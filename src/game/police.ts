// Wanted level, police dispatch, pursuit driving, foot officers, roadblocks, helicopter and search decay.
import * as THREE from 'three';
import { QUALITY_PRESETS, type QualityPreset } from '../config';
import { angleDelta, clamp } from '../core/rng';
import type { CollisionWorld } from '../world/collision';
import type { GameMaterials } from '../world/materials';
import { ROADS, type RoadEdge } from '../world/roads';
import { regionAt, WATER_LEVEL } from '../world/terrain';
import type { Ped } from './pedestrians';
import type { PedManager } from './pedestrians';
import { makeRoute, type AiRoute, type TrafficManager } from './traffic';
import type { VehicleEntity } from './vehiclePhysics';
import { vehControls } from './vehiclePhysics';
import type { VehicleManager } from './vehicles';

export interface PoliceHooks {
  onOfficerShoot?: (ped: Ped | null, dist: number, source: 'cop' | 'thug' | 'heli') => void;
  onBusted?: () => void;
  onHeatChange?: (stars: number) => void;
  onRadio?: (text: string) => void;
}

interface Unit {
  veh: VehicleEntity;
  state: 'patrol' | 'chase' | 'deploy' | 'blockade' | 'abandoned';
  modeT: number;
  stuckT: number;
  reverseT: number;
  reverseSteer: number;
  patrol: AiRoute | null;
  shootT: number;
  age: number;
  officersSpawned: number;
}

export interface PlayerPose {
  x: number; y: number; z: number;
  heading: number; vx: number; vz: number;
  inVehicle: VehicleEntity | null;
  insideInterior: boolean;
  alive: boolean;
  speed: number;
}

export class PoliceSystem {
  heat = 0;
  searchTimer = 0;
  lastKnown = { x: 0, z: 0 };
  bustT = 0;
  units: Unit[] = [];
  patrol: Unit | null = null;
  officers = new Set<Ped>();
  sirenLevel = 0;
  heliActive = false;
  heliX = 0; heliY = 120; heliZ = 0;
  private heliPhase = 0;
  private heliShootT = 2.5;
  private dispatchT = 1.2;
  private roadblockT = 10;
  private patrolT = 0;
  private ackT = 0;
  private lastAckStars = 0;
  private heliGroup: THREE.Group;
  private heliRotor: THREE.Object3D;
  private heliTail: THREE.Object3D;
  private heliBeam: THREE.Mesh;
  hooks: PoliceHooks = {};

  constructor(
    readonly vm: VehicleManager, readonly peds: PedManager, readonly collision: CollisionWorld,
    scene: THREE.Scene, mats: GameMaterials,
  ) {
    this.heliGroup = this.buildHeli(mats);
    this.heliGroup.visible = false;
    scene.add(this.heliGroup);
    this.heliRotor = this.heliGroup.getObjectByName('rotor')!;
    this.heliTail = this.heliGroup.getObjectByName('tailrotor')!;
    this.heliBeam = this.heliGroup.getObjectByName('beam') as THREE.Mesh;
  }

  private buildHeli(mats: GameMaterials): THREE.Group {
    const g = new THREE.Group();
    g.name = 'police_heli';
    const dark = mats.get('police_uniform');
    const glass = mats.get('glass_dark');
    const body = new THREE.Mesh(new THREE.SphereGeometry(1.5, 12, 8), dark);
    body.scale.set(1.0, 0.95, 1.65); body.position.y = 0; g.add(body);
    const cab = new THREE.Mesh(new THREE.SphereGeometry(1.05, 10, 8), glass);
    cab.scale.set(0.92, 0.8, 1.15); cab.position.set(0, 0.22, 1.2); g.add(cab);
    const boom = new THREE.Mesh(new THREE.BoxGeometry(0.42, 0.42, 4.2), dark);
    boom.position.set(0, 0.25, -3.1); g.add(boom);
    const fin = new THREE.Mesh(new THREE.BoxGeometry(0.14, 1.3, 0.9), dark);
    fin.position.set(0, 0.8, -4.9); g.add(fin);
    const stab = new THREE.Mesh(new THREE.BoxGeometry(2.1, 0.1, 0.55), mats.get('white_trim'));
    stab.position.set(0, 0.3, -4.5); g.add(stab);
    // Skids
    for (const sx of [-0.95, 0.95]) {
      const skid = new THREE.Mesh(new THREE.BoxGeometry(0.1, 0.1, 3.4), mats.get('dark_trim'));
      skid.position.set(sx, -1.25, 0.1); g.add(skid);
      for (const lz of [-1.0, 1.0]) {
        const strut = new THREE.Mesh(new THREE.BoxGeometry(0.08, 0.7, 0.08), mats.get('dark_trim'));
        strut.position.set(sx, -0.9, lz); g.add(strut);
      }
    }
    const rotor = new THREE.Group(); rotor.name = 'rotor'; rotor.position.set(0, 1.25, 0);
    for (let i = 0; i < 2; i++) {
      const blade = new THREE.Mesh(new THREE.BoxGeometry(11.5, 0.06, 0.34), mats.get('dark_trim'));
      blade.rotation.y = i * Math.PI / 2; rotor.add(blade);
    }
    const mast = new THREE.Mesh(new THREE.CylinderGeometry(0.12, 0.16, 0.7, 6), mats.get('galvanized'));
    mast.position.y = -0.35; rotor.add(mast);
    g.add(rotor);
    const tail = new THREE.Group(); tail.name = 'tailrotor'; tail.position.set(0.16, 0.85, -4.95);
    const tb = new THREE.Mesh(new THREE.BoxGeometry(0.05, 1.5, 0.18), mats.get('dark_trim'));
    tail.add(tb);
    const tb2 = new THREE.Mesh(new THREE.BoxGeometry(0.05, 0.18, 1.5), mats.get('dark_trim'));
    tail.add(tb2);
    g.add(tail);
    // Nav lights + light beam
    const red = new THREE.Mesh(new THREE.SphereGeometry(0.12, 6, 4), mats.get('neon_red'));
    red.position.set(-1.2, 0.4, 0); g.add(red);
    const blue = new THREE.Mesh(new THREE.SphereGeometry(0.12, 6, 4), mats.get('neon_blue'));
    blue.position.set(1.2, 0.4, 0); g.add(blue);
    const beamMat = new THREE.MeshBasicMaterial({ color: 0xfff1c0, transparent: true, opacity: 0.085, depthWrite: false, blending: THREE.AdditiveBlending, side: THREE.DoubleSide, fog: false });
    const beam = new THREE.Mesh(new THREE.ConeGeometry(7.5, 40, 18, 1, true), beamMat);
    beam.position.set(0, -20.5, 3); beam.rotation.x = -0.12; beam.name = 'beam';
    g.add(beam);
    g.scale.setScalar(1.3);
    return g;
  }

  get wantedStars(): number { return Math.ceil(this.heat - 0.001); }
  get searching(): boolean { return this.heat > 0 && this.searchTimer > 0 && this.searchTimer < 10; }

  // ---------------------------------------------------------------------------
  // Public control
  // ---------------------------------------------------------------------------

  /** Report a crime. `stars` is the minimum wanted level for the crime. */
  reportCrime(stars: number, x: number, z: number): void {
    if (stars <= 0) return;
    const old = this.wantedStars;
    this.heat = clamp(Math.max(this.heat, stars), 0, 5);
    this.lastKnown = { x, z };
    this.searchTimer = 12 + this.heat * 3;
    this.dispatchT = Math.min(this.dispatchT, this.heat >= 3 ? 0.4 : 1.4);
    if (this.wantedStars > old) {
      this.hooks.onHeatChange?.(this.wantedStars);
      if (old === 0) this.hooks.onRadio?.('All units: suspect reported. Code 3.');
    }
  }

  /** Raise heat by one star (used for escalation when police are assaulted). */
  escalate(x: number, z: number): void {
    const old = this.wantedStars;
    this.heat = clamp(Math.ceil(this.heat - 0.001) + 1, 0, 5);
    this.lastKnown = { x, z };
    this.searchTimer = 13 + this.heat * 3;
    if (this.wantedStars > old) this.hooks.onHeatChange?.(this.wantedStars);
  }

  clearWanted(quiet = false): void {
    const had = this.wantedStars > 0;
    this.heat = 0; this.searchTimer = 0; this.bustT = 0; this.heliActive = false;
    this.heliGroup.visible = false;
    for (const u of this.units) {
      if (u.state === 'abandoned') continue;
      if (u.patrol) { u.state = 'patrol'; u.veh.sirenOn = false; }
      else { u.state = 'abandoned'; u.modeT = 0; u.veh.sirenOn = false; }
    }
    this.peds.setCopsHostile(false);
    for (const o of Array.from(this.officers)) { o.hostile = false; }
    if (had && !quiet) this.hooks.onHeatChange?.(0);
  }

  reset(): void {
    this.clearWanted(true);
    for (const u of this.units) { this.vm.remove(u.veh); }
    this.units = [];
    for (const o of Array.from(this.officers)) { if (this.peds.peds.includes(o)) this.peds.remove(o); }
    this.officers.clear();
    this.heat = 0; this.searchTimer = 0; this.bustT = 0; this.dispatchT = 1.2; this.roadblockT = 10; this.patrolT = 0;
    this.heliGroup.visible = false; this.heliActive = false;
  }

  /** Officer sees a crime / player: refresh the search timer. */
  notifySpotted(x: number, z: number): void {
    this.lastKnown = { x, z };
    if (this.heat > 0) this.searchTimer = Math.max(this.searchTimer, 12);
  }

  /** Called by the game when the player steals/enters a police vehicle. */
  onPoliceCarStolen(x: number, z: number): void {
    this.reportCrime(Math.min(3, Math.max(2, this.wantedStars + 1)), x, z);
  }

  // ---------------------------------------------------------------------------
  // Per-frame update
  // ---------------------------------------------------------------------------

  update(dt: number, time: number, player: PlayerPose, quality: QualityPreset, traffic: TrafficManager): void {
    const stars = this.wantedStars;
    const peds = this.peds;
    // Found-player check: any active unit close to the player with rough line of sight
    let nearestUnit = Infinity;
    let nearestOfficer = Infinity;
    let officerForBust: Ped | null = null;
    if (player.alive && !player.insideInterior) {
      for (const u of this.units) {
        if (u.veh.dead) continue;
        const d = Math.hypot(u.veh.x - player.x, u.veh.z - player.z);
        if (d < 70 && u.state !== 'abandoned' && d < nearestUnit) nearestUnit = d;
      }
      for (const o of this.officers) {
        if (o.dead) continue;
        const d = Math.hypot(o.x - player.x, o.z - player.z);
        if (d < 55 && d < nearestOfficer) nearestOfficer = d;
        if (stars > 0 && !player.inVehicle && d < 2.5) officerForBust = o;
      }
    }
    const seen = nearestUnit < 62 || nearestOfficer < 45;

    if (stars > 0) {
      if (seen && player.alive) {
        this.lastKnown = { x: player.x, z: player.z };
        if (player.inVehicle) { this.lastKnown.x += player.vx * 0.6; this.lastKnown.z += player.vz * 0.6; }
        this.searchTimer = 11 + stars * 2.5;
      } else {
        // Hide timer only counts down when the player is not being observed
        this.searchTimer -= dt;
        if (this.searchTimer <= 0) {
          this.heat = Math.max(0, this.heat - 1);
          this.searchTimer = this.heat > 0 ? 7 : 0;
          this.hooks.onHeatChange?.(this.wantedStars);
          if (this.heat <= 0) {
            this.clearWanted(true);
            this.hooks.onRadio?.('Suspect lost. Units return to patrol.');
          } else {
            this.hooks.onRadio?.('Search narrowing. Suspect may still be nearby.');
          }
        }
      }
      // Busted check
      if (officerForBust && !player.inVehicle && player.alive) {
        this.bustT += dt;
        if (this.bustT > 1.15) {
          this.bustT = 0;
          this.hooks.onBusted?.();
        }
      } else {
        this.bustT = Math.max(0, this.bustT - dt * 2);
      }
    } else {
      this.bustT = 0;
      // Acknowledge radio spam throttle
      this.ackT -= dt;
    }
    void this.ackT; void this.lastAckStars;

    // --- Patrol (0 stars) / dispatch -----------------------------------------
    if (stars === 0) {
      this.updatePatrol(dt, player, traffic, quality);
    } else {
      // Keep patrol car, if any, or convert to chase
      this.dispatchT -= dt;
      const chaseUnits = this.units.filter((u) => u.state === 'chase' || u.state === 'deploy').length;
      const wantedUnits = [1, 2, 2, 3, 4, 5][stars - 1] ?? 1;
      if (this.dispatchT <= 0 && chaseUnits < wantedUnits) {
        this.dispatchT = stars >= 4 ? 3.2 : stars >= 2 ? 4.2 : 5.5;
        if (this.units.length < 7) this.spawnChaseUnit(player);
      }
    }

    // --- Roadblocks (3+ stars) ------------------------------------------------
    if (stars >= 3) {
      this.roadblockT -= dt;
      if (this.roadblockT <= 0) {
        this.roadblockT = 24;
        const existing = this.units.filter((u) => u.state === 'blockade').length;
        if (existing < 2 && this.units.length < 8) this.spawnRoadblock(player);
      }
    }

    // --- Helicopter (4+ stars) -------------------------------------------------
    if (stars >= 4 && player.alive && !player.insideInterior) {
      if (!this.heliActive) {
        this.heliActive = true;
        this.heliPhase = Math.atan2(player.x - (player.x + 40), 1);
        this.heliX = player.x + 45; this.heliZ = player.z + 45; this.heliY = 42;
        this.heliGroup.visible = true;
        this.hooks.onRadio?.('Air One is overhead. Suspect is in the open.');
      }
    } else if (this.heliActive && (stars < 4 || !player.alive || player.insideInterior)) {
      this.heliActive = false;
      this.heliGroup.visible = false;
    }
    if (this.heliActive) this.updateHeli(dt, time, player);

    // --- Units ---------------------------------------------------------------
    this.sirenLevel = 0;
    const activeChaseTarget = player.alive && stars > 0 ? { x: this.lastKnown.x, z: this.lastKnown.z } : null;
    for (const u of Array.from(this.units)) {
      u.age += dt;
      const v = u.veh;
      const dPlayer = Math.hypot(v.x - player.x, v.z - player.z);
      // Pilot siren volume from closest unit
      if (u.state === 'chase' || u.state === 'deploy' || u.state === 'blockade') {
        const lvl = clamp(1 - dPlayer / 85, 0, 1);
        if (lvl > this.sirenLevel) this.sirenLevel = lvl;
        v.sirenOn = !v.dead && (u.state !== 'deploy' || dPlayer < 60);
      }
      if (u.state === 'patrol') {
        // handled in updatePatrol / driveAI
        continue;
      }
      if (u.state === 'abandoned') {
        u.modeT += dt;
        v.sirenOn = false;
        u.veh.throttle = 0; u.veh.brake = 1; u.veh.steer = 0;
        this.driveCopCar(v, dt, 0, 1, 0);
        // Clean abandoned units
        if (u.modeT > 12 || (u.modeT > 4 && dPlayer > 90) || v.dead) {
          this.removeUnit(u);
        }
        continue;
      }
      if (u.state === 'blockade') {
        v.throttle = 0; v.brake = 1; v.steer = 0;
        this.driveCopCar(v, dt, 0, 1, 0);
        if (dPlayer < 110) this.notifySpottedIfClose(player, 4);
        if (dPlayer > 190 || u.age > 75) { this.removeUnit(u); continue; }
        // Officers from the roadblock are ordinary hostile cops
        continue;
      }
      if (u.state === 'deploy') {
        v.throttle = 0; v.brake = 1; v.steer = 0;
        this.driveCopCar(v, dt, 0, 1, 0);
        if (dPlayer > 130 && u.age > 8) { this.removeUnit(u); continue; }
        continue;
      }
      // Chase
      if (v.dead) {
        // Crew bails out on foot if the player is near
        if (dPlayer < 60 && player.alive && u.officersSpawned < 2 && stars > 0) { this.deployOfficers(u, player); }
        u.state = 'abandoned'; u.modeT = 0; v.sirenOn = false;
        continue;
      }
      if (!activeChaseTarget) {
        // No active chase (heat cleared) — head to patrol/abandoned
        u.modeT += dt;
        this.driveCopCar(v, dt, 0, 0.4, 0);
        if (u.modeT > 4) { u.state = 'abandoned'; u.modeT = 0; u.veh.sirenOn = false; }
        continue;
      }
      this.chaseDrive(u, dt, activeChaseTarget, player, stars, this.wantedUnitsFor(stars));
    }

    // --- Officers on foot ------------------------------------------------------
    for (const o of Array.from(this.officers)) {
      if (!peds.peds.includes(o)) { this.officers.delete(o); continue; }
      if (stars === 0) {
        // Calm cops are removed once the situation is over
        if (o.dead) { this.officers.delete(o); continue; }
        const d = Math.hypot(o.x - player.x, o.z - player.z);
        if (d > 100) { peds.remove(o); this.officers.delete(o); }
        continue;
      }
      if (o.hostile && !o.dead && player.alive && !player.insideInterior) {
        const d = Math.hypot(o.x - player.x, o.z - player.z);
        if (d < 70) { this.lastKnown = { x: player.x + player.vx * 0.3, z: player.z + player.vz * 0.3 }; }
      }
      if (o.dead || (Math.hypot(o.x - player.x, o.z - player.z) > 150 && stars > 0)) {
        if (o.dead || stars === 0) { peds.remove(o); this.officers.delete(o); }
      }
    }
    // Foot cops count toward siren presence (radio chatter feel)
    for (const o of this.officers) {
      if (o.dead) continue;
      const lvl = clamp(1 - Math.hypot(o.x - player.x, o.z - player.z) / 60, 0, 1) * 0.6;
      if (lvl > this.sirenLevel) this.sirenLevel = lvl;
    }
    void QUALITY_PRESETS; void WATER_LEVEL; void regionAt;
  }

  private wantedUnitsFor(stars: number): number {
    return [1, 2, 2, 3, 4, 5][stars - 1] ?? 1;
  }

  private notifySpottedIfClose(player: PlayerPose, radius: number): void {
    void player; void radius;
  }

  // ---------------------------------------------------------------------------
  // Patrol and spawning
  // ---------------------------------------------------------------------------

  private updatePatrol(dt: number, player: PlayerPose, traffic: TrafficManager, quality: QualityPreset): void {
    this.patrolT -= dt;
    // Convert existing patrol into an abandoned unit when wanted starts
    if (this.patrol && this.wantedStars > 0) {
      this.patrol.veh.sirenOn = true;
      this.patrol = null;
    }
    if (this.patrol && (!this.units.includes(this.patrol) || this.patrol.veh.dead)) this.patrol = null;
    if (this.patrol && this.patrol.patrol) {
      const u = this.patrol;
      const d = Math.hypot(u.veh.x - player.x, u.veh.z - player.z);
      if (d > 175) {
        traffic.routes.delete(u.veh.id);
        this.removeUnit(u);
        this.patrol = null;
      } else {
        // Drive the patrol car with the shared lane-following AI (traffic.update ignores owner !== 'traffic').
        const route = u.patrol!;
        traffic.driveAI(u.veh, route, dt, performance.now() / 1000, player.x, player.z);
      }
    }
    if (!this.patrol && this.patrolT <= 0) {
      this.patrolT = 4;
      if (quality.traffic <= 0) return;
      this.spawnPatrol(player);
    }
  }

  private spawnPatrol(player: PlayerPose): void {
    if (regionAt(player.x, player.z) !== 'city') return;
    const pose = this.randomEdgePoseNear(player.x, player.z, 55, 120);
    if (!pose) return;
    const v = this.vm.spawn(pose.edge.bridge ? 'policeSuv' : Math.random() < 0.6 ? 'police' : 'policeSuv', pose.x, pose.z, pose.heading, {
      owner: 'police', y: pose.y, label: 'Caligo PD Patrol', noDespawn: true,
    });
    v.sirenOn = false;
    const route = makeRoute(pose.edgeId, pose.dir, pose.idx);
    const u: Unit = { veh: v, state: 'patrol', modeT: 0, stuckT: 0, reverseT: 0, reverseSteer: 1, patrol: route, shootT: 0, age: 0, officersSpawned: 0 };
    this.units.push(u);
    this.patrol = u;
  }

  private randomEdgePoseNear(px: number, pz: number, minD: number, maxD: number): { edge: RoadEdge; edgeId: number; dir: 1 | -1; x: number; z: number; y: number; heading: number; idx: number } | null {
    // Restrict to nearby edges so dispatch stays fast and reliable on the larger road graph.
    const near = ROADS.edgesNear(px, pz, Math.max(1, minD - 40), maxD + 40, (e) => !e.tunnel && !e.bridge);
    if (near.length === 0) return null;
    for (let attempt = 0; attempt < 40; attempt++) {
      const e = near[Math.floor(Math.random() * near.length)];
      if (e.tunnel || e.bridge) continue;
      const m = e.points[Math.floor(e.points.length / 2)];
      const d = Math.hypot(m.x - px, m.z - pz);
      if (d < minD - 40 || d > maxD + 40) continue;
      const dir: 1 | -1 = Math.random() < 0.5 ? 1 : -1;
      const lane = ROADS.lanePoints(e.id, dir);
      if (lane.length < 2) continue;
      const idx = Math.floor((0.15 + Math.random() * 0.7) * (lane.length - 1));
      const p = lane[idx], q = lane[Math.min(lane.length - 1, idx + 1)];
      const dd = Math.hypot(p.x - px, p.z - pz);
      if (dd < minD || dd > maxD) continue;
      // Keep clear of other cars
      let blocked = false;
      for (const v of this.vm.vehicles) if ((v.x - p.x) ** 2 + (v.z - p.z) ** 2 < 64) { blocked = true; break; }
      if (blocked) continue;
      return { edge: e, edgeId: e.id, dir, x: p.x, z: p.z, y: p.y, heading: Math.atan2(q.x - p.x, q.z - p.z), idx };
    }
    return null;
  }

  private spawnChaseUnit(player: PlayerPose): void {
    let pose: ReturnType<PoliceSystem['randomEdgePoseNear']> = null;
    for (let i = 0; i < 3 && !pose; i++) {
      const maxR = 150 + i * 50;
      pose = this.randomEdgePoseNear(player.x, player.z, 55, maxR);
    }
    let v: VehicleEntity;
    if (!pose) {
      // Fallback: spawn behind the player on a clear spot
      const bx = player.x - Math.sin(player.heading) * 50, bz = player.z - Math.cos(player.heading) * 50;
      v = this.vm.spawn('police', bx, bz, player.heading, { owner: 'police', label: 'Caligo PD', noDespawn: true });
    } else {
      const spec = this.wantedStars >= 3 && Math.random() < 0.45 ? 'policeSuv' : 'police';
      v = this.vm.spawn(spec, pose.x, pose.z, pose.heading, { owner: 'police', y: pose.y, label: 'Caligo PD', noDespawn: true });
    }
    // Face the player at spawn
    v.heading = Math.atan2(player.x - v.x, player.z - v.z);
    v.vx = Math.sin(v.heading) * 8; v.vz = Math.cos(v.heading) * 8;
    v.sirenOn = true;
    this.units.push({ veh: v, state: 'chase', modeT: 0, stuckT: 0, reverseT: 0, reverseSteer: 1, patrol: null, shootT: 0, age: 0, officersSpawned: 0 });
  }

  private spawnRoadblock(player: PlayerPose): void {
    // Place the roadblock 140-190 m ahead of the player (or along the nearest road).
    let tx = player.x + Math.sin(player.heading) * 160, tz = player.z + Math.cos(player.heading) * 160;
    if (Math.hypot(player.vx, player.vz) > 5) {
      const sp = Math.hypot(player.vx, player.vz);
      tx = player.x + (player.vx / sp) * 165; tz = player.z + (player.vz / sp) * 165;
    }
    const info = ROADS.nearestRoadInfo(tx, tz, 30);
    let x = tx, z = tz, heading = player.heading + Math.PI / 2;
    if (info) {
      const e = info.edge;
      const p = e.points[Math.floor(e.points.length / 2)];
      const q = e.points[Math.min(e.points.length - 1, Math.floor(e.points.length / 2) + 1)];
      const rh = Math.atan2(q.x - p.x, q.z - p.z);
      x = (p.x + q.x) / 2; z = (p.z + q.z) / 2;
      heading = rh + Math.PI / 2;
    }
    if (Math.hypot(x - player.x, z - player.z) < 85) return;
    for (const v of this.vm.vehicles) if ((v.x - x) ** 2 + (v.z - z) ** 2 < 49) return;
    const v = this.vm.spawn(this.wantedStars >= 4 ? 'policeSuv' : 'police', x, z, heading, { owner: 'police', label: 'Caligo PD Roadblock', noDespawn: true });
    v.sirenOn = true;
    const u: Unit = { veh: v, state: 'blockade', modeT: 0, stuckT: 0, reverseT: 0, reverseSteer: 1, patrol: null, shootT: 0, age: 0, officersSpawned: 0 };
    this.units.push(u);
    // Two officers take cover beside the cruiser
    const rx = Math.cos(heading), rz = -Math.sin(heading);
    for (const side of [-2.2, 2.2]) {
      const ox = x + rx * side + Math.sin(heading) * 2.2, oz = z + rz * side + Math.cos(heading) * 2.2;
      const o = this.peds.spawnCop(ox, oz, { hostile: true });
      o.heading = Math.atan2(player.x - ox, player.z - oz);
      o.walkSpeed = 2.4;
      this.officers.add(o);
    }
    this.hooks.onRadio?.('Units: rolling roadblock ahead. Spike strips not authorised.');
  }

  private deployOfficers(u: Unit, player: PlayerPose): void {
    const v = u.veh;
    const fx = Math.sin(v.heading), fz = Math.cos(v.heading);
    const rx = Math.cos(v.heading), rz = -Math.sin(v.heading);
    for (const side of [1, -1]) {
      if (u.officersSpawned >= 2) break;
      let ox = v.x + rx * side * (v.width * 0.5 + 1.0) + fx * 0.4;
      let oz = v.z + rz * side * (v.width * 0.5 + 1.0) + fz * 0.4;
      // Resolve overlap with the world
      const res = this.collision.resolveCircle(ox, oz, 0.4, v.y + 0.3, 1.7);
      if (res.hit) { ox = res.x; oz = res.z; }
      const o = this.peds.spawnCop(ox, oz, { hostile: true });
      o.heading = Math.atan2(player.x - ox, player.z - oz);
      o.walkSpeed = 3.3;
      this.officers.add(o);
      u.officersSpawned++;
    }
    u.state = 'deploy';
    u.modeT = 0;
  }

  private removeUnit(u: Unit): void {
    const i = this.units.indexOf(u);
    if (i >= 0) this.units.splice(i, 1);
    if (this.patrol === u) this.patrol = null;
    if (this.vm.vehicles.includes(u.veh)) this.vm.remove(u.veh);
  }

  // ---------------------------------------------------------------------------
  // Pursuit driving
  // ---------------------------------------------------------------------------

  private driveCopCar(v: VehicleEntity, dt: number, throttle: number, brake: number, steer: number): void {
    this.vm.drive(v, dt, vehControls(throttle, brake, steer, false));
  }

  private chaseDrive(u: Unit, dt: number, target: { x: number; z: number }, player: PlayerPose, stars: number, wantedUnits: number): void {
    const v = u.veh;
    const dx = target.x - v.x, dz = target.z - v.z;
    const dist = Math.hypot(dx, dz);
    // Arrival: deploy foot officers when close to a stationary or dismounted player
    const playerSlow = player.inVehicle ? player.speed < 3.0 : true;
    const deployRange = 13 + (stars >= 3 ? 2 : 0);
    if (dist < deployRange && playerSlow && player.alive && u.age > 1.0) {
      if (u.officersSpawned < 2 && this.officersCountForStars() < wantedUnits * 2) {
        this.deployOfficers(u, player);
      }
    }
    // Give up if too far from the player for a long time and not the only unit
    if (dist > 320 && u.age > 12 && this.units.filter((x) => x.state === 'chase' || x.state === 'deploy').length > 1) {
      u.state = 'abandoned'; u.modeT = 0; v.sirenOn = false;
      return;
    }
    const fx = Math.sin(v.heading), fz = Math.cos(v.heading);
    let desiredHeading = Math.atan2(dx, dz);
    // Obstacle avoidance: feeler ray straight ahead against static colliders
    const feeler = 6 + Math.abs(v.speed) * 0.75;
    const ray = this.collision.raycast(v.x, v.y + 0.9, v.z, v.x + fx * feeler, v.y + 0.9, v.z + fz * feeler, feeler);
    const aheadDist = ray ? ray.t * feeler : Infinity;
    let avoid = 0;
    let blockedClose = false;
    if (aheadDist < 14) {
      const d = aheadDist;
      if (d < 14) blockedClose = true;
      const sideSign = (Math.sin(performance.now() * 0.0007 + u.age) >= 0) ? 1 : -1;
      avoid = sideSign * clamp(1 - d / 16, 0.25, 1);
    }
    // Look slightly ahead of the player if they move fast
    if (dist > 14 && player.inVehicle) {
      desiredHeading = Math.atan2(dx + player.vx * 0.25, dz + player.vz * 0.25);
    }
    if (dist < 6) desiredHeading = Math.atan2(dx, dz);
    let err = angleDelta(v.heading, desiredHeading) * -1; // positive error -> target to the left -> steer left (negative)
    // Our steer sign: steer>0 turns right (decreasing heading). bearing - heading positive = left turn.
    const bearingErr = angleDelta(v.heading, desiredHeading); // >0 means need to increase heading (left)
    err = bearingErr;
    let steer = clamp(-err * 2.0, -1, 1);
    steer = clamp(steer + avoid, -1, 1);
    const absErr = Math.abs(err);
    let throttle = 1, brake = 0;
    // Brake when facing the wrong way at speed
    if (absErr > 1.5 && v.speed > 9) { throttle = 0.25; brake = 0.55; }
    if (absErr > 2.2 && v.speed > 3) { throttle = 0; brake = 1; steer = clamp(-Math.sign(err), -1, 1); }
    // Slow near the target
    if (dist < 16) {
      throttle = clamp((dist - 6) / 14, 0, 1) * 0.8;
      brake = dist < 10 ? clamp((10 - dist) / 10, 0, 1) : 0;
      if (playerSlow) { throttle = 0; brake = 1; }
    }
    if (aheadDist < 3.5 + Math.abs(v.speed) * 0.22 && !blockedClose) { throttle = Math.min(throttle, 0.3); }
    if (blockedClose && v.speed > 10) { brake = Math.max(brake, 0.5); throttle = Math.min(throttle, 0.4); }
    // Reverse out of stuck situations
    if (u.reverseT > 0) {
      u.reverseT -= dt;
      throttle = 0; brake = 1; steer = -u.reverseSteer;
    } else {
      if (Math.abs(v.speed) < 1.2 && throttle > 0.4) u.stuckT += dt; else u.stuckT = Math.max(0, u.stuckT - dt * 1.5);
      if (u.stuckT > 1.8) {
        u.stuckT = 0;
        u.reverseT = 1.25;
        u.reverseSteer = Math.sin(u.age * 7.3) >= 0 ? 1 : -1;
      }
    }
    // Avoid running over the player on foot: brake at very close range
    if (!player.inVehicle && dist < 7.5 && v.speed > 6) { throttle = 0; brake = 1; }
    this.driveCopCar(v, dt, throttle, brake, steer);
    u.modeT += dt;
    if (Math.abs(v.speed) > 2.2) u.modeT = 0;
    // If the car has been motionless for a long time, bail out and continue on foot
    if (u.modeT > 6 && dist < 90 && u.officersSpawned < 2 && player.alive) {
      this.deployOfficers(u, player);
    }
  }

  private officersCountForStars(): number { return this.officers.size; }

  // ---------------------------------------------------------------------------
  // Helicopter
  // ---------------------------------------------------------------------------

  private updateHeli(dt: number, time: number, player: PlayerPose): void {
    this.heliPhase += dt * 0.32;
    const radius = 30;
    const tx = player.x + Math.sin(this.heliPhase) * radius;
    const tz = player.z + Math.cos(this.heliPhase) * radius;
    const ty = Math.max(36, player.y + 36);
    this.heliX += (tx - this.heliX) * Math.min(1, dt * 0.6);
    this.heliY += (ty - this.heliY) * Math.min(1, dt * 0.5);
    this.heliZ += (tz - this.heliZ) * Math.min(1, dt * 0.6);
    this.heliGroup.position.set(this.heliX, this.heliY, this.heliZ);
    const face = Math.atan2(player.x - this.heliX, player.z - this.heliZ);
    this.heliGroup.rotation.y = face;
    // Slight nose-down attitude
    this.heliGroup.rotation.x = 0.1;
    this.heliRotor.rotation.y += dt * 28;
    this.heliTail.rotation.x += dt * 40;
    this.heliBeam.visible = Math.sin(time * 14) > -0.6;
    // Shooting runs
    this.heliShootT -= dt;
    if (this.heliShootT <= 0 && !player.insideInterior && player.alive) {
      this.heliShootT = 1.6 + Math.random() * 1.2;
      this.hooks.onOfficerShoot?.(null, 26, 'heli');
    }
  }
}
