// Procedural building interiors: laid out deterministically from a building's seed, footprint and
// type into a single reusable interior slot. Walls, partitions, door, windows, furniture, clutter
// and ceiling lights are all generated here; nothing is added to the street chunks.
import * as THREE from 'three';
import { clamp, mulberry32, pick } from '../core/rng';
import type { AABB } from '../world/collision';
import type { GameMaterials } from '../world/materials';
import { FACADE_INFO } from '../world/textures';
import { RECIPES } from '../world/facadeTex';
import type { BuildingRecord, BuildingType } from '../world/buildings';
import { computeVerticalCore, type VerticalCore } from '../world/floorMetadata';
import { buildVerticalCoreGroup } from './verticalCore';

export interface PlanRect { minX: number; maxX: number; minZ: number; maxZ: number }
export interface PlanRoom extends PlanRect { label: string }
export interface PlanFixture extends PlanRect { kind: string }
export interface PlanWindow { x: number; y: number; z: number; ry: number; w: number; h: number }
export interface PlanLight { x: number; y: number; z: number }

export interface GeneratedInteriorPlan {
  buildingKey: string;
  buildingName: string;
  seed: number;
  type: BuildingType;
  style: string;
  district: string;
  originX: number;
  y: number;
  width: number;
  depth: number;
  ceilingHeight: number;
  wallMat: string;
  floorMat: string;
  doorX: number;
  doorZ: number;
  doorLocalX: number;
  exitZ: number;
  spawnX: number;
  spawnZ: number;
  rooms: PlanRoom[];
  walls: PlanRect[];
  fixtures: PlanFixture[];
  windows: PlanWindow[];
  lights: PlanLight[];
  signature: string;
}

export interface GeneratedInteriorBuild {
  group: THREE.Group;
  lights: THREE.PointLight[];
  ambient: THREE.AmbientLight;
  colliders: AABB[];
  plan: GeneratedInteriorPlan;
}

const wallMatCache = new Map<string, THREE.MeshStandardMaterial>();

function interiorWallMaterial(style: string): THREE.MeshStandardMaterial {
  let m = wallMatCache.get(style);
  if (!m) {
    const info = FACADE_INFO[style] ?? FACADE_INFO.concrete;
    const hex = info.tint ?? RECIPES[info.texture].wall;
    m = new THREE.MeshStandardMaterial({
      color: new THREE.Color(hex),
      roughness: Math.min(0.95, info.rough + 0.05),
      metalness: info.metal * 0.35,
    });
    m.name = `interior_wall_${style}`;
    wallMatCache.set(style, m);
  }
  return m;
}

const DISTRICT_TRIM: Record<string, string[]> = {
  downtown: ['deco_stone', 'glass_dark', 'chrome'],
  midtown: ['awning_teal', 'awning_red', 'deco_stone'],
  marisol: ['awning_teal', 'awning_orange', 'stucco_coral'],
  harbor: ['container_blue', 'rust_metal', 'awning_teal'],
  foundry: ['rust_metal', 'brick_plain', 'container_orange'],
  vesper: ['awning_cream', 'roof_tile', 'wood_light'],
  northgate: ['awning_green', 'wood_light', 'awning_cream'],
  heights: ['awning_cream', 'deco_stone', 'wood_dark'],
  cinder: ['fabric_red', 'fabric_blue', 'neon_pink'],
  oldtown: ['wood_dark', 'brick_plain', 'awning_cream'],
  larkfield: ['concrete', 'awning_green', 'deco_stone'],
};
const DEFAULT_TRIM = ['concrete', 'wood_dark', 'awning_cream'];

const ROOM_LIMITS: Record<BuildingType, { minW: number; maxW: number; minD: number; maxD: number; minH: number; maxH: number }> = {
  studio: { minW: 6.4, maxW: 20, minD: 5.8, maxD: 16, minH: 3.0, maxH: 3.3 },
  apartment: { minW: 7.2, maxW: 24, minD: 6.4, maxD: 18, minH: 3.1, maxH: 3.4 },
  townhouse: { minW: 6.4, maxW: 15, minD: 6.4, maxD: 20, minH: 3.1, maxH: 3.5 },
  shop: { minW: 7.0, maxW: 26, minD: 6.4, maxD: 20, minH: 3.4, maxH: 4.0 },
  office: { minW: 7.5, maxW: 28, minD: 6.8, maxD: 22, minH: 3.5, maxH: 4.1 },
  warehouse: { minW: 9.0, maxW: 34, minD: 7.5, maxD: 26, minH: 4.9, maxH: 6.2 },
};

const FLOOR_RES_BY_DISTRICT: Record<string, string[]> = {
  oldtown: ['wood_dark', 'wood'],
  marisol: ['wood', 'wood_light'],
  heights: ['wood', 'wood_dark', 'awning_cream'],
  vesper: ['wood_light', 'wood'],
  northgate: ['wood_light', 'wood', 'awning_cream'],
};
const FLOOR_RES_FALLBACK = ['wood', 'wood_light', 'wood_dark'];

const FURN_COLORS = ['fabric_blue', 'fabric_teal', 'fabric_red', 'fabric_orange', 'fabric_grey', 'fabric_khaki', 'fabric_yellow'];
const CLUTTER_MATS = ['wood', 'wood_dark', 'wood_light', 'container_blue', 'container_red', 'container_orange', 'container_teal', 'container_green', 'galvanized', 'awning_cream'];

function round1(v: number): number { return Math.round(v * 10) / 10; }

export function buildGeneratedInterior(building: BuildingRecord, mats: GameMaterials, originX: number): GeneratedInteriorBuild {
  const rng = mulberry32(building.seed ^ 0x3c6ef372);
  const limits = ROOM_LIMITS[building.type];
  const frontW = building.side === 'n' || building.side === 's' ? building.w : building.d;
  const frontD = building.side === 'n' || building.side === 's' ? building.d : building.w;
  const width = round1(clamp(frontW * 0.52, limits.minW, limits.maxW));
  const depth = round1(clamp(frontD * 0.55, limits.minD, limits.maxD));
  const ceilingHeight = round1(limits.minH + rng() * (limits.maxH - limits.minH));
  const hw = width / 2, hd = depth / 2;
  const H = ceilingHeight;

  const wallMat = interiorWallMaterial(building.style);
  const wallMatName = wallMat.name;
  const trimKey = pick(DISTRICT_TRIM[building.district] ?? DEFAULT_TRIM, rng());
  const style = building.style;
  const type = building.type;

  let floorKey: string;
  let ceilKey: string;
  if (type === 'warehouse') {
    floorKey = pick(['concrete', 'concrete_dark', 'parking_concrete'] as const, rng());
    ceilKey = 'concrete_dark';
  } else if (type === 'office') {
    floorKey = pick(['concrete_dark', 'fabric_grey', 'fabric_blue', 'plaza'] as const, rng());
    ceilKey = 'awning_cream';
  } else if (type === 'shop') {
    floorKey = pick(['awning_cream', 'plaza', 'concrete_dark'] as const, rng());
    ceilKey = 'awning_cream';
  } else {
    const list = FLOOR_RES_BY_DISTRICT[building.district] ?? FLOOR_RES_FALLBACK;
    if (style.includes('brick') || style === 'brownstone') floorKey = pick(['wood_dark', 'wood'] as const, rng());
    else if (style.startsWith('house_')) floorKey = pick(['wood_light', 'wood'] as const, rng());
    else floorKey = pick(list, rng());
    ceilKey = 'awning_cream';
  }

  const group = new THREE.Group();
  group.name = `generated_interior_${building.key}`;
  group.position.set(originX, 700, 0);
  const colliders: AABB[] = [];
  const lights: THREE.PointLight[] = [];

  const plan: GeneratedInteriorPlan = {
    buildingKey: building.key, buildingName: building.name, seed: building.seed, type, style, district: building.district,
    originX, y: 700, width, depth, ceilingHeight, wallMat: wallMatName, floorMat: floorKey,
    doorX: 0, doorZ: hd, doorLocalX: 0, exitZ: hd, spawnX: 0, spawnZ: 0,
    rooms: [], walls: [], fixtures: [], windows: [], lights: [], signature: '',
  };

  const localRooms: Array<{ x0: number; x1: number; z0: number; z1: number; label: string }> = [];
  const solidRects: PlanRect[] = [];
  const reservedRects: PlanRect[] = [];
  let verticalCore: VerticalCore | null = null;

  function matOf(k: string | THREE.Material): THREE.Material {
    return typeof k === 'string' ? mats.get(k) : k;
  }

  function addMesh(k: string | THREE.Material, w: number, h: number, d: number, x: number, y: number, z: number, ry = 0): THREE.Mesh {
    const mesh = new THREE.Mesh(new THREE.BoxGeometry(w, h, d), matOf(k));
    mesh.position.set(x, y, z);
    if (ry) mesh.rotation.y = ry;
    mesh.receiveShadow = false;
    group.add(mesh);
    return mesh;
  }

  function addCyl(k: string | THREE.Material, rTop: number, rBot: number, h: number, x: number, y: number, z: number, seg = 10): THREE.Mesh {
    const mesh = new THREE.Mesh(new THREE.CylinderGeometry(rTop, rBot, h, seg), matOf(k));
    mesh.position.set(x, y, z);
    group.add(mesh);
    return mesh;
  }

  function addCollider(lx: number, lz: number, w: number, d: number, y0: number, y1: number, kind = 'interior'): void {
    colliders.push({
      minX: originX + lx - w / 2, maxX: originX + lx + w / 2,
      minZ: lz - d / 2, maxZ: lz + d / 2,
      minY: 700 + y0, maxY: 700 + y1, kind,
    });
  }

  function localRect(lx: number, lz: number, w: number, d: number): PlanRect {
    return { minX: lx - w / 2, maxX: lx + w / 2, minZ: lz - d / 2, maxZ: lz + d / 2 };
  }

  function pushFixture(kind: string, lx: number, lz: number, w: number, d: number): void {
    plan.fixtures.push({ minX: originX + lx - w / 2, maxX: originX + lx + w / 2, minZ: lz - d / 2, maxZ: lz + d / 2, kind });
  }

  function addRoom(x0: number, x1: number, z0: number, z1: number, label: string): void {
    localRooms.push({ x0, x1, z0, z1, label });
    plan.rooms.push({ minX: originX + x0, maxX: originX + x1, minZ: z0, maxZ: z1, label });
  }

  function overlaps(a: PlanRect, b: PlanRect, m: number): boolean {
    return a.maxX + m > b.minX && a.minX - m < b.maxX && a.maxZ + m > b.minZ && a.minZ - m < b.maxZ;
  }

  function canPlace(lx: number, lz: number, w: number, d: number, margin = 0.22): boolean {
    if (lx - w / 2 < -hw + 0.26 || lx + w / 2 > hw - 0.26 || lz - d / 2 < -hd + 0.26 || lz + d / 2 > hd - 0.26) return false;
    const r = localRect(lx, lz, w, d);
    for (const s of solidRects) if (overlaps(r, s, margin)) return false;
    for (const q of reservedRects) if (overlaps(r, q, 0.04)) return false;
    return true;
  }

  function addWallBox(lx: number, lz: number, w: number, d: number, height: number, yBase: number, track: boolean, addPlan: boolean): void {
    addMesh(wallMat, w, height, d, lx, yBase + height / 2, lz);
    if (track || addPlan) {
      addCollider(lx, lz, w, d, yBase - 0.1, yBase + height);
      const r = localRect(lx, lz, w, d);
      if (track) solidRects.push(r);
      if (addPlan) plan.walls.push({ minX: originX + r.minX, maxX: originX + r.maxX, minZ: r.minZ, maxZ: r.maxZ });
    }
  }

  function addPartitionLine(axis: 'h' | 'v', coord: number, a1: number, a2: number,
    gaps: Array<{ center: number; width: number }> = [], thickness = 0.18): void {
    const allGaps = gaps.slice();
    // Leave the vertical-access core clear of interior partitions.
    if (verticalCore && verticalCore.type !== 'none') {
      if (axis === 'h' && coord > verticalCore.minZ - 0.14 && coord < verticalCore.maxZ + 0.14) {
        const len = verticalCore.maxX - verticalCore.minX;
        const center = (verticalCore.minX + verticalCore.maxX) / 2;
        if (center + len / 2 > a1 && center - len / 2 < a2) allGaps.push({ center, width: len });
      } else if (axis === 'v' && coord > verticalCore.minX - 0.14 && coord < verticalCore.maxX + 0.14) {
        const len = verticalCore.maxZ - verticalCore.minZ;
        const center = (verticalCore.minZ + verticalCore.maxZ) / 2;
        if (center + len / 2 > a1 && center - len / 2 < a2) allGaps.push({ center, width: len });
      }
    }
    const sorted = allGaps.slice().sort((p, q) => p.center - q.center);
    let cursor = a1;
    const segs: Array<[number, number]> = [];
    for (const g of sorted) {
      const g0 = g.center - g.width / 2;
      const g1 = g.center + g.width / 2;
      if (g0 > cursor + 0.05) segs.push([cursor, Math.min(g0, a2)]);
      cursor = Math.max(cursor, g1);
      if (axis === 'h') {
        reservedRects.push({ minX: g.center - g.width / 2 - 0.12, maxX: g.center + g.width / 2 + 0.12, minZ: coord - 0.85, maxZ: coord + 0.85 });
      } else {
        reservedRects.push({ minX: coord - 0.85, maxX: coord + 0.85, minZ: g.center - g.width / 2 - 0.12, maxZ: g.center + g.width / 2 + 0.12 });
      }
    }
    if (a2 > cursor + 0.05) segs.push([cursor, a2]);
    for (const [s0, s1] of segs) {
      const mid = (s0 + s1) / 2;
      const len = s1 - s0;
      if (axis === 'h') addWallBox(mid, coord, len, thickness, H, 0, true, true);
      else addWallBox(coord, mid, thickness, len, H, 0, true, true);
    }
  }

  // -------------------------------------------------------------------------
  // Room shell: floor, ceiling, outer walls, front doorway, windows, trim
  // -------------------------------------------------------------------------

  const doorLocalX = clamp((building.doorT - 0.5) * width * 0.9, -(hw - 1.55), hw - 1.55);
  const doorGapW = 1.72;
  const doorH = Math.min(2.55, H - 0.25);
  plan.doorLocalX = doorLocalX;
  plan.doorX = originX + doorLocalX;
  plan.doorZ = hd;
  plan.exitZ = hd;
  plan.spawnX = originX + doorLocalX;
  plan.spawnZ = hd - 1.45;

  // Multi-storey buildings get a stairs/elevator core on every floor; reserve its footprint
  // before laying out furniture so the room layout stays clear of the vertical access.
  const coreShell = { width, depth, height: H, doorLocalX };
  verticalCore = computeVerticalCore(building, coreShell);
  if (verticalCore.type !== 'none') {
    const coreRect = localRect(
      (verticalCore.minX + verticalCore.maxX) / 2,
      (verticalCore.minZ + verticalCore.maxZ) / 2,
      verticalCore.maxX - verticalCore.minX,
      verticalCore.maxZ - verticalCore.minZ,
    );
    solidRects.push(coreRect);
    reservedRects.push(coreRect);
    reservedRects.push({ ...verticalCore.frontRect });
    const builtCore = buildVerticalCoreGroup({
      core: verticalCore, mats, wallMat, originX, baseY: 700, height: H, floor: 0,
    });
    if (builtCore) {
      group.add(builtCore.group);
      for (const c of builtCore.colliders) colliders.push(c);
      for (const w of builtCore.planWalls) {
        plan.walls.push({ minX: originX + w.minX, maxX: originX + w.maxX, minZ: w.minZ, maxZ: w.maxZ });
      }
      for (const f of builtCore.planFixtures) {
        plan.fixtures.push({ minX: originX + f.minX, maxX: originX + f.maxX, minZ: f.minZ, maxZ: f.maxZ, kind: f.kind });
      }
    }
  }

  // Floor and ceiling slabs
  addMesh(matOf(floorKey), width + 0.6, 0.3, depth + 0.6, 0, -0.15, 0);
  addMesh(matOf(ceilKey), width + 0.6, 0.25, depth + 0.6, 0, H + 0.12, 0);

  // Outer walls (back, sides, front split around the doorway)
  const wallT = 0.3;
  addWallBox(0, -hd - wallT / 2, width + wallT * 2, wallT, H, 0, false, true);
  addWallBox(-hw - wallT / 2, 0, wallT, depth + wallT * 2, H, 0, false, true);
  addWallBox(hw + wallT / 2, 0, wallT, depth + wallT * 2, H, 0, false, true);
  const frontLeftEnd = doorLocalX - doorGapW / 2;
  const frontRightStart = doorLocalX + doorGapW / 2;
  const leftLen = frontLeftEnd - (-hw - wallT);
  if (leftLen > 0.06) addWallBox(-hw - wallT + leftLen / 2, hd + wallT / 2, leftLen, wallT, H, 0, false, true);
  const rightLen = (hw + wallT) - frontRightStart;
  if (rightLen > 0.06) addWallBox(frontRightStart + rightLen / 2, hd + wallT / 2, rightLen, wallT, H, 0, false, true);
  // Lintel above the front door
  if (H - doorH > 0.08) {
    addMesh(wallMat, doorGapW, H - doorH, wallT, doorLocalX, doorH + (H - doorH) / 2, hd + wallT / 2);
  }

  // Door frame, threshold, exit pad and dark vestibule backing
  addMesh('wood_dark', 0.16, doorH, 0.42, doorLocalX - doorGapW / 2, doorH / 2, hd + 0.08);
  addMesh('wood_dark', 0.16, doorH, 0.42, doorLocalX + doorGapW / 2, doorH / 2, hd + 0.08);
  addMesh('wood_dark', doorGapW + 0.18, 0.18, 0.42, doorLocalX, doorH + 0.04, hd + 0.08);
  addMesh('dark_metal', doorGapW, 0.04, 0.5, doorLocalX, 0.02, hd - 0.08);
  const exitPad = new THREE.Mesh(new THREE.PlaneGeometry(doorGapW * 0.72, 0.9), mats.get('collectible'));
  exitPad.rotation.x = -Math.PI / 2;
  exitPad.position.set(doorLocalX, 0.025, hd + 0.5);
  group.add(exitPad);
  addMesh('window_dark', doorGapW + 0.9, H, 0.12, doorLocalX, H / 2, hd + 0.85);

  // Baseboards and a district-coloured trim band along the back wall
  addMesh(trimKey, width, 0.16, 0.08, 0, 0.08, -hd + 0.05);
  addMesh('wood_dark', 0.08, 0.16, depth - 0.2, -hw + 0.05, 0.08, 0);
  addMesh('wood_dark', 0.08, 0.16, depth - 0.2, hw - 0.05, 0.08, 0);
  addMesh(trimKey, width * 0.9, 0.09, 0.05, 0, 2.75, -hd + 0.04);

  // Keep the entry corridor and spawn clear of furniture.
  reservedRects.push({ minX: doorLocalX - 1.05, maxX: doorLocalX + 1.05, minZ: hd - 2.65, maxZ: hd });

  // Windows on back and side walls; skipped where a partition wall meets the exterior wall.
  function sideWallFree(side: 'back' | 'left' | 'right', a: number, span: number): boolean {
    const r: PlanRect = side === 'back'
      ? { minX: a - span / 2, maxX: a + span / 2, minZ: -hd - 0.1, maxZ: -hd + 0.25 }
      : side === 'left'
        ? { minX: -hw - 0.25, maxX: -hw + 0.1, minZ: a - span / 2, maxZ: a + span / 2 }
        : { minX: hw - 0.1, maxX: hw + 0.25, minZ: a - span / 2, maxZ: a + span / 2 };
    for (const s of solidRects) if (overlaps(r, s, 0.02)) return false;
    return true;
  }

  function addWindow(side: 'back' | 'left' | 'right', a: number, ww = 1.8, wh = 1.2, sillY = 1.05): void {
    if (!sideWallFree(side, a, ww + 0.1)) return;
    const cy = sillY + wh / 2;
    if (side === 'back') {
      addMesh('glass_dark', ww, wh, 0.08, a, cy, -hd + 0.06);
      addMesh('wood_dark', ww + 0.22, 0.1, 0.14, a, sillY - 0.04, -hd + 0.09);
      addMesh('wood_dark', ww + 0.22, 0.1, 0.14, a, sillY + wh + 0.04, -hd + 0.09);
      addMesh('wood_dark', 0.09, wh + 0.18, 0.14, a, cy, -hd + 0.09);
      plan.windows.push({ x: originX + a, y: 700 + cy, z: -hd, ry: 0, w: ww, h: wh });
    } else {
      const sx = side === 'left' ? -hw + 0.06 : hw - 0.06;
      const fx = side === 'left' ? -hw + 0.09 : hw - 0.09;
      addMesh('glass_dark', 0.08, wh, ww, sx, cy, a);
      addMesh('wood_dark', 0.14, 0.1, ww + 0.22, fx, sillY - 0.04, a);
      addMesh('wood_dark', 0.14, 0.1, ww + 0.22, fx, sillY + wh + 0.04, a);
      addMesh('wood_dark', 0.14, wh + 0.18, 0.09, fx, cy, a);
      plan.windows.push({ x: originX + sx, y: 700 + cy, z: a, ry: side === 'left' ? Math.PI / 2 : -Math.PI / 2, w: ww, h: wh });
    }
  }

  function addWallDecor(matKey: string, side: 'back' | 'left' | 'right', a: number, y: number, w: number, h: number): void {
    if (side === 'back') addMesh(matKey, w, h, 0.06, a, y, -hd + 0.04);
    else if (side === 'left') addMesh(matKey, 0.06, h, w, -hw + 0.04, y, a);
    else addMesh(matKey, 0.06, h, w, hw - 0.04, y, a);
  }

  // -------------------------------------------------------------------------
  // Furniture / clutter helpers
  // -------------------------------------------------------------------------

  function addSolid(kind: string, matKey: string | THREE.Material, lx: number, lz: number, w: number, d: number, h: number, yBase = 0, collide = true): boolean {
    if (!canPlace(lx, lz, w, d)) return false;
    addMesh(matKey, w, h, d, lx, yBase + h / 2, lz);
    if (collide) addCollider(lx, lz, w, d, yBase, yBase + Math.max(h, 0.85));
    solidRects.push(localRect(lx, lz, w, d));
    pushFixture(kind, lx, lz, w, d);
    return true;
  }

  function addRug(lx: number, lz: number, w: number, d: number, matKey: string): void {
    addMesh(matKey, w, 0.025, d, lx, 0.018, lz);
  }

  function addBed(lx: number, lz: number, alongX: boolean, head: 1 | -1 = -1): boolean {
    const w = alongX ? 2.12 : 1.5;
    const d = alongX ? 1.5 : 2.12;
    if (!canPlace(lx, lz, w, d)) return false;
    const frame = 'wood_dark';
    addMesh(frame, w, 0.34, d, lx, 0.17, lz);
    addMesh('fabric_white', w - 0.12, 0.22, d - 0.12, lx, 0.47, lz);
    const blanket = pick(['fabric_blue', 'fabric_red', 'fabric_teal', 'fabric_grey'] as const, rng());
    if (alongX) {
      addMesh(blanket, w * 0.56, 0.08, d - 0.14, lx - head * w * 0.16, 0.62, lz);
      addMesh('fabric_white', 0.46, 0.13, d * 0.56, lx + head * w * 0.35, 0.66, lz);
    } else {
      addMesh(blanket, w - 0.14, 0.08, d * 0.56, lx, 0.62, lz - head * d * 0.16);
      addMesh('fabric_white', w * 0.56, 0.13, 0.46, lx, 0.66, lz + head * d * 0.35);
    }
    addCollider(lx, lz, w, d, 0, 0.72);
    solidRects.push(localRect(lx, lz, w, d));
    pushFixture('bed', lx, lz, w, d);
    return true;
  }

  function addSofa(lx: number, lz: number, back: 'n' | 's' | 'e' | 'w', matKey?: string): boolean {
    const alongX = back === 'n' || back === 's';
    const w = alongX ? 2.1 : 0.95;
    const d = alongX ? 0.95 : 2.1;
    if (!canPlace(lx, lz, w, d)) return false;
    const m = matKey ?? pick(FURN_COLORS, rng());
    addMesh(m, w * 0.92, 0.38, d * 0.92, lx, 0.19, lz);
    if (back === 'n') {
      addMesh(m, w, 0.64, 0.24, lx, 0.55, lz - d / 2 + 0.12);
      addMesh(m, 0.2, 0.5, d, lx - w / 2 + 0.1, 0.35, lz);
      addMesh(m, 0.2, 0.5, d, lx + w / 2 - 0.1, 0.35, lz);
    } else if (back === 's') {
      addMesh(m, w, 0.64, 0.24, lx, 0.55, lz + d / 2 - 0.12);
      addMesh(m, 0.2, 0.5, d, lx - w / 2 + 0.1, 0.35, lz);
      addMesh(m, 0.2, 0.5, d, lx + w / 2 - 0.1, 0.35, lz);
    } else if (back === 'w') {
      addMesh(m, 0.24, 0.64, d, lx - w / 2 + 0.12, 0.55, lz);
      addMesh(m, w, 0.5, 0.2, lx, 0.35, lz - d / 2 + 0.1);
      addMesh(m, w, 0.5, 0.2, lx, 0.35, lz + d / 2 - 0.1);
    } else {
      addMesh(m, 0.24, 0.64, d, lx + w / 2 - 0.12, 0.55, lz);
      addMesh(m, w, 0.5, 0.2, lx, 0.35, lz - d / 2 + 0.1);
      addMesh(m, w, 0.5, 0.2, lx, 0.35, lz + d / 2 - 0.1);
    }
    addCollider(lx, lz, w, d, 0, 0.72);
    solidRects.push(localRect(lx, lz, w, d));
    pushFixture('sofa', lx, lz, w, d);
    return true;
  }

  function addChair(lx: number, lz: number, facing: number): void {
    if (lx - 0.28 < -hw + 0.3 || lx + 0.28 > hw - 0.3 || lz - 0.28 < -hd + 0.3 || lz + 0.28 > hd - 0.3) return;
    if (!canPlace(lx, lz, 0.56, 0.56, 0.02)) return;
    addMesh('dark_metal', 0.46, 0.07, 0.46, lx, 0.45, lz);
    addMesh('dark_metal', 0.08, 0.45, 0.08, lx, 0.22, lz);
    const bx = lx - Math.sin(facing) * 0.22, bz = lz - Math.cos(facing) * 0.22;
    addMesh('dark_metal', 0.46, 0.46, 0.08, bx, 0.7, bz, facing);
  }

  function addTable(lx: number, lz: number, w: number, d: number, matKey: string, withChairs: boolean): boolean {
    if (!canPlace(lx, lz, w, d)) return false;
    addMesh(matKey, w, 0.07, d, lx, 0.74, lz);
    addMesh('chrome', 0.12, 0.7, 0.12, lx, 0.35, lz);
    addCollider(lx, lz, w * 0.92, d * 0.92, 0, 0.78);
    solidRects.push(localRect(lx, lz, w, d));
    pushFixture('table', lx, lz, w, d);
    if (withChairs) {
      if (w >= 1.1) { addChair(lx - w * 0.28, lz - d / 2 - 0.42, 0); addChair(lx + w * 0.28, lz + d / 2 + 0.42, Math.PI); }
      if (d >= 1.1) { addChair(lx - w / 2 - 0.42, lz, Math.PI / 2); addChair(lx + w / 2 + 0.42, lz, -Math.PI / 2); }
    }
    return true;
  }

  function addDesk(lx: number, lz: number, alongX: boolean): boolean {
    const w = alongX ? 1.5 : 0.76;
    const d = alongX ? 0.76 : 1.5;
    if (!canPlace(lx, lz, w, d)) return false;
    addMesh('wood_dark', w, 0.07, d, lx, 0.75, lz);
    addMesh('dark_metal', w * 0.8, 0.7, d * 0.72, lx, 0.36, lz);
    // Monitor, keyboard and mug clutter on the desktop.
    const mx = alongX ? lx : lx + (w / 2 - 0.12);
    const mz = alongX ? lz + (d / 2 - 0.12) : lz;
    addMesh('black_metal', alongX ? 0.62 : 0.08, 0.36, alongX ? 0.08 : 0.62, mx, 1.05, mz);
    addMesh('glass_dark', alongX ? 0.54 : 0.05, 0.28, alongX ? 0.05 : 0.54, mx, 1.06, mz + (alongX ? -0.04 : 0), 0);
    addMesh('black_metal', alongX ? 0.42 : 0.22, 0.03, alongX ? 0.22 : 0.42, lx - (alongX ? 0 : 0.1), 0.79, lz + (alongX ? -0.1 : 0));
    addMesh('white_trim', 0.14, 0.16, 0.14, lx + w * 0.26, 0.86, lz - d * 0.2);
    addCollider(lx, lz, w, d, 0, 0.8);
    solidRects.push(localRect(lx, lz, w, d));
    pushFixture('desk', lx, lz, w, d);
    addChair(alongX ? lx : lx - w / 2 - 0.42, alongX ? lz - d / 2 - 0.42 : lz, alongX ? 0 : Math.PI / 2);
    return true;
  }

  function addCounter(lx: number, lz: number, w: number, d: number, matKey: string, detail: 'kitchen' | 'shop' | 'reception' | 'none'): boolean {
    if (!canPlace(lx, lz, w, d)) return false;
    addMesh(matKey, w, 0.9, d, lx, 0.45, lz);
    addMesh('white_trim', w + 0.08, 0.09, d + 0.08, lx, 0.95, lz);
    addCollider(lx, lz, w, d, 0, 1.0);
    solidRects.push(localRect(lx, lz, w, d));
    pushFixture('counter', lx, lz, w, d);
    if (detail === 'kitchen') {
      if (w >= d) {
        addMesh('black_metal', Math.min(0.75, w * 0.3), 0.05, d * 0.62, lx - w * 0.22, 0.995, lz);
        addMesh('chrome', Math.min(0.55, w * 0.24), 0.06, d * 0.55, lx + w * 0.22, 1.0, lz);
        addMesh('dark_metal', 0.05, 0.32, 0.05, lx + w * 0.22, 1.12, lz + d * 0.2);
      } else {
        addMesh('black_metal', w * 0.62, 0.05, Math.min(0.75, d * 0.3), lx, 0.995, lz - d * 0.22);
        addMesh('chrome', w * 0.55, 0.06, Math.min(0.55, d * 0.24), lx, 1.0, lz + d * 0.22);
        addMesh('dark_metal', 0.05, 0.32, 0.05, lx + w * 0.2, 1.12, lz + d * 0.22);
      }
    } else if (detail === 'shop') {
      addMesh('dark_metal', 0.42, 0.28, 0.36, lx - w * 0.22, 1.13, lz);
      addMesh('glass_dark', Math.min(0.9, w * 0.35), 0.26, Math.min(0.6, d * 0.5), lx + w * 0.2, 1.12, lz);
    } else if (detail === 'reception') {
      addMesh('black_metal', 0.52, 0.32, 0.38, lx, 1.14, lz);
      addMesh('glass_dark', 0.4, 0.22, 0.04, lx, 1.16, lz + 0.2);
    }
    return true;
  }

  function addFridge(lx: number, lz: number): boolean {
    if (!canPlace(lx, lz, 0.82, 0.78)) return false;
    addMesh('galvanized', 0.8, 1.9, 0.76, lx, 0.95, lz);
    addMesh('chrome', 0.05, 0.5, 0.06, lx + 0.28, 1.15, lz + 0.4);
    addCollider(lx, lz, 0.82, 0.78, 0, 1.95);
    solidRects.push(localRect(lx, lz, 0.82, 0.78));
    pushFixture('fridge', lx, lz, 0.82, 0.78);
    return true;
  }

  function addShelf(lx: number, lz: number, w: number, d: number, h: number, matKey: string, products: boolean): boolean {
    if (!canPlace(lx, lz, w, d)) return false;
    const alongX = w >= d;
    if (alongX) {
      addMesh(matKey, w, h, 0.08, lx, h / 2, lz - d / 2 + 0.05);
      addMesh(matKey, 0.08, h, d, lx - w / 2 + 0.04, h / 2, lz);
      addMesh(matKey, 0.08, h, d, lx + w / 2 - 0.04, h / 2, lz);
    } else {
      addMesh(matKey, 0.08, h, d, lx - w / 2 + 0.05, h / 2, lz);
      addMesh(matKey, w, h, 0.08, lx, h / 2, lz - d / 2 + 0.04);
      addMesh(matKey, w, h, 0.08, lx, h / 2, lz + d / 2 - 0.04);
    }
    const levels = Math.max(2, Math.min(4, Math.floor(h / 0.55)));
    for (let i = 0; i < levels; i++) {
      const y = 0.28 + i * (h - 0.45) / Math.max(1, levels - 1);
      if (alongX) addMesh('wood_dark', w, 0.05, d, lx, y, lz);
      else addMesh('wood_dark', w, 0.05, d, lx, y, lz);
      if (products) {
        const count = clamp(Math.floor((alongX ? w : d) / 0.42), 1, 5);
        for (let b = 0; b < count; b++) {
          const along = ((b + 0.5) / count - 0.5) * (alongX ? w : d) * 0.86;
          const pm = pick(CLUTTER_MATS, rng());
          if (alongX) addMesh(pm, 0.24, 0.25, 0.2, lx + along, y + 0.15, lz + d * 0.12);
          else addMesh(pm, 0.2, 0.25, 0.24, lx + w * 0.12, y + 0.15, lz + along);
        }
      }
    }
    addCollider(lx, lz, w, d, 0, Math.max(h, 1.0));
    solidRects.push(localRect(lx, lz, w, d));
    pushFixture('shelf', lx, lz, w, d);
    return true;
  }

  function addCabinet(lx: number, lz: number, w: number, d: number, h: number, matKey: string, kind = 'cabinet'): boolean {
    if (!canPlace(lx, lz, w, d)) return false;
    addMesh(matKey, w, h, d, lx, h / 2, lz);
    const drawers = Math.max(1, Math.floor(h / 0.55));
    for (let i = 0; i < drawers; i++) {
      const y = 0.32 + i * (h - 0.35) / drawers;
      if (w >= d) addMesh('dark_metal', w * 0.55, 0.05, 0.04, lx, y, lz + d / 2 + 0.02);
      else addMesh('dark_metal', 0.04, 0.05, d * 0.55, lx + w / 2 + 0.02, y, lz);
    }
    addCollider(lx, lz, w, d, 0, Math.max(h, 1.0));
    solidRects.push(localRect(lx, lz, w, d));
    pushFixture(kind, lx, lz, w, d);
    return true;
  }

  function addWardrobe(lx: number, lz: number, alongX: boolean, matKey = 'wood_dark'): boolean {
    const w = alongX ? 1.5 : 0.65, d = alongX ? 0.65 : 1.5;
    if (!canPlace(lx, lz, w, d)) return false;
    addMesh(matKey, w, 2.05, d, lx, 1.02, lz);
    if (alongX) addMesh('chrome', 0.04, 0.42, 0.05, lx, 1.1, lz + d / 2 + 0.03);
    else addMesh('chrome', 0.05, 0.42, 0.04, lx + w / 2 + 0.03, 1.1, lz);
    addCollider(lx, lz, w, d, 0, 2.1);
    solidRects.push(localRect(lx, lz, w, d));
    pushFixture('wardrobe', lx, lz, w, d);
    return true;
  }

  function addToilet(lx: number, lz: number, facing: number): void {
    if (lx - 0.32 < -hw + 0.3 || lx + 0.32 > hw - 0.3 || lz - 0.38 < -hd + 0.3 || lz + 0.38 > hd - 0.3) return;
    if (!canPlace(lx, lz, 0.7, 0.7, 0.02)) return;
    addMesh('white_trim', 0.48, 0.42, 0.34, lx - Math.sin(facing) * 0.28, 0.48, lz - Math.cos(facing) * 0.28);
    addCyl('white_trim', 0.25, 0.22, 0.38, lx + Math.sin(facing) * 0.02, 0.19, lz + Math.cos(facing) * 0.02, 10);
    addMesh('white_trim', 0.44, 0.06, 0.5, lx + Math.sin(facing) * 0.04, 0.43, lz + Math.cos(facing) * 0.04);
    addCollider(lx, lz, 0.7, 0.7, 0, 0.8);
    solidRects.push(localRect(lx, lz, 0.7, 0.7));
    pushFixture('toilet', lx, lz, 0.7, 0.7);
  }

  function addSinkUnit(lx: number, lz: number, alongX: boolean): void {
    const w = alongX ? 0.8 : 0.5, d = alongX ? 0.5 : 0.8;
    if (!canPlace(lx, lz, w, d)) return;
    addMesh('white_trim', w, 0.82, d, lx, 0.41, lz);
    addMesh('chrome', w * 0.55, 0.05, d * 0.55, lx, 0.85, lz);
    addMesh('chrome', 0.04, 0.2, 0.04, lx, 0.96, lz);
    addCollider(lx, lz, w, d, 0, 0.9);
    solidRects.push(localRect(lx, lz, w, d));
    pushFixture('sink', lx, lz, w, d);
  }

  function addTub(lx: number, lz: number, alongX: boolean): boolean {
    const w = alongX ? 1.65 : 0.78, d = alongX ? 0.78 : 1.65;
    if (!canPlace(lx, lz, w + 0.05, d + 0.05)) return false;
    addMesh('white_trim', w, 0.56, d, lx, 0.28, lz);
    addMesh('pool_water', w - 0.16, 0.03, d - 0.16, lx, 0.55, lz);
    addCollider(lx, lz, w, d, 0, 0.62);
    solidRects.push(localRect(lx, lz, w, d));
    pushFixture('tub', lx, lz, w, d);
    return true;
  }

  function addPlant(lx: number, lz: number, scale = 1): void {
    if (lx - 0.3 * scale < -hw + 0.3 || lx + 0.3 * scale > hw - 0.3 || lz - 0.3 * scale < -hd + 0.3 || lz + 0.3 * scale > hd - 0.3) return;
    if (!canPlace(lx, lz, 0.42 * scale, 0.42 * scale, 0.05)) return;
    addCyl('adobe', 0.2 * scale, 0.16 * scale, 0.34 * scale, lx, 0.17 * scale, lz, 9);
    addMesh('shrub', 0.46 * scale, 0.55 * scale, 0.46 * scale, lx, 0.62 * scale, lz);
    addMesh('leaf_broad_a', 0.3 * scale, 0.4 * scale, 0.3 * scale, lx + 0.14 * scale, 0.95 * scale, lz - 0.08 * scale);
  }

  function addColumn(lx: number, lz: number): boolean {
    if (!canPlace(lx, lz, 0.52, 0.52, 0.1)) return false;
    addMesh('concrete_dark', 0.52, H, 0.52, lx, H / 2, lz);
    addMesh('marking_yellow', 0.62, 0.18, 0.62, lx, 0.09, lz);
    addCollider(lx, lz, 0.52, 0.52, 0, H);
    solidRects.push(localRect(lx, lz, 0.52, 0.52));
    pushFixture('column', lx, lz, 0.52, 0.52);
    return true;
  }

  function addCrate(lx: number, lz: number, size = 0.65, matKey?: string, collide = true): boolean {
    if (!canPlace(lx, lz, size, size)) return false;
    const m = matKey ?? pick(['wood', 'wood_light', 'galvanized'] as const, rng());
    addMesh(m, size, size, size, lx, size / 2, lz);
    if (size > 0.5) addMesh('wood_dark', size * 0.95, 0.06, size * 0.95, lx, size * 0.75, lz);
    if (collide) addCollider(lx, lz, size, size, 0, Math.max(size, 0.6));
    solidRects.push(localRect(lx, lz, size, size));
    pushFixture('crate', lx, lz, size, size);
    return true;
  }

  function addBarrel(lx: number, lz: number, matKey = 'container_blue'): boolean {
    if (!canPlace(lx, lz, 0.62, 0.62)) return false;
    addCyl(matKey, 0.28, 0.3, 0.85, lx, 0.425, lz, 10);
    addCyl('dark_metal', 0.3, 0.3, 0.05, lx, 0.87, lz, 10);
    addCollider(lx, lz, 0.58, 0.58, 0, 0.9);
    solidRects.push(localRect(lx, lz, 0.62, 0.62));
    pushFixture('barrel', lx, lz, 0.62, 0.62);
    return true;
  }

  function addRack(lx: number, lz: number, w: number, d: number, h: number, withGoods: boolean): boolean {
    if (!canPlace(lx, lz, w, d)) return false;
    const alongX = w >= d;
    const matKey = pick(['dark_metal', 'galvanized', 'rust_metal'] as const, rng());
    // Uprights and shelf beams
    if (alongX) {
      const posts = Math.max(2, Math.round(w / 1.5) + 1);
      for (let i = 0; i < posts; i++) {
        const px = lx - w / 2 + 0.08 + (w - 0.16) * i / (posts - 1);
        addMesh(matKey, 0.1, h, 0.1, px, h / 2, lz - d / 2 + 0.08);
        addMesh(matKey, 0.1, h, 0.1, px, h / 2, lz + d / 2 - 0.08);
      }
      for (let level = 0; level < 3; level++) {
        const y = 0.25 + level * (h - 0.5) / 3;
        addMesh(matKey, w, 0.09, d, lx, y, lz);
        if (withGoods) {
          const boxes = clamp(Math.floor(w / 1.1), 1, 4);
          for (let b = 0; b < boxes; b++) {
            const bx = lx + ((b + 0.5) / boxes - 0.5) * w * 0.82;
            const bm = pick(['container_blue', 'container_red', 'container_orange', 'container_teal', 'wood_light'] as const, rng());
            addMesh(bm, 0.72, 0.5, Math.min(0.75, d * 0.7), bx, y + 0.32, lz + (rng() - 0.5) * d * 0.12);
          }
        }
      }
    } else {
      const posts = Math.max(2, Math.round(d / 1.5) + 1);
      for (let i = 0; i < posts; i++) {
        const pz = lz - d / 2 + 0.08 + (d - 0.16) * i / (posts - 1);
        addMesh(matKey, 0.1, h, 0.1, lx - w / 2 + 0.08, h / 2, pz);
        addMesh(matKey, 0.1, h, 0.1, lx + w / 2 - 0.08, h / 2, pz);
      }
      for (let level = 0; level < 3; level++) {
        const y = 0.25 + level * (h - 0.5) / 3;
        addMesh(matKey, w, 0.09, d, lx, y, lz);
        if (withGoods) {
          const boxes = clamp(Math.floor(d / 1.1), 1, 4);
          for (let b = 0; b < boxes; b++) {
            const bz = lz + ((b + 0.5) / boxes - 0.5) * d * 0.82;
            const bm = pick(['container_blue', 'container_red', 'container_orange', 'container_teal', 'wood_light'] as const, rng());
            addMesh(bm, Math.min(0.75, w * 0.7), 0.5, 0.72, lx + (rng() - 0.5) * w * 0.12, y + 0.32, bz);
          }
        }
      }
    }
    addCollider(lx, lz, w, d, 0, h);
    solidRects.push(localRect(lx, lz, w, d));
    pushFixture('rack', lx, lz, w, d);
    return true;
  }

  function addWallClutter(count: number): void {
    for (let i = 0; i < count; i++) {
      const side = Math.floor(rng() * 4) % 4;
      const size = 0.28 + rng() * 0.34;
      let lx = 0, lz = 0;
      if (side === 0) { lx = -hw + 0.42 + size / 2; lz = -hd + 0.5 + rng() * (depth - 1); }
      else if (side === 1) { lx = hw - 0.42 - size / 2; lz = -hd + 0.5 + rng() * (depth - 1); }
      else if (side === 2) { lx = -hw + 0.5 + rng() * (width - 1); lz = -hd + 0.42 + size / 2; }
      else { lx = -hw + 0.5 + rng() * (width - 1); lz = hd - 0.42 - size / 2; }
      if (!canPlace(lx, lz, size, size, 0.05)) continue;
      const m = pick(CLUTTER_MATS, rng());
      addMesh(m, size, size * (0.7 + rng() * 0.7), size, lx, size * 0.45, lz);
      addCollider(lx, lz, size, size, 0, 0.5);
      solidRects.push(localRect(lx, lz, size, size));
      pushFixture('clutter', lx, lz, size, size);
    }
  }

  function addFloorClutter(count: number): void {
    for (let i = 0; i < count; i++) {
      const size = 0.18 + rng() * 0.26;
      const lx = -hw + 0.7 + rng() * (width - 1.4);
      const lz = -hd + 0.7 + rng() * (depth - 1.4);
      if (!canPlace(lx, lz, size, size, 0.04)) continue;
      const m = pick(CLUTTER_MATS, rng());
      if (rng() < 0.45) addCyl(m, size * 0.35, size * 0.42, size * 1.4, lx, size * 0.7, lz, 8);
      else addMesh(m, size * 1.2, size * 0.9, size, lx, size * 0.45, lz);
      pushFixture('clutter', lx, lz, size * 1.2, size);
    }
  }

  function addCeilingLight(lx: number, lz: number): void {
    addMesh('lamp_on', 1.35, 0.07, 0.4, lx, H - 0.04, lz);
    const l = new THREE.PointLight(0xffdfb4, 90, Math.max(16, Math.max(width, depth) * 1.25), 1.5);
    l.position.set(lx, H - 0.35, lz);
    group.add(l);
    lights.push(l);
    plan.lights.push({ x: originX + lx, y: 700 + H - 0.35, z: lz });
  }

  // -------------------------------------------------------------------------
  // Per-type procedural layout
  // -------------------------------------------------------------------------

  if (type === 'studio') {
    // Bathroom cubicle in one back corner
    const sideBath = rng() < 0.5 ? -1 : 1;
    const bw = clamp(width * 0.37, 2.05, 2.9);
    const bd = clamp(depth * 0.36, 1.85, 2.6);
    const innerX = sideBath < 0 ? -hw + bw : hw - bw;
    const innerZ = -hd + bd;
    const x0 = sideBath < 0 ? -hw : innerX;
    const x1 = sideBath < 0 ? innerX : hw;
    const bathCenterX = (x0 + x1) / 2;
    addRoom(x0, x1, -hd, innerZ, 'Bathroom');
    addPartitionLine('h', innerZ, x0, x1, [{ center: bathCenterX, width: 0.94 }]);
    addPartitionLine('v', innerX, -hd, innerZ, []);
    // Bathroom fixtures
    const bathSideX = sideBath * (hw - 0.72);
    addToilet(bathSideX, -hd + 0.82, sideBath < 0 ? -Math.PI / 2 : Math.PI / 2);
    addSinkUnit(bathSideX, innerZ - 0.62, false);
    if (bw >= 2.4) addTub(bathCenterX + (sideBath < 0 ? 0.4 : -0.4), -hd + bd - 0.55, true);
    addRoom(-hw, hw, innerZ, hd, 'Studio');

    // Bed on the side opposite the bathroom, head against the back wall
    const bedSide = -sideBath;
    const bedX = bedSide * (hw - 0.34 - 0.78);
    addBed(bedX, -hd + 0.36 + 1.05, false, -1);
    if (!canPlace(bedX, -hd + 0.36 + 1.05, 1.5, 2.12)) addBed(bedX, -hd + 0.38 + 0.85, true, -1);

    // Kitchenette along the bathroom side wall in the front half
    const kitSide = sideBath;
    const kitLen = clamp(Math.min(2.6, depth - bd - 1.4), 1.4, 2.8);
    const kitX = kitSide * (hw - 0.34 - 0.45);
    const kitZ = innerZ + 0.75;
    if (!addCounter(kitX, kitZ + kitLen * 0.2, 0.86, kitLen, pick(['wood_light', 'white_trim'] as const, rng()), 'kitchen')) {
      addCounter(-kitSide * (hw - 0.34 - 0.45), kitZ + kitLen * 0.2, 0.86, kitLen, 'wood_light', 'kitchen');
    }
    addFridge(kitSide * (hw - 0.34 - 0.42), Math.min(hd - 1.3, kitZ + kitLen + 0.6));

    // Seating area and TV
    const sofaBack: 'n' | 's' | 'e' | 'w' = kitSide < 0 ? 'e' : 'w';
    const sofaX = -kitSide * (hw - 0.34 - 0.5);
    const sofaZ = clamp(kitZ + 0.4, -hd + 3.4, hd - 1.4);
    addSofa(sofaX, sofaZ, sofaBack);
    addTable(sofaX + kitSide * 1.25, sofaZ, 0.95, 0.55, 'wood_dark', false);
    addRug(-kitSide * (hw * 0.28), sofaZ, Math.min(2.6, width * 0.4), 1.8, pick(['fabric_red', 'fabric_teal', 'fabric_khaki'] as const, rng()));
    addWallDecor(pick(['black_metal', 'fabric_dark'] as const, rng()), kitSide < 0 ? 'left' : 'right', sofaZ, 1.5, 1.7, 1.0);
    // Desk and shelf on remaining wall
    addDesk(-bedSide * (hw - 0.34 - 0.4), hd - 2.8, false);
    addShelf(bedSide * (hw - 0.34 - 0.3), -hd + bd + 2.9, 0.5, 1.3, 1.9, 'wood_dark', true);
    addPlant(bedSide * (hw - 0.65), hd - 0.75, 0.9);
    addWallDecor('neon_orange', 'back', sideBath * (hw * 0.35), 2.0, 1.1, 0.6);
    addWindow('left', clamp(sofaZ, -hd + 1.2, hd - 1.2), Math.min(1.5, depth * 0.38), 1.15, 1.1);
    addWindow('right', clamp(sofaZ, -hd + 1.2, hd - 1.2), Math.min(1.5, depth * 0.38), 1.15, 1.1);
    addWindow('back', clamp(bedX, -hw + 0.9, hw - 0.9), 1.35, 1.1, 1.15);
    addWallClutter(3);
    addFloorClutter(2);
  } else if (type === 'apartment') {
    const backDepth = clamp(depth * 0.42, 2.75, 5.2);
    const pz = -hd + backDepth;
    const bays = width >= 10.4 ? 3 : 2;
    const bayW = width / bays;
    const edges: number[] = [];
    for (let i = 0; i <= bays; i++) edges.push(-hw + bayW * i);
    for (let i = 1; i < bays; i++) addPartitionLine('v', edges[i], -hd, pz, []);
    const gaps: Array<{ center: number; width: number }> = [];
    const bayCenters: number[] = [];
    for (let i = 0; i < bays; i++) {
      const cx = (edges[i] + edges[i + 1]) / 2;
      bayCenters.push(cx);
      gaps.push({ center: cx, width: 0.94 });
    }
    addPartitionLine('h', pz, -hw, hw, gaps);
    addRoom(-hw, hw, pz, hd, 'Living & Kitchen');

    // Back rooms: bedrooms at the ends, bathroom/den in the middle bay (or chosen side with two bays)
    const bedBay = rng() < 0.5 ? 0 : bays - 1;
    for (let i = 0; i < bays; i++) {
      const x0 = edges[i] + 0.1, x1 = edges[i + 1] - 0.1;
      const cx = bayCenters[i];
      if (i === bedBay || (bays === 3 && i !== 1)) {
        addRoom(x0, x1, -hd, pz, i === bedBay ? 'Bedroom' : 'Second Bedroom');
        const bw = x1 - x0;
        const bedW = clamp(bw - 1.0, 1.15, 1.55);
        addBed(cx, -hd + 0.30 + 1.05, false, -1);
        // Wardrobe and nightstand when the bay is wide enough
        if (bw >= 2.7) {
          addWardrobe(edges[i + 1] - 0.34 - 0.32, -hd + 2.6, false);
          addCabinet(cx - bedW / 2 - 0.32, -hd + 0.78, 0.42, 0.42, 0.55, 'wood_dark', 'nightstand');
        } else {
          addCabinet(cx, pz - 0.85, 0.8, 0.42, 0.62, 'wood_dark', 'dresser');
        }
        addRug(cx, -hd + 2.0, Math.min(1.8, bw * 0.6), 1.2, pick(['fabric_red', 'fabric_teal', 'fabric_khaki'] as const, rng()));
        addWindow('back', cx, Math.min(1.7, bw * 0.55));
      } else {
        addRoom(x0, x1, -hd, pz, 'Bathroom');
        const bw = x1 - x0;
        const fx = edges[i] + 0.72;
        addToilet(fx, -hd + 0.8, -Math.PI / 2);
        addSinkUnit(edges[i + 1] - 0.65, -hd + 0.95, false);
        if (bw >= 2.8) addTub(cx + 0.15, -hd + Math.min(1.55, backDepth - 0.95), true);
        addWindow('back', cx, Math.min(1.2, bw * 0.45), 0.9, 1.3);
      }
    }

    // Front living / kitchen
    const frontDepth = depth - backDepth;
    const kitSide = rng() < 0.5 ? -1 : 1;
    const kitLen = clamp(frontDepth * 0.55, 1.5, 3.0);
    const kitX = kitSide * (hw - 0.34 - 0.45);
    const kitZ = pz + 0.75 + kitLen * 0.45;
    if (!addCounter(kitX, kitZ, 0.88, kitLen, pick(['wood_light', 'white_trim', 'awning_cream'] as const, rng()), 'kitchen')) {
      addCounter(-kitSide * (hw - 0.34 - 0.45), kitZ, 0.88, kitLen, 'wood_light', 'kitchen');
    }
    addFridge(kitSide * (hw - 0.34 - 0.44), clamp(pz + 0.75 + kitLen + 0.58, -hd + 0.9, hd - 1.2));
    addSofa(-kitSide * (hw - 0.34 - 0.5), clamp(pz + frontDepth * 0.45, pz + 0.8, hd - 1.6), kitSide < 0 ? 'e' : 'w');
    addWallDecor('black_metal', kitSide < 0 ? 'left' : 'right', pz + frontDepth * 0.45, 1.45, 1.55, 0.92);
    addRug(-kitSide * hw * 0.22, pz + frontDepth * 0.48, Math.min(2.6, width * 0.35), 1.8, pick(['fabric_red', 'fabric_teal', 'fabric_khaki', 'fabric_blue'] as const, rng()));
    addTable(kitSide * hw * 0.16, clamp(pz + frontDepth * 0.52, pz + 1.0, hd - 1.8), 1.15, 0.72, 'wood_dark', true);
    if (width > 8.6 && frontDepth > 3.4) {
      addCabinet(-kitSide * (hw - 0.34 - 0.35), hd - 1.15, 0.6, 1.1, 1.15, 'wood_dark', 'sideboard');
    }
    addPlant(kitSide * (hw - 0.62), hd - 0.72, 0.9);
    addWallDecor('neon_teal', 'back', bedBay === 0 ? edges[1] - 0.5 : edges[bays - 1] + 0.5, 2.1, 0.8, 0.5);
    addWindow('left', clamp(0, -hd + depth * 0.3, hd - depth * 0.3), 1.6);
    addWindow('right', clamp(0, -hd + depth * 0.3, hd - depth * 0.3), 1.6);
    addWallClutter(4);
    addFloorClutter(3);
  } else if (type === 'townhouse') {
    const backDepth = clamp(depth * 0.30, 2.45, 4.4);
    const frontDepth = clamp(depth * 0.36, 2.65, 4.8);
    const midDepth = depth - backDepth - frontDepth;
    const three = midDepth >= 2.35;
    if (three) {
      const pz1 = -hd + backDepth;
      const pz2 = hd - frontDepth;
      addRoom(-hw, hw, hd - frontDepth, hd, 'Living Room');
      addRoom(-hw, hw, pz1, pz2, 'Kitchen & Dining');
      const backLabel = rng() < 0.5 ? 'Bedroom' : 'Study';
      addRoom(-hw, hw, -hd, pz1, backLabel);
      addPartitionLine('h', pz1, -hw, hw, [{ center: rng() < 0.5 ? -hw * 0.35 : hw * 0.35, width: 0.94 }]);
      addPartitionLine('h', pz2, -hw, hw, [{ center: clamp(doorLocalX * 0.6, -hw + 1.1, hw - 1.1), width: 1.35 }]);
      // Back room
      if (backLabel === 'Bedroom' && backDepth >= 3.0) {
        addBed(0, -hd + 0.36 + 1.04, false, -1);
        addWardrobe(hw - 0.34 - 0.32, -hd + 2.4, false);
        addWindow('back', 0, Math.min(1.7, width * 0.45));
      } else {
        addDesk(-hw * 0.25, -hd + 0.36 + 0.42, true);
        addShelf(hw - 0.34 - 0.28, -hd + 1.9, 0.5, 1.5, 1.9, 'wood_dark', true);
        addCabinet(-hw + 0.65, -hd + 0.9, 0.55, 0.9, 1.15, 'wood_dark', 'cabinet');
        addWindow('back', hw * 0.3, Math.min(1.5, width * 0.42));
      }
      // Mid kitchen/dining
      const midLen = clamp(midDepth * 0.55, 1.2, 2.6);
      addCounter(hw - 0.34 - 0.44, pz1 + 0.55 + midLen / 2, 0.86, midLen, pick(['wood_light', 'white_trim'] as const, rng()), 'kitchen');
      addFridge(hw - 0.34 - 0.42, clamp(pz2 - 0.75, pz1 + 0.8, pz2 - 0.6));
      addTable(-hw * 0.22, (pz1 + pz2) / 2, 1.05, 0.68, 'wood_dark', true);
      addRug(0, (pz1 + pz2) / 2, Math.min(2.0, width * 0.38), Math.min(1.1, midDepth * 0.42), pick(['fabric_red', 'fabric_teal', 'fabric_khaki'] as const, rng()));
      // Front living
      addSofa(-hw + 0.34 + 0.5, pz2 + frontDepth * 0.45, 'w');
      addWallDecor('black_metal', 'right', pz2 + frontDepth * 0.45, 1.45, 1.5, 0.9);
      addTable(0.15, clamp(pz2 + frontDepth * 0.55, pz2 + 0.8, hd - 1.3), 0.9, 0.55, 'wood_dark', false);
      addRug(0, pz2 + frontDepth * 0.55, Math.min(2.4, width * 0.42), Math.min(1.6, frontDepth * 0.48), pick(['fabric_red', 'fabric_teal', 'fabric_khaki'] as const, rng()));
      addPlant(hw - 0.62, hd - 0.72, 0.85);
      addWindow('left', pz2 + frontDepth * 0.5, 1.5);
      addWindow('right', pz2 + frontDepth * 0.5, 1.5);
    } else {
      const pz = -hd + depth * 0.46;
      addRoom(-hw, hw, pz, hd, 'Living Room');
      addRoom(-hw, hw, -hd, pz, 'Kitchen');
      addPartitionLine('h', pz, -hw, hw, [{ center: clamp(-doorLocalX * 0.4, -hw + 1.1, hw - 1.1), width: 1.2 }]);
      addCounter(0, -hd + 0.34 + 0.45, Math.min(width - 1.2, 3.0), 0.86, 'wood_light', 'kitchen');
      addFridge(-hw + 0.34 + 0.44, -hd + 1.55);
      addTable(hw * 0.25, -hd + 1.55, 0.95, 0.65, 'wood_dark', true);
      addSofa(-hw + 0.34 + 0.5, pz + (hd - pz) * 0.48, 'w');
      addWallDecor('black_metal', 'right', pz + (hd - pz) * 0.48, 1.45, 1.5, 0.9);
      addTable(0.15, pz + (hd - pz) * 0.56, 0.9, 0.55, 'wood_dark', false);
      addRug(0, pz + (hd - pz) * 0.56, Math.min(2.2, width * 0.4), 1.4, pick(['fabric_red', 'fabric_teal', 'fabric_khaki'] as const, rng()));
      addPlant(hw - 0.62, hd - 0.72, 0.85);
      addWindow('back', 0, Math.min(1.7, width * 0.45));
      addWindow('left', pz + (hd - pz) * 0.5, 1.4);
      addWindow('right', pz + (hd - pz) * 0.5, 1.4);
    }
    addWallClutter(3);
    addFloorClutter(2);
  } else if (type === 'shop') {
    const stockDepth = clamp(depth * 0.30, 2.25, 4.2);
    const pz = -hd + stockDepth;
    const stockDoorSide = rng() < 0.5 ? -1 : 1;
    const stockGapX = clamp(stockDoorSide * (hw * 0.48), -hw + 1.05, hw - 1.05);
    addPartitionLine('h', pz, -hw, hw, [{ center: stockGapX, width: 1.1 }]);
    addRoom(-hw, hw, pz, hd, 'Sales Floor');
    addRoom(-hw, hw, -hd, pz, 'Stockroom');
    const accentCounter = pick(['awning_teal', 'awning_red', 'awning_orange', 'awning_green', 'awning_cream'] as const, rng());

    // Checkout counter near the front, offset from the doorway
    const counterSide = rng() < 0.5 ? -1 : 1;
    let counterPlaced = addCounter(counterSide * (hw - 0.34 - 0.5), hd - 2.15, 1.0, 2.1, accentCounter, 'shop');
    if (!counterPlaced) counterPlaced = addCounter(-counterSide * (hw - 0.34 - 0.5), hd - 2.15, 1.0, 2.1, accentCounter, 'shop');
    if (!counterPlaced) addCounter(counterSide * (hw - 0.34 - 0.5), hd - 1.45, 1.0, 1.5, accentCounter, 'shop');

    // Wall shelves on both sides of the sales floor
    const shelfSpan = depth - stockDepth;
    const shelfCount = clamp(Math.floor(shelfSpan / 2.2), 1, 3);
    for (let s = 0; s < shelfCount; s++) {
      const z = pz + 0.8 + (s + 0.5) * (shelfSpan - 1.2) / shelfCount;
      addShelf(-hw + 0.34 + 0.32, z, 0.55, Math.min(1.8, shelfSpan / shelfCount - 0.35), 2.0, 'wood_light', true);
      addShelf(hw - 0.34 - 0.32, z, 0.55, Math.min(1.8, shelfSpan / shelfCount - 0.35), 2.0, 'wood_light', true);
    }
    // Central display tables / racks
    const displays = clamp(Math.round(width / 7), 1, 3);
    for (let d = 0; d < displays; d++) {
      for (let tries = 0; tries < 6; tries++) {
        const lx = (rng() * 2 - 1) * (hw - 1.0);
        const lz = pz + 0.8 + rng() * Math.max(0.2, shelfSpan - 2.0);
        if (d % 2 === 0) {
          if (addCounter(lx, lz, 1.25, 0.75, pick(['wood_light', 'wood_dark'] as const, rng()), 'shop')) break;
        } else if (addShelf(lx, lz, 1.3, 0.55, 1.65, 'galvanized', true)) break;
      }
    }
    // Stockroom shelving and boxes
    addShelf(0, -hd + 0.34 + 0.32, Math.min(width - 1.4, 4.2), 0.56, 2.0, 'galvanized', true);
    addShelf(-hw + 0.34 + 0.35, -hd + stockDepth * 0.55, 0.58, Math.min(1.6, stockDepth * 0.5), 1.9, 'galvanized', true);
    addShelf(hw - 0.34 - 0.35, -hd + stockDepth * 0.55, 0.58, Math.min(1.6, stockDepth * 0.5), 1.9, 'galvanized', true);
    addCabinet(-stockGapX * 0.7, pz - 0.58, 0.9, 0.5, 0.78, 'wood_dark', 'desk');
    addCrate(stockGapX * 0.72, pz - 0.62, 0.62);
    // Front display windows and a shop sign band
    const frontSpace = hw - doorGapW / 2 - 0.5;
    if (frontSpace > 0.85) {
      // Dedicated front-wall display glass on the left and right segments
      const lw = Math.min(2.0, leftLen - 0.7);
      if (lw > 0.6) {
        addMesh('glass_dark', lw, 1.5, 0.08, -hw + 0.25 + lw / 2, 1.75, hd - 0.05);
        addMesh('wood_dark', lw + 0.2, 0.09, 0.14, -hw + 0.25 + lw / 2, 0.94, hd - 0.08);
        addMesh('wood_dark', lw + 0.2, 0.09, 0.14, -hw + 0.25 + lw / 2, 2.54, hd - 0.08);
      }
      const rw = Math.min(2.0, rightLen - 0.7);
      if (rw > 0.6) {
        addMesh('glass_dark', rw, 1.5, 0.08, hw - 0.25 - rw / 2, 1.75, hd - 0.05);
        addMesh('wood_dark', rw + 0.2, 0.09, 0.14, hw - 0.25 - rw / 2, 0.94, hd - 0.08);
        addMesh('wood_dark', rw + 0.2, 0.09, 0.14, hw - 0.25 - rw / 2, 2.54, hd - 0.08);
      }
    }
    addWallDecor(accentCounter, 'back', 0, 2.55, Math.min(3.6, width * 0.5), 0.45);
    addWallDecor('neon_orange', 'back', stockDoorSide * -hw * 0.3, 2.0, 1.2, 0.5);
    addWindow('left', pz + shelfSpan * 0.5, Math.min(1.6, shelfSpan * 0.7), 1.0, 1.3);
    addWindow('right', pz + shelfSpan * 0.5, Math.min(1.6, shelfSpan * 0.7), 1.0, 1.3);
    addWallClutter(3);
    addFloorClutter(3);
  } else if (type === 'office') {
    const hasMeeting = width >= 9.2 && depth >= 8.2;
    const sideRoom = rng() < 0.5 ? -1 : 1;
    let meetingX0 = -hw, meetingX1 = -hw, meetingZ1 = -hd;
    if (hasMeeting) {
      const mw = clamp(width * 0.30, 3.0, 5.0);
      const md = clamp(depth * 0.32, 2.8, 4.3);
      meetingX0 = sideRoom < 0 ? -hw : hw - mw;
      meetingX1 = sideRoom < 0 ? -hw + mw : hw;
      meetingZ1 = -hd + md;
      const innerX = sideRoom < 0 ? meetingX1 : meetingX0;
      const mzCenter = -hd + md * 0.55;
      addPartitionLine('v', innerX, -hd, meetingZ1, [{ center: mzCenter, width: 0.98 }]);
      addPartitionLine('h', meetingZ1, meetingX0, meetingX1, []);
      addRoom(meetingX0, meetingX1, -hd, meetingZ1, 'Meeting Room');
      const mcx = (meetingX0 + meetingX1) / 2, mcz = (meetingZ1 - hd) / 2 - hd + 0;
      addTable(mcx, (-hd + meetingZ1) / 2, Math.min(2.2, mw - 0.9), Math.min(1.0, md - 1.5), 'wood_dark', true);
      addWallDecor('white_trim', sideRoom < 0 ? 'back' : 'back', mcx, 2.35, Math.min(2.2, mw * 0.55), 0.75);
      void mcz;
    }
    addRoom(-hw, hw, -hd, hd, 'Open Office');

    // Reception desk near the entrance
    const recSide = rng() < 0.5 ? -1 : 1;
    let recPlaced = addCounter(recSide * (hw - 0.34 - 0.42), hd - 1.95, 0.85, 1.7, 'wood_dark', 'reception');
    if (!recPlaced) addCounter(-recSide * (hw - 0.34 - 0.42), hd - 1.95, 0.85, 1.7, 'wood_dark', 'reception');

    // Open office desk clusters in a loose grid with clear aisles.
    let desks = 0;
    const rowStart = -hd + (hasMeeting ? clamp(depth * 0.32, 2.8, 4.3) + 1.0 : 0.9);
    const rowEnd = hd - 2.9;
    const cols = clamp(Math.floor((width - 2.0) / 2.5), 1, 3);
    const rows = clamp(Math.floor((rowEnd - rowStart) / 2.3) + 1, 1, 3);
    for (let r = 0; r < rows && desks < 7; r++) {
      for (let c = 0; c < cols && desks < 7; c++) {
        const lx = -hw + 1.5 + (width - 3.0) * (cols === 1 ? 0.5 : c / (cols - 1));
        const lz = rows === 1 ? (rowStart + rowEnd) / 2 : rowStart + (rowEnd - rowStart) * r / (rows - 1);
        const jx = lx + (rng() - 0.5) * 0.25;
        const jz = lz + (rng() - 0.5) * 0.2;
        if (addDesk(jx, jz, rng() < 0.5)) {
          desks++;
          if (rng() < 0.5) addWallDecor('fabric_blue', 'back', jx, 0.55, 0.9, 0.55);
        }
      }
    }
    // Guarantee at least one workstation in tight or core-blocked offices.
    for (let tries = 0; tries < 10 && desks === 0; tries++) {
      const jx = (rng() * 2 - 1) * (hw - 1.1);
      const jz = (rng() * 2 - 1) * (hd - 1.1);
      if (addDesk(jx, jz, tries % 2 === 0)) desks++;
    }
    // Filing cabinets, copier, water cooler and plants along the walls
    addCabinet(-hw + 0.34 + 0.33, -hd + 1.0, 0.66, 1.3, 1.45, 'galvanized', 'filing cabinet');
    addCabinet(-hw + 0.34 + 0.33, -hd + 2.45, 0.66, 1.25, 1.45, 'galvanized', 'filing cabinet');
    addCabinet(hw - 0.34 - 0.35, clamp(hd * 0.25, -hd + 1.5, hd - 2.4), 0.7, 1.2, 1.05, 'galvanized', 'copier');
    addCyl('white_trim', 0.22, 0.25, 0.95, -hw + 0.62, 0.48, hd - 2.25, 10);
    addCyl('container_blue', 0.19, 0.19, 0.38, -hw + 0.62, 1.15, hd - 2.25, 10);
    addPlant(hw - 0.62, hd - 0.72, 1.0);
    addPlant(-hw + 0.62, -hd + 0.68, 0.95);
    addWallDecor('white_trim', 'back', 0, 2.45, Math.min(3.2, width * 0.4), 0.95);
    addWallDecor('fabric_dark', 'right', 0, 2.5, 1.2, 0.55);
    addWindow('back', clamp(0, -hw * 0.45, hw * 0.45), 1.6, 1.1, 1.2);
    addWindow('left', clamp(0, -hd + depth * 0.35, hd - depth * 0.3), 1.6, 1.1, 1.2);
    addWindow('right', clamp(0, -hd + depth * 0.35, hd - depth * 0.3), 1.6, 1.1, 1.2);
    addWallClutter(2);
    addFloorClutter(2);
  } else {
    // Warehouse
    const hasOffice = width >= 12.2 && depth >= 10.2;
    const officeSide = rng() < 0.5 ? -1 : 1;
    if (hasOffice) {
      const ow = clamp(width * 0.22, 3.0, 4.6);
      const od = clamp(depth * 0.25, 2.7, 3.9);
      const ox0 = officeSide < 0 ? -hw : hw - ow;
      const ox1 = officeSide < 0 ? -hw + ow : hw;
      const innerX = officeSide < 0 ? ox1 : ox0;
      const oz1 = -hd + od;
      addPartitionLine('v', innerX, -hd, oz1, [{ center: -hd + od * 0.55, width: 0.98 }]);
      addPartitionLine('h', oz1, ox0, ox1, []);
      addRoom(ox0, ox1, -hd, oz1, 'Foreman Office');
      const ocx = (ox0 + ox1) / 2;
      addDesk(ocx, -hd + 0.36 + 0.42, true);
      addCabinet(officeSide < 0 ? ox0 + 0.55 : ox1 - 0.55, -hd + Math.min(1.8, od - 0.6), 0.55, 0.9, 1.6, 'galvanized', 'cabinet');
    }
    addRoom(-hw, hw, -hd, hd, 'Warehouse Floor');

    // Central aisle from the door to the loading bay
    reservedRects.push({ minX: doorLocalX - 1.35, maxX: doorLocalX + 1.35, minZ: -hd + 0.8, maxZ: hd });

    // Loading bay roll-up door on the back wall
    const bayW = Math.min(width * 0.32, 7.2);
    const bayX = clamp(doorLocalX * 0.35, -hw + bayW / 2 + 0.5, hw - bayW / 2 - 0.5);
    addMesh('galvanized', bayW, Math.min(H - 0.7, 4.4), 0.18, bayX, Math.min(H - 0.7, 4.4) / 2, -hd + 0.1);
    for (let i = 0; i < 6; i++) {
      addMesh('dark_metal', bayW + 0.1, 0.07, 0.22, bayX, 0.38 + i * (Math.min(H - 0.7, 4.4) / 6), -hd + 0.13);
    }
    // Safety stripe from the door into the aisle
    addMesh('marking_yellow', 0.16, 0.02, Math.min(depth - 1.5, 6), doorLocalX, 0.026, hd - 1.4);
    addMesh('marking_yellow', 0.16, 0.02, Math.min(depth - 1.5, 6), doorLocalX - 1.3, 0.026, hd - 1.4);
    addMesh('marking_yellow', 0.16, 0.02, Math.min(depth - 1.5, 6), doorLocalX + 1.3, 0.026, hd - 1.4);

    // Structural columns
    const colXs = [-(hw * 0.48), hw * 0.48];
    const colZs = [-hd * 0.42, 0, hd * 0.42];
    for (const cx of colXs) for (const cz of colZs) addColumn(cx + (rng() - 0.5) * 0.2, cz + (rng() - 0.5) * 0.2);

    // Pallet racks along both side walls and the back wall
    const sideRackCount = clamp(Math.floor((depth - 2.0) / 3.0), 1, 4);
    for (let i = 0; i < sideRackCount; i++) {
      const z = -hd + 1.2 + (i + 0.5) * (depth - 2.4) / sideRackCount;
      const rw = 0.9;
      const rd = Math.min(2.3, (depth - 2.6) / sideRackCount - 0.35);
      addRack(-hw + 0.36 + rw / 2, z, rw, rd, 3.2, true);
      addRack(hw - 0.36 - rw / 2, z, rw, rd, 3.2, true);
    }
    const backRackW = Math.min(2.8, (width - 4.0) / 2);
    if (backRackW > 1.0) {
      addRack(clamp(-hw + 0.6 + backRackW / 2, -hw + 1.0, -hw + 4.5), -hd + 0.36 + 0.45, backRackW, 0.9, 3.0, true);
      addRack(clamp(hw - 0.6 - backRackW / 2, hw - 4.5, hw - 1.0), -hd + 0.36 + 0.45, backRackW, 0.9, 3.0, true);
    }
    // Interior rack rows parallel to the central aisle
    const rowGap = 1.8;
    const innerRackX1 = doorLocalX - 1.5 - 1.1;
    const innerRackX2 = doorLocalX + 1.5 + 1.1;
    for (const rx of [innerRackX1, innerRackX2]) {
      const rackLen = clamp(depth * 0.34, 2.0, 5.0);
      for (let k = 0; k < 2; k++) {
        const rz = (k === 0 ? -hd * 0.32 : hd * 0.28) + (rng() - 0.5) * 0.6;
        addRack(rx, rz, 0.95, rackLen, 3.1, true);
      }
      void rowGap;
    }
    // Crates, pallets and barrels
    const stackN = clamp(Math.round(width / 7), 2, 5);
    for (let i = 0; i < stackN; i++) {
      for (let tries = 0; tries < 6; tries++) {
        const lx = (rng() * 2 - 1) * (hw - 1.1);
        const lz = -hd + 1.0 + rng() * (depth - 2.2);
        const size = 0.62 + rng() * 0.32;
        if (i % 3 === 0) { if (addBarrel(lx, lz, pick(['container_blue', 'container_red', 'container_orange', 'container_teal'] as const, rng()))) break; }
        else if (addCrate(lx, lz, size)) break;
      }
    }
    // Foreman office adjoining the back wall
    if (hasOffice) {
      const ocx = officeSide < 0 ? -hw + clamp(width * 0.22, 3.0, 4.6) / 2 : hw - clamp(width * 0.22, 3.0, 4.6) / 2;
      addChair(ocx, -hd + 1.65, 0);
    }
    addWallDecor('fabric_dark', 'back', clamp(-doorLocalX, -hw + 1.2, hw - 1.2), 2.7, 2.0, 0.6);
    addWindow('left', 0.2, 1.8, 1.1, 2.1);
    addWindow('right', -0.2, 1.8, 1.1, 2.1);
    addWallClutter(4);
    addFloorClutter(3);
  }

  // -------------------------------------------------------------------------
  // Ceiling lights from the generated rooms (grid for large spaces, capped)
  // -------------------------------------------------------------------------

  const lightPts: Array<{ x: number; z: number }> = [];
  for (const r of localRooms) {
    const rw = r.x1 - r.x0, rd = r.z1 - r.z0;
    if (rw > 12 || rd > 10) {
      const nx = clamp(Math.round(rw / 8), 1, 3);
      const nz = clamp(Math.round(rd / 8), 1, 2);
      for (let ix = 0; ix < nx; ix++) {
        for (let iz = 0; iz < nz; iz++) {
          lightPts.push({
            x: round1(r.x0 + ((ix + 0.5) / nx) * rw),
            z: round1(r.z0 + ((iz + 0.5) / nz) * rd),
          });
        }
      }
    } else {
      lightPts.push({ x: round1((r.x0 + r.x1) / 2), z: round1((r.z0 + r.z1) / 2) });
    }
  }
  if (lightPts.length === 0) lightPts.push({ x: 0, z: 0 });
  const chosenLights: Array<{ x: number; z: number }> = [];
  for (const p of lightPts) {
    if (chosenLights.some((q) => Math.hypot(q.x - p.x, q.z - p.z) < 2.0)) continue;
    chosenLights.push(p);
    if (chosenLights.length >= 5) break;
  }
  if (chosenLights.length === 0) chosenLights.push({ x: 0, z: 0 });
  for (const p of chosenLights) addCeilingLight(clamp(p.x, -hw + 1.0, hw - 1.0), clamp(p.z, -hd + 1.0, hd - 1.0));

  const ambient = new THREE.AmbientLight(0xffe4c8, 0.92);
  group.add(ambient);

  // A compact, deterministic signature of the generated layout (useful for verification).
  const sigParts = [
    type, style, building.seed,
    width.toFixed(2), depth.toFixed(2), ceilingHeight.toFixed(2),
    doorLocalX.toFixed(2), floorKey, trimKey,
    verticalCore ? verticalCore.type : 'flat',
    plan.walls.length, plan.fixtures.length, plan.windows.length, plan.lights.length,
    ...plan.fixtures.slice(0, 10).map((f) => `${f.kind}:${(f.minX - originX).toFixed(1)},${f.minZ.toFixed(1)}`),
  ];
  plan.signature = sigParts.join('|');

  return { group, lights, ambient, colliders, plan };
}
