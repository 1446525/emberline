// Multi-storey metadata for generated building interiors: storey counts, floor purposes,
// the deterministic vertical core (stairs or elevator) shared by every floor, and the
// pure floor-layout generator used for upper floors and the rooftop.
import { clamp, mulberry32 } from '../core/rng';
import type { BuildingRecord, BuildingType } from './buildings';

export type FloorPurpose = 'lobby' | 'apartment' | 'office' | 'storage' | 'roof';

export interface InteriorShell {
  width: number;
  depth: number;
  height: number;
  doorLocalX: number;
}

export interface VerticalCore {
  type: 'none' | 'stairs' | 'elevator';
  /** -1 = core on the left (-x) wall, +1 = core on the right (+x) wall. */
  side: -1 | 1;
  minX: number; maxX: number;
  minZ: number; maxZ: number;
  faceX: number;
  zCenter: number;
  landingX: number;
  landingZ: number;
  landingHeading: number;
  frontRect: { minX: number; maxX: number; minZ: number; maxZ: number };
  stories: number;
}

export interface FloorPlanFixture { minX: number; maxX: number; minZ: number; maxZ: number; kind: string }

export interface FloorPlan {
  floor: number;
  label: string;
  purpose: FloorPurpose;
  originX: number;
  width: number;
  depth: number;
  minX: number; maxX: number; minZ: number; maxZ: number;
  walls: Array<{ minX: number; maxX: number; minZ: number; maxZ: number }>;
  rooms: Array<{ minX: number; maxX: number; minZ: number; maxZ: number; label: string }>;
  fixtures: FloorPlanFixture[];
  door?: { x: number; z: number; width: number };
  stairsUp?: { x: number; z: number };
  stairsDown?: { x: number; z: number };
  elevator?: { x: number; z: number };
  roofDoor?: { x: number; z: number };
  returnDoor?: { x: number; z: number };
}

export interface CoreTriggers {
  landing: { x: number; z: number; heading: number };
  stairsUp?: { x: number; z: number };
  stairsDown?: { x: number; z: number };
  elevator?: { x: number; z: number };
  roofDoor?: { x: number; z: number };
  returnDoor?: { x: number; z: number };
}

export interface UpperFloorFurniture {
  kind: string;
  x: number; z: number;
  w: number; d: number; h: number;
  ry: number;
  collide: boolean;
  mat?: string;
}

export interface UpperFloorLayout {
  floor: number;
  purpose: FloorPurpose;
  isRoof: boolean;
  width: number; depth: number; height: number;
  halfW: number; halfD: number;
  floorMat: string;
  ceilMat: string;
  wallStyle: string;
  trimMat: string;
  core: VerticalCore;
  triggers: CoreTriggers;
  spawn: { x: number; z: number; heading: number };
  walls: Array<{ minX: number; maxX: number; minZ: number; maxZ: number }>;
  colliders: Array<{ minX: number; maxX: number; minZ: number; maxZ: number; kind: string }>;
  furniture: UpperFloorFurniture[];
  rooms: Array<{ minX: number; maxX: number; minZ: number; maxZ: number; label: string }>;
  windows: Array<{ side: 'back' | 'left' | 'right' | 'front'; along: number; w: number; h: number; sill: number }>;
  lights: Array<{ x: number; z: number; color: number; intensity: number }>;
  npcSpots: Array<{ key: string; name: string; lookSeed: number; x: number; z: number; heading: number; sit: boolean }>;
  roofDoor?: { x: number; z: number };
  returnDoor?: { x: number; z: number };
}

// Mirrors the ground-floor generated interior limits so every storey of a building shares its shell.
const ROOM_LIMITS: Record<BuildingType, { minW: number; maxW: number; minD: number; maxD: number; minH: number; maxH: number }> = {
  studio: { minW: 6.4, maxW: 20, minD: 5.8, maxD: 16, minH: 3.0, maxH: 3.3 },
  apartment: { minW: 7.2, maxW: 24, minD: 6.4, maxD: 18, minH: 3.1, maxH: 3.4 },
  townhouse: { minW: 6.4, maxW: 15, minD: 6.4, maxD: 20, minH: 3.1, maxH: 3.5 },
  shop: { minW: 7.0, maxW: 26, minD: 6.4, maxD: 20, minH: 3.4, maxH: 4.0 },
  office: { minW: 7.5, maxW: 28, minD: 6.8, maxD: 22, minH: 3.5, maxH: 4.1 },
  warehouse: { minW: 9.0, maxW: 34, minD: 7.5, maxD: 26, minH: 4.9, maxH: 6.2 },
};

function round1(v: number): number { return Math.round(v * 10) / 10; }

export function isTowerBuilding(b: BuildingRecord): boolean {
  return b.type === 'office'
    && (b.district === 'downtown' || b.district === 'midtown')
    && b.height >= 24;
}

export function buildingStories(b: BuildingRecord): number {
  if (b.type === 'warehouse') return 1;
  if (isTowerBuilding(b)) return clamp(Math.round(b.height / 4.2), 3, 12);
  const s = Math.max(1, Math.round(b.height / 3.2));
  if (b.type === 'shop') return clamp(s, 1, 4);
  if (b.type === 'studio') return clamp(s, 1, 5);
  return clamp(s, 1, 10);
}

export function buildingHasElevator(b: BuildingRecord): boolean {
  return isTowerBuilding(b) && buildingStories(b) > 1;
}

export function buildingHasStairs(b: BuildingRecord): boolean {
  return buildingStories(b) > 1 && !buildingHasElevator(b);
}

export function floorPurposeFor(b: BuildingRecord, floor: number): FloorPurpose {
  const stories = buildingStories(b);
  if (floor >= stories) return 'roof';
  if (isTowerBuilding(b)) {
    if (floor === 0) return 'lobby';
    if (floor === stories - 1) return 'storage';
    return 'office';
  }
  if (b.type === 'warehouse') return 'storage';
  if (b.type === 'apartment') {
    if (stories > 1 && floor === stories - 1) return 'storage';
    return floor === 0 ? 'lobby' : 'apartment';
  }
  if (b.type === 'townhouse' || b.type === 'studio') {
    if (stories > 1 && floor === stories - 1) return 'storage';
    return 'apartment';
  }
  if (b.type === 'office') {
    if (stories > 1 && floor === stories - 1) return 'storage';
    return floor === 0 ? 'lobby' : 'office';
  }
  if (b.type === 'shop') {
    if (floor === 0) return 'lobby';
    return stories > 1 && floor === stories - 1 ? 'storage' : 'apartment';
  }
  if (stories > 1 && floor === stories - 1) return 'storage';
  return floor === 0 ? 'lobby' : 'apartment';
}

export function floorPurposeLabel(p: FloorPurpose): string {
  switch (p) {
    case 'lobby': return 'Lobby';
    case 'apartment': return 'Apartments';
    case 'office': return 'Offices';
    case 'storage': return 'Storage';
    case 'roof': return 'Roof';
  }
}

export function floorLabelFor(b: BuildingRecord, floor: number): string {
  return floor >= buildingStories(b) ? 'Roof' : `Floor ${floor + 1}`;
}

export function computeGeneratedShell(b: BuildingRecord): InteriorShell {
  const rng = mulberry32(b.seed ^ 0x3c6ef372);
  const limits = ROOM_LIMITS[b.type] ?? ROOM_LIMITS.apartment;
  const frontW = b.side === 'n' || b.side === 's' ? b.w : b.d;
  const frontD = b.side === 'n' || b.side === 's' ? b.d : b.w;
  const width = round1(clamp(frontW * 0.52, limits.minW, limits.maxW));
  const depth = round1(clamp(frontD * 0.55, limits.minD, limits.maxD));
  const height = round1(limits.minH + rng() * (limits.maxH - limits.minH));
  const doorLocalX = clamp((b.doorT - 0.5) * width * 0.9, -(width / 2 - 1.55), width / 2 - 1.55);
  return { width, depth, height, doorLocalX };
}

export function computeVerticalCore(b: BuildingRecord, shell: InteriorShell): VerticalCore {
  const stories = buildingStories(b);
  const elevator = buildingHasElevator(b) && stories > 1;
  const stairs = buildingHasStairs(b) && stories > 1;
  const side: -1 | 1 = shell.doorLocalX >= 0 ? -1 : 1;
  if (!elevator && !stairs) {
    return {
      type: 'none', side, minX: 0, maxX: 0, minZ: 0, maxZ: 0,
      faceX: 0, zCenter: 0, landingX: 0, landingZ: 0, landingHeading: Math.PI,
      frontRect: { minX: 0, maxX: 0, minZ: 0, maxZ: 0 }, stories,
    };
  }
  const hw = shell.width / 2, hd = shell.depth / 2;
  const coreW = clamp(shell.width * 0.24, 1.7, 2.4);
  const coreD = clamp(shell.depth * 0.30, 2.15, 3.4);
  const zc = hd - 0.65 - coreD / 2;
  const x0 = side < 0 ? -hw : hw - coreW;
  const x1 = side < 0 ? -hw + coreW : hw;
  const z0 = zc - coreD / 2;
  const z1 = zc + coreD / 2;
  const faceX = side < 0 ? x1 : x0;
  const outDir = -side;
  const landingX = faceX + outDir * 0.55;
  const frontRect = {
    minX: Math.min(faceX, faceX + outDir * 1.25),
    maxX: Math.max(faceX, faceX + outDir * 1.25),
    minZ: zc - 1.0,
    maxZ: zc + 1.0,
  };
  return {
    type: elevator ? 'elevator' : 'stairs',
    side, minX: x0, maxX: x1, minZ: z0, maxZ: z1,
    faceX, zCenter: zc, landingX, landingZ: zc,
    landingHeading: outDir * Math.PI / 2,
    frontRect, stories,
  };
}

export function coreTriggersForFloor(b: BuildingRecord, core: VerticalCore, floor: number, shell: InteriorShell): CoreTriggers {
  const stories = buildingStories(b);
  const hd = shell.depth / 2;
  const landing = { x: core.landingX, z: core.landingZ, heading: core.landingHeading };
  if (floor >= stories) {
    return {
      landing: { x: 0, z: -hd + 1.8, heading: 0 },
      returnDoor: { x: 0, z: -hd + 1.05 },
    };
  }
  const triggers: CoreTriggers = { landing };
  if (core.type === 'stairs') {
    if (floor < stories - 1) triggers.stairsUp = { x: core.landingX, z: core.zCenter - 0.55 };
    if (floor > 0) triggers.stairsDown = { x: core.landingX, z: core.zCenter + 0.55 };
  } else if (core.type === 'elevator') {
    triggers.elevator = { x: core.landingX, z: core.zCenter };
  }
  if (floor === stories - 1 && stories > 1) {
    triggers.roofDoor = { x: 0, z: -hd + 1.05 };
  }
  return triggers;
}

function styleMaterialKeys(b: BuildingRecord): { floorMat: string; ceilMat: string; trimMat: string } {
  const style = b.style;
  const officeLike = b.type === 'office' || b.type === 'warehouse';
  if (style === 'metal' || b.type === 'warehouse') return { floorMat: 'concrete', ceilMat: 'concrete_dark', trimMat: 'dark_metal' };
  if (style.startsWith('glass') || style === 'deco_stone' || style === 'concrete') {
    return { floorMat: b.type === 'office' ? 'concrete_dark' : 'deco_stone', ceilMat: 'awning_cream', trimMat: 'dark_metal' };
  }
  if (style.startsWith('brick') || style === 'brownstone') {
    return { floorMat: officeLike ? 'concrete' : 'wood_dark', ceilMat: 'awning_cream', trimMat: 'wood_dark' };
  }
  if (style.startsWith('stucco') || style === 'adobe' || style.startsWith('house_')) {
    return { floorMat: officeLike ? 'concrete' : 'wood_light', ceilMat: 'awning_cream', trimMat: 'wood_dark' };
  }
  return { floorMat: 'concrete_dark', ceilMat: 'awning_cream', trimMat: 'dark_metal' };
}

function wallStyleFor(b: BuildingRecord): string {
  const style = b.style;
  if (style.startsWith('glass') || style === 'deco_stone' || style === 'concrete') return 'concrete';
  if (style.startsWith('brick') || style === 'brownstone') return 'brick_plain';
  if (style.startsWith('stucco') || style === 'adobe' || style.startsWith('house_')) return 'awning_cream';
  if (style === 'metal') return 'galvanized';
  return 'white_trim';
}

interface Box2 { minX: number; maxX: number; minZ: number; maxZ: number }
interface FurnSpec { w: number; d: number; h: number; wall: boolean }

const FURN: Record<string, FurnSpec> = {
  bed: { w: 2.0, d: 1.35, h: 0.78, wall: true },
  sofa: { w: 2.1, d: 0.85, h: 0.92, wall: true },
  table: { w: 1.35, d: 1.0, h: 0.8, wall: false },
  kitchen: { w: 2.6, d: 0.72, h: 1.05, wall: true },
  fridge: { w: 0.8, d: 0.75, h: 1.95, wall: true },
  tv: { w: 1.5, d: 0.42, h: 1.45, wall: true },
  shelf: { w: 1.15, d: 0.4, h: 1.9, wall: true },
  desk: { w: 1.75, d: 1.35, h: 1.25, wall: true },
  meetingTable: { w: 2.8, d: 1.8, h: 0.8, wall: false },
  cabinet: { w: 1.15, d: 0.62, h: 1.35, wall: true },
  rack: { w: 2.2, d: 0.78, h: 2.0, wall: true },
  crate: { w: 0.95, d: 0.95, h: 0.9, wall: false },
  plant: { w: 0.55, d: 0.55, h: 1.4, wall: false },
  watercooler: { w: 0.5, d: 0.5, h: 1.55, wall: true },
  ac: { w: 1.8, d: 1.3, h: 1.2, wall: false },
  vent: { w: 1.0, d: 1.0, h: 1.5, wall: false },
};

const FIRST_NAMES = ['Mara', 'Dov', 'Ines', 'Tomas', 'Elio', 'Nico', 'Sable', 'June', 'Caleb', 'Oriol', 'Vera', 'Hugo', 'Lena', 'Miles', 'Nadia', 'Oscar', 'Pia', 'Quinn', 'Rosa', 'Silas', 'Tessa', 'Uma', 'Vince', 'Wren', 'Yara', 'Zane'];
const LAST_NAMES = ['Vale', 'Mercer', 'Soto', 'Kerr', 'Lund', 'Ordonez', 'Pike', 'Quill', 'Reyes', 'Sable', 'Trent', 'Ustinov', 'Voss', 'Ward', 'Ybarra', 'Zeller', 'Ashby', 'Brant', 'Cruz', 'Dunn', 'Ellery', 'Farr', 'Grey', 'Holt', 'Ives', 'Jansen', 'Kane', 'Larkin', 'Morrow', 'Nash'];

function overlap(a: Box2, b: Box2, pad = 0): boolean {
  return a.minX < b.maxX + pad && a.maxX > b.minX - pad && a.minZ < b.maxZ + pad && a.maxZ > b.minZ - pad;
}

function shuffle<T>(arr: T[], rand: () => number): T[] {
  for (let i = arr.length - 1; i > 0; i--) {
    const j = Math.floor(rand() * (i + 1));
    const t = arr[i]; arr[i] = arr[j]; arr[j] = t;
  }
  return arr;
}

function footprintOf(w: number, d: number, ry: number): { hx: number; hz: number } {
  const c = Math.abs(Math.cos(ry)), s = Math.abs(Math.sin(ry));
  return { hx: c * w * 0.5 + s * d * 0.5, hz: s * w * 0.5 + c * d * 0.5 };
}

function roofLayout(b: BuildingRecord, floor: number, shell: InteriorShell, core: VerticalCore): UpperFloorLayout {
  const hw = shell.width / 2, hd = shell.depth / 2;
  const furniture: UpperFloorFurniture[] = [];
  const colliders: UpperFloorLayout['colliders'] = [];
  const addFixed = (kind: string, x: number, z: number, ry = 0): void => {
    const spec = FURN[kind] ?? { w: 1, d: 1, h: 1, wall: false };
    const fx = clamp(x, -hw + 0.9 + spec.w / 2, hw - 0.9 - spec.w / 2);
    const fz = clamp(z, -hd + 0.9 + spec.d / 2, hd - 0.9 - spec.d / 2);
    furniture.push({ kind, x: fx, z: fz, w: spec.w, d: spec.d, h: spec.h, ry, collide: true });
    colliders.push({ minX: fx - spec.w / 2, maxX: fx + spec.w / 2, minZ: fz - spec.d / 2, maxZ: fz + spec.d / 2, kind: 'furniture' });
  };
  if (hw >= 5.2 && hd >= 4.4) {
    addFixed('ac', -hw + 1.9, -hd + 1.8, 0);
    addFixed('ac', hw - 1.9, -hd + 1.8, 0);
    if (hw >= 6.2) addFixed('vent', -hw + 1.4, hd - 2.4, 0);
  }
  const triggers = coreTriggersForFloor(b, core, floor, shell);
  return {
    floor, purpose: 'roof', isRoof: true,
    width: shell.width, depth: shell.depth, height: 1.15, halfW: hw, halfD: hd,
    floorMat: 'concrete_dark', ceilMat: 'concrete_dark', wallStyle: 'concrete', trimMat: 'dark_metal',
    core, triggers,
    spawn: { x: 0, z: -hd + 1.8, heading: 0 },
    walls: [], colliders, furniture,
    rooms: [{ minX: -hw, maxX: hw, minZ: -hd, maxZ: hd, label: 'Roof' }],
    windows: [], lights: [{ x: 0, z: 0, color: 0xfff0d0, intensity: 40 }],
    npcSpots: [],
    returnDoor: triggers.returnDoor,
  };
}

export function generateUpperFloorLayout(
  b: BuildingRecord, floor: number, shell: InteriorShell, core: VerticalCore,
): UpperFloorLayout {
  if (floor >= buildingStories(b)) return roofLayout(b, floor, shell, core);
  const purpose = floorPurposeFor(b, floor);
  const { width, depth, height: H } = shell;
  const hw = width / 2, hd = depth / 2;
  const { floorMat, ceilMat, trimMat } = styleMaterialKeys(b);
  const wallStyle = wallStyleFor(b);
  const seed = ((b.seed ^ Math.imul(floor + 1, 0x9e3779b1) ^ Math.imul(purpose.length + 17, 40503)) >>> 0);
  const rng = mulberry32(seed);
  const triggers = coreTriggersForFloor(b, core, floor, shell);
  const reserved: Box2[] = [];
  if (core.type !== 'none') {
    reserved.push({ minX: core.minX - 0.15, maxX: core.maxX + 0.15, minZ: core.minZ - 0.15, maxZ: core.maxZ + 0.15 });
    reserved.push({ ...core.frontRect });
    // Clear walkway from the core doorway through the floor.
    const lx = core.landingX;
    reserved.push({ minX: lx - 0.85, maxX: lx + 0.85, minZ: -hd + 0.7, maxZ: core.zCenter + 0.55 });
  } else {
    reserved.push({ minX: -1.2, maxX: 1.2, minZ: -hd + 0.6, maxZ: hd - 2.4 });
  }
  if (triggers.roofDoor) {
    reserved.push({ minX: -1.4, maxX: 1.4, minZ: -hd, maxZ: -hd + 2.0 });
  }

  const walls: UpperFloorLayout['walls'] = [];
  const colliders: UpperFloorLayout['colliders'] = [];
  const rooms: UpperFloorLayout['rooms'] = [];
  const furniture: UpperFloorFurniture[] = [];

  const addWall = (minX: number, maxX: number, minZ: number, maxZ: number): void => {
    const box = { minX, maxX, minZ, maxZ };
    walls.push(box);
    colliders.push({ ...box, kind: 'interior' });
    reserved.push({ minX: minX - 0.12, maxX: maxX + 0.12, minZ: minZ - 0.12, maxZ: maxZ + 0.12 });
  };

  // Interior partitions by floor purpose, always leaving a doorway gap.
  if (purpose === 'apartment' && depth >= 8.0) {
    const zPart = clamp(core.type !== 'none' ? core.minZ - 1.1 : 0, -hd + 2.4, 0.4);
    if (zPart > -hd + 1.8 && zPart < hd - 1.8) {
      const gapX = clamp(core.type !== 'none' ? core.landingX : 0, -hw + 1.1, hw - 1.1);
      const t = 0.14;
      if (gapX - 0.58 > -hw + 0.3) addWall(-hw + 0.3, gapX - 0.58, zPart - t / 2, zPart + t / 2);
      if (gapX + 0.58 < hw - 0.3) addWall(gapX + 0.58, hw - 0.3, zPart - t / 2, zPart + t / 2);
      rooms.push({ minX: -hw, maxX: hw, minZ: -hd, maxZ: zPart, label: 'Apartment' });
      rooms.push({ minX: -hw, maxX: hw, minZ: zPart, maxZ: hd, label: 'Landing' });
    } else {
      rooms.push({ minX: -hw, maxX: hw, minZ: -hd, maxZ: hd, label: 'Apartment' });
    }
  } else if (purpose === 'office') {
    const hasMeeting = width >= 11 && depth >= 8.2;
    if (hasMeeting) {
      const rightSide = core.type === 'none' ? true : core.side < 0;
      const roomW = Math.min(4.2, width * 0.34);
      const roomD = Math.min(3.6, depth * 0.36);
      const roomMinX = rightSide ? hw - roomW : -hw + roomW;
      const roomMaxX = rightSide ? hw : -hw + roomW;
      const roomMinZ = -hd + 0.3;
      const roomMaxZ = roomMinZ + roomD;
      const innerX = rightSide ? roomMinX : roomMaxX;
      const t = 0.18;
      // Inner wall facing the open office with a central doorway gap.
      const gapMid = (roomMinZ + roomMaxZ) / 2;
      if (gapMid - 0.58 > roomMinZ + 0.1) addWall(innerX - t / 2, innerX + t / 2, roomMinZ, gapMid - 0.58);
      if (gapMid + 0.58 < roomMaxZ - 0.1) addWall(innerX - t / 2, innerX + t / 2, gapMid + 0.58, roomMaxZ);
      // End wall separating the meeting room from the rest of the floor.
      addWall(Math.min(roomMinX, roomMaxX), Math.max(roomMinX, roomMaxX), roomMaxZ - t / 2, roomMaxZ + t / 2);
      rooms.push({ minX: roomMinX, maxX: roomMaxX, minZ: roomMinZ, maxZ: roomMaxZ, label: 'Meeting room' });
      reserved.push({ minX: roomMinX - 0.1, maxX: roomMaxX + 0.1, minZ: roomMinZ - 0.1, maxZ: roomMaxZ + 0.1 });
      reserved.push({ minX: Math.min(innerX, innerX + (rightSide ? -1.1 : 1.1)), maxX: Math.max(innerX, innerX + (rightSide ? -1.1 : 1.1)), minZ: gapMid - 0.85, maxZ: gapMid + 0.85 });
      // Meeting table fixed in the room.
      const spec = FURN.meetingTable;
      const mx = (roomMinX + roomMaxX) / 2;
      const mz = (roomMinZ + roomMaxZ) / 2;
      if (roomW > spec.w + 0.5 && roomD > spec.d + 0.5) {
        furniture.push({ kind: 'meetingTable', x: mx, z: mz, w: spec.w, d: spec.d, h: spec.h, ry: 0, collide: true });
        colliders.push({ minX: mx - spec.w / 2, maxX: mx + spec.w / 2, minZ: mz - spec.d / 2, maxZ: mz + spec.d / 2, kind: 'furniture' });
      }
    }
    if (rooms.length === 0) rooms.push({ minX: -hw, maxX: hw, minZ: -hd, maxZ: hd, label: 'Offices' });
  } else if (purpose === 'storage') {
    rooms.push({ minX: -hw, maxX: hw, minZ: -hd, maxZ: hd, label: 'Storage' });
  } else {
    rooms.push({ minX: -hw, maxX: hw, minZ: -hd, maxZ: hd, label: floorPurposeLabel(purpose) });
  }

  const blocked: Box2[] = reserved.map((r) => ({ ...r }));
  for (const w of walls) blocked.push({ ...w });

  const tryPlace = (kind: string, collide = true): UpperFloorFurniture | null => {
    const spec = FURN[kind];
    if (!spec) return null;
    const w = spec.w, d = spec.d, h = spec.h;
    if (w > width - 1.2 || d > depth - 1.2) return null;
    const wallCands: Array<{ x: number; z: number; ry: number }> = [];
    const addWallCands = (ry: number): void => {
      const alongX = ry === 0 || ry === Math.PI;
      const span = alongX ? width : depth;
      const usable = Math.max(0, span - w - 1.4);
      for (let k = 0; k < 14; k++) {
        const along = usable > 0 ? -usable / 2 + (k / 13) * usable + (rng() - 0.5) * 0.3 : 0;
        if (ry === 0) wallCands.push({ x: along, z: -hd + 0.44 + d / 2, ry });
        else if (ry === Math.PI) wallCands.push({ x: along, z: hd - 0.44 - d / 2, ry });
        else if (ry === Math.PI / 2) wallCands.push({ x: -hw + 0.44 + d / 2, z: along, ry });
        else wallCands.push({ x: hw - 0.44 - d / 2, z: along, ry });
      }
    };
    addWallCands(0);
    addWallCands(Math.PI);
    addWallCands(Math.PI / 2);
    addWallCands(Math.PI * 1.5);
    shuffle(wallCands, rng);
    const floorCands: Array<{ x: number; z: number; ry: number }> = [];
    const mx = Math.max(0.2, hw - 0.9), mz = Math.max(0.2, hd - 0.9);
    for (let k = 0; k < 48; k++) {
      floorCands.push({
        x: (rng() * 2 - 1) * mx,
        z: (rng() * 2 - 1) * mz,
        ry: rng() < 0.5 ? 0 : Math.PI / 2,
      });
    }
    const cands = spec.wall ? wallCands.concat(floorCands) : floorCands.concat(wallCands);
    for (const c of cands) {
      const { hx, hz } = footprintOf(w, d, c.ry);
      if (c.x - hx < -hw + 0.22 || c.x + hx > hw - 0.22) continue;
      if (c.z - hz < -hd + 0.22 || c.z + hz > hd - 0.22) continue;
      const box: Box2 = { minX: c.x - hx, maxX: c.x + hx, minZ: c.z - hz, maxZ: c.z + hz };
      if (collide) {
        let bad = false;
        for (const other of blocked) {
          if (overlap(box, other, 0.16)) { bad = true; break; }
        }
        if (bad) continue;
      }
      const item: UpperFloorFurniture = { kind, x: c.x, z: c.z, w, d, h, ry: c.ry, collide };
      furniture.push(item);
      if (collide) {
        blocked.push(box);
        colliders.push({ ...box, kind: 'furniture' });
      }
      return item;
    }
    return null;
  };

  const area = width * depth;
  if (purpose === 'apartment') {
    const units = clamp(Math.floor(area / 95), 1, 3);
    for (let u = 0; u < units; u++) {
      tryPlace('bed');
      tryPlace('sofa');
      tryPlace('table');
      tryPlace('tv');
      tryPlace('kitchen');
      tryPlace('fridge');
      tryPlace('shelf');
    }
    tryPlace('plant');
  } else if (purpose === 'office') {
    const desks = clamp(Math.round(area / 34), 2, 5);
    for (let i = 0; i < desks; i++) tryPlace('desk');
    if (!furniture.some((f) => f.kind === 'meetingTable')) tryPlace('meetingTable');
    tryPlace('cabinet');
    tryPlace('cabinet');
    tryPlace('plant');
    tryPlace('watercooler');
  } else if (purpose === 'storage') {
    const racks = clamp(Math.round(area / 36), 2, 5);
    for (let i = 0; i < racks; i++) tryPlace('rack');
    const crates = clamp(Math.round(area / 48), 2, 4);
    for (let i = 0; i < crates; i++) tryPlace('crate');
    tryPlace('shelf');
  } else {
    tryPlace('crate');
    tryPlace('shelf');
  }
  if (furniture.length === 0) tryPlace('crate');

  // Windows on the outer walls, avoiding the core shaft and any wall fixtures.
  const windows: UpperFloorLayout['windows'] = [];
  const coreOnLeft = core.type !== 'none' && core.side < 0;
  const coreOnRight = core.type !== 'none' && core.side > 0;
  const wallFree = (side: 'back' | 'left' | 'right' | 'front', along: number, ww: number): boolean => {
    if (side === 'left' && coreOnLeft && along + ww / 2 > core.minZ - 0.2 && along - ww / 2 < core.maxZ + 0.2) return false;
    if (side === 'right' && coreOnRight && along + ww / 2 > core.minZ - 0.2 && along - ww / 2 < core.maxZ + 0.2) return false;
    if (side === 'back' && triggers.roofDoor && Math.abs(along) < 1.35) return false;
    if (side === 'back' && along - ww / 2 < -hw + 0.4) return false;
    if (side === 'front' && core.type !== 'none' && Math.abs(along - core.zCenter) < 1.4) {
      // Front-wall positions run along x; core is at the side; still keep corners clear.
    }
    for (const w of walls) {
      if (side === 'back') {
        if (along + ww / 2 > w.minX && along - ww / 2 < w.maxX && w.minZ < -hd + 0.35) return false;
      } else if (side === 'front') {
        if (along + ww / 2 > w.minX && along - ww / 2 < w.maxX && w.maxZ > hd - 0.35) return false;
      } else if (side === 'left') {
        if (along + ww / 2 > w.minZ && along - ww / 2 < w.maxZ && w.minX < -hw + 0.35) return false;
      } else {
        if (along + ww / 2 > w.minZ && along - ww / 2 < w.maxZ && w.maxX > hw - 0.35) return false;
      }
    }
    return true;
  };
  const addWindowRows = (side: 'back' | 'left' | 'right' | 'front', span: number, step: number): void => {
    const ww = Math.min(1.6, step * 0.45);
    for (let a = -span / 2 + 1.2; a <= span / 2 - 1.2; a += step) {
      if (!wallFree(side, a, ww)) continue;
      windows.push({ side, along: Math.round(a * 100) / 100, w: ww, h: 1.15, sill: 1.05 });
    }
  };
  addWindowRows('back', width, 3.4);
  addWindowRows('front', width, 3.8);
  addWindowRows('left', depth, 3.8);
  addWindowRows('right', depth, 3.8);
  if (windows.length === 0) windows.push({ side: 'back', along: hw * 0.25, w: 1.2, h: 1.05, sill: 1.05 });

  // Ceiling lights spread over the floor; storage floors get dimmer task lighting.
  const lights: UpperFloorLayout['lights'] = [];
  const color = purpose === 'storage' ? 0xffe6c0 : purpose === 'office' ? 0xeaf1ff : 0xffdfb4;
  const intensity = purpose === 'storage' ? 65 : purpose === 'office' ? 95 : 90;
  if (width >= 10 && depth >= 8) {
    lights.push({ x: -hw * 0.42, z: -hd * 0.38, color, intensity });
    lights.push({ x: hw * 0.42, z: -hd * 0.38, color, intensity });
    lights.push({ x: 0, z: hd * 0.15, color, intensity: intensity * 0.9 });
    if (purpose !== 'storage') lights.push({ x: core.side * -hw * 0.15, z: -hd * 0.72, color, intensity: intensity * 0.75 });
  } else {
    lights.push({ x: 0, z: -hd * 0.25, color, intensity });
    lights.push({ x: 0, z: hd * 0.3, color, intensity: intensity * 0.85 });
  }
  if (purpose === 'storage' && lights.length > 2) lights.length = 2;

  // NPC spots matched to the floor's purpose.
  const npcSpots: UpperFloorLayout['npcSpots'] = [];
  let npcIndex = 0;
  const addSpot = (x: number, z: number, heading: number, sit: boolean): void => {
    if (npcSpots.length >= 3) return;
    const name = `${FIRST_NAMES[Math.floor(rng() * FIRST_NAMES.length) % FIRST_NAMES.length]} ${LAST_NAMES[Math.floor(rng() * LAST_NAMES.length) % LAST_NAMES.length]}`;
    npcSpots.push({
      key: `npc_f${floor}_${npcIndex++}`,
      name,
      lookSeed: Math.floor(rng() * 4294967296) >>> 0,
      x: clamp(x, -hw + 0.75, hw - 0.75),
      z: clamp(z, -hd + 0.75, hd - 0.75),
      heading, sit,
    });
  };
  if (purpose === 'apartment') {
    const picks = furniture.filter((f) => f.kind === 'sofa' || f.kind === 'bed' || f.kind === 'table');
    for (const f of picks) {
      if (npcSpots.length >= 2) break;
      addSpot(f.x, f.z, f.ry, f.kind !== 'table');
    }
    if (npcSpots.length === 0 && core.type !== 'none') addSpot(core.landingX, -hd + 2.2, core.landingHeading, false);
  } else if (purpose === 'office') {
    const desks = furniture.filter((f) => f.kind === 'desk');
    for (const f of desks) {
      if (npcSpots.length >= 3) break;
      addSpot(f.x + Math.sin(f.ry) * 0.25, f.z + Math.cos(f.ry) * 0.25, f.ry, true);
    }
    if (npcSpots.length === 0 && core.type !== 'none') addSpot(core.landingX, -hd + 2.2, core.landingHeading, false);
  } else if (purpose === 'storage') {
    const rack = furniture.find((f) => f.kind === 'rack');
    if (rack) addSpot(rack.x + 0.9, rack.z, 0, false);
    else if (core.type !== 'none') addSpot(core.landingX, -hd + 2.2, core.landingHeading, false);
  } else if (core.type !== 'none') {
    addSpot(core.landingX, -hd + 2.2, core.landingHeading, false);
  }
  if (npcSpots.length === 0) {
    const fx = core.type !== 'none' ? core.landingX : 0;
    addSpot(fx, clamp(-hd + 2.2, -hd + 0.8, hd - 0.8), core.type !== 'none' ? core.landingHeading : 0, false);
  }

  const landing = triggers.landing;
  return {
    floor, purpose, isRoof: false,
    width, depth, height: H, halfW: hw, halfD: hd,
    floorMat, ceilMat, wallStyle, trimMat,
    core, triggers,
    spawn: { x: landing.x, z: landing.z, heading: landing.heading },
    walls, colliders, furniture, rooms, windows, lights, npcSpots,
    roofDoor: triggers.roofDoor,
  };
}

export function groundFloorPlan(
  b: BuildingRecord,
  gen: {
    width: number; depth: number; ceilingHeight: number;
    doorLocalX: number; exitZ: number;
    spawnX: number; spawnZ: number;
    walls: Array<{ minX: number; maxX: number; minZ: number; maxZ: number }>;
    rooms: Array<{ minX: number; maxX: number; minZ: number; maxZ: number; label: string }>;
    fixtures: Array<{ minX: number; maxX: number; minZ: number; maxZ: number; kind: string }>;
  },
  core: VerticalCore,
  shell: InteriorShell,
  originX: number,
): FloorPlan {
  const triggers = coreTriggersForFloor(b, core, 0, shell);
  const hw = gen.width / 2, hd = gen.depth / 2;
  const plan: FloorPlan = {
    floor: 0,
    label: floorLabelFor(b, 0),
    purpose: floorPurposeFor(b, 0),
    originX, width: gen.width, depth: gen.depth,
    minX: originX - hw, maxX: originX + hw, minZ: -hd, maxZ: hd,
    walls: gen.walls.map((w) => ({ ...w })),
    rooms: gen.rooms.map((r) => ({ ...r })),
    fixtures: gen.fixtures.map((f) => ({ ...f })),
    door: { x: originX + gen.doorLocalX, z: hd, width: 1.72 },
  };
  if (triggers.stairsUp) plan.stairsUp = { x: originX + triggers.stairsUp.x, z: triggers.stairsUp.z };
  if (triggers.stairsDown) plan.stairsDown = { x: originX + triggers.stairsDown.x, z: triggers.stairsDown.z };
  if (triggers.elevator) plan.elevator = { x: originX + triggers.elevator.x, z: triggers.elevator.z };
  if (triggers.roofDoor) plan.roofDoor = { x: originX + triggers.roofDoor.x, z: triggers.roofDoor.z };
  return plan;
}

export function upperFloorPlan(
  b: BuildingRecord,
  floor: number,
  layout: UpperFloorLayout,
  coreWalls: Array<{ minX: number; maxX: number; minZ: number; maxZ: number }>,
  originX: number,
): FloorPlan {
  const hw = layout.halfW, hd = layout.halfD;
  const t = layout.triggers;
  const plan: FloorPlan = {
    floor,
    label: floorLabelFor(b, floor),
    purpose: layout.purpose,
    originX, width: layout.width, depth: layout.depth,
    minX: originX - hw, maxX: originX + hw, minZ: -hd, maxZ: hd,
    walls: [
      ...coreWalls.map((w) => ({ minX: originX + w.minX, maxX: originX + w.maxX, minZ: w.minZ, maxZ: w.maxZ })),
      ...layout.walls.map((w) => ({ minX: originX + w.minX, maxX: originX + w.maxX, minZ: w.minZ, maxZ: w.maxZ })),
    ],
    rooms: layout.rooms.map((r) => ({ minX: originX + r.minX, maxX: originX + r.maxX, minZ: r.minZ, maxZ: r.maxZ, label: r.label })),
    fixtures: layout.colliders.map((c) => ({ minX: originX + c.minX, maxX: originX + c.maxX, minZ: c.minZ, maxZ: c.maxZ, kind: c.kind })),
  };
  if (t.stairsUp) plan.stairsUp = { x: originX + t.stairsUp.x, z: t.stairsUp.z };
  if (t.stairsDown) plan.stairsDown = { x: originX + t.stairsDown.x, z: t.stairsDown.z };
  if (t.elevator) plan.elevator = { x: originX + t.elevator.x, z: t.elevator.z };
  if (t.roofDoor) plan.roofDoor = { x: originX + t.roofDoor.x, z: t.roofDoor.z };
  if (t.returnDoor) plan.returnDoor = { x: originX + t.returnDoor.x, z: t.returnDoor.z };
  return plan;
}

export interface FloorNpcSpotInfo { key: string; name: string; x: number; z: number; heading: number; sit: boolean; lookSeed: number }

/** NPC spots for a ground-floor generated interior, derived deterministically from its fixtures. */
export function groundNpcSpots(
  b: BuildingRecord,
  gen: {
    width: number; depth: number; ceilingHeight: number;
    fixtures: Array<{ minX: number; maxX: number; minZ: number; maxZ: number; kind: string }>;
  },
  originX: number,
): FloorNpcSpotInfo[] {
  const rng = mulberry32((b.seed ^ 0x51ed270b) >>> 0);
  const hw = gen.width / 2, hd = gen.depth / 2;
  const wanted = new Set(['bed', 'sofa', 'desk', 'table', 'counter', 'reception', 'bench']);
  const picks = gen.fixtures.filter((f) => wanted.has(f.kind));
  const out: FloorNpcSpotInfo[] = [];
  for (let i = picks.length - 1; i > 0; i--) {
    const j = Math.floor(rng() * (i + 1));
    const t = picks[i]; picks[i] = picks[j]; picks[j] = t;
  }
  const take = Math.min(2, picks.length);
  for (let i = 0; i < take; i++) {
    const f = picks[i];
    const name = `${FIRST_NAMES[Math.floor(rng() * FIRST_NAMES.length) % FIRST_NAMES.length]} ${LAST_NAMES[Math.floor(rng() * LAST_NAMES.length) % LAST_NAMES.length]}`;
    const x = (f.minX + f.maxX) / 2;
    const z = (f.minZ + f.maxZ) / 2;
    void originX;
    out.push({
      key: `npc_g_${i}`, name, x, z,
      heading: 0, sit: f.kind === 'bed' || f.kind === 'sofa' || f.kind === 'desk' || f.kind === 'bench',
      lookSeed: Math.floor(rng() * 4294967296) >>> 0,
    });
  }
  if (out.length === 0) {
    const name = `${FIRST_NAMES[Math.floor(rng() * FIRST_NAMES.length) % FIRST_NAMES.length]} ${LAST_NAMES[Math.floor(rng() * LAST_NAMES.length) % LAST_NAMES.length]}`;
    out.push({
      key: 'npc_g_0', name,
      x: originX + clamp(0, -hw + 0.9, hw - 0.9),
      z: clamp(-hd + 2.2, -hd + 0.9, hd - 0.9),
      heading: 0, sit: false,
      lookSeed: Math.floor(rng() * 4294967296) >>> 0,
    });
  }
  return out;
}
