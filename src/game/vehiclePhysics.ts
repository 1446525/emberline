// Vehicle physics entity: arcade-sim ground cars, motorcycles and boats with damage,
// collisions, airtime, water handling, wheels, lights and siren animation.
import * as THREE from 'three';
import { VEHICLE_SPECS, WORLD, type VehicleSpec } from '../config';
import { clamp, lerp } from '../core/rng';
import type { GameMaterials } from '../world/materials';
import type { CollisionWorld } from '../world/collision';
import { regionAt, WATER_LEVEL } from '../world/terrain';
import { buildVehicle, type VehicleVisual } from './vehicleModel';

export interface VehicleControls { throttle: number; brake: number; steer: number; handbrake: boolean }
export type VehicleOwner = 'parked' | 'traffic' | 'police' | 'player' | 'mission' | 'escape';

export interface VehicleHooks {
  collision: CollisionWorld;
  floorAt(x: number, z: number, entityY: number): number;
  onImpact?(v: VehicleEntity, strength: number, x: number, z: number, kind: 'wall' | 'terrain' | 'water'): void;
}

export const IDLE_CONTROLS: VehicleControls = { throttle: 0, brake: 0, steer: 0, handbrake: false };

export class VehicleEntity {
  readonly id: number;
  readonly spec: VehicleSpec;
  readonly colorHex: string;
  readonly visual: VehicleVisual;
  readonly isBoat: boolean;
  owner: VehicleOwner = 'parked';
  label = '';
  locked = false;
  noDespawn = false;

  x = 0; y = 0; z = 0;
  heading = 0;
  vx = 0; vy = 0; vz = 0;
  speed = 0;          // signed forward speed m/s
  yawRate = 0;
  steer = 0;          // smoothed steering input (-1..1, +1 = right)
  throttle = 0; brake = 0; handbrake = false;
  health: number;
  dead = false;
  exploded = false;
  burnTimer = 0;
  submerged = false;
  airborne = false;
  wheelSpin = 0;
  sirenOn = false;
  headlightsBroken = false;
  maxSpeed: number;
  // AI scratch data
  aiProgress = 0;
  aiEdge = -1;
  aiDir: 1 | -1 = 1;
  aiNextEdge = -1;
  aiNextDir: 1 | -1 = 1;
  aiCooldown = 0;
  aiStuck = 0;
  aiSirenWail = 0;
  lastDriverWasPlayerT = -100;

  private pitch = 0; private roll = 0;
  private animTime = 0;
  private impactCooldown = 0;
  private low = false;
  private sightsDirty = false;

  constructor(id: number, specId: string, colorHex: string, mats: GameMaterials, opts: { withLow?: boolean } = {}) {
    this.id = id;
    this.spec = VEHICLE_SPECS[specId] ?? VEHICLE_SPECS.sedan;
    this.isBoat = !!this.spec.isBoat;
    this.colorHex = colorHex;
    this.health = this.spec.maxHealth;
    this.maxSpeed = this.spec.maxSpeed;
    this.visual = buildVehicle(this.spec.id, colorHex, mats, opts.withLow !== false);
    this.visual.group.rotation.order = 'YXZ';
  }

  get speedKmh(): number { return Math.abs(this.speed) * 3.6; }
  get forwardSpeed(): number { return this.speed; }
  get length(): number { return this.spec.length; }
  get width(): number { return this.spec.width; }
  get maxHealth(): number { return this.spec.maxHealth; }

  setLod(high: boolean): void {
    if (this.low === !high) return;
    this.low = !high;
    this.visual.setLod(high);
  }

  teleport(x: number, y: number, z: number, heading: number): void {
    this.x = x; this.y = y; this.z = z; this.heading = heading;
    this.vx = 0; this.vy = 0; this.vz = 0; this.speed = 0; this.yawRate = 0; this.steer = 0;
    this.airborne = false; this.syncTransform();
  }

  drive(dt: number, c: VehicleControls, hooks: VehicleHooks): void {
    this.animTime += dt;
    if (this.impactCooldown > 0) this.impactCooldown -= dt;
    if (this.dead) {
      this.burnTimer += dt;
      c = { throttle: 0, brake: 0.35, steer: c.steer * 0.25, handbrake: true };
    }
    if (this.isBoat) this.driveBoat(dt, c, hooks);
    else this.driveGround(dt, c, hooks);
    this.updateVisual(dt, hooks);
  }

  private driveGround(dt: number, c: VehicleControls, hooks: VehicleHooks): void {
    const s = this.spec;
    this.throttle = c.throttle; this.brake = c.brake; this.handbrake = c.handbrake;
    const h = this.heading;
    const fx = Math.sin(h), fz = Math.cos(h);
    const rx = -Math.cos(h), rz = Math.sin(h);
    let vf = this.vx * fx + this.vz * fz;
    let vl = this.vx * rx + this.vz * rz;
    const region = regionAt(this.x, this.z);
    const offroad = region !== 'city';
    const maxV = this.maxSpeed * (this.health < s.maxHealth * 0.25 ? 0.7 : 1);
    let a = 0;
    if (c.throttle > 0.01) {
      if (vf < -0.8) a += s.brake * c.throttle * 0.9;
      else a += s.accel * c.throttle * (1 - clamp(vf / maxV, 0, 1) * 0.86) * (offroad ? 0.82 : 1);
    }
    if (c.brake > 0.01) {
      if (vf > 0.7) a -= s.brake * c.brake;
      else a -= s.accel * 0.62 * c.brake * (1 - clamp(-vf / (maxV * 0.32), 0, 1));
    }
    if (c.handbrake) a -= vf * 2.2;
    // Rolling resistance when coasting
    if (c.throttle < 0.02 && c.brake < 0.02) vf *= Math.exp(-0.36 * dt);
    vf += a * dt;

    // Steering (positive input = right, which decreases heading)
    this.steer += (clamp(c.steer, -1, 1) - this.steer) * Math.min(1, dt * 6.5);
    const grounded = !this.airborne;
    const speedFactor = clamp(Math.abs(vf) / 5.0, 0, 1);
    const steerReduce = 1 / (1 + Math.abs(vf) * 0.038);
    const drifting = c.handbrake && Math.abs(vf) > 4.5;
    let turn = 0;
    if (grounded) {
      turn = -this.steer * s.steer * 1.3 * speedFactor * steerReduce * Math.sign(vf || 1);
      if (drifting) turn *= 1.45;
    }
    const newH = h + turn * dt;
    const fx2 = Math.sin(newH), fz2 = Math.cos(newH);
    const rx2 = -Math.cos(newH), rz2 = Math.sin(newH);

    // Lateral slip: rotating the frame creates lateral velocity, grip removes it over time.
    if (grounded) vl += vf * turn * dt * 1.5;
    const grip = s.grip * (drifting ? 0.16 : 1) * (offroad ? 0.78 : 1) * (this.dead ? 0.35 : 1) * (grounded ? 1 : 0.15);
    vl *= Math.exp(-grip * dt);
    vl = clamp(vl, -28, 28);

    // Slope resistance
    if (grounded) {
      const gF = hooks.floorAt(this.x + fx2 * 1.4, this.z + fz2 * 1.4, this.y);
      const gB = hooks.floorAt(this.x - fx2 * 1.4, this.z - fz2 * 1.4, this.y);
      const slope = clamp((gF - gB) / 2.8, -0.65, 0.65);
      vf -= slope * 8.5 * dt / (1 + Math.abs(vf) * 0.06);
    }
    if (Math.abs(vf) > maxV) vf = Math.sign(vf) * Math.max(maxV, Math.abs(vf) * Math.exp(-2.2 * dt));
    if (Math.abs(vf) < 0.04 && c.throttle < 0.02 && c.brake < 0.02) vf = 0;

    this.heading = newH;
    this.vx = fx2 * vf + rx2 * vl;
    this.vz = fz2 * vf + rz2 * vl;
    this.speed = vf;
    this.yawRate = turn;

    // Position integration
    let nx = this.x + this.vx * dt;
    let nz = this.z + this.vz * dt;
    const lim = WORLD.half - 12;
    if (Math.abs(nx) > lim) { nx = clamp(nx, -lim, lim); this.vx *= -0.25; vf *= 0.4; }
    if (Math.abs(nz) > lim) { nz = clamp(nz, -lim, lim); this.vz *= -0.25; vf *= 0.4; }

    // Ground and stairs/cliffs
    let gy = hooks.floorAt(nx, nz, this.y);
    if (!this.airborne && gy > this.y + 0.8) {
      // Too steep to climb: treat as a wall
      const impact = Math.abs(vf);
      nx = this.x; nz = this.z;
      this.vx *= -0.2; this.vz *= -0.2; vf *= -0.2;
      this.speed = vf;
      this.damageFromImpact(impact, nx, nz, hooks, 'terrain');
      gy = hooks.floorAt(nx, nz, this.y);
    }
    this.x = nx; this.z = nz;

    if (this.airborne) {
      this.vy -= 24 * dt;
      this.y += this.vy * dt;
      if (this.y <= gy) {
        const landing = -this.vy;
        this.y = gy; this.vy = 0; this.airborne = false;
        if (landing > 7.5) this.damageFromImpact((landing - 5.5) * 1.5, this.x, this.z, hooks, 'terrain');
      }
    } else if (this.y > gy + 0.36) {
      // Drove off an edge (bridge, pier, quay)
      this.airborne = true;
      this.vy = Math.min(0, (gy - this.y) * 0.1);
    } else {
      this.y += (gy - this.y) * Math.min(1, dt * (this.y < gy ? 20 : 11));
      if (Math.abs(gy - this.y) < 0.01) this.y = gy;
    }

    // Water
    if (gy < WATER_LEVEL - 0.35) {
      if (this.y <= WATER_LEVEL + 0.12) {
        if (!this.submerged) {
          this.submerged = true;
          hooks.onImpact?.(this, 6, this.x, this.z, 'water');
        }
        this.vx *= Math.exp(-2.8 * dt); this.vz *= Math.exp(-2.8 * dt);
        vf *= Math.exp(-2.8 * dt);
        this.y = Math.max(WATER_LEVEL - 0.45, this.y - dt * 0.35);
        this.y = Math.min(this.y, WATER_LEVEL - 0.1);
        this.applyDamage(16 * dt);
      } else {
        this.submerged = false;
      }
    } else if (this.submerged) {
      this.submerged = false;
    }

    // Static collision (three circles along the body)
    const r = Math.max(0.75, s.width * 0.5);
    const offs = s.kind === 'moto' ? [0] : [s.length * 0.3, 0, -s.length * 0.3];
    let pushX = 0, pushZ = 0, hitAny = false;
    const hNow = this.heading;
    const fxn = Math.sin(hNow), fzn = Math.cos(hNow);
    for (const off of offs) {
      const cx = this.x + fxn * off, cz = this.z + fzn * off;
      const res = hooks.collision.resolveCircle(cx, cz, r * 0.92, this.y + 0.22, Math.min(1.4, s.height * 0.72));
      if (res.hit) { pushX += res.x - cx; pushZ += res.z - cz; hitAny = true; }
    }
    if (hitAny) {
      this.x += pushX; this.z += pushZ;
      const pl = Math.hypot(pushX, pushZ) || 1;
      const pnx = pushX / pl, pnz = pushZ / pl;
      const vn = this.vx * pnx + this.vz * pnz;
      if (vn < 0) {
        const impactSpeed = -vn;
        this.vx -= pnx * vn * 1.2; this.vz -= pnz * vn * 1.2;
        this.vx *= 0.88; this.vz *= 0.88;
        this.speed = this.vx * fxn + this.vz * fzn;
        if (impactSpeed > 5 && this.impactCooldown <= 0) {
          this.impactCooldown = 0.25;
          this.damageFromImpact(impactSpeed, this.x + pnx * r, this.z + pnz * r, hooks, 'wall');
        }
      }
    }
  }

  private driveBoat(dt: number, c: VehicleControls, hooks: VehicleHooks): void {
    const s = this.spec;
    this.throttle = c.throttle; this.brake = c.brake; this.handbrake = false;
    const h = this.heading;
    const fx = Math.sin(h), fz = Math.cos(h);
    const rx = -Math.cos(h), rz = Math.sin(h);
    let vf = this.vx * fx + this.vz * fz;
    let vl = this.vx * rx + this.vz * rz;
    let a = 0;
    if (c.throttle > 0.01) a += s.accel * c.throttle * (1 - clamp(vf / s.maxSpeed, 0, 1) * 0.82);
    if (c.brake > 0.01) {
      if (vf > 0.5) a -= s.brake * c.brake;
      else a -= s.accel * 0.42 * c.brake * (1 - clamp(-vf / (s.maxSpeed * 0.3), 0, 1));
    }
    a -= vf * 0.11;
    if (c.throttle < 0.02 && c.brake < 0.02) vf *= Math.exp(-0.22 * dt);
    vf += a * dt;
    this.steer += (clamp(c.steer, -1, 1) - this.steer) * Math.min(1, dt * 4.2);
    const sf = clamp(Math.abs(vf) / 3.5, 0, 1);
    const turn = -this.steer * s.steer * 0.95 * sf * Math.sign(vf || 1) * (1 / (1 + Math.abs(vf) * 0.025));
    const newH = h + turn * dt;
    const fx2 = Math.sin(newH), fz2 = Math.cos(newH);
    const rx2 = -Math.cos(newH), rz2 = Math.sin(newH);
    vl += vf * turn * dt * 1.2;
    vl *= Math.exp(-s.grip * 1.1 * dt);
    this.heading = newH;
    this.vx = fx2 * vf + rx2 * vl;
    this.vz = fz2 * vf + rz2 * vl;
    this.speed = vf;
    this.yawRate = turn;
    let nx = this.x + this.vx * dt, nz = this.z + this.vz * dt;
    const lim = WORLD.half - 14;
    nx = clamp(nx, -lim, lim); nz = clamp(nz, -lim, lim);
    // Shallow ground: beaching
    const floor = hooks.floorAt(nx, nz, WATER_LEVEL);
    if (floor > WATER_LEVEL - 0.32) {
      const impact = Math.abs(vf);
      nx = this.x; nz = this.z;
      this.vx *= -0.25; this.vz *= -0.25; vf *= -0.25; vl = 0;
      this.speed = vf;
      if (impact > 4) this.damageFromImpact(impact * 0.6, nx, nz, hooks, 'terrain');
    }
    this.x = nx; this.z = nz;
    // Float height with bobbing
    const targetY = WATER_LEVEL + Math.sin(this.animTime * 1.35 + this.id * 0.7) * 0.045 + clamp(Math.abs(vf) / s.maxSpeed, 0, 1) * 0.06;
    this.y += (targetY - this.y) * Math.min(1, dt * 4);
    this.airborne = false;
  }

  private damageFromImpact(impactSpeed: number, x: number, z: number, hooks: VehicleHooks, kind: 'wall' | 'terrain' | 'water'): void {
    const dmg = Math.max(0, (impactSpeed - 4.6) * 1.35);
    if (dmg > 0) this.applyDamage(dmg);
    hooks.onImpact?.(this, impactSpeed, x, z, kind);
  }

  applyDamage(amount: number): void {
    if (amount <= 0 || this.dead) { if (!this.dead) this.health = Math.max(0, this.health - amount); return; }
    this.health = Math.max(0, this.health - amount);
    if (this.health <= 0) {
      this.dead = true;
      this.sirenOn = false;
    }
  }

  repair(): void {
    this.health = this.maxHealth;
    this.dead = false;
    this.exploded = false;
    this.burnTimer = 0;
    this.submerged = false;
    this.health = this.maxHealth;
  }

  syncTransform(): void {
    this.visual.group.position.set(this.x, this.y, this.z);
    this.visual.group.rotation.set(this.pitch, this.heading, this.roll);
  }

  private updateVisual(dt: number, hooks: VehicleHooks): void {
    const s = this.spec;
    // Wheel spin + steering
    this.wheelSpin += (this.speed / Math.max(0.1, s.wheelRadius)) * dt;
    for (const w of this.visual.wheels) {
      w.spin.rotation.x = this.wheelSpin;
      if (w.front) w.steer.rotation.y = -this.steer * 0.42;
    }
    // Sirens
    const anySiren = this.visual.sirenRed.length + this.visual.sirenBlue.length + this.visual.sirenAmber.length > 0;
    if (anySiren) {
      const active = this.sirenOn && !this.dead;
      if (active || this.sightsDirty) {
        const phase = this.animTime * 7.5;
        const red = active && Math.floor(phase) % 2 === 0;
        for (const m of this.visual.sirenRed) m.visible = active && (this.visual.sirenBlue.length ? red : Math.sin(phase * 1.3) > 0);
        for (const m of this.visual.sirenBlue) m.visible = active && !red;
        for (const m of this.visual.sirenAmber) m.visible = active && Math.floor(phase * 1.2) % 2 === 0;
        this.sightsDirty = active;
      }
    }
    // Orientation: slope / boat lean
    let targetPitch = 0, targetRoll = 0;
    if (this.isBoat) {
      targetRoll = clamp(this.yawRate * this.speed * 0.035, -0.22, 0.22) + Math.sin(this.animTime * 1.1 + this.id) * 0.035;
      targetPitch = clamp(-this.speed * 0.006, -0.1, 0.04) + Math.sin(this.animTime * 0.9 + this.id * 0.4) * 0.02;
    } else if (!this.airborne) {
      const fx = Math.sin(this.heading), fz = Math.cos(this.heading);
      const rx = -Math.cos(this.heading), rz = Math.sin(this.heading);
      const gF = hooks.floorAt(this.x + fx * 1.5, this.z + fz * 1.5, this.y);
      const gB = hooks.floorAt(this.x - fx * 1.5, this.z - fz * 1.5, this.y);
      const gR = hooks.floorAt(this.x + rx * 1.0, this.z + rz * 1.0, this.y);
      const gL = hooks.floorAt(this.x - rx * 1.0, this.z - rz * 1.0, this.y);
      targetPitch = clamp((gB - gF) / 3.0, -0.45, 0.45);
      targetRoll = clamp((gL - gR) / 2.0, -0.35, 0.35) - clamp(this.yawRate * this.speed * 0.004, -0.08, 0.08);
      // Wrecked cars sag
      if (this.dead) targetRoll += 0.04;
    }
    const k = Math.min(1, dt * 7);
    this.pitch = lerp(this.pitch, targetPitch, k);
    this.roll = lerp(this.roll, targetRoll, k);
    this.visual.group.position.set(this.x, this.y, this.z);
    this.visual.group.rotation.set(this.pitch, this.heading, this.roll);
  }

  /** World-space point at the driver door (used when exiting). */
  driverDoorPoint(): { x: number; z: number } {
    // Left-hand drive: driver sits on the left side of the car (right = -x when heading 0).
    const rx = -Math.cos(this.heading), rz = Math.sin(this.heading);
    const off = this.width * 0.5 + 0.85;
    return { x: this.x - rx * off, z: this.z - rz * off };
  }

  dispose(): void {
    this.visual.dispose();
    const parent = this.visual.group.parent;
    if (parent) parent.remove(this.visual.group);
  }
}

export function vehControls(throttle: number, brake: number, steer: number, handbrake = false): VehicleControls {
  return { throttle: clamp(throttle, 0, 1), brake: clamp(brake, 0, 1), steer: clamp(steer, -1, 1), handbrake };
}
