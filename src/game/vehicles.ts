// Vehicle manager: spawning, despawning, LOD, vehicle-to-vehicle collisions, nearest queries.
import * as THREE from 'three';
import { VEHICLE_SPECS, type QualityPreset } from '../config';
import { hash2 } from '../core/rng';
import type { GameMaterials } from '../world/materials';
import { groundHeightAt, WATER_LEVEL } from '../world/terrain';
import { VehicleEntity, type VehicleHooks, type VehicleOwner } from './vehiclePhysics';

export interface SpawnOptions {
  color?: string;
  owner?: VehicleOwner;
  label?: string;
  locked?: boolean;
  noDespawn?: boolean;
  withLow?: boolean;
  y?: number;
  colorIndex?: number;
  health?: number;
}

export interface VehicleManagerHooks {
  onImpact?: (v: VehicleEntity, strength: number, x: number, z: number, kind: 'wall' | 'terrain' | 'water') => void;
  onWreckTick?: (v: VehicleEntity, dt: number) => void;
  onVehicleCollision?: (a: VehicleEntity, b: VehicleEntity, strength: number, x: number, z: number) => void;
  floorAt?: (x: number, z: number, entityY: number) => number;
}

export function pickVehicleColor(specId: string, seed: number): string {
  const spec = VEHICLE_SPECS[specId] ?? VEHICLE_SPECS.sedan;
  const i = Math.floor(hash2(seed, 17, 991) * spec.colors.length) % spec.colors.length;
  return spec.colors[i];
}

export class VehicleManager {
  readonly vehicles: VehicleEntity[] = [];
  readonly root = new THREE.Group();
  private nextId = 1;
  hooks: VehicleManagerHooks = {};
  private tmpFloor = (x: number, z: number, y: number): number => groundHeightAt(x, z, y);

  constructor(readonly mats: GameMaterials) {
    this.root.name = 'vehicles';
  }

  spawn(specId: string, x: number, z: number, heading: number, opts: SpawnOptions = {}): VehicleEntity {
    const spec = VEHICLE_SPECS[specId] ? specId : 'sedan';
    const specDef = VEHICLE_SPECS[spec];
    let color = opts.color;
    if (!color) {
      if (opts.colorIndex !== undefined) color = specDef.colors[opts.colorIndex % specDef.colors.length];
      else color = pickVehicleColor(spec, this.nextId * 131 + Math.round(x) * 7 + Math.round(z) * 3);
    }
    const ent = new VehicleEntity(this.nextId++, spec, color, this.mats, { withLow: opts.withLow });
    ent.owner = opts.owner ?? 'parked';
    ent.label = opts.label ?? '';
    ent.locked = !!opts.locked;
    ent.noDespawn = !!opts.noDespawn;
    if (opts.health !== undefined) ent.health = opts.health;
    const y = opts.y ?? (specDef.isBoat ? WATER_LEVEL : groundHeightAt(x, z, 999));
    ent.teleport(x, y, z, heading);
    this.vehicles.push(ent);
    this.root.add(ent.visual.group);
    return ent;
  }

  remove(v: VehicleEntity): void {
    const i = this.vehicles.indexOf(v);
    if (i >= 0) this.vehicles.splice(i, 1);
    v.dispose();
  }

  clear(keep?: (v: VehicleEntity) => boolean): void {
    for (const v of Array.from(this.vehicles)) {
      if (keep && keep(v)) continue;
      this.remove(v);
    }
  }

  nearest(x: number, z: number, maxDist: number, filter?: (v: VehicleEntity) => boolean): VehicleEntity | null {
    let best: VehicleEntity | null = null;
    let bestD = maxDist;
    for (const v of this.vehicles) {
      if (filter && !filter(v)) continue;
      // Distance to the vehicle's side (approx): subtract half width.
      const d = Math.hypot(v.x - x, v.z - z) - v.width * 0.45;
      if (d < bestD) { bestD = d; best = v; }
    }
    return best;
  }

  findById(id: number): VehicleEntity | null {
    return this.vehicles.find((v) => v.id === id) ?? null;
  }

  private currentCollision: VehicleHooks['collision'] | null = null;
  private driveHooks: VehicleHooks | null = null;
  setCollision(c: VehicleHooks['collision']): void { this.currentCollision = c; this.driveHooks = null; }

  /** Drive one vehicle with its owner's controls, using shared world hooks. */
  drive(v: VehicleEntity, dt: number, ctrl: import('./vehiclePhysics').VehicleControls): void {
    if (!this.currentCollision) return;
    if (!this.driveHooks) {
      const col = this.currentCollision;
      this.driveHooks = {
        collision: col,
        floorAt: (x, z, y) => (this.hooks.floorAt ?? this.tmpFloor)(x, z, y),
        onImpact: (veh, strength, x, z, kind) => this.hooks.onImpact?.(veh, strength, x, z, kind),
      };
    }
    v.drive(dt, ctrl, this.driveHooks);
  }

  /** Per-frame bookkeeping: LOD, wreck effects, vehicle-vehicle collisions. Entities are driven by their owners. */
  update(dt: number, px: number, pz: number, _quality: QualityPreset, focus: VehicleEntity | null): void {
    let highCount = 0;
    for (const v of this.vehicles) {
      const special = v === focus || v.owner === 'police' || v.owner === 'mission' || v.owner === 'escape' || v.owner === 'player';
      const d2 = (v.x - px) ** 2 + (v.z - pz) ** 2;
      const high = special || d2 < 115 * 115;
      v.setLod(high);
      if (high) highCount++;
      if (v.dead) this.hooks.onWreckTick?.(v, dt);
    }
    this.resolveVehicleCollisions(dt);
    void highCount;
  }

  private resolveVehicleCollisions(_dt: number): void {
    const list = this.vehicles;
    for (let i = 0; i < list.length; i++) {
      const a = list[i];
      for (let j = i + 1; j < list.length; j++) {
        const b = list[j];
        if (a.isBoat !== b.isBoat) continue;
        const dx = b.x - a.x, dz = b.z - a.z;
        const reach = (a.length + b.length) * 0.5 + 1.0;
        if (Math.abs(dx) > reach || Math.abs(dz) > reach) continue;
        if (dx * dx + dz * dz > reach * reach) continue;
        // Two circles per vehicle along its length approximate an oriented box.
        const ca = this.circlePositions(a), cb = this.circlePositions(b);
        const ra = Math.max(0.75, a.width * 0.5), rb = Math.max(0.75, b.width * 0.5);
        let bestOverlap = 0, bnx = 0, bnz = 0;
        for (const pa of ca) {
          for (const pb of cb) {
            const ddx = pb.x - pa.x, ddz = pb.z - pa.z;
            const d = Math.hypot(ddx, ddz);
            const overlap = ra + rb - d;
            if (overlap > bestOverlap && d > 0.001) {
              bestOverlap = overlap; bnx = ddx / d; bnz = ddz / d;
            } else if (overlap > bestOverlap && d <= 0.001) {
              bestOverlap = overlap; bnx = dx !== 0 ? Math.sign(dx) : 1; bnz = dz !== 0 ? Math.sign(dz) : 0;
            }
          }
        }
        if (bestOverlap <= 0) continue;
        // Separate
        const ma = a.spec.mass, mb = b.spec.mass;
        const wa = mb / (ma + mb), wb = ma / (ma + mb);
        const push = Math.min(bestOverlap, 1.5);
        a.x -= bnx * push * wa; a.z -= bnz * push * wa;
        b.x += bnx * push * wb; b.z += bnz * push * wb;
        // Velocity impulse along the normal
        const rel = (b.vx - a.vx) * bnx + (b.vz - a.vz) * bnz;
        if (rel < 0) {
          const e = 0.22;
          const imp = -(1 + e) * rel / (1 / ma + 1 / mb);
          a.vx -= (imp / ma) * bnx; a.vz -= (imp / ma) * bnz;
          b.vx += (imp / mb) * bnx; b.vz += (imp / mb) * bnz;
          // Recompute forward speeds
          a.speed = a.vx * Math.sin(a.heading) + a.vz * Math.cos(a.heading);
          b.speed = b.vx * Math.sin(b.heading) + b.vz * Math.cos(b.heading);
          const strength = -rel;
          if (strength > 5) {
            const dmg = Math.min(60, (strength - 4) * 1.15);
            a.applyDamage(dmg * (mb / (ma + mb)) * 2 * 0.5 + dmg * 0.25);
            b.applyDamage(dmg * (ma / (ma + mb)) * 2 * 0.5 + dmg * 0.25);
            this.hooks.onVehicleCollision?.(a, b, strength, (a.x + b.x) / 2, (a.z + b.z) / 2);
            if (a.dead) a.sirenOn = false;
            if (b.dead) b.sirenOn = false;
          }
        }
        // Small yaw kick
        if (!a.isBoat && !a.airborne) a.yawRate += 0;
        if (!b.isBoat && !b.airborne) b.yawRate += 0;
        // Wake sleeping vehicles
        a.aiStuck = 0; b.aiStuck = 0;
      }
    }
  }

  private circlePositions(v: VehicleEntity): Array<{ x: number; z: number }> {
    const fx = Math.sin(v.heading), fz = Math.cos(v.heading);
    const off = v.length * 0.23;
    return [{ x: v.x + fx * off, z: v.z + fz * off }, { x: v.x - fx * off, z: v.z - fz * off }];
  }
}
