// Interior life: generated NPC populations (residents, office workers, warehouse crews,
// shopkeepers, gang-den thugs) and working interactive objects (TVs, radios, ceiling lights,
// searchable containers, rest beds) for generated building interiors.
import * as THREE from 'three';
import { hash2, mulberry32 } from '../core/rng';
import type { GameMaterials } from '../world/materials';
import type { BuildingRecord } from '../world/buildings';
import type { GeneratedInteriorBuild, GeneratedInteriorPlan, PlanRect, PlanRoom } from './generatedInterior';
import type { Ped, PedManager } from './pedestrians';
import { NAMED_LOOKS, randomCivilianLook, type Look } from './characters';
import {
  CONTAINER_RESTOCK_SECONDS, bumpLine, containerLabel, entryLine, isGangDen, isSafehouse,
  npcLines, personName, rollLoot, type ContainerKind, type LootResult, type NpcRole,
} from './interiorContent';

export type LifeObjectKind = 'tv' | 'radio' | 'light' | 'container' | 'bed';

export interface LifeInteractInfo {
  key: string;
  id: string;
  prompt: string;
  label: string;
  dist: number;
}

export type LifeUseResult =
  | { type: 'toggle'; kind: 'tv' | 'radio' | 'light'; on: boolean; label: string }
  | { type: 'loot'; container: ContainerKind; loot: LootResult }
  | { type: 'empty'; container: ContainerKind; restock: number }
  | { type: 'bed'; safehouse: boolean };

export interface LifeNpcInfo {
  key: string;
  name: string;
  role: NpcRole;
  x: number;
  z: number;
  dead: boolean;
}

export interface LifeBark { name: string; text: string }

interface LifeObject {
  id: string;
  kind: LifeObjectKind;
  label: string;
  x: number;
  z: number;
  radius: number;
  on: boolean;
  seed: number;
  containerKind?: ContainerKind;
  searched: boolean;
  restockT: number;
  restockMax: number;
  rollCount: number;
  setOpen?: (open: boolean) => void;
  lightRef?: THREE.PointLight;
  lightBase?: number;
  screenMesh?: THREE.Mesh;
  fixtureMesh?: THREE.Mesh;
  ledMesh?: THREE.Mesh;
  bedSafehouse?: boolean;
}

interface NpcDef {
  key: string;
  name: string;
  role: NpcRole;
  x: number; z: number;
  heading: number;
  facing: number | null;
  sit: boolean;
  lying: boolean;
  work: boolean;
  talkable: boolean;
  lines: string[];
  look: Look;
  maxHealth: number;
  armed: boolean;
  loot: number;
  fixedYOffset: number;
}

interface LiveNpc {
  def: NpcDef;
  ped: Ped;
  bumpCooldown: number;
  turnBackT: number;
  lineIndex: number;
  hurtBarked: boolean;
}

interface ContainerVisual { setOpen: (open: boolean) => void }

const DOOR_MAT: Record<ContainerKind, string> = {
  fridge: 'galvanized',
  cupboard: 'wood_dark',
  safe: 'galvanized',
  dumpster: 'dark_metal',
  loot: 'container_red',
};

const BODY_MAT: Record<ContainerKind, string> = {
  fridge: 'white_trim',
  cupboard: 'wood_light',
  safe: 'dark_metal',
  dumpster: 'container_green',
  loot: 'container_teal',
};

const FIXTURE_HEIGHT: Record<string, number> = {
  fridge: 1.9, shelf: 2.0, cabinet: 1.15, sideboard: 1.15, wardrobe: 2.05,
  'filing cabinet': 1.45, copier: 1.05, nightstand: 0.55, dresser: 0.62, crate: 0.7,
};

type Side = { nx: number; nz: number };
const SIDES: Side[] = [{ nx: 0, nz: -1 }, { nx: 0, nz: 1 }, { nx: -1, nz: 0 }, { nx: 1, nz: 0 }];

function rectsOverlap(a: PlanRect, b: PlanRect, m: number): boolean {
  return a.maxX + m > b.minX && a.minX - m < b.maxX && a.maxZ + m > b.minZ && a.minZ - m < b.maxZ;
}

function rectOf(x: number, z: number, w: number, d: number): PlanRect {
  return { minX: x - w / 2, maxX: x + w / 2, minZ: z - d / 2, maxZ: z + d / 2 };
}

function clampNum(v: number, lo: number, hi: number): number {
  return v < lo ? lo : v > hi ? hi : v;
}

export class InteriorLife {
  readonly gangDen: boolean;
  readonly safehouse: boolean;
  readonly objects: LifeObject[] = [];
  private readonly npcDefs: NpcDef[] = [];
  private readonly npcs = new Map<string, LiveNpc>();
  private readonly occupied: PlanRect[] = [];
  private readonly usedFixtures = new Set<PlanRect>();
  private readonly barks: LifeBark[] = [];
  private readonly originX: number;
  private readonly seed: number;
  private readonly isResidential: boolean;
  private disposed = false;

  constructor(
    readonly build: GeneratedInteriorBuild,
    readonly building: BuildingRecord,
    readonly mats: GameMaterials,
    readonly peds: PedManager,
  ) {
    this.originX = build.plan.originX;
    this.seed = building.seed;
    this.isResidential = building.type === 'studio' || building.type === 'apartment' || building.type === 'townhouse';
    this.gangDen = isGangDen(building.seed);
    this.safehouse = this.isResidential && isSafehouse(building.seed);
    // Occupancy map for prop placement: walls + furniture, leaving the door corridor clear.
    for (const w of build.plan.walls) this.occupied.push(w);
    for (const f of build.plan.fixtures) {
      if (f.kind === 'clutter') continue;
      this.occupied.push(f);
    }
    this.occupied.push({
      minX: build.plan.doorX - 1.25, maxX: build.plan.doorX + 1.25,
      minZ: build.plan.doorZ - 2.5, maxZ: build.plan.doorZ + 0.6,
    });
    this.createInteractables();
    this.buildNpcDefs();
  }

  // -------------------------------------------------------------------------
  // Interactables
  // -------------------------------------------------------------------------

  private get plan(): GeneratedInteriorPlan { return this.build.plan; }

  private localX(worldX: number): number { return worldX - this.originX; }

  private addMesh(matKey: string, w: number, h: number, d: number, wx: number, y: number, wz: number, ry = 0): THREE.Mesh {
    const m = new THREE.Mesh(new THREE.BoxGeometry(w, h, d), this.mats.get(matKey));
    m.position.set(this.localX(wx), y, wz);
    if (ry) m.rotation.y = ry;
    this.build.group.add(m);
    return m;
  }

  private roomAt(x: number, z: number): PlanRoom | null {
    let best: PlanRoom | null = null;
    let bestArea = Infinity;
    for (const r of this.plan.rooms) {
      if (x >= r.minX - 0.2 && x <= r.maxX + 0.2 && z >= r.minZ - 0.2 && z <= r.maxZ + 0.2) {
        const area = (r.maxX - r.minX) * (r.maxZ - r.minZ);
        if (area < bestArea) { bestArea = area; best = r; }
      }
    }
    return best;
  }

  private roomLabelAt(x: number, z: number): string {
    return this.roomAt(x, z)?.label ?? '';
  }

  private isFree(rect: PlanRect, margin: number): boolean {
    for (const o of this.occupied) {
      if (rectsOverlap(rect, o, margin)) return false;
    }
    return true;
  }

  private insideAnyRoom(rect: PlanRect): PlanRoom | null {
    for (const r of this.plan.rooms) {
      if (rect.minX >= r.minX - 0.3 && rect.maxX <= r.maxX + 0.3 && rect.minZ >= r.minZ - 0.3 && rect.maxZ <= r.maxZ + 0.3) return r;
    }
    return null;
  }

  private preferRooms(labels: string[]): PlanRoom[] {
    const ordered: PlanRoom[] = [];
    for (const label of labels) {
      for (const r of this.plan.rooms) if (r.label === label && !ordered.includes(r)) ordered.push(r);
    }
    for (const r of this.plan.rooms) if (!ordered.includes(r) && r.label !== 'Bathroom') ordered.push(r);
    for (const r of this.plan.rooms) if (!ordered.includes(r)) ordered.push(r);
    return ordered;
  }

  private hasWallAt(x: number, z: number): boolean {
    for (const w of this.plan.walls) {
      if (x >= w.minX - 0.25 && x <= w.maxX + 0.25 && z >= w.minZ - 0.25 && z <= w.maxZ + 0.25) return true;
    }
    return false;
  }

  /** Find a free axis-aligned floor spot for a prop of size w x d, preferring rooms by label. */
  private findSpot(w: number, d: number, prefer: string[], margin = 0.34): { x: number; z: number; room: PlanRoom } | null {
    const rooms = this.preferRooms(prefer);
    const test = (x: number, z: number): boolean => {
      if (Math.hypot(x - this.plan.doorX, z - this.plan.spawnZ) < 1.0) return false;
      return this.isFree(rectOf(x, z, w, d), margin);
    };
    for (const room of rooms) {
      const minX = room.minX + 0.34, maxX = room.maxX - 0.34, minZ = room.minZ + 0.34, maxZ = room.maxZ - 0.34;
      if (maxX - minX < w || maxZ - minZ < d) continue;
      // Wall-hugging candidates first, only where an actual wall segment backs the spot
      // (never inside a doorway gap between rooms).
      for (let x = minX + w / 2; x <= maxX - w / 2 + 0.001; x += 0.42) {
        const zN = minZ + d / 2 + 0.06;
        if (test(x, zN) && this.hasWallAt(x, room.minZ)) return { x, z: zN, room };
        const zS = maxZ - d / 2 - 0.06;
        if (test(x, zS) && this.hasWallAt(x, room.maxZ)) return { x, z: zS, room };
      }
      for (let z = minZ + d / 2; z <= maxZ - d / 2 + 0.001; z += 0.42) {
        const xW = minX + w / 2 + 0.06;
        if (test(xW, z) && this.hasWallAt(room.minX, z)) return { x: xW, z, room };
        const xE = maxX - w / 2 - 0.06;
        if (test(xE, z) && this.hasWallAt(room.maxX, z)) return { x: xE, z, room };
      }
      const x0 = minX + w / 2, x1 = maxX - w / 2, z0 = minZ + d / 2, z1 = maxZ - d / 2;
      for (let z = z0; z <= z1 + 0.001; z += 0.55) {
        for (let x = x0; x <= x1 + 0.001; x += 0.55) {
          if (test(x, z)) return { x, z, room };
        }
      }
    }
    return null;
  }

  /** A standing point beside a fixture, facing its centre. */
  private standBeside(rect: PlanRect): { x: number; z: number; heading: number } | null {
    const cx = (rect.minX + rect.maxX) / 2, cz = (rect.minZ + rect.maxZ) / 2;
    const hw = (rect.maxX - rect.minX) / 2, hd = (rect.maxZ - rect.minZ) / 2;
    const options: Array<{ x: number; z: number }> = [
      { x: cx, z: rect.maxZ + 0.58 }, { x: cx, z: rect.minZ - 0.58 },
      { x: rect.maxX + 0.58, z: cz }, { x: rect.minX - 0.58, z: cz },
    ];
    for (const p of options) {
      const probe = rectOf(p.x, p.z, 0.5, 0.5);
      const room = this.insideAnyRoom(probe);
      if (!room) continue;
      if (Math.hypot(p.x - this.plan.doorX, p.z - this.plan.spawnZ) < 0.9) continue;
      let blocked = false;
      for (const o of this.occupied) {
        if (o === rect) continue;
        if (rectsOverlap(probe, o, 0.06)) { blocked = true; break; }
      }
      if (blocked) continue;
      return { x: p.x, z: p.z, heading: Math.atan2(cx - p.x, cz - p.z) };
    }
    void hw; void hd;
    return null;
  }

  private createInteractables(): void {
    // Ceiling lights (toggleable individually)
    const lampOnMat = this.mats.get('lamp_on');
    this.build.lights.forEach((light, i) => {
      const lx = light.position.x, lz = light.position.z;
      let fixture: THREE.Mesh | null = null;
      for (const child of this.build.group.children) {
        const mesh = child as THREE.Mesh;
        if (!(mesh as THREE.Mesh).isMesh) continue;
        if (mesh.material === lampOnMat && Math.abs(mesh.position.x - lx) < 0.4 && Math.abs(mesh.position.z - lz) < 0.4) {
          fixture = mesh;
          break;
        }
      }
      if (!fixture) fixture = this.addMesh('lamp_on', 1.2, 0.07, 0.4, this.originX + lx, this.plan.ceilingHeight - 0.05, lz);
      const obj: LifeObject = {
        id: `light${i}`, kind: 'light', label: 'Ceiling light',
        x: this.originX + lx, z: lz, radius: 2.7, on: true, seed: this.seed + i * 31,
        searched: false, restockT: 0, restockMax: 0, rollCount: 0,
        lightRef: light, lightBase: light.intensity, fixtureMesh: fixture,
      };
      this.objects.push(obj);
      this.applyToggleVisual(obj);
    });

    this.placeTv();
    this.placeRadio();
    this.placeContainers();
    this.makeBeds();
  }

  private applyToggleVisual(obj: LifeObject): void {
    if (obj.kind === 'light') {
      if (obj.lightRef) {
        obj.lightRef.visible = obj.on;
        obj.lightRef.intensity = obj.on ? (obj.lightBase ?? 90) : 0;
      }
      if (obj.fixtureMesh) obj.fixtureMesh.material = this.mats.get(obj.on ? 'lamp_on' : 'lamp_off');
    } else if (obj.kind === 'tv') {
      if (obj.screenMesh) obj.screenMesh.material = this.mats.get(obj.on ? 'neon_white' : 'window_dark');
      if (obj.lightRef) {
        obj.lightRef.visible = obj.on;
        obj.lightRef.intensity = obj.on ? 7 : 0;
      }
    } else if (obj.kind === 'radio') {
      if (obj.ledMesh) obj.ledMesh.material = this.mats.get(obj.on ? 'neon_orange' : 'lamp_off');
    }
  }

  private placeTv(): void {
    const prefer = ['Living Room', 'Studio', 'Living & Kitchen', 'Kitchen & Dining', 'Sales Floor', 'Open Office', 'Warehouse Floor', 'Foreman Office', 'Meeting Room'];
    for (const room of this.preferRooms(prefer)) {
      const cx = (room.minX + room.maxX) / 2, cz = (room.minZ + room.maxZ) / 2;
      const rw = room.maxX - room.minX, rd = room.maxZ - room.minZ;
      const options = [
        { wx: cx, wz: room.minZ + 0.18, nx: 0, nz: 1, span: rw },
        { wx: cx, wz: room.maxZ - 0.18, nx: 0, nz: -1, span: rw },
        { wx: room.minX + 0.18, wz: cz, nx: 1, nz: 0, span: rd },
        { wx: room.maxX - 0.18, wz: cz, nx: -1, nz: 0, span: rd },
      ];
      for (const o of options) {
        if (o.span < 2.2) continue;
        if (!this.hasWallAt(o.wx, o.wz)) continue;
        const probe = rectOf(o.wx + o.nx * 0.95, o.wz + o.nz * 0.95, 0.9, 0.9);
        if (!this.insideAnyRoom(probe)) continue;
        if (!this.isFree(probe, 0.02)) continue;
        const ry = Math.atan2(o.nx, o.nz);
        this.addMesh('black_metal', 1.45, 0.86, 0.13, o.wx, 1.55, o.wz, ry);
        const screen = this.addMesh('window_dark', 1.26, 0.68, 0.04, o.wx + o.nx * 0.09, 1.55, o.wz + o.nz * 0.09, ry);
        this.addMesh('dark_metal', 0.5, 0.5, 0.05, o.wx, 1.05, o.wz, ry);
        const light = new THREE.PointLight(0x9fd4ff, 0, 6.5, 1.4);
        light.position.set(this.localX(o.wx + o.nx * 1.1), 1.55, o.wz + o.nz * 1.1);
        this.build.group.add(light);
        const obj: LifeObject = {
          id: 'tv', kind: 'tv', label: 'TV', x: o.wx + o.nx * 0.75, z: o.wz + o.nz * 0.75,
          radius: 2.6, on: false, seed: this.seed + 101,
          searched: false, restockT: 0, restockMax: 0, rollCount: 0,
          screenMesh: screen, lightRef: light,
        };
        this.objects.push(obj);
        this.applyToggleVisual(obj);
        return;
      }
    }
    // Fallback: freestanding TV on a stand in a free spot.
    const spot = this.findSpot(1.3, 0.55, prefer, 0.25);
    if (!spot) return;
    this.addMesh('wood_dark', 1.2, 0.5, 0.45, spot.x, 0.25, spot.z);
    this.addMesh('black_metal', 1.2, 0.78, 0.12, spot.x, 1.15, spot.z);
    const screen = this.addMesh('window_dark', 1.02, 0.62, 0.04, spot.x, 1.15, spot.z + 0.08);
    const light = new THREE.PointLight(0x9fd4ff, 0, 6, 1.4);
    light.position.set(this.localX(spot.x), 1.4, spot.z + 0.7);
    this.build.group.add(light);
    this.pushPropCollider(spot.x, spot.z, 1.25, 0.5, 0.9, 'tv');
    const obj: LifeObject = {
      id: 'tv', kind: 'tv', label: 'TV', x: spot.x, z: spot.z, radius: 2.5, on: false,
      seed: this.seed + 101, searched: false, restockT: 0, restockMax: 0, rollCount: 0,
      screenMesh: screen, lightRef: light,
    };
    this.objects.push(obj);
    this.applyToggleVisual(obj);
  }

  private placeRadio(): void {
    const prefer = ['Kitchen & Dining', 'Living & Kitchen', 'Kitchen', 'Stockroom', 'Sales Floor', 'Warehouse Floor', 'Open Office', 'Foreman Office', 'Meeting Room', 'Bedroom', 'Studio', 'Living Room'];
    const topOf: Record<string, number> = { counter: 1.0, table: 0.82, desk: 0.82 };
    for (const roomLabel of this.preferRooms(prefer).map((r) => r.label)) {
      const fixture = this.plan.fixtures.find((f) =>
        f.kind in topOf && this.roomLabelAt((f.minX + f.maxX) / 2, (f.minZ + f.maxZ) / 2) === roomLabel);
      if (!fixture) continue;
      const cx = (fixture.minX + fixture.maxX) / 2, cz = (fixture.minZ + fixture.maxZ) / 2;
      const top = topOf[fixture.kind];
      this.addMesh('wood_dark', 0.36, 0.2, 0.2, cx, top + 0.11, cz);
      const led = this.addMesh('lamp_off', 0.07, 0.05, 0.03, cx + 0.09, top + 0.14, cz + 0.11);
      this.addMesh('dark_metal', 0.16, 0.14, 0.03, cx - 0.07, top + 0.12, cz + 0.105);
      const obj: LifeObject = {
        id: 'radio', kind: 'radio', label: 'Radio', x: cx, z: cz, radius: 2.2, on: false,
        seed: this.seed + 211, searched: false, restockT: 0, restockMax: 0, rollCount: 0, ledMesh: led,
      };
      this.objects.push(obj);
      this.applyToggleVisual(obj);
      return;
    }
    const spot = this.findSpot(0.6, 0.5, prefer, 0.25);
    if (!spot) return;
    this.addMesh('wood_dark', 0.55, 0.7, 0.45, spot.x, 0.35, spot.z);
    this.addMesh('wood_dark', 0.36, 0.2, 0.2, spot.x, 0.81, spot.z);
    const led = this.addMesh('lamp_off', 0.07, 0.05, 0.03, spot.x + 0.09, 0.84, spot.z + 0.11);
    this.pushPropCollider(spot.x, spot.z, 0.58, 0.48, 0.75, 'radio');
    const obj: LifeObject = {
      id: 'radio', kind: 'radio', label: 'Radio', x: spot.x, z: spot.z, radius: 2.1, on: false,
      seed: this.seed + 211, searched: false, restockT: 0, restockMax: 0, rollCount: 0, ledMesh: led,
    };
    this.objects.push(obj);
    this.applyToggleVisual(obj);
  }

  private pushPropCollider(x: number, z: number, w: number, d: number, h: number, kind: string): void {
    this.build.colliders.push({
      minX: x - w / 2, maxX: x + w / 2, minZ: z - d / 2, maxZ: z + d / 2,
      minY: this.plan.y, maxY: this.plan.y + h, kind: `interior_${kind}`,
    });
    this.occupied.push(rectOf(x, z, w, d));
  }

  private addContainerObject(kind: ContainerKind, x: number, z: number, visual: ContainerVisual, seedOffset: number): LifeObject {
    const obj: LifeObject = {
      id: kind, kind: 'container', label: containerLabel(kind), x, z,
      radius: kind === 'dumpster' ? 2.8 : 2.4, on: false, seed: this.seed + seedOffset,
      containerKind: kind, searched: false, restockT: 0, restockMax: CONTAINER_RESTOCK_SECONDS,
      rollCount: 0, setOpen: visual.setOpen,
    };
    this.objects.push(obj);
    visual.setOpen(false);
    return obj;
  }

  private faceRoom(spot: { x: number; z: number; room: PlanRoom }): number {
    const dx = (spot.room.minX + spot.room.maxX) / 2 - spot.x;
    const dz = (spot.room.minZ + spot.room.maxZ) / 2 - spot.z;
    if (Math.abs(dx) > Math.abs(dz)) return dx > 0 ? Math.PI / 2 : -Math.PI / 2;
    return dz >= 0 ? 0 : Math.PI;
  }

  private buildContainerProp(kind: ContainerKind, x: number, z: number, w: number, d: number, h: number, ry = 0): ContainerVisual {
    const bodyMat = BODY_MAT[kind];
    const doorMat = DOOR_MAT[kind];
    const root = new THREE.Group();
    root.position.set(this.localX(x), 0, z);
    root.rotation.y = ry;
    this.build.group.add(root);
    const mk = (matKey: string, bw: number, bh: number, bd: number, px: number, py: number, pz: number): THREE.Mesh => {
      const mesh = new THREE.Mesh(new THREE.BoxGeometry(bw, bh, bd), this.mats.get(matKey));
      mesh.position.set(px, py, pz);
      root.add(mesh);
      return mesh;
    };
    mk(bodyMat, w, h, d, 0, h / 2, 0);
    // Dark interior recess and an outward-facing hinged door/lid.
    mk('window_dark', w * 0.72, h * 0.7, 0.03, 0, h * 0.52, d / 2 + 0.015);
    const hinge = new THREE.Group();
    hinge.position.set(-w * 0.42, h * 0.52, d / 2 + 0.035);
    root.add(hinge);
    const door = new THREE.Mesh(new THREE.BoxGeometry(w * 0.84, h * 0.78, 0.045), this.mats.get(doorMat));
    door.position.set(w * 0.42, 0, 0);
    hinge.add(door);
    const handle = new THREE.Mesh(new THREE.BoxGeometry(0.06, 0.26, 0.05), this.mats.get('chrome'));
    handle.position.set(w * 0.74, 0, 0.04);
    hinge.add(handle);
    if (kind === 'fridge') {
      const seam = new THREE.Mesh(new THREE.BoxGeometry(w * 0.84, 0.035, 0.05), this.mats.get('dark_metal'));
      seam.position.set(w * 0.42, h * 0.14, 0.005);
      hinge.add(seam);
    } else if (kind === 'safe') {
      const dial = new THREE.Mesh(new THREE.CylinderGeometry(0.1, 0.1, 0.05, 12), this.mats.get('gold_badge'));
      dial.rotation.x = Math.PI / 2;
      dial.position.set(w * 0.42, 0.12, 0.05);
      hinge.add(dial);
    } else if (kind === 'loot') {
      const emblem = new THREE.Mesh(new THREE.BoxGeometry(0.3, 0.16, 0.045), this.mats.get('collectible'));
      emblem.position.set(w * 0.42, 0.12, 0.05);
      hinge.add(emblem);
      mk('collectible', 0.12, 0.12, 0.12, -w * 0.28, h + 0.06, d * 0.2);
    } else if (kind === 'dumpster') {
      const lidGroup = new THREE.Group();
      lidGroup.position.set(0, h + 0.02, -d / 2);
      root.add(lidGroup);
      const lid = new THREE.Mesh(new THREE.BoxGeometry(w + 0.06, 0.08, d + 0.06), this.mats.get('dark_metal'));
      lid.position.set(0, 0, d / 2);
      lidGroup.add(lid);
      for (const sx of [-1, 1]) {
        const wheel = new THREE.Mesh(new THREE.CylinderGeometry(0.1, 0.1, 0.08, 10), this.mats.get('shoe'));
        wheel.rotation.z = Math.PI / 2;
        wheel.position.set(sx * w * 0.36, 0.1, -d * 0.3);
        root.add(wheel);
      }
      return {
        setOpen: (open: boolean) => {
          hinge.rotation.y = open ? -1.1 : 0;
          lidGroup.rotation.x = open ? -0.95 : 0;
        },
      };
    }
    return { setOpen: (open: boolean) => { hinge.rotation.y = open ? -1.15 : 0; } };
  }

  private attachFixtureContainer(kind: ContainerKind, fixture: PlanRect, seedOffset: number): boolean {
    if (this.usedFixtures.has(fixture)) return false;
    this.usedFixtures.add(fixture);
    const cx = (fixture.minX + fixture.maxX) / 2, cz = (fixture.minZ + fixture.maxZ) / 2;
    const room = this.roomAt(cx, cz);
    const fw = fixture.maxX - fixture.minX, fd = fixture.maxZ - fixture.minZ;
    const fixtureKind = this.plan.fixtures.find((f) => f === fixture)?.kind ?? 'cabinet';
    const height = FIXTURE_HEIGHT[fixtureKind] ?? 1.1;
    // Pick the side with the most open space as the front.
    let bestSide: Side = SIDES[1];
    let bestScore = -Infinity;
    for (const side of SIDES) {
      const halfExt = side.nx !== 0 ? fw / 2 : fd / 2;
      const fx = cx + side.nx * (halfExt + 0.55), fz = cz + side.nz * (halfExt + 0.55);
      const probe = rectOf(fx, fz, 0.6, 0.6);
      if (!this.insideAnyRoom(probe)) continue;
      let score = 0;
      if (room) score -= Math.hypot(fx - (room.minX + room.maxX) / 2, fz - (room.minZ + room.maxZ) / 2) * 0.2;
      if (this.isFree(probe, 0.02)) score += 2;
      if (score > bestScore) { bestScore = score; bestSide = side; }
    }
    const n = bestSide;
    const halfExt = n.nx !== 0 ? fw / 2 : fd / 2;
    const doorW = (n.nx !== 0 ? fd : fw) * 0.82;
    const doorH = Math.min(height * 0.82, 1.75);
    const doorY = doorH / 2 + 0.08;
    const ry = Math.atan2(n.nx, n.nz);
    const tx = n.nz, tz = -n.nx;
    const hingeWx = cx + n.nx * (halfExt + 0.05) - tx * (doorW / 2);
    const hingeWz = cz + n.nz * (halfExt + 0.05) - tz * (doorW / 2);
    const hinge = new THREE.Group();
    hinge.position.set(this.localX(hingeWx), doorY, hingeWz);
    hinge.rotation.y = ry;
    this.build.group.add(hinge);
    const door = new THREE.Mesh(new THREE.BoxGeometry(doorW, doorH, 0.045), this.mats.get(DOOR_MAT[kind]));
    door.position.set(doorW / 2, 0, 0.02);
    hinge.add(door);
    const recess = new THREE.Mesh(new THREE.BoxGeometry(doorW * 0.92, doorH * 0.9, 0.02), this.mats.get('window_dark'));
    recess.position.set(this.localX(cx + n.nx * (halfExt + 0.015)), doorY, cz + n.nz * (halfExt + 0.015));
    recess.rotation.y = ry;
    this.build.group.add(recess);
    this.addContainerObject(kind, cx, cz, {
      setOpen: (open: boolean) => { hinge.rotation.y = ry + (open ? -1.2 : 0); },
    }, seedOffset);
    return true;
  }

  private placeContainers(): void {
    // Fridge
    const fridgeFixture = this.plan.fixtures.find((f) => f.kind === 'fridge');
    if (fridgeFixture) {
      this.attachFixtureContainer('fridge', fridgeFixture, 3);
    } else {
      const spot = this.findSpot(0.8, 0.74, ['Stockroom', 'Kitchen', 'Living & Kitchen', 'Sales Floor', 'Open Office', 'Warehouse Floor', 'Foreman Office'], 0.25)
        ?? this.findSpot(0.62, 0.56, ['Sales Floor', 'Open Office', 'Warehouse Floor', 'Stockroom'], 0.2);
      if (spot) {
        const w = 0.8, d = 0.74, h = 1.9;
        const ry = this.faceRoom(spot);
        const swap = Math.abs(Math.sin(ry)) > 0.5;
        this.pushPropCollider(spot.x, spot.z, (swap ? d : w) + 0.05, (swap ? w : d) + 0.05, h, 'fridge');
        const vis = this.buildContainerProp('fridge', spot.x, spot.z, w, d, h, ry);
        this.addContainerObject('fridge', spot.x, spot.z, vis, 3);
      } else {
        const fb = this.plan.fixtures.find((f) => (f.kind === 'cabinet' || f.kind === 'shelf') && !this.usedFixtures.has(f));
        if (fb) this.attachFixtureContainer('fridge', fb, 3);
      }
    }
    // Cupboard
    const cupboardFixture = this.plan.fixtures.find((f) => {
      if (!['cabinet', 'shelf', 'sideboard', 'filing cabinet', 'rack'].includes(f.kind)) return false;
      if (this.usedFixtures.has(f)) return false;
      const label = this.roomLabelAt((f.minX + f.maxX) / 2, (f.minZ + f.maxZ) / 2);
      return label !== 'Bathroom';
    });
    if (cupboardFixture) {
      this.attachFixtureContainer('cupboard', cupboardFixture, 5);
    } else {
      const spot = this.findSpot(1.05, 0.5, ['Stockroom', 'Kitchen', 'Living & Kitchen', 'Kitchen & Dining', 'Open Office', 'Foreman Office', 'Warehouse Floor'], 0.24);
      if (spot) {
        const ry = this.faceRoom(spot);
        const swap = Math.abs(Math.sin(ry)) > 0.5;
        this.pushPropCollider(spot.x, spot.z, swap ? 0.54 : 1.1, swap ? 1.1 : 0.54, 1.9, 'cupboard');
        const vis = this.buildContainerProp('cupboard', spot.x, spot.z, 1.05, 0.5, 1.9, ry);
        this.addContainerObject('cupboard', spot.x, spot.z, vis, 5);
      }
    }
    // Safe
    const safeSpot = this.findSpot(0.68, 0.58, ['Stockroom', 'Bedroom', 'Foreman Office', 'Open Office', 'Meeting Room', 'Living Room', 'Studio', 'Sales Floor'], 0.22);
    if (safeSpot) {
      const ry = this.faceRoom(safeSpot);
      const swap = Math.abs(Math.sin(ry)) > 0.5;
      this.pushPropCollider(safeSpot.x, safeSpot.z, swap ? 0.62 : 0.72, swap ? 0.72 : 0.62, 0.72, 'safe');
      const vis = this.buildContainerProp('safe', safeSpot.x, safeSpot.z, 0.68, 0.58, 0.72, ry);
      this.addContainerObject('safe', safeSpot.x, safeSpot.z, vis, 7);
    } else {
      const fb = this.plan.fixtures.find((f) => ['cabinet', 'nightstand', 'dresser', 'filing cabinet', 'copier', 'shelf', 'rack', 'table'].includes(f.kind) && !this.usedFixtures.has(f));
      if (fb) this.attachFixtureContainer('safe', fb, 7);
    }
    // Dumpster
    let dumpSpot = this.findSpot(1.45, 0.92, ['Warehouse Floor', 'Stockroom', 'Foreman Office'], 0.28);
    let dw = 1.45, dd = 0.92, dh = 1.1;
    if (!dumpSpot) {
      dumpSpot = this.findSpot(1.0, 0.72, ['Stockroom', 'Living & Kitchen', 'Living Room', 'Studio', 'Open Office', 'Sales Floor', 'Kitchen & Dining'], 0.2);
      dw = 1.0; dd = 0.72; dh = 0.95;
    }
    if (!dumpSpot) {
      dumpSpot = this.findSpot(0.78, 0.56, ['Stockroom', 'Living & Kitchen', 'Living Room', 'Studio', 'Open Office', 'Sales Floor', 'Kitchen & Dining', 'Bedroom'], 0.16);
      dw = 0.78; dd = 0.56; dh = 0.85;
    }
    if (dumpSpot) {
      const ry = this.faceRoom(dumpSpot);
      const swap = Math.abs(Math.sin(ry)) > 0.5;
      this.pushPropCollider(dumpSpot.x, dumpSpot.z, (swap ? dd : dw) + 0.05, (swap ? dw : dd) + 0.05, dh, 'dumpster');
      const vis = this.buildContainerProp('dumpster', dumpSpot.x, dumpSpot.z, dw, dd, dh, ry);
      this.addContainerObject('dumpster', dumpSpot.x, dumpSpot.z, vis, 9);
    } else {
      const fb = this.plan.fixtures.find((f) => (f.kind === 'crate' || f.kind === 'barrel') && !this.usedFixtures.has(f));
      if (fb) this.attachFixtureContainer('dumpster', fb, 9);
    }
    // Gang den loot cache
    if (this.gangDen) {
      const spot = this.findSpot(0.95, 0.58, ['Warehouse Floor', 'Living Room', 'Living & Kitchen', 'Studio', 'Stockroom', 'Open Office', 'Sales Floor'], 0.22);
      if (spot) {
        const ry = this.faceRoom(spot);
        const swap = Math.abs(Math.sin(ry)) > 0.5;
        this.pushPropCollider(spot.x, spot.z, swap ? 0.62 : 1.0, swap ? 1.0 : 0.62, 0.64, 'loot');
        const vis = this.buildContainerProp('loot', spot.x, spot.z, 0.95, 0.58, 0.64, ry);
        this.addContainerObject('loot', spot.x, spot.z, vis, 11);
      } else {
        const fb = this.plan.fixtures.find((f) => (f.kind === 'cabinet' || f.kind === 'crate' || f.kind === 'table') && !this.usedFixtures.has(f));
        if (fb) this.attachFixtureContainer('loot', fb, 11);
      }
    }
  }

  private makeBeds(): void {
    if (!this.isResidential) return;
    for (const bed of this.plan.fixtures.filter((f) => f.kind === 'bed')) {
      const cx = (bed.minX + bed.maxX) / 2, cz = (bed.minZ + bed.maxZ) / 2;
      const room = this.roomAt(cx, cz);
      const hw = (bed.maxX - bed.minX) / 2, hd = (bed.maxZ - bed.minZ) / 2;
      let bx = cx, bz = cz;
      if (room) {
        const dx = (room.minX + room.maxX) / 2 - cx;
        const dz = (room.minZ + room.maxZ) / 2 - cz;
        if (Math.abs(dx) > Math.abs(dz)) bx = cx + Math.sign(dx) * (hw + 0.35);
        else bz = cz + Math.sign(dz || 1) * (hd + 0.35);
      }
      const obj: LifeObject = {
        id: this.objects.some((o) => o.kind === 'bed') ? `bed_${this.objects.filter((o) => o.kind === 'bed').length}` : 'bed',
        kind: 'bed', label: 'Bed', x: bx, z: bz, radius: 1.9, on: false, seed: this.seed + 17,
        searched: false, restockT: 0, restockMax: 0, rollCount: 0, bedSafehouse: this.safehouse,
      };
      this.objects.push(obj);
    }
  }

  // -------------------------------------------------------------------------
  // NPC definitions / spawning
  // -------------------------------------------------------------------------

  private nextLook(index: number): Look {
    const rng = mulberry32((this.seed ^ (index * 0x9e3779b1)) >>> 0);
    return randomCivilianLook(rng);
  }

  private addDef(def: NpcDef): void { this.npcDefs.push(def); }

  private buildNpcDefs(): void {
    if (this.gangDen) { this.buildGangDefs(); return; }
    const type = this.building.type;
    if (type === 'studio' || type === 'apartment' || type === 'townhouse') this.buildResidentDefs();
    else if (type === 'office') this.buildOfficeDefs();
    else if (type === 'shop') this.buildShopDefs();
    else this.buildWarehouseDefs();
  }

  private makeDef(index: number, role: NpcRole, x: number, z: number, heading: number, extra: Partial<NpcDef> = {}): NpcDef {
    const key = `n${index}`;
    const lines = npcLines(role, this.seed, index, role === 'shopkeeper' ? this.building.name : undefined);
    const def: NpcDef = {
      key, name: personName(this.seed, index), role, x, z, heading, facing: heading,
      sit: false, lying: false, work: false, talkable: true, lines,
      look: this.nextLook(index), maxHealth: role === 'thug' ? 78 : 55,
      armed: role === 'thug', loot: role === 'thug' ? 25 + Math.floor(hash2(this.seed & 0xffff, index, 0x3311) * 25) : 0,
      fixedYOffset: 0, ...extra,
    };
    return def;
  }

  private seatAtTable(table: PlanRect, index: number): { x: number; z: number; heading: number } | null {
    const cx = (table.minX + table.maxX) / 2, cz = (table.minZ + table.maxZ) / 2;
    const w = table.maxX - table.minX, d = table.maxZ - table.minZ;
    const seats: Array<{ x: number; z: number; heading: number }> = [];
    if (w >= 1.1) {
      seats.push({ x: cx - w * 0.28, z: table.minZ - 0.42, heading: 0 });
      seats.push({ x: cx + w * 0.28, z: table.maxZ + 0.42, heading: Math.PI });
    }
    if (d >= 1.1) {
      seats.push({ x: table.minX - 0.42, z: cz, heading: Math.PI / 2 });
      seats.push({ x: table.maxX + 0.42, z: cz, heading: -Math.PI / 2 });
    }
    // Fallback sides when the table is small.
    seats.push({ x: cx, z: table.maxZ + 0.5, heading: Math.PI });
    seats.push({ x: cx, z: table.minZ - 0.5, heading: 0 });
    for (let k = 0; k < seats.length; k++) {
      const s = seats[(k + index) % seats.length];
      const probe = rectOf(s.x, s.z, 0.5, 0.5);
      if (!this.insideAnyRoom(probe)) continue;
      let blocked = false;
      for (const o of this.occupied) {
        if (o === table) continue;
        if (rectsOverlap(probe, o, 0.04)) { blocked = true; break; }
      }
      if (!blocked) return s;
    }
    return null;
  }

  private buildResidentDefs(): void {
    const fixtures = this.plan.fixtures;
    const sofas = fixtures.filter((f) => f.kind === 'sofa');
    let counters = fixtures.filter((f) => f.kind === 'counter' && /kitchen|living|studio/i.test(this.roomLabelAt((f.minX + f.maxX) / 2, (f.minZ + f.maxZ) / 2)));
    if (counters.length === 0) counters = fixtures.filter((f) => f.kind === 'counter');
    const tables = fixtures.filter((f) => f.kind === 'table');
    const beds = fixtures.filter((f) => f.kind === 'bed');
    const tv = this.objects.find((o) => o.kind === 'tv');
    type Activity = { kind: 'watch' | 'cook' | 'sit' | 'sleep'; x: number; z: number; heading: number; facing: number | null; sit: boolean; lying: boolean; work: boolean; fixedYOffset: number };
    const available: Activity[] = [];
    if (sofas.length > 0) {
      const s = sofas[0];
      const sx = (s.minX + s.maxX) / 2, sz = (s.minZ + s.maxZ) / 2;
      const face = tv ? Math.atan2(tv.x - sx, tv.z - sz) : 0;
      available.push({ kind: 'watch', x: sx, z: sz, heading: face, facing: face, sit: true, lying: false, work: false, fixedYOffset: 0 });
    }
    if (counters.length > 0) {
      const c = counters[0];
      const spot = this.standBeside(c);
      if (spot) available.push({ kind: 'cook', x: spot.x, z: spot.z, heading: spot.heading, facing: spot.heading, sit: false, lying: false, work: true, fixedYOffset: 0 });
    }
    if (beds.length > 0) {
      const b = beds[0];
      const bx = (b.minX + b.maxX) / 2, bz = (b.minZ + b.maxZ) / 2;
      const w = b.maxX - b.minX, d = b.maxZ - b.minZ;
      const heading = w > d ? Math.PI / 2 : 0;
      available.push({ kind: 'sleep', x: bx, z: bz, heading, facing: heading, sit: false, lying: true, work: false, fixedYOffset: 0.36 });
    }
    if (tables.length > 0) {
      for (let k = 0; k < Math.min(2, tables.length); k++) {
        const seat = this.seatAtTable(tables[k], k);
        if (seat) { available.push({ kind: 'sit', x: seat.x, z: seat.z, heading: seat.heading, facing: seat.heading, sit: true, lying: false, work: false, fixedYOffset: 0 }); break; }
      }
    }
    if (available.length === 0 && sofas.length > 0) {
      const s = sofas[0];
      const sx = (s.minX + s.maxX) / 2, sz = (s.minZ + s.maxZ) / 2;
      available.push({ kind: 'sit', x: sx, z: sz, heading: 0, facing: 0, sit: true, lying: false, work: false, fixedYOffset: 0 });
    }
    if (available.length === 0) {
      const spot = this.findSpot(0.55, 0.55, ['Living Room', 'Studio', 'Living & Kitchen', 'Kitchen & Dining'], 0.12);
      if (spot) available.push({ kind: 'sit', x: spot.x, z: spot.z, heading: 0, facing: null, sit: false, lying: false, work: false, fixedYOffset: 0 });
    }
    if (available.length === 0) return;
    if (tv && available.some((a) => a.kind === 'watch') && !tv.on) {
      tv.on = true;
      this.applyToggleVisual(tv);
    }
    const lo = this.seed & 0xffff, hi = (this.seed >>> 16) & 0xffff;
    const count = Math.max(1, Math.min(available.length, 2 + (hash2(lo, hi, 0x8a01) < 0.3 ? 1 : 0)));
    const start = Math.floor(hash2(lo + 3, hi + 5, 0x8a02) * available.length) % available.length;
    let index = 0;
    for (let k = 0; k < count; k++) {
      const act = available[(start + k) % available.length];
      const def = this.makeDef(index, 'resident', act.x, act.z, act.heading, {
        facing: act.facing, sit: act.sit, lying: act.lying, work: act.work, fixedYOffset: act.fixedYOffset,
      });
      this.addDef(def);
      index++;
    }
  }

  private buildOfficeDefs(): void {
    const desks = this.plan.fixtures.filter((f) => f.kind === 'desk');
    const lo = this.seed & 0xffff, hi = (this.seed >>> 16) & 0xffff;
    const wanted = Math.min(desks.length, 2 + Math.floor(hash2(lo, hi, 0x9b01) * 3));
    let index = 0;
    const used: PlanRect[] = [];
    for (const desk of desks) {
      if (index >= wanted) break;
      const cx = (desk.minX + desk.maxX) / 2, cz = (desk.minZ + desk.maxZ) / 2;
      const w = desk.maxX - desk.minX, d = desk.maxZ - desk.minZ;
      const options: Array<{ x: number; z: number; heading: number }> = w >= d
        ? [
          { x: cx, z: desk.minZ - 0.46, heading: 0 },
          { x: cx, z: desk.maxZ + 0.46, heading: Math.PI },
          { x: desk.minX - 0.46, z: cz, heading: Math.PI / 2 },
          { x: desk.maxX + 0.46, z: cz, heading: -Math.PI / 2 },
        ]
        : [
          { x: desk.minX - 0.46, z: cz, heading: Math.PI / 2 },
          { x: desk.maxX + 0.46, z: cz, heading: -Math.PI / 2 },
          { x: cx, z: desk.minZ - 0.46, heading: 0 },
          { x: cx, z: desk.maxZ + 0.46, heading: Math.PI },
        ];
      let chosen: { x: number; z: number; heading: number } | null = null;
      for (const o of options) {
        const probe = rectOf(o.x, o.z, 0.48, 0.48);
        if (!this.insideAnyRoom(probe)) continue;
        let blocked = false;
        for (const f of this.plan.fixtures) {
          if (f === desk || f.kind === 'clutter') continue;
          if (rectsOverlap(probe, f, 0.02)) { blocked = true; break; }
        }
        if (!blocked) { chosen = o; break; }
      }
      if (!chosen) continue;
      used.push(desk);
      this.addDef(this.makeDef(index, 'office', chosen.x, chosen.z, chosen.heading, {
        facing: chosen.heading, sit: true, fixedYOffset: 0,
      }));
      index++;
    }
    if (index === 0) {
      const spot = this.findSpot(0.55, 0.55, ['Open Office', 'Meeting Room'], 0.12);
      if (spot) this.addDef(this.makeDef(0, 'office', spot.x, spot.z, 0, { facing: null }));
    }
    void used;
  }

  private buildShopDefs(): void {
    const counters = this.plan.fixtures.filter((f) => f.kind === 'counter');
    const doorX = this.plan.doorX, doorZ = this.plan.doorZ;
    counters.sort((a, b) => {
      const da = Math.hypot((a.minX + a.maxX) / 2 - doorX, (a.minZ + a.maxZ) / 2 - doorZ);
      const db = Math.hypot((b.minX + b.maxX) / 2 - doorX, (b.minZ + b.maxZ) / 2 - doorZ);
      return da - db;
    });
    let spot: { x: number; z: number; heading: number } | null = null;
    if (counters.length > 0) {
      const c = counters[0];
      const cx = (c.minX + c.maxX) / 2, cz = (c.minZ + c.maxZ) / 2;
      const w = c.maxX - c.minX, d = c.maxZ - c.minZ;
      const dx = cx - doorX, dz = cz - doorZ;
      const len = Math.hypot(dx, dz) || 1;
      const ux = dx / len, uz = dz / len;
      const halfExt = Math.abs(ux) > Math.abs(uz) ? w / 2 : d / 2;
      const behind = { x: cx + ux * (halfExt + 0.55), z: cz + uz * (halfExt + 0.55) };
      const probe = rectOf(behind.x, behind.z, 0.5, 0.5);
      if (this.insideAnyRoom(probe)) {
        let blocked = false;
        for (const o of this.occupied) {
          if (o === c) continue;
          if (rectsOverlap(probe, o, 0.03)) { blocked = true; break; }
        }
        if (!blocked) spot = { x: behind.x, z: behind.z, heading: Math.atan2(doorX - behind.x, doorZ - behind.z) };
      }
      if (!spot) {
        const beside = this.standBeside(c);
        if (beside) spot = { x: beside.x, z: beside.z, heading: Math.atan2(doorX - beside.x, doorZ - beside.z) };
      }
    }
    if (!spot) {
      const free = this.findSpot(0.55, 0.55, ['Sales Floor', 'Stockroom'], 0.14);
      if (free) spot = { x: free.x, z: free.z, heading: Math.atan2(doorX - free.x, doorZ - free.z) };
    }
    if (!spot) return;
    this.addDef(this.makeDef(0, 'shopkeeper', spot.x, spot.z, spot.heading, {
      facing: null, sit: false, fixedYOffset: 0,
    }));
  }

  private buildWarehouseDefs(): void {
    const anchors = this.plan.fixtures.filter((f) => f.kind === 'rack' || f.kind === 'crate' || f.kind === 'barrel');
    const lo = this.seed & 0xffff, hi = (this.seed >>> 16) & 0xffff;
    const wanted = 2 + Math.floor(hash2(lo, hi, 0xab01) * 3);
    let index = 0;
    for (const f of anchors) {
      if (index >= wanted) break;
      const spot = this.standBeside(f);
      if (!spot) continue;
      const probe = rectOf(spot.x, spot.z, 0.5, 0.5);
      let blocked = false;
      for (const o of this.occupied) {
        if (o === f) continue;
        if (rectsOverlap(probe, o, 0.02)) { blocked = true; break; }
      }
      if (blocked) continue;
      this.addDef(this.makeDef(index, 'worker', spot.x, spot.z, spot.heading, {
        facing: spot.heading, work: true, fixedYOffset: 0,
      }));
      index++;
    }
    while (index < Math.min(2, wanted)) {
      const spot = this.findSpot(0.55, 0.55, ['Warehouse Floor', 'Stockroom', 'Foreman Office'], 0.14);
      if (!spot) break;
      this.addDef(this.makeDef(index, 'worker', spot.x, spot.z, 0, { facing: null }));
      index++;
    }
  }

  private buildGangDefs(): void {
    const lo = this.seed & 0xffff, hi = (this.seed >>> 16) & 0xffff;
    const count = 2 + Math.floor(hash2(lo, hi, 0xcb01) * 2);
    const prefer = ['Warehouse Floor', 'Living Room', 'Living & Kitchen', 'Studio', 'Open Office', 'Sales Floor', 'Stockroom'];
    const thugLook = (index: number): Look => {
      const rng = mulberry32((this.seed ^ (index * 0x51ed270b)) >>> 0);
      const base = randomCivilianLook(rng);
      return { ...base, ...NAMED_LOOKS.thug, skin: base.skin, hair: base.hair, female: base.female, bulk: 1.04 + rng() * 0.1 };
    };
    let made = 0;
    for (let attempt = 0; attempt < 8 && made < count; attempt++) {
      const spot = this.findSpot(0.6, 0.6, prefer, 0.18);
      if (!spot) break;
      this.occupied.push(rectOf(spot.x, spot.z, 0.65, 0.65));
      const def = this.makeDef(made, 'thug', spot.x, spot.z, Math.atan2(this.plan.doorX - spot.x, this.plan.doorZ - spot.z), {
        facing: null, sit: false, fixedYOffset: 0, look: thugLook(made), maxHealth: 78, armed: true,
      });
      def.lines = npcLines('thug', this.seed, made);
      this.addDef(def);
      made++;
    }
  }

  /** Spawn the generated NPCs for this interior. Returns key -> ped for the interior manager. */
  spawnNpcs(): Map<string, Ped> {
    const out = new Map<string, Ped>();
    this.npcs.clear();
    for (const def of this.npcDefs) {
      let ped: Ped;
      if (def.role === 'thug') {
        ped = this.peds.spawnThug(def.x, def.z, {
          name: def.name, indoor: true, fixedY: this.plan.y + def.fixedYOffset, hostile: true, armed: true,
          maxHealth: def.maxHealth, loot: def.loot, dialogue: def.lines, look: def.look,
          state: 'idle', timer: 9999, facing: def.facing, heading: def.heading,
        });
      } else {
        ped = this.peds.spawnNpc(def.x, def.z, def.heading, def.look, {
          name: def.name, indoor: true, fixedY: this.plan.y + def.fixedYOffset, sitMode: def.sit,
          facing: def.facing, dialogue: def.lines, noHit: false, maxHealth: def.maxHealth, armed: false,
          state: 'npc',
        });
        if (def.lying) ped.rig.setLying(true);
        else if (def.work) ped.rig.setMode('work');
      }
      this.npcs.set(def.key, { def, ped, bumpCooldown: 0, turnBackT: 0, lineIndex: 0, hurtBarked: false });
      out.set(def.key, ped);
    }
    return out;
  }

  /** Called when the player leaves the interior; spawned peds are removed by the interior manager. */
  clearNpcs(): void {
    this.npcs.clear();
    this.barks.length = 0;
  }

  // -------------------------------------------------------------------------
  // Runtime
  // -------------------------------------------------------------------------

  entryBark(): LifeBark | null {
    if (this.npcDefs.length === 0) return null;
    if (this.gangDen) {
      const thug = this.npcDefs.find((d) => d.role === 'thug');
      return thug ? { name: thug.name, text: entryLine('gang', this.seed) } : null;
    }
    if (this.isResidential) {
      const resident = this.npcDefs.find((d) => d.role === 'resident');
      return resident ? { name: resident.name, text: entryLine('home', this.seed) } : null;
    }
    return null;
  }

  takeBark(): LifeBark | null {
    return this.barks.shift() ?? null;
  }

  update(dt: number, px: number, pz: number): void {
    if (this.disposed) return;
    // Restock searched containers after a while.
    for (const obj of this.objects) {
      if (obj.kind !== 'container' || !obj.searched) continue;
      obj.restockT -= dt;
      if (obj.restockT <= 0) {
        obj.searched = false;
        obj.restockT = 0;
        obj.setOpen?.(false);
      }
    }
    // NPC reactions: bumps and turning back after noticing the player.
    for (const live of this.npcs.values()) {
      if (live.bumpCooldown > 0) live.bumpCooldown = Math.max(0, live.bumpCooldown - dt);
      if (live.turnBackT > 0) {
        live.turnBackT -= dt;
        if (live.turnBackT <= 0 && live.def.facing !== null) live.ped.facing = live.def.facing;
      }
      const ped = live.ped;
      if (ped.dead) continue;
      const d = Math.hypot(ped.x - px, ped.z - pz);
      if (ped.hurtFlash > 0.5 && !live.hurtBarked && d < 8) {
        live.hurtBarked = true;
        this.barks.push({ name: live.def.name, text: bumpLine(live.def.role, this.seed, 5) });
        live.turnBackT = 4;
        ped.facing = null;
      } else if (ped.hurtFlash <= 0.05) {
        live.hurtBarked = false;
      }
      if (d < 0.92 && live.bumpCooldown <= 0) {
        live.bumpCooldown = 6;
        live.turnBackT = 3;
        ped.facing = null;
        this.barks.push({ name: live.def.name, text: bumpLine(live.def.role, this.seed, live.def.key.charCodeAt(1) || 1) });
      }
    }
  }

  setDisposed(): void { this.disposed = true; }

  // --- Interactions ---------------------------------------------------------

  private promptFor(obj: LifeObject): { prompt: string; label: string; token: string } {
    if (obj.kind === 'tv') return { prompt: `Turn TV ${obj.on ? 'off' : 'on'}`, label: 'USE', token: obj.on ? '1' : '0' };
    if (obj.kind === 'radio') return { prompt: `Turn radio ${obj.on ? 'off' : 'on'}`, label: 'USE', token: obj.on ? '1' : '0' };
    if (obj.kind === 'light') return { prompt: `Turn ceiling light ${obj.on ? 'off' : 'on'}`, label: 'USE', token: obj.on ? '1' : '0' };
    if (obj.kind === 'bed') {
      const base = obj.bedSafehouse ? 'Sleep & save (safehouse)' : 'Rest & wait on bed';
      return { prompt: base, label: obj.bedSafehouse ? 'SAVE' : 'REST', token: '0' };
    }
    if (obj.searched) return { prompt: `${obj.label} (searched — restocking)`, label: 'USE', token: '1' };
    return { prompt: `Search ${obj.label.toLowerCase()}`, label: 'USE', token: '0' };
  }

  findInteractable(px: number, pz: number): LifeInteractInfo | null {
    let best: LifeObject | null = null;
    let bestD = Infinity;
    for (const obj of this.objects) {
      const d = Math.hypot(obj.x - px, obj.z - pz);
      if (d > obj.radius) continue;
      if (d < bestD) { bestD = d; best = obj; }
    }
    if (!best) return null;
    const info = this.promptFor(best);
    return {
      key: `life:${best.id}:${info.token}`, id: best.id, prompt: info.prompt, label: info.label, dist: bestD,
    };
  }

  useInteractable(id: string): LifeUseResult | null {
    const obj = this.objects.find((o) => o.id === id);
    if (!obj) return null;
    const kind = obj.kind;
    if (kind === 'tv' || kind === 'radio' || kind === 'light') {
      obj.on = !obj.on;
      this.applyToggleVisual(obj);
      return { type: 'toggle', kind, on: obj.on, label: obj.label };
    }
    if (obj.kind === 'bed') {
      return { type: 'bed', safehouse: !!obj.bedSafehouse };
    }
    if (obj.kind === 'container') {
      const kind = obj.containerKind ?? 'cupboard';
      if (obj.searched) return { type: 'empty', container: kind, restock: Math.max(0, obj.restockT) };
      obj.searched = true;
      obj.restockT = obj.restockMax;
      obj.rollCount++;
      obj.setOpen?.(true);
      return { type: 'loot', container: kind, loot: rollLoot(kind, obj.seed, obj.rollCount) };
    }
    return null;
  }

  talkableNpcNear(px: number, pz: number, radius: number): { key: string; name: string; dist: number } | null {
    let best: { key: string; name: string; dist: number } | null = null;
    for (const [key, live] of this.npcs) {
      if (live.ped.dead || !live.def.talkable) continue;
      const d = Math.hypot(live.ped.x - px, live.ped.z - pz);
      if (d > radius) continue;
      if (!best || d < best.dist) best = { key, name: live.def.name, dist: d };
    }
    return best;
  }

  npcLine(key: string): { name: string; text: string } | null {
    const live = this.npcs.get(key);
    if (!live || live.def.lines.length === 0) return null;
    const text = live.def.lines[live.lineIndex % live.def.lines.length];
    live.lineIndex++;
    return { name: live.def.name, text };
  }

  npcInfo(key: string): LifeNpcInfo | null {
    const live = this.npcs.get(key);
    if (!live) return null;
    return { key, name: live.def.name, role: live.def.role, x: live.ped.x, z: live.ped.z, dead: live.ped.dead };
  }

  get npcEntries(): Array<{ key: string; name: string; role: NpcRole; x: number; z: number; dead: boolean }> {
    const out: Array<{ key: string; name: string; role: NpcRole; x: number; z: number; dead: boolean }> = [];
    for (const [key, live] of this.npcs) {
      out.push({ key, name: live.def.name, role: live.def.role, x: live.ped.x, z: live.ped.z, dead: live.ped.dead });
    }
    return out;
  }

  bedMarker(): { x: number; z: number; safehouse: boolean } | null {
    const bed = this.objects.find((o) => o.kind === 'bed');
    return bed ? { x: bed.x, z: bed.z, safehouse: !!bed.bedSafehouse } : null;
  }

  debugState(): Record<string, unknown> {
    return {
      buildingKey: this.building.key,
      buildingName: this.building.name,
      type: this.building.type,
      gangDen: this.gangDen,
      safehouse: this.safehouse,
      objects: this.objects.map((o) => ({
        id: o.id, kind: o.kind, label: o.label, x: +o.x.toFixed(2), z: +o.z.toFixed(2),
        on: o.kind === 'tv' || o.kind === 'radio' || o.kind === 'light' ? o.on : null,
        searched: o.kind === 'container' ? o.searched : null,
        restock: o.kind === 'container' && o.searched ? +o.restockT.toFixed(1) : null,
        container: o.containerKind ?? null,
        safehouse: o.kind === 'bed' ? !!o.bedSafehouse : null,
      })),
      npcs: this.npcEntries.map((n) => ({ ...n, x: +n.x.toFixed(2), z: +n.z.toFixed(2) })),
    };
  }
}
