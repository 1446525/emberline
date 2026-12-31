// Pedestrians, police officers on foot, hostile thugs and scripted NPCs.
import * as THREE from 'three';
import type { GameMaterials } from '../world/materials';
import type { CollisionWorld } from '../world/collision';
import { HumanRig, NAMED_LOOKS, randomCivilianLook, type AnimMode, type Look } from './characters';
import { clamp } from '../core/rng';
import { terrainHeight, WATER_LEVEL } from '../world/terrain';

export type PedKind = 'civilian' | 'cop' | 'thug' | 'npc';
export type PedState = 'walk' | 'idle' | 'flee' | 'talk' | 'npc' | 'combat' | 'dead';

export interface Ped {
  id: number;
  kind: PedKind;
  rig: HumanRig;
  name: string;
  x: number; y: number; z: number;
  heading: number;
  vx: number; vz: number;
  speed: number;
  health: number; maxHealth: number;
  dead: boolean;
  state: PedState;
  timer: number;
  idleTime: number;
  walkSpeed: number;
  // movement target
  tx: number; tz: number;
  hasTarget: boolean;
  // combat
  hostile: boolean;
  armed: boolean;
  fireTimer: number;
  burst: number;
  hurtFlash: number;
  // scripted
  fixedY: number | null;
  indoor: boolean;
  sitMode: boolean;
  look: Look;
  facing: number | null;
  noHit: boolean;
  removeMe: boolean;
  loot: number;
  dialogue: string[];
  hitCooldown: number;
}

export interface PedHooks {
  onEnemyShoot?: (ped: Ped, dist: number) => void;
  onPedDied?: (ped: Ped, byPlayer: boolean) => void;
  onPedHurt?: (ped: Ped, byPlayer: boolean) => void;
  pickSidewalkTarget?: (x: number, z: number, out: { x: number; z: number }) => boolean;
  floorAt: (x: number, z: number, y: number) => number;
}

const MAX_PEDS = 48;

function disposeRig(rig: HumanRig): void {
  rig.root.traverse((o) => {
    const m = o as THREE.Mesh;
    if (m.isMesh) m.geometry.dispose();
  });
  rig.root.removeFromParent();
}

export class PedManager {
  readonly root = new THREE.Group();
  readonly peds: Ped[] = [];
  private nextId = 1;
  hooks: PedHooks;
  private tmpTarget = { x: 0, z: 0 };

  constructor(readonly mats: GameMaterials, readonly collision: CollisionWorld, hooks: PedHooks) {
    this.root.name = 'peds';
    this.hooks = hooks;
  }

  private makePed(kind: PedKind, x: number, z: number, look: Look, opts: Partial<Ped> = {}): Ped {
    const rig = new HumanRig(look, this.mats);
    let y = opts.fixedY ?? this.hooks.floorAt(x, z, 999);
    if (opts.indoor) y = opts.fixedY ?? 700;
    const ped: Ped = {
      id: this.nextId++, kind, rig, name: opts.name ?? '', x, y, z, heading: opts.heading ?? Math.random() * Math.PI * 2,
      vx: 0, vz: 0, speed: 0, health: opts.maxHealth ?? 60, maxHealth: opts.maxHealth ?? 60, dead: false,
      state: 'walk', timer: 0, idleTime: 0, walkSpeed: 1.25 + Math.random() * 0.65,
      tx: x, tz: z, hasTarget: false, hostile: !!opts.hostile, armed: opts.armed ?? false,
      fireTimer: 1 + Math.random() * 1.2, burst: 0, hurtFlash: 0,
      fixedY: opts.fixedY ?? (opts.indoor ? 700 : null), indoor: !!opts.indoor, sitMode: !!opts.sitMode,
      look, facing: opts.facing ?? null, noHit: !!opts.noHit, removeMe: false, loot: opts.loot ?? 0,
      dialogue: opts.dialogue ?? [], hitCooldown: 0,
    };
    ped.state = opts.state ?? (ped.sitMode ? 'npc' : 'walk');
    rig.root.position.set(x, y, z);
    rig.root.rotation.y = ped.heading;
    if (ped.sitMode) rig.setMode('sit');
    if (ped.armed) rig.setWeapon('pistol');
    if (ped.indoor) {
      // Interior rigs need no shadows
      rig.root.traverse((o) => { if ((o as THREE.Mesh).isMesh) o.castShadow = false; });
    }
    this.peds.push(ped);
    this.root.add(rig.root);
    return ped;
  }

  spawnCivilian(x: number, z: number, opts: Partial<Ped> = {}): Ped {
    const look = opts.look ?? randomCivilianLook(Math.random);
    return this.makePed('civilian', x, z, look, { maxHealth: 55, ...opts });
  }

  spawnCop(x: number, z: number, opts: Partial<Ped> = {}): Ped {
    return this.makePed('cop', x, z, NAMED_LOOKS.cop, {
      maxHealth: 90, hostile: true, armed: true, name: 'Caligo PD', loot: 0, walkSpeed: 3.1, ...opts,
    });
  }

  spawnThug(x: number, z: number, opts: Partial<Ped> = {}): Ped {
    return this.makePed('thug', x, z, opts.look ?? NAMED_LOOKS.thug, {
      maxHealth: 80, hostile: true, armed: true, name: 'Vanta Crew', loot: 40, walkSpeed: 2.9, ...opts,
    });
  }

  spawnNpc(x: number, z: number, heading: number, look: Look, opts: Partial<Ped> = {}): Ped {
    return this.makePed('npc', x, z, look, {
      heading, state: 'npc', noHit: true, facing: heading, maxHealth: 9999, armed: false, ...opts,
    });
  }

  remove(ped: Ped): void {
    const i = this.peds.indexOf(ped);
    if (i >= 0) this.peds.splice(i, 1);
    disposeRig(ped.rig);
  }

  clear(keep?: (p: Ped) => boolean): void {
    for (const p of Array.from(this.peds)) {
      if (keep && keep(p)) continue;
      this.remove(p);
    }
  }

  nearest(x: number, z: number, maxDist: number, filter?: (p: Ped) => boolean): Ped | null {
    let best: Ped | null = null;
    let bd = maxDist * maxDist;
    for (const p of this.peds) {
      if (filter && !filter(p)) continue;
      const d = (p.x - x) ** 2 + (p.z - z) ** 2;
      if (d < bd) { bd = d; best = p; }
    }
    return best;
  }

  /** Make nearby civilians flee from a threat. */
  alarm(x: number, z: number, radius: number, dur = 7): void {
    for (const p of this.peds) {
      if (p.kind !== 'civilian' || p.dead || p.state === 'flee') continue;
      if (p.indoor) continue;
      const d = Math.hypot(p.x - x, p.z - z);
      if (d < radius) {
        p.state = 'flee';
        p.timer = dur + Math.random() * 3;
        const dx = p.x - x, dz = p.z - z;
        const l = Math.hypot(dx, dz) || 1;
        p.tx = p.x + (dx / l) * 40 + (Math.random() - 0.5) * 20;
        p.tz = p.z + (dz / l) * 40 + (Math.random() - 0.5) * 20;
        p.hasTarget = true;
        p.heading = Math.atan2(p.tx - p.x, p.tz - p.z);
      }
    }
  }

  /** Cops become hostile (or calm down) when the wanted state changes. */
  setCopsHostile(hostile: boolean): void {
    for (const p of this.peds) {
      if (p.kind !== 'cop' || p.dead) continue;
      p.hostile = hostile;
      if (!hostile) { p.state = 'idle'; p.timer = 2 + Math.random() * 2; }
    }
  }

  /** Damage a ped. Returns true if the ped died from this hit. */
  damage(ped: Ped, amount: number, fromX: number, fromZ: number, byPlayer: boolean): boolean {
    if (ped.dead || ped.noHit) return false;
    ped.health -= amount;
    ped.hurtFlash = 1;
    ped.rig.triggerHurt();
    this.hooks.onPedHurt?.(ped, byPlayer);
    if (ped.kind === 'civilian' && !ped.dead) {
      // Civilians run from whoever hurt them
      ped.state = 'flee';
      ped.timer = 8;
      const dx = ped.x - fromX, dz = ped.z - fromZ;
      const l = Math.hypot(dx, dz) || 1;
      ped.tx = ped.x + (dx / l) * 36; ped.tz = ped.z + (dz / l) * 36; ped.hasTarget = true;
    } else if ((ped.kind === 'thug') && !ped.hostile) {
      ped.hostile = true; ped.state = 'combat';
    } else if (ped.kind === 'npc' && !ped.dead && ped.indoor) {
      // Interior NPCs can be fought: they stagger back from the hit and flee a short step.
      if (ped.rig.isLying) { ped.rig.setLying(false); ped.fixedY = 700; ped.y = 700; }
      const dx = ped.x - fromX, dz = ped.z - fromZ;
      const l = Math.hypot(dx, dz) || 1;
      ped.state = 'flee';
      ped.timer = 1.6;
      ped.tx = ped.x + (dx / l) * 2.4;
      ped.tz = ped.z + (dz / l) * 2.4;
      ped.hasTarget = true;
    }
    if (ped.health <= 0) {
      ped.dead = true;
      ped.state = 'dead';
      ped.hostile = false;
      ped.rig.setLying(true);
      ped.rig.root.position.y = ped.y + 0.02;
      ped.rig.root.rotation.x = 0;
      this.hooks.onPedDied?.(ped, byPlayer);
      return true;
    }
    return false;
  }

  update(dt: number, time: number, px: number, pz: number, playerAlive: boolean, playerIndoor = false): void {
    const h = this.hooks;
    for (let i = this.peds.length - 1; i >= 0; i--) {
      const p = this.peds[i];
      const dpx = p.x - px, dpz = p.z - pz;
      const distP = Math.hypot(dpx, dpz);
      // Cull far ambient peds and old corpses
      if (p.kind === 'civilian' && distP > 135) { this.remove(p); continue; }
      if (p.dead) {
        p.timer += dt;
        if (!p.indoor && (p.timer > 28 || distP > 80)) { this.remove(p); continue; }
        continue;
      }
      if (p.hurtFlash > 0) p.hurtFlash = Math.max(0, p.hurtFlash - dt * 2.5);
      if (p.hitCooldown > 0) p.hitCooldown = Math.max(0, p.hitCooldown - dt);

      if (p.state === 'npc') {
        // Stand or sit still, face optional fixed direction or the player when close
        const targetHeading = p.facing !== null
          ? p.facing
          : (distP < 4.5 ? Math.atan2(dpx, dpz) : p.heading);
        p.heading = turnToward(p.heading, targetHeading, dt * 3.5);
        p.rig.root.position.set(p.x, p.fixedY ?? p.y, p.z);
        p.rig.root.rotation.y = p.heading;
        p.rig.update(dt, 0, {});
        continue;
      }

      // Combat: hostile cops / thugs (including indoor gang-den thugs when the player is inside)
      const canFightPlayer = playerAlive && (p.indoor ? playerIndoor : !playerIndoor);
      if ((p.kind === 'cop' || p.kind === 'thug') && p.hostile && canFightPlayer) {
        p.state = 'combat';
        const dist = Math.max(0.1, distP);
        const toPlayer = Math.atan2(-dpx, -dpz);
        p.heading = turnToward(p.heading, toPlayer, dt * 6.5);
        p.rig.setAiming(true);
        let moveSpeed = 0;
        if (dist > 12) moveSpeed = p.walkSpeed;
        else if (dist < 4.5) moveSpeed = -p.walkSpeed * 0.7;
        // Move toward/away from player
        const fx = Math.sin(p.heading), fz = Math.cos(p.heading);
        if (p.kind === 'thug' && dist < 16) moveSpeed = Math.min(moveSpeed, p.walkSpeed * 0.8);
        const nx = p.x + fx * moveSpeed * dt;
        const nz = p.z + fz * moveSpeed * dt;
        this.movePed(p, nx, nz, dt, 0.36);
        p.timer -= dt;
        if (p.timer <= 0) {
          // Sidestep occasionally
          p.timer = 1.6 + Math.random() * 2.4;
          p.tx = (Math.random() - 0.5) * 3; p.tz = (Math.random() - 0.5) * 3;
        }
        p.fireTimer -= dt;
        if (p.fireTimer <= 0 && dist < 30 && dist > 1.5) {
          p.burst -= 1;
          if (p.burst <= 0) { p.burst = p.kind === 'cop' ? 2 + Math.floor(Math.random() * 2) : 1; p.fireTimer = 1.1 + Math.random() * 1.1; }
          else p.fireTimer = 0.16;
          p.rig.triggerAttack();
          h.onEnemyShoot?.(p, dist);
        }
        p.rig.update(dt, Math.abs(moveSpeed), { aiming: true, weapon: true });
        p.speed = Math.abs(moveSpeed);
        continue;
      }
      p.rig.setAiming(false);

      if (p.kind === 'cop' && !p.hostile) {
        // Calm cop idles, then walks a short beat and despawns when far
        if (distP > 75) { this.remove(p); continue; }
        p.timer -= dt;
        p.rig.update(dt, 0, {});
        if (p.timer <= 0) { p.timer = 2 + Math.random() * 3; }
        continue;
      }

      // Civilians: walk / idle / flee / talk
      let wantSpeed = 0;
      if (p.state === 'talk') {
        p.heading = turnToward(p.heading, Math.atan2(-dpx, -dpz), dt * 5);
        p.rig.update(dt, 0, {});
        p.speed = 0;
        continue;
      }
      if (p.state === 'flee') {
        p.timer -= dt;
        wantSpeed = 4.5;
        if (p.timer <= 0 || !p.hasTarget) { p.state = 'idle'; p.timer = 1 + Math.random() * 2; p.hasTarget = false; wantSpeed = 0; }
      } else if (p.state === 'idle') {
        p.timer -= dt;
        if (p.timer <= 0) { this.pickNewTarget(p); p.state = 'walk'; }
      } else {
        wantSpeed = p.walkSpeed;
      }
      if (p.state === 'walk' || p.state === 'flee') {
        if (!p.hasTarget) this.pickNewTarget(p);
        const dx = p.tx - p.x, dz = p.tz - p.z;
        const dd = Math.hypot(dx, dz);
        if (dd < 1.4) {
          if (p.state === 'flee') { p.state = 'idle'; p.timer = 0.6 + Math.random() * 1.4; p.hasTarget = false; }
          else { p.state = 'idle'; p.timer = 1 + Math.random() * 3.5; p.hasTarget = false; }
          wantSpeed = 0;
        } else {
          const th = Math.atan2(dx, dz);
          p.heading = turnToward(p.heading, th, dt * (p.state === 'flee' ? 8 : 4.5));
        }
      }
      p.speed += (wantSpeed - p.speed) * Math.min(1, dt * 5);
      let nx = p.x + Math.sin(p.heading) * p.speed * dt;
      let nz = p.z + Math.cos(p.heading) * p.speed * dt;
      // Steer around the player so peds do not walk through them
      if (distP < 1.6 && p.speed > 0.2 && p.state !== 'flee') {
        const side = Math.sin(time * 0.7 + p.id) > 0 ? 1 : -1;
        nx += Math.cos(p.heading) * side * dt * 1.4;
        nz -= Math.sin(p.heading) * side * dt * 1.4;
      }
      this.movePed(p, nx, nz, dt, 0.32);
      p.rig.update(dt, p.speed, {});
      const sc = p.speed > 4 ? 'grass' : '';
      void sc;
    }
  }

  private movePed(p: Ped, nx: number, nz: number, dt: number, radius: number): void {
    const res = this.collision.resolveCircle(nx, nz, radius, (p.fixedY ?? p.y) + 0.3, 1.7);
    if (res.hit) {
      p.x = res.x; p.z = res.z;
      // Slide around small obstacles
      if (p.state === 'walk' && Math.hypot(p.tx - p.x, p.tz - p.z) > 2) {
        p.hasTarget = false;
      }
    } else {
      p.x = nx; p.z = nz;
    }
    if (p.fixedY === null) {
      p.y = this.hooks.floorAt(p.x, p.z, p.y);
      if (p.y < -0.9) p.y = -0.9;
    } else {
      p.y = p.fixedY;
    }
    // Push out of the player is handled by the game; peds keep their own position.
    p.rig.root.position.set(p.x, p.y, p.z);
    p.rig.root.rotation.y = p.heading;
    void dt;
  }

  private pickNewTarget(p: Ped): void {
    const out = this.tmpTarget;
    if (this.hooks.pickSidewalkTarget && this.hooks.pickSidewalkTarget(p.x, p.z, out)) {
      p.tx = out.x; p.tz = out.z; p.hasTarget = true;
      return;
    }
    // Fallback: random heading in open terrain
    for (let i = 0; i < 4; i++) {
      const ang = Math.random() * Math.PI * 2;
      const len = 14 + Math.random() * 22;
      const tx = p.x + Math.sin(ang) * len;
      const tz = p.z + Math.cos(ang) * len;
      if (terrainHeight(tx, tz) > WATER_LEVEL + 0.25) { p.tx = tx; p.tz = tz; p.hasTarget = true; return; }
    }
    p.tx = p.x - Math.sin(p.heading) * 8; p.tz = p.z - Math.cos(p.heading) * 8;
    p.hasTarget = true;
  }

  get maxPeds(): number { return MAX_PEDS; }
}

export function turnToward(cur: number, target: number, maxStep: number): number {
  let d = target - cur;
  while (d > Math.PI) d -= Math.PI * 2;
  while (d < -Math.PI) d += Math.PI * 2;
  if (Math.abs(d) <= maxStep) return target;
  return cur + Math.sign(d) * maxStep;
}

export { clamp };
