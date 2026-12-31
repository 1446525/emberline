// Traffic system: ambient AI vehicles follow road lanes, obey signals and avoid each other.
// Parked cars are placed deterministically along city blocks near the player.
import { CITY, PARKED_MIX, QUALITY_PRESETS, TRAFFIC_MIX, type QualityPreset } from '../config';
import { bayBridgeProjection } from '../world/layout';
import { blockBounds, cityNodeExists, cityRoadHalf, cityXLine, cityZLine, inHarborWater } from '../world/layout';
import { ROADS, type RoadEdge } from '../world/roads';
import { regionAt, terrainHeight } from '../world/terrain';
import { clamp, hash2 } from '../core/rng';
import type { VehicleEntity } from './vehiclePhysics';
import { vehControls } from './vehiclePhysics';
import type { VehicleManager } from './vehicles';

function wrapAngle(a: number): number {
  while (a > Math.PI) a -= Math.PI * 2;
  while (a < -Math.PI) a += Math.PI * 2;
  return a;
}

export interface AiRoute {
  lane: Array<{ x: number; y: number; z: number }>;
  idx: number;
  edgeId: number;
  dir: 1 | -1;
  stuckT: number;
  honkT: number;
  blockedT: number;
}

export class TrafficManager {
  readonly routes = new Map<number, AiRoute>();
  private parkedKeys = new Set<string>();
  private spawnTimer = 2;
  private parkedTimer = 0;
  onVehicleHorn: ((x: number, z: number) => void) | null = null;

  constructor(readonly vm: VehicleManager) {}

  reset(): void {
    this.routes.clear();
    this.parkedKeys.clear();
    this.spawnTimer = 1.5;
  }

  // ---------------------------------------------------------------------------
  // Ambient traffic
  // ---------------------------------------------------------------------------

  private pickTrafficSpec(px: number, pz: number): string {
    const region = regionAt(px, pz);
    const r = Math.random();
    if (region === 'city') return TRAFFIC_MIX[Math.floor(Math.random() * TRAFFIC_MIX.length)];
    if (region === 'countryside') return r < 0.42 ? 'pickup' : r < 0.7 ? 'suv' : r < 0.85 ? 'sedan' : r < 0.94 ? 'van' : 'truck';
    return r < 0.38 ? 'pickup' : r < 0.62 ? 'suv' : r < 0.76 ? 'sedan' : r < 0.9 ? 'van' : 'muscle';
  }

  private isBridgeEdge(e: RoadEdge): boolean { return e.bridge; }

  private randomLanePose(px: number, pz: number, minD: number, maxD: number): { edge: RoadEdge; dir: 1 | -1; x: number; z: number; heading: number; y: number; idx: number } | null {
    // Narrow the candidate edges to the neighbourhood first; the city grid now has thousands of edges.
    const near = ROADS.edgesNear(px, pz, Math.max(1, minD - 90), maxD + 90, (e) => !e.tunnel);
    if (near.length === 0) return null;
    for (let attempt = 0; attempt < 18; attempt++) {
      const e = near[Math.floor(Math.random() * near.length)];
      if (e.tunnel) continue;
      const m = e.points[Math.floor(e.points.length / 2)];
      const d = Math.hypot(m.x - px, m.z - pz);
      if (d < minD - e.length * 0.5 || d > maxD + e.length * 0.5) continue;
      if (e.bridge) {
        // Only spawn on the bridge when the player is on or close to it.
        const b = bayBridgeProjection(px, pz);
        if (b.along < -120 || b.along > b.length + 120) continue;
      }
      const dir: 1 | -1 = Math.random() < 0.5 ? 1 : -1;
      const t = 0.15 + Math.random() * 0.7;
      const lane = ROADS.lanePoints(e.id, dir);
      if (lane.length < 2) continue;
      const idx = Math.min(lane.length - 1, Math.floor(t * (lane.length - 1)));
      const p = lane[idx];
      const q = lane[Math.min(lane.length - 1, idx + 1)];
      const heading = Math.atan2(q.x - p.x, q.z - p.z) || Math.atan2(lane[idx].x - lane[Math.max(0, idx - 1)].x, lane[idx].z - lane[Math.max(0, idx - 1)].z);
      const dd = Math.hypot(p.x - px, p.z - pz);
      if (dd < minD * 0.75 || dd > maxD) continue;
      return { edge: e, dir, x: p.x, z: p.z, heading, y: p.y, idx };
    }
    return null;
  }

  private spawnAmbient(px: number, pz: number): VehicleEntity | null {
    const pose = this.randomLanePose(px, pz, 55, 135);
    if (!pose) return null;
    const spec = this.pickTrafficSpec(px, pz);
    // Do not spawn on top of another vehicle
    for (const v of this.vm.vehicles) {
      if ((v.x - pose.x) ** 2 + (v.z - pose.z) ** 2 < 64) return null;
    }
    const v = this.vm.spawn(spec, pose.x, pose.z, pose.heading, { owner: 'traffic', y: pose.y });
    this.routes.set(v.id, { lane: ROADS.lanePoints(pose.edge.id, pose.dir), idx: pose.idx, edgeId: pose.edge.id, dir: pose.dir, stuckT: 0, honkT: 0, blockedT: 0 });
    return v;
  }

  private trafficCount(): number {
    let n = 0;
    for (const v of this.vm.vehicles) if (v.owner === 'traffic') n++;
    return n;
  }

  // ---------------------------------------------------------------------------
  // Parked cars
  // ---------------------------------------------------------------------------

  ensureParked(px: number, pz: number): void {
    if (regionAt(px, pz) !== 'city') return;
    // Find the city block cell nearest the player and scan a 3x3 ring of blocks.
    const bi = Math.floor((px - CITY.x0) / CITY.step);
    const bj = Math.floor((pz - CITY.z0) / CITY.step);
    for (let oi = -1; oi <= 1; oi++) {
      for (let oj = -1; oj <= 1; oj++) {
        const i = bi + oi, j = bj + oj;
        if (i < 0 || j < 0 || i >= CITY.lines || j >= CITY.lines) continue;
        if (!cityNodeExists(i, j) || !cityNodeExists(i + 1, j) || !cityNodeExists(i, j + 1) || !cityNodeExists(i + 1, j + 1)) continue;
        const b = blockBounds(i, j);
        if (b.water || inHarborWater(b.cx, b.cz)) continue;
        let n = 1 + Math.floor(hash2(i, j, 501) * 3);
        for (let side = 0; side < 4; side++) {
          const key = `${i},${j},${side}`;
          if (this.parkedKeys.has(key)) continue;
          const h = hash2(i * 7 + side, j * 3 + 1, 733);
          if (h > 0.5) continue; // 50% chance a parked car on this side
          if (this.parkedKeys.size > 260) break;
          this.parkedKeys.add(key);
          const t = 0.22 + 0.56 * hash2(i * 13 + side, j * 11 + 5, 911);
          let x = b.cx, z = b.cz, heading = 0, specId = '';
          const specIdx = Math.floor(hash2(i * 5 + side, j * 17 + 3, 313) * PARKED_MIX.length) % PARKED_MIX.length;
          specId = PARKED_MIX[specIdx];
          if (side === 0) { // north curb, car faces west (parked along +x direction)
            x = b.minX + (b.maxX - b.minX) * t; z = b.minZ + cityRoadHalf(j, 'z') + 2.35; heading = -Math.PI / 2;
          } else if (side === 1) { // south curb
            x = b.minX + (b.maxX - b.minX) * t; z = b.maxZ - cityRoadHalf(j + 1, 'z') - 2.35; heading = Math.PI / 2;
          } else if (side === 2) { // west curb
            x = b.minX + cityRoadHalf(i, 'x') + 2.35; z = b.minZ + (b.maxZ - b.minZ) * t; heading = Math.PI;
          } else {
            x = b.maxX - cityRoadHalf(i + 1, 'x') - 2.35; z = b.minZ + (b.maxZ - b.minZ) * t; heading = 0;
          }
          // Skip if too close to the player
          if ((x - px) ** 2 + (z - pz) ** 2 < 100) continue;
          // Skip if occupied
          let occupied = false;
          for (const v of this.vm.vehicles) {
            if ((v.x - x) ** 2 + (v.z - z) ** 2 < 30) { occupied = true; break; }
          }
          if (occupied) continue;
          // Leave some blocks open for the fixed POI parking; random spacing by block index
          if ((i + j + side) % 6 === 0 && n >= 2) continue;
          this.vm.spawn(specId, x, z, heading, { owner: 'parked', y: 0 });
          if (n-- <= 0) break;
        }
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Per-frame update
  // ---------------------------------------------------------------------------

  update(dt: number, px: number, pz: number, time: number, quality: QualityPreset, focus: VehicleEntity | null): void {
    this.ensurePopulation(dt, px, pz, quality, focus);
    this.updateVehicles(dt, px, pz, time, focus);
    // Periodic parked scan
    this.parkedTimer -= dt;
    if (this.parkedTimer <= 0) {
      this.parkedTimer = 1.5;
      this.ensureParked(px, pz);
    }
  }

  private ensurePopulation(dt: number, px: number, pz: number, quality: QualityPreset, focus: VehicleEntity | null): void {
    this.spawnTimer -= dt;
    const region = regionAt(px, pz);
    const target = Math.round(quality.traffic * (region === 'city' ? 1 : 0.45));
    // Despawn distant or dead traffic
    for (const v of Array.from(this.vm.vehicles)) {
      if (v.owner !== 'traffic') continue;
      const d = Math.hypot(v.x - px, v.z - pz);
      if (d > 185 || v.dead || v.submerged || (focus === v)) {
        this.routes.delete(v.id);
        if (v.dead || v.submerged) v.owner = 'parked'; // leave wrecks behind briefly
        else this.vm.remove(v);
      }
    }
    if (this.trafficCount() >= target) return;
    if (this.spawnTimer > 0) return;
    this.spawnTimer = 0.22;
    // Do not spawn while the player is in a long tunnel or far outside
    const maxAttempts = 3;
    for (let i = 0; i < maxAttempts; i++) {
      const sp = this.spawnAmbient(px, pz);
      if (sp) break;
    }
    void terrainHeight;
  }

  private updateVehicles(dt: number, px: number, pz: number, time: number, focus: VehicleEntity | null): void {
    const vehicles = this.vm.vehicles;
    for (const v of vehicles) {
      const route = this.routes.get(v.id);
      if (!route || v.owner !== 'traffic' || v === focus) continue;
      // Too far from the player: stop simulating
      const distP = Math.hypot(v.x - px, v.z - pz);
      if (distP > 200) continue;
      this.driveAI(v, route, dt, time, px, pz);
    }
  }

  /** Shared lane-following controller used by traffic (and optional police cruising). */
  driveAI(v: VehicleEntity, route: AiRoute, dt: number, time: number, _px: number, _pz: number): void {
    const lane = route.lane;
    if (route.idx >= lane.length) route.idx = lane.length - 1;
    const target = lane[route.idx];
    let dx = target.x - v.x, dz = target.z - v.z;
    let dist = Math.hypot(dx, dz);
    // Advance along the lane
    let guard = 0;
    while (dist < Math.max(3.2, v.speed * 0.28 + 2.0) && guard++ < 6) {
      if (route.idx >= lane.length - 1) { this.advanceEdge(v, route, time); break; }
      route.idx++;
      const t2 = lane[route.idx];
      dx = t2.x - v.x; dz = t2.z - v.z; dist = Math.hypot(dx, dz);
    }
    const tgt = lane[Math.min(route.idx, lane.length - 1)];
    const bearing = Math.atan2(tgt.x - v.x, tgt.z - v.z);
    const err = wrapAngle(bearing - v.heading);
    const steer = clamp(-err * 2.1, -1, 1);

    const edge = ROADS.edges[route.edgeId];
    const endNode = route.dir === 1 ? edge.b : edge.a;
    const remaining = this.remainingOnEdge(v, route);
    let desired = edge.speedLimit;

    // Slow for sharp corners toward the end of the edge
    const node = ROADS.nodes[endNode];
    if (remaining < 26) {
      // Check the angle of the next edge (if known) via adjacency heuristic: slow down for turns
      desired = Math.min(desired, 7.5 + remaining * 0.28);
    }
    // Traffic signal at the end of the edge (or very close)
    if (node.signal && remaining < 20) {
      const green = ROADS.signalGreen(node, edge.axis, time);
      if (!green) {
        if (remaining > 8) desired = Math.min(desired, Math.max(0, (remaining - 7) * 0.9));
        else desired = 0;
      }
    }
    // Bridge single-lane caution
    if (edge.bridge) desired = Math.min(desired, 15);

    // Car-following: look for vehicles ahead in our lane
    const fx = Math.sin(v.heading), fz = Math.cos(v.heading);
    let blockDist = 99;
    for (const o of this.vm.vehicles) {
      if (o === v) continue;
      const ox = o.x - v.x, oz = o.z - v.z;
      const fwd = ox * fx + oz * fz;
      if (fwd < 0.5 || fwd > 18) continue;
      const side = Math.abs(ox * fz - oz * fx);
      if (side > 2.6 + o.width * 0.3) continue;
      if (o.dead) { if (fwd < 7) { blockDist = Math.min(blockDist, fwd); } continue; }
      blockDist = Math.min(blockDist, fwd - o.length * 0.5 - v.length * 0.5);
    }
    if (blockDist < 14) {
      desired = Math.min(desired, Math.max(0, (blockDist - 1.6) * 1.15));
      route.blockedT += dt;
      if (route.blockedT > 3.5 && route.honkT <= 0) {
        route.honkT = 2.5;
        this.onVehicleHorn?.(v.x, v.z);
      }
    } else {
      route.blockedT = Math.max(0, route.blockedT - dt * 0.5);
    }
    route.honkT -= dt;
    // Slow slightly for the lane curvature: based on steering magnitude
    desired = Math.min(desired, edge.speedLimit * (1.05 - Math.abs(steer) * 0.35));

    const errSpeed = desired - v.speed;
    let throttle = 0, brake = 0;
    if (errSpeed > 0.3) throttle = clamp(errSpeed * 0.55, 0, 1);
    else if (errSpeed < -0.4) brake = clamp(-errSpeed * 0.42, 0, 1);
    if (desired < 0.05) { throttle = 0; brake = 1; }

    // Stuck detection
    if (v.speed > 0.6) route.stuckT = 0; else route.stuckT += dt;
    if (route.stuckT > 6) {
      route.blockedT += 0;
      // If truly wedged, teleport onto the next lane point or despawn
      if (route.stuckT > 9) {
        const p = lane[Math.min(lane.length - 1, route.idx)];
        const q = lane[Math.min(lane.length - 1, route.idx + 1)];
        v.teleport(p.x, p.y, p.z, Math.atan2(q.x - p.x, q.z - p.z));
        route.stuckT = 0;
      }
    }
    this.vm.drive(v, dt, vehControls(throttle, brake, steer, false));
  }

  private remainingOnEdge(v: VehicleEntity, route: AiRoute): number {
    const lane = route.lane;
    let rem = 0;
    const last = lane[lane.length - 1];
    // Distance to the final lane point + distance from the final lane point to the actual node
    const edge = ROADS.edges[route.edgeId];
    const endNode = route.dir === 1 ? edge.b : edge.a;
    const n = ROADS.nodes[endNode];
    rem = Math.hypot(last.x - v.x, last.z - v.z) + Math.hypot(n.x - last.x, n.z - last.z);
    for (let i = route.idx; i < lane.length - 1 && i < route.idx + 3; i++) {
      rem += Math.hypot(lane[i + 1].x - lane[i].x, lane[i + 1].z - lane[i].z);
    }
    return rem;
  }

  private advanceEdge(v: VehicleEntity, route: AiRoute, _time: number): void {
    const edge = ROADS.edges[route.edgeId];
    const endNode = route.dir === 1 ? edge.b : edge.a;
    const next = ROADS.chooseNextEdge(endNode, edge.id, route.dir, Math.random());
    if (!next) {
      // Dead end: turn around
      route.dir = route.dir === 1 ? -1 : 1;
      route.lane = ROADS.lanePoints(route.edgeId, route.dir);
      route.idx = 1;
      return;
    }
    const ne = ROADS.edges[next.edgeId];
    if (ne.tunnel) {
      // Avoid tunnels for ambient traffic: pick again, else U-turn
      const alt = ROADS.outgoing(endNode).find((a) => a.edgeId !== edge.id && !ROADS.edges[a.edgeId].tunnel && a.edgeId !== next.edgeId);
      if (!alt) {
        route.dir = route.dir === 1 ? -1 : 1;
        route.lane = ROADS.lanePoints(route.edgeId, route.dir);
        route.idx = 1;
        return;
      }
      route.edgeId = alt.edgeId; route.dir = alt.dir;
      route.lane = ROADS.lanePoints(alt.edgeId, alt.dir);
      route.idx = 1;
      return;
    }
    route.edgeId = next.edgeId;
    route.dir = next.dir;
    route.lane = ROADS.lanePoints(next.edgeId, next.dir);
    route.idx = 1;
    void v;
  }
}

export function makeRoute(edgeId: number, dir: 1 | -1, idx = 0): AiRoute {
  return { lane: ROADS.lanePoints(edgeId, dir), idx, edgeId, dir, stuckT: 0, honkT: 0, blockedT: 0 };
}

void QUALITY_PRESETS; void cityXLine; void cityZLine;
