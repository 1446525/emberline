// City builder: 48 x 48 blocks (2,304), eleven districts, roads, landmarks and street dressing.
// Geometry is generated deterministically per 500 m chunk and merged into a few
// meshes per LOD level.
import * as THREE from 'three';
import { CITY } from '../config';
import { hash2, lerp, pick } from '../core/rng';
import type { BlockBounds, SpecialSite } from './layout';
import {
  SPECIAL_SITES, blockBounds, cityNodeExists, cityRoadHalf, cityXLine, cityZLine, inHarborWater, specialSiteAtBlock,
} from './layout';
import { FACADE_INFO } from './textures';
import type { GameMaterials } from './materials';
import type { ChunkBuildContext, Lod } from './chunkTypes';
import {
  boxBase, boxC, coneBase, cylBase, cylC, facadeFaces, flatMark, gableRoofGeom, icoC, planeTop, pyramidRoofGeom, quadVert, sphereC,
} from './geometry';
import { billboardMat, neonMat, plaqueAtlasMat, plaqueTextGeometry, signMat } from './signs';
import { buildingSeed, makeShopSite, type ShopSite } from './shops';
import { computeBuildingRecord, registerBuilding, sideFromNormal, type BuildingRecord } from './buildings';
import { WORLD } from '../config';

export type District =
  | 'downtown' | 'midtown' | 'marisol' | 'harbor' | 'foundry' | 'vesper' | 'northgate' | 'heights'
  | 'cinder' | 'oldtown' | 'larkfield';

const DISTRICT_LABELS: Record<District, string> = {
  downtown: 'Downtown Caligo', midtown: 'Midtown', marisol: 'Little Marisol', harbor: 'Harbor District',
  foundry: 'Foundry Row', vesper: 'Vesper Hills', northgate: 'Northgate', heights: 'Caligo Heights',
  cinder: 'Cinder Park', oldtown: 'Old Quarter', larkfield: 'Larkfield Campus',
};

export function districtLabel(d: District): string { return DISTRICT_LABELS[d]; }

export function cityDistrict(x: number, z: number): District {
  const fx = (x - CITY.minX) / (CITY.maxX - CITY.minX);
  const fz = (z - CITY.minZ) / (CITY.maxZ - CITY.minZ);
  if (fz > 0.86 && fx < 0.66) return 'harbor';
  if (fx < 0.22 && fz > 0.40) return 'foundry';
  if (fx < 0.22) return 'vesper';
  if (fx > 0.72 && fz < 0.34) return 'larkfield';
  if (fx > 0.66 && fz >= 0.64) return 'cinder';
  if (fx > 0.60 && fz >= 0.34) return 'marisol';
  if (fx > 0.46 && fx <= 0.72 && fz < 0.34) return 'oldtown';
  if (fx >= 0.22 && fz < 0.34) return 'northgate';
  const e = ((fx - 0.40) / 0.16) ** 2 + ((fz - 0.50) / 0.14) ** 2;
  if (e < 1) return 'downtown';
  if (e < 1.5) return 'midtown';
  return 'heights';
}

export function districtAtPoint(x: number, z: number): string {
  if (z < CITY.minZ) {
    if (z < -2250 && z > -2750 && x > 580 && x < 1220) return 'Pinehaven';
    return 'Pinehaven Countryside';
  }
  if (x > CITY.maxX) {
    if (Math.hypot(x - 3300, z - 1420) < 520) return 'Rustwater';
    if (Math.hypot(x - 4770, z - 800) < 420) return 'Rustwater Airstrip';
    if (Math.hypot(x - 4705, z - 2540) < 340) return 'Old Refinery';
    return 'Rustwater Desert';
  }
  return DISTRICT_LABELS[cityDistrict(x, z)];
}

// ---------------------------------------------------------------------------
// Road surface and marking generation
// ---------------------------------------------------------------------------

interface ChunkRoads {
  horiz: Array<[number, number]>;
  vert: Array<[number, number]>;
  nodes: Array<[number, number]>;
}

let roadMaps: Map<string, ChunkRoads> | null = null;
let blockMaps: Map<string, Array<[number, number]>> | null = null;

function chunkKeyOf(x: number, z: number): string {
  return `${Math.floor((x + WORLD.half) / WORLD.chunk)},${Math.floor((z + WORLD.half) / WORLD.chunk)}`;
}

function ensureMaps(): void {
  if (roadMaps && blockMaps) return;
  roadMaps = new Map();
  blockMaps = new Map();
  const getRoads = (key: string): ChunkRoads => {
    let r = roadMaps!.get(key);
    if (!r) { r = { horiz: [], vert: [], nodes: [] }; roadMaps!.set(key, r); }
    return r;
  };
  // Horizontal segments: along z line j, between x lines i and i+1.
  for (let j = 0; j <= CITY.lines; j++) {
    for (let i = 0; i < CITY.lines; i++) {
      if (!cityNodeExists(i, j) || !cityNodeExists(i + 1, j)) continue;
      const xL = cityXLine(i), xR = cityXLine(i + 1), z = cityZLine(j);
      if (inHarborWater((xL + xR) / 2, z)) continue;
      getRoads(chunkKeyOf((xL + xR) / 2, z)).horiz.push([i, j]);
    }
  }
  // Vertical segments: along x line i, between z lines j and j+1.
  for (let i = 0; i <= CITY.lines; i++) {
    for (let j = 0; j < CITY.lines; j++) {
      if (!cityNodeExists(i, j) || !cityNodeExists(i, j + 1)) continue;
      const x = cityXLine(i), zT = cityZLine(j), zB = cityZLine(j + 1);
      if (inHarborWater(x, (zT + zB) / 2)) continue;
      getRoads(chunkKeyOf(x, (zT + zB) / 2)).vert.push([i, j]);
    }
  }
  for (let i = 0; i <= CITY.lines; i++) {
    for (let j = 0; j <= CITY.lines; j++) {
      if (!cityNodeExists(i, j)) continue;
      getRoads(chunkKeyOf(cityXLine(i), cityZLine(j))).nodes.push([i, j]);
    }
  }
  for (let i = 0; i < CITY.lines; i++) {
    for (let j = 0; j < CITY.lines; j++) {
      const b = blockBounds(i, j);
      const key = chunkKeyOf(b.cx, b.cz);
      const arr = blockMaps.get(key);
      if (arr) arr.push([i, j]); else blockMaps.set(key, [[i, j]]);
    }
  }
}

function dashedMark(b: { add: (key: string, g: THREE.BufferGeometry, mats: GameMaterials) => void }, mats: GameMaterials,
  axis: 'h' | 'v', a1: number, a2: number, c: number, key: string, width = 0.14, dash = 2.4, gap = 3.6, y = 0.045): void {
  const step = dash + gap;
  for (let a = a1; a < a2 - 0.5; a += step) {
    const e = Math.min(a2, a + dash);
    if (e - a < 0.5) break;
    if (axis === 'h') b.add(key, flatMark(a, c, e, c, width, y), mats);
    else b.add(key, flatMark(c, a, c, e, width, y), mats);
  }
}

function solidMark(b: { add: (key: string, g: THREE.BufferGeometry, mats: GameMaterials) => void }, mats: GameMaterials,
  axis: 'h' | 'v', a1: number, a2: number, c: number, key: string, width = 0.14, y = 0.045): void {
  if (a2 - a1 < 1) return;
  if (axis === 'h') b.add(key, flatMark(a1, c, a2, c, width, y), mats);
  else b.add(key, flatMark(c, a1, c, a2, width, y), mats);
}

function addLaneMarkings(b: { add: (key: string, g: THREE.BufferGeometry, mats: GameMaterials) => void }, mats: GameMaterials,
  axis: 'h' | 'v', a1: number, a2: number, c: number, width: number): void {
  if (a2 - a1 < 2) return;
  const s = a1 + 0.8, e = a2 - 0.8;
  if (width >= 22) {
    solidMark(b, mats, axis, s, e, c - 0.2, 'marking_yellow');
    solidMark(b, mats, axis, s, e, c + 0.2, 'marking_yellow');
    const off = width >= 27 ? width * 0.25 : width * 0.26;
    dashedMark(b, mats, axis, s, e, c - off, 'marking_white', 0.13, 2.6, 5.2);
    dashedMark(b, mats, axis, s, e, c + off, 'marking_white', 0.13, 2.6, 5.2);
    // Edge lines
    solidMark(b, mats, axis, s, e, c - width / 2 + 0.55, 'marking_white', 0.12);
    solidMark(b, mats, axis, s, e, c + width / 2 - 0.55, 'marking_white', 0.12);
  } else {
    dashedMark(b, mats, axis, s, e, c, 'marking_yellow', 0.14, 2.2, 3.4);
    if (width >= 15) {
      solidMark(b, mats, axis, s, e, c - width / 2 + 0.5, 'marking_white', 0.11);
      solidMark(b, mats, axis, s, e, c + width / 2 - 0.5, 'marking_white', 0.11);
    }
  }
}

function addCrosswalks(ctx: ChunkBuildContext, b: { add: (key: string, g: THREE.BufferGeometry, mats: GameMaterials) => void },
  ix: number, iz: number, hx: number, hz: number): void {
  const y = 0.047;
  const mats = ctx.mats;
  // Crosswalks across the east-west road (left/right of intersection)
  for (const dir of [-1, 1]) {
    const xc = ix + dir * (hx + 2.3);
    for (let z = iz - hz + 0.8; z <= iz + hz - 0.8; z += 1.3) {
      b.add('marking_white', flatMark(xc - 1.45, z, xc + 1.45, z, 0.56, y), mats);
    }
  }
  // Crosswalks across the north-south road (above/below intersection)
  for (const dir of [-1, 1]) {
    const zc = iz + dir * (hz + 2.3);
    for (let x = ix - hx + 0.8; x <= ix + hx - 0.8; x += 1.3) {
      b.add('marking_white', flatMark(x, zc - 1.45, x, zc + 1.45, 0.56, y), mats);
    }
  }
}

function buildCityRoads(ctx: ChunkBuildContext, lod: Lod): void {
  ensureMaps();
  const key = `${ctx.cx},${ctx.cz}`;
  const items = roadMaps!.get(key);
  if (!items) return;
  const b = ctx.bucket(lod);
  const mats = ctx.mats;
  const high = lod === 'high';

  for (const [i, j] of items.horiz) {
    const xL = cityXLine(i) + cityRoadHalf(i, 'x');
    const xR = cityXLine(i + 1) - cityRoadHalf(i + 1, 'x');
    const width = cityRoadHalf(j, 'z') * 2;
    const z = cityZLine(j);
    const cx = (xL + xR) / 2, len = xR - xL;
    if (len <= 0.5) continue;
    b.add('asphalt', planeTop(len, width, cx, 0.03, z, 8, 8), mats);
    if (high) addLaneMarkings(b, mats, 'h', xL, xR, z, width);
  }
  for (const [i, j] of items.vert) {
    const zT = cityZLine(j) + cityRoadHalf(j, 'z');
    const zB = cityZLine(j + 1) - cityRoadHalf(j + 1, 'z');
    const width = cityRoadHalf(i, 'x') * 2;
    const x = cityXLine(i);
    const cz = (zT + zB) / 2, len = zB - zT;
    if (len <= 0.5) continue;
    b.add('asphalt', planeTop(width, len, x, 0.03, cz, 8, 8), mats);
    if (high) addLaneMarkings(b, mats, 'v', zT, zB, x, width);
  }
  for (const [i, j] of items.nodes) {
    const x = cityXLine(i), z = cityZLine(j);
    const wx = cityRoadHalf(i, 'x') * 2, wz = cityRoadHalf(j, 'z') * 2;
    b.add('asphalt', planeTop(wx, wz, x, 0.034, z, 8, 8), mats);
    if (high) {
      const signal = (i % CITY.avenueEvery === 0 || i === CITY.lines) && (j % CITY.avenueEvery === 0 || j === 0);
      if (signal) {
        addCrosswalks(ctx, b, x, z, wx / 2, wz / 2);
      }
    }
  }
}

// ---------------------------------------------------------------------------
// Building helpers
// ---------------------------------------------------------------------------

const BASE_Y = 0.1;

interface SignSpec { text: string; sub?: string; accent?: string; width?: number; height?: number }
type FrontSide = 0 | 1 | 2 | 3; // 0 north(-z), 1 south(+z), 2 west(-x), 3 east(+x)

function sideInfo(side: FrontSide, x: number, z: number, w: number, d: number) {
  switch (side) {
    case 0: return { px: x, pz: z - d / 2, nx: 0, nz: -1, ry: Math.PI, span: w };
    case 1: return { px: x, pz: z + d / 2, nx: 0, nz: 1, ry: 0, span: w };
    case 2: return { px: x - w / 2, pz: z, nx: -1, nz: 0, ry: -Math.PI / 2, span: d };
    default: return { px: x + w / 2, pz: z, nx: 1, nz: 0, ry: Math.PI / 2, span: d };
  }
}

function addWallSign(ctx: ChunkBuildContext, lod: Lod, side: FrontSide, x: number, z: number, w: number, d: number,
  y: number, sign: SignSpec, off = 0.14): boolean {
  if (lod !== 'high' || ctx.signsUsed >= 6) return false;
  if (!ctx.high) return false;
  const s = sideInfo(side, x, z, w, d);
  const sw = Math.min(sign.width ?? s.span * 0.62, s.span * 0.86);
  const sh = sign.height ?? 1.7;
  const geom = quadVert(sw, sh, s.px + s.nx * off, y, s.pz + s.nz * off, s.ry);
  const mat = signMat(sign.text, { fg: '#fff1dc', accent: sign.accent ?? '#ffb347', sub: sign.sub });
  ctx.high.addExtra({ geom, mat, castShadow: false, receiveShadow: false });
  ctx.signsUsed++;
  return true;
}

function addAwning(b: { add: (key: string, g: THREE.BufferGeometry, mats: GameMaterials) => void }, mats: GameMaterials,
  side: FrontSide, x: number, z: number, w: number, d: number, y: number, width: number, depth: number, key: string): void {
  const s = sideInfo(side, x, z, w, d);
  const cxp = s.px + s.nx * (depth * 0.5 + 0.05);
  const czp = s.pz + s.nz * (depth * 0.5 + 0.05);
  const horizontal = side === 0 || side === 1;
  if (horizontal) {
    b.add(key, boxC(width, 0.22, depth, cxp, y, czp, 0, 0.0, 0), mats);
    b.add(key, boxC(width, 0.42, 0.12, cxp, y - 0.24, czp + s.nz * (depth * 0.5 - 0.05)), mats);
  } else {
    b.add(key, boxC(depth, 0.22, width, cxp, y, czp), mats);
    b.add(key, boxC(0.12, 0.42, width, cxp + s.nx * (depth * 0.5 - 0.05), y - 0.24, czp), mats);
  }
}

function addStorefrontGlass(b: { add: (key: string, g: THREE.BufferGeometry, mats: GameMaterials) => void }, mats: GameMaterials,
  side: FrontSide, x: number, z: number, w: number, d: number, baseY: number, width: number): void {
  const s = sideInfo(side, x, z, w, d);
  const horizontal = side === 0 || side === 1;
  const cxp = s.px + s.nx * 0.08, czp = s.pz + s.nz * 0.08;
  if (horizontal) {
    b.add('glass_dark', boxC(width, 2.3, 0.12, cxp, baseY + 2.05, czp), mats);
    b.add('lamp_on', boxC(width * 0.92, 0.16, 0.08, cxp + s.nx * 0.05, baseY + 3.22, czp + s.nz * 0.05), mats);
  } else {
    b.add('glass_dark', boxC(0.12, 2.3, width, cxp, baseY + 2.05, czp), mats);
    b.add('lamp_on', boxC(0.08, 0.16, width * 0.92, cxp + s.nx * 0.05, baseY + 3.22, czp + s.nz * 0.05), mats);
  }
}

// Ground-floor shop front: glazed windows either side of a lit door, type awning,
// business sign and window dressing that matches the shop type.
function addShopFront(ctx: ChunkBuildContext, lod: Lod, shop: ShopSite, front: FrontSide,
  x: number, z: number, w: number, d: number, baseY: number, buildingH: number): void {
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  const s = sideInfo(front, x, z, w, d);
  const { nx, nz, ry } = s;
  const span = s.span;
  const alongX = (along: number, out: number): number => s.px + nx * out + Math.cos(ry) * along;
  const alongZ = (along: number, out: number): number => s.pz + nz * out - Math.sin(ry) * along;
  const part = (mat: string, along: number, y: number, out: number, bw: number, bh: number, bd: number): void => {
    b.add(mat, boxC(bw, bh, bd, alongX(along, out), y, alongZ(along, out), ry), m);
  };
  const glow = (color: string, along: number, y: number, out: number, bw: number, bh: number, bd: number): void => {
    if (!ctx.high) return;
    ctx.high.addMat(neonMat(color), boxC(bw, bh, bd, alongX(along, out), y, alongZ(along, out), ry));
  };

  const frontW = Math.min(span * 0.78, 12.5);
  const doorW = 1.7, doorH = 2.72;
  const glassW = Math.max(0.7, frontW / 2 - doorW / 2 - 0.35);
  const glassH = 2.25;
  const glassY = baseY + 1.95;
  const glassAlong = doorW / 2 + 0.35 + glassW / 2;

  // Two display windows with frames and sills.
  for (const dir of [-1, 1]) {
    const a = dir * glassAlong;
    part('glass_dark', a, glassY, 0.09, glassW, glassH, 0.12);
    part('white_trim', a, glassY + glassH / 2 + 0.12, 0.14, glassW + 0.18, 0.1, 0.12);
    part('white_trim', a, baseY + 0.72, 0.14, glassW + 0.18, 0.16, 0.16);
    part('dark_metal', a, glassY, 0.15, 0.06, glassH, 0.1);
  }

  // Door, handle, threshold and accent frame.
  part('black_metal', 0, baseY + doorH / 2, 0.1, doorW + 0.24, doorH + 0.12, 0.22);
  part('glass_dark', 0, baseY + doorH * 0.62, 0.22, doorW * 0.62, doorH * 0.46, 0.06);
  part('chrome', doorW * 0.32, baseY + 1.25, 0.26, 0.07, 0.38, 0.07);
  part('wood_dark', 0, baseY + 0.03, 0.55, doorW + 0.5, 0.07, 0.85);
  glow(shop.accent, -(doorW / 2 + 0.16), baseY + doorH / 2 + 0.05, 0.2, 0.09, doorH + 0.2, 0.1);
  glow(shop.accent, doorW / 2 + 0.16, baseY + doorH / 2 + 0.05, 0.2, 0.09, doorH + 0.2, 0.1);
  glow(shop.accent, 0, baseY + doorH + 0.1, 0.2, doorW + 0.42, 0.09, 0.1);

  // Type-coloured awning and business sign.
  addAwning(b, m, front, x, z, w, d, baseY + 3.42, frontW + 0.9, 1.7, shop.awning);
  const signW = Math.min(span * 0.62, 8.5);
  const signH = 1.4;
  const signY = baseY + Math.min(buildingH - signH / 2 - 0.2, 4.85);
  part('black_metal', 0, signY, 0.17, signW + 0.4, signH + 0.24, 0.1);
  if (ctx.high) {
    ctx.high.addExtra({
      geom: quadVert(signW, signH, alongX(0, 0.25), signY, alongZ(0, 0.25), ry),
      mat: signMat(shop.signText, { fg: '#fff1dc', accent: shop.accent, sub: shop.sub }),
      castShadow: false, receiveShadow: false,
    });
  }

  // Window dressing matched to the business.
  if (shop.type === 'diner') {
    for (const dir of [-1, 1]) {
      const a = dir * glassAlong;
      part('white_trim', a - dir * 0.2, glassY + 0.35, 0.17, Math.min(glassW * 0.5, 1.4), 0.8, 0.05);
      glow('#ffb347', a - dir * 0.2, glassY + 0.55, 0.2, Math.min(glassW * 0.42, 1.15), 0.08, 0.04);
      glow('#ffb347', a - dir * 0.2, glassY + 0.35, 0.2, Math.min(glassW * 0.42, 1.15), 0.06, 0.04);
      part('fabric_red', a + dir * 0.1, glassY - 0.45, 0.19, glassW * 0.5, 0.5, 0.12);
      part('white_trim', a + dir * 0.1, glassY - 0.72, 0.2, glassW * 0.62, 0.1, 0.14);
    }
    glow('#ffb347', 0, baseY + doorH + 0.3, 0.22, 1.5, 0.14, 0.05);
    // Pie stand by the door.
    part('wood_dark', doorW / 2 + 1.1, baseY + 0.45, 0.5, 0.7, 0.9, 0.5);
    b.add('glass_dark', cylBase(0.32, 0.32, 0.32, 12, alongX(doorW / 2 + 1.1, 0.5), baseY + 0.95, alongZ(doorW / 2 + 1.1, 0.5)), m);
  } else if (shop.type === 'bar') {
    for (const dir of [-1, 1]) {
      const a = dir * glassAlong;
      part('wood_dark', a, glassY - 0.55, 0.16, glassW * 0.9, 0.7, 0.08);
      glow(dir < 0 ? '#ff4f9a' : '#2ce4d4', a, glassY + 0.7, 0.19, glassW * 0.6, 0.07, 0.05);
      glow(dir < 0 ? '#2ce4d4' : '#ff4f9a', a, glassY + 0.42, 0.19, glassW * 0.4, 0.07, 0.05);
      for (let k = 0; k < 3; k++) {
        const along = a + (k - 1) * 0.45;
        b.add('chrome', cylBase(0.045, 0.055, 0.45, 8, alongX(along, 0.21), glassY - 0.2, alongZ(along, 0.21)), m);
      }
    }
    glow('#ff4f9a', 0, baseY + doorH + 0.3, 0.22, 1.7, 0.12, 0.05);
  } else if (shop.type === 'store') {
    for (const dir of [-1, 1]) {
      const a = dir * glassAlong;
      part('galvanized', a, glassY + 0.75, 0.16, glassW * 0.95, 0.07, 0.08);
      part('galvanized', a, glassY + 0.25, 0.16, glassW * 0.95, 0.07, 0.08);
      for (let k = 0; k < 6; k++) {
        const col = pick(['container_red', 'container_blue', 'container_orange', 'container_teal', 'fabric_yellow', 'fabric_red'], hash2(shop.seed & 0xffff, k + dir * 17, 0x5701));
        const along = a - glassW * 0.34 + (k / 5) * glassW * 0.68;
        part(col, along, glassY + 0.53, 0.19, 0.24, 0.3, 0.12);
        part(col, along, glassY + 0.05, 0.19, 0.26, 0.28, 0.12);
      }
    }
    // Produce crates by the door.
    for (const dir of [-1, 1]) {
      const along = dir * (doorW / 2 + 0.75);
      part('wood', along, baseY + 0.3, 0.55, 0.85, 0.6, 0.6);
      part(dir < 0 ? 'fabric_orange' : 'awning_green', along, baseY + 0.66, 0.55, 0.72, 0.16, 0.48);
    }
  } else if (shop.type === 'pharmacy') {
    for (const dir of [-1, 1]) {
      const a = dir * glassAlong;
      part('white_trim', a, glassY - 0.45, 0.16, glassW * 0.85, 0.75, 0.08);
      part('fabric_white', a - dir * 0.35, glassY + 0.35, 0.18, 0.62, 0.7, 0.05);
      glow('#5fe0b5', a + dir * 0.45, glassY + 0.45, 0.2, 0.5, 0.13, 0.05);
      glow('#5fe0b5', a + dir * 0.45, glassY + 0.45, 0.2, 0.13, 0.62, 0.05);
      for (let k = 0; k < 3; k++) part('white_trim', a - 0.5 + k * 0.5, glassY - 0.45, 0.21, 0.3, 0.26, 0.08);
      part('fabric_red', a - 0.5, glassY - 0.45, 0.24, 0.1, 0.1, 0.03);
    }
    glow('#5fe0b5', 0, baseY + doorH + 0.3, 0.22, 1.4, 0.12, 0.05);
  } else if (shop.type === 'barber') {
    // Barber pole beside the door.
    const poleAlong = -(doorW / 2 + 0.6);
    const stripes = ['white_trim', 'fabric_red', 'fabric_blue', 'white_trim', 'fabric_red', 'fabric_blue'];
    for (let k = 0; k < stripes.length; k++) {
      b.add(stripes[k], cylBase(0.11, 0.11, 0.24, 12, alongX(poleAlong, 0.32), baseY + 0.85 + k * 0.24, alongZ(poleAlong, 0.32)), m);
    }
    b.add('chrome', cylBase(0.13, 0.13, 0.08, 12, alongX(poleAlong, 0.32), baseY + 2.33, alongZ(poleAlong, 0.32)), m);
    for (const dir of [-1, 1]) {
      const a = dir * glassAlong;
      part('chrome', a, glassY + 0.25, 0.17, glassW * 0.55, glassH * 0.6, 0.06);
      part('fabric_red', a, glassY - 0.55, 0.19, glassW * 0.4, 0.5, 0.12);
      part('chrome', a, glassY - 0.25, 0.19, 0.1, 0.3, 0.1);
    }
    glow('#ff5b7a', 0, baseY + doorH + 0.3, 0.22, 1.7, 0.12, 0.05);
  } else if (shop.type === 'clothing') {
    for (const dir of [-1, 1]) {
      const a = dir * glassAlong;
      // Mannequin in the window and folded colour stacks beside it.
      const mx2 = a + dir * glassW * 0.12;
      part('white_trim', mx2, baseY + 0.25, 0.35, 0.5, 0.35, 0.5);
      part(dir < 0 ? 'fabric_teal' : 'fabric_red', mx2, baseY + 0.95, 0.35, 0.42, 0.78, 0.26);
      part('fabric_dark', mx2, baseY + 0.6, 0.35, 0.38, 0.16, 0.24);
      if (ctx.high) b.add('white_trim', sphereC(0.16, 10, 8, alongX(mx2, 0.35), baseY + 1.5, alongZ(mx2, 0.35)), m);
      for (let k = 0; k < 4; k++) {
        const col = pick(['fabric_orange', 'fabric_teal', 'fabric_red', 'fabric_white', 'fabric_blue', 'fabric_yellow'], hash2(shop.seed & 0xffff, k + dir * 31, 0x6701));
        part(col, a - dir * glassW * 0.3, glassY - 0.45 + (k % 2) * 0.28, 0.19, glassW * 0.26, 0.22, 0.14);
      }
    }
    glow('#ff5b9a', 0, baseY + doorH + 0.3, 0.22, 1.7, 0.12, 0.05);
  } else if (shop.type === 'gunshop') {
    for (const dir of [-1, 1]) {
      const a = dir * glassAlong;
      const bars = Math.max(3, Math.floor(glassW / 0.42));
      for (let k = 0; k < bars; k++) {
        const along = a - glassW * 0.42 + (k / Math.max(1, bars - 1)) * glassW * 0.84;
        part('dark_metal', along, glassY, 0.2, 0.05, glassH, 0.07);
      }
      part('wood_dark', a, glassY - 0.55, 0.17, glassW * 0.8, 0.12, 0.08);
      part('weapon_dark', a - 0.3, glassY - 0.1, 0.21, 0.75, 0.09, 0.07);
      part('weapon_dark', a + 0.35, glassY - 0.1, 0.21, 0.55, 0.08, 0.07);
      part('fabric_white', a + dir * 0.15, glassY + 0.55, 0.18, 0.62, 0.62, 0.05);
      part('fabric_red', a + dir * 0.15, glassY + 0.55, 0.21, 0.24, 0.24, 0.04);
    }
    glow('#ffb347', 0, baseY + doorH + 0.3, 0.22, 1.7, 0.12, 0.05);
  } else {
    // Garage: roll-up bay slats, tire stacks and an oil drum.
    for (const dir of [-1, 1]) {
      const a = dir * glassAlong;
      for (let k = 0; k < 7; k++) {
        part(k % 2 === 0 ? 'galvanized' : 'concrete_dark', a, baseY + 0.95 + k * 0.35, 0.18, glassW * 0.98, 0.3, 0.12);
      }
      part('marking_yellow', a, baseY + 2.9, 0.2, glassW * 0.98, 0.08, 0.08);
    }
    for (const dir of [-1, 1]) {
      const along = dir * (doorW / 2 + 0.75);
      b.add('tire', cylBase(0.42, 0.42, 0.28, 14, alongX(along, 0.65), baseY + 0.28, alongZ(along, 0.65)), m);
      b.add('tire', cylBase(0.42, 0.42, 0.28, 14, alongX(along, 0.65), baseY + 0.56, alongZ(along, 0.65)), m);
      if (dir > 0) b.add('container_red', cylBase(0.3, 0.3, 0.9, 12, alongX(along + 0.8, 0.6), baseY + 0.45, alongZ(along + 0.8, 0.6)), m);
    }
    glow('#4bd6c8', 0, baseY + doorH + 0.3, 0.22, 1.7, 0.12, 0.05);
  }
}

// Simplified shop door and awning for low-LOD chunks so every business reads as a
// shopfront from a distance as well.
function addShopFrontLow(ctx: ChunkBuildContext, shop: ShopSite, front: FrontSide,
  x: number, z: number, w: number, d: number, baseY: number): void {
  const b = ctx.bucket('low');
  const m = ctx.mats;
  const s = sideInfo(front, x, z, w, d);
  const ry = s.ry;
  const px = s.px + s.nx * 0.1, pz = s.pz + s.nz * 0.1;
  const doorW = 1.7, doorH = 2.72;
  b.add('black_metal', boxC(doorW + 0.24, doorH + 0.12, 0.22, px, baseY + doorH / 2, pz, ry), m);
  b.add('glass_dark', boxC(doorW * 0.62, doorH * 0.46, 0.06, px + s.nx * 0.12, baseY + doorH * 0.62, pz + s.nz * 0.12, ry), m);
  b.add('chrome', boxC(0.07, 0.38, 0.07, px + s.nx * 0.16, baseY + 1.25, pz + s.nz * 0.16, ry), m);
  addAwning(b, m, front, x, z, w, d, baseY + 3.42, Math.min(s.span * 0.78, 12.5) + 0.9, 1.7, shop.awning);
}

interface GenericBld {
  x: number; z: number; w: number; d: number; h: number; style: string;
  roof?: 'flat' | 'gable' | 'pyramid' | 'none';
  rise?: number; roofMat?: string; baseY?: number; noCollider?: boolean;
  details?: boolean; waterTank?: boolean; antenna?: boolean; chimney?: boolean;
  front?: FrontSide; awning?: string; sign?: SignSpec; storefront?: boolean;
  special?: SpecialSite;
  /** Full building height for the registry when this call is only the ground tier of a taller tower. */
  metaHeight?: number;
  noRegister?: boolean;
}

const SPECIAL_OWN_DOOR = new Set(['armory', 'dinerHarbor', 'dinerRustwater', 'garage', 'precinct', 'spire']);

const DOOR_ACCENT_BY_DISTRICT: Record<string, string> = {
  downtown: 'neon_orange', midtown: 'neon_teal', marisol: 'neon_orange', harbor: 'neon_teal',
  foundry: 'neon_orange', vesper: 'neon_white', northgate: 'neon_white', heights: 'neon_orange',
  cinder: 'neon_pink', oldtown: 'neon_orange', larkfield: 'neon_teal',
};

function doorAccentKey(district: string): string {
  return DOOR_ACCENT_BY_DISTRICT[district] ?? 'neon_orange';
}

function doorLeafKey(type: BuildingRecord['type'], style: string): string {
  if (type === 'warehouse') return 'galvanized';
  if (type === 'office') return 'black_metal';
  if (type === 'shop') return 'wood_dark';
  if (style === 'brownstone' || style === 'brick_red' || style === 'brick_dark') return 'wood_dark';
  if (style.startsWith('glass')) return 'black_metal';
  return 'wood_dark';
}

/** Street-level building door: leaf, glazing, handle and a lit accent frame. */
function addBuildingDoor(ctx: ChunkBuildContext, lod: Lod, rec: BuildingRecord): void {
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  const ry = Math.atan2(rec.doorNX, rec.doorNZ);
  const px = rec.doorX + rec.doorNX * 0.08;
  const pz = rec.doorZ + rec.doorNZ * 0.08;
  const doorW = 1.55, doorH = 2.55;
  const leaf = doorLeafKey(rec.type, rec.style);
  b.add('black_metal', boxC(doorW + 0.26, doorH + 0.14, 0.16, px - rec.doorNX * 0.04, BASE_Y + doorH / 2, pz - rec.doorNZ * 0.04, ry), m);
  b.add(leaf, boxC(doorW, doorH, 0.2, px + rec.doorNX * 0.03, BASE_Y + doorH / 2, pz + rec.doorNZ * 0.03, ry), m);
  b.add('glass_dark', boxC(doorW * 0.56, doorH * 0.42, 0.05, px + rec.doorNX * 0.14, BASE_Y + doorH * 0.62, pz + rec.doorNZ * 0.14, ry), m);
  const tx = Math.cos(ry), tz = -Math.sin(ry);
  b.add('chrome', boxC(0.07, 0.4, 0.07, px + rec.doorNX * 0.18 + tx * doorW * 0.32, BASE_Y + 1.25, pz + rec.doorNZ * 0.18 + tz * doorW * 0.32, ry), m);
  const accent = doorAccentKey(rec.district);
  const stripH = doorH + 0.2;
  b.add(accent, boxC(0.08, stripH, 0.1, px + rec.doorNX * 0.06 + tx * (doorW / 2 + 0.13), BASE_Y + stripH / 2, pz + rec.doorNZ * 0.06 + tz * (doorW / 2 + 0.13), ry), m);
  b.add(accent, boxC(0.08, stripH, 0.1, px + rec.doorNX * 0.06 - tx * (doorW / 2 + 0.13), BASE_Y + stripH / 2, pz + rec.doorNZ * 0.06 - tz * (doorW / 2 + 0.13), ry), m);
  b.add(accent, boxC(doorW + 0.34, 0.08, 0.1, px + rec.doorNX * 0.06, BASE_Y + doorH + 0.12, pz + rec.doorNZ * 0.06, ry), m);
  b.add('lamp_on', boxC(0.5, 0.1, 0.22, px + rec.doorNX * 0.2, BASE_Y + doorH + 0.3, pz + rec.doorNZ * 0.2, ry), m);
}

/** Small address plaque beside the door, with its number drawn from the shared digit atlas. */
function addAddressPlaque(ctx: ChunkBuildContext, lod: Lod, rec: BuildingRecord): void {
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  const ry = Math.atan2(rec.doorNX, rec.doorNZ);
  const tx = Math.cos(ry), tz = -Math.sin(ry);
  const sideSign = (rec.seed & 1) === 0 ? 1 : -1;
  const off = sideSign * (rec.specialId ? 2.0 : rec.type === 'shop' ? 1.55 : 1.12);
  let wx = rec.doorX + tx * off;
  let wz = rec.doorZ + tz * off;
  if (Math.abs(tx) > 0.5) wx = Math.max(rec.minX + 0.45, Math.min(rec.maxX - 0.45, wx));
  else wz = Math.max(rec.minZ + 0.45, Math.min(rec.maxZ - 0.45, wz));
  const px = wx + rec.doorNX * 0.09;
  const pz = wz + rec.doorNZ * 0.09;
  const py = BASE_Y + 2.05;
  b.add('black_metal', boxC(0.66, 0.3, 0.07, px, py, pz, ry), m);
  const geom = plaqueTextGeometry(String(rec.number), 0.15, px + rec.doorNX * 0.045, py, pz + rec.doorNZ * 0.045, ry);
  b.addMat(plaqueAtlasMat(), geom);
}

function registerCityBuilding(ctx: ChunkBuildContext, lod: Lod, bl: GenericBld, style: string, front: FrontSide, shop: ShopSite | null): BuildingRecord | null {
  const baseY = bl.baseY ?? BASE_Y;
  if (bl.noCollider || bl.noRegister || baseY > BASE_Y + 0.5) return null;
  const special = bl.special;
  let rec = computeBuildingRecord({
    x: bl.x, z: bl.z, w: bl.w, d: bl.d, h: bl.metaHeight ?? bl.h, style,
    district: cityDistrict(bl.x, bl.z),
    storefront: bl.storefront || !!bl.sign || !!shop,
    hasSign: !!bl.sign || !!shop,
    special: special ? {
      id: special.id, name: special.name, kind: special.kind, interiorId: special.interiorId,
      doorX: special.doorX, doorZ: special.doorZ, doorNX: special.doorNX, doorNZ: special.doorNZ,
      exitX: special.exitX, exitZ: special.exitZ, height: special.height,
      blockI: special.blockI >= 0 ? special.blockI : undefined, blockJ: special.blockJ >= 0 ? special.blockJ : undefined,
    } : undefined,
  });
  if (shop && !special) {
    rec = {
      ...rec,
      name: shop.name,
      address: `${rec.number} ${shop.name}`,
    };
    const shopSide = sideFromNormal(shop.doorNX, shop.doorNZ);
    if (rec.side === shopSide) {
      rec = {
        ...rec,
        doorX: shop.doorX, doorZ: shop.doorZ, doorNX: shop.doorNX, doorNZ: shop.doorNZ,
        doorT: 0.5, exitX: shop.exitX, exitZ: shop.exitZ,
      };
    }
  }
  rec = registerBuilding(rec);
  const hasOwnShopDoor = !!shop && !special && rec.doorX === shop.doorX && rec.doorZ === shop.doorZ && rec.doorNX === shop.doorNX && rec.doorNZ === shop.doorNZ;
  const hasOwnSpecialDoor = !!special && SPECIAL_OWN_DOOR.has(special.id);
  if (!hasOwnShopDoor && !hasOwnSpecialDoor) {
    addBuildingDoor(ctx, lod, rec);
  }
  addAddressPlaque(ctx, lod, rec);
  // Keep the front-side helper referenced for future LOD variations.
  void front;
  return rec;
}

function addBuilding(ctx: ChunkBuildContext, lod: Lod, bl: GenericBld): void {
  const b = ctx.bucket(lod);
  const mats = ctx.mats;
  const baseY = bl.baseY ?? BASE_Y;
  const style = FACADE_INFO[bl.style] ? bl.style : 'concrete';
  const info = FACADE_INFO[style];
  const { sides, top } = facadeFaces(bl.w, bl.h, bl.d, bl.x, baseY, bl.z, info.tileW, info.tileH, 6);
  b.add(`facade_${style}`, sides, mats);
  const roofKind = bl.roof ?? 'flat';
  const roofMat = bl.roofMat ?? (roofKind === 'gable' || roofKind === 'pyramid' ? 'roof_tile' : 'roof');
  const roofY = baseY + bl.h;
  if (roofKind === 'flat') {
    b.add(roofMat, top, mats);
  } else if (roofKind === 'gable') {
    const rise = bl.rise ?? Math.min(bl.w, bl.d) * 0.24;
    const ridgeAlongX = bl.w >= bl.d;
    if (ridgeAlongX) b.add(roofMat, gableRoofGeom(bl.w, bl.d, rise, bl.x, roofY, bl.z, 0, 0.5), mats);
    else b.add(roofMat, gableRoofGeom(bl.d, bl.w, rise, bl.x, roofY, bl.z, Math.PI / 2, 0.5), mats);
  } else if (roofKind === 'pyramid') {
    const rise = bl.rise ?? Math.min(bl.w, bl.d) * 0.22;
    b.add(roofMat, pyramidRoofGeom(bl.w, bl.d, rise, bl.x, roofY, bl.z, 0.55), mats);
  }
  if (!bl.noCollider) {
    const topY = roofY + (roofKind === 'flat' ? 0.8 : bl.rise ?? 2.5);
    ctx.addCollider(bl.x - bl.w / 2, bl.z - bl.d / 2, bl.x + bl.w / 2, bl.z + bl.d / 2, baseY, topY, 'building');
  }

  const front: FrontSide = bl.front ?? 1;
  const s = sideInfo(front, bl.x, bl.z, bl.w, bl.d);
  const commercial = baseY <= BASE_Y + 0.01 && bl.details !== false && bl.h >= 5.5 && bl.w >= 6 && bl.d >= 6
    && (bl.storefront || !!bl.sign);
  let shop: ShopSite | null = null;
  if (commercial) {
    const seed = buildingSeed(bl.x, bl.z, bl.w, bl.d, front);
    shop = makeShopSite(seed, cityDistrict(bl.x, bl.z), bl.x, bl.z, bl.w, bl.d, front);
    if (ctx.collectShops) ctx.shops.push(shop);
  }
  registerCityBuilding(ctx, lod, bl, style, front, shop);

  if (shop && lod === 'low') {
    addShopFrontLow(ctx, shop, front, bl.x, bl.z, bl.w, bl.d, baseY);
  }

  if (lod === 'high' && bl.details !== false) {
    // Parapet or rooftop clutter
    if (roofKind === 'flat') {
      const ph = 0.7;
      b.add('concrete_dark', boxC(bl.w + 0.2, ph, 0.4, bl.x, roofY + ph / 2, bl.z - bl.d / 2 + 0.2), mats);
      b.add('concrete_dark', boxC(bl.w + 0.2, ph, 0.4, bl.x, roofY + ph / 2, bl.z + bl.d / 2 - 0.2), mats);
      b.add('concrete_dark', boxC(0.4, ph, bl.d, bl.x - bl.w / 2 + 0.2, roofY + ph / 2, bl.z), mats);
      b.add('concrete_dark', boxC(0.4, ph, bl.d, bl.x + bl.w / 2 - 0.2, roofY + ph / 2, bl.z), mats);
      if (bl.w > 10 && bl.d > 10) {
        const nUnits = bl.w > 35 ? 3 : 1;
        for (let k = 0; k < nUnits; k++) {
          const ux = bl.x + (k - (nUnits - 1) / 2) * bl.w * 0.24;
          const uz = bl.z + (hash2(Math.round(bl.x), Math.round(bl.z) + k, 33) - 0.5) * bl.d * 0.35;
          b.add('galvanized', boxBase(3.4, 1.7, 2.6, ux, roofY, uz), mats);
          b.add('dark_metal', boxBase(2.4, 0.5, 2.0, ux, roofY + 1.7, uz), mats);
        }
      }
      if (bl.waterTank || (bl.h < 38 && (style === 'brick_red' || style === 'brownstone' || style === 'brick_dark') && hash2(Math.round(bl.x), Math.round(bl.z), 77) < 0.45)) {
        const tx = bl.x + bl.w * 0.25, tz = bl.z - bl.d * 0.2;
        b.add('dark_metal', cylBase(1.6, 1.6, 3.2, 10, tx, roofY + 1.4, tz), mats);
        b.add('wood_dark', cylBase(1.7, 1.7, 0.25, 10, tx, roofY + 4.6, tz), mats);
        b.add('dark_metal', boxBase(0.18, 1.5, 0.18, tx - 1, roofY, tz - 1), mats);
        b.add('dark_metal', boxBase(0.18, 1.5, 0.18, tx + 1, roofY, tz - 1), mats);
        b.add('dark_metal', boxBase(0.18, 1.5, 0.18, tx - 1, roofY, tz + 1), mats);
        b.add('dark_metal', boxBase(0.18, 1.5, 0.18, tx + 1, roofY, tz + 1), mats);
      }
    }
    if (bl.chimney) {
      const cx = bl.x + (hash2(Math.round(bl.x), Math.round(bl.z), 55) - 0.5) * bl.w * 0.4;
      const cz = bl.z + (hash2(Math.round(bl.x), Math.round(bl.z), 56) - 0.5) * bl.d * 0.3;
      b.add('brick_plain', boxBase(0.9, (bl.rise ?? 2.5) + 1.8, 0.9, cx, roofY - 0.3, cz), mats);
    }
    if (bl.antenna || bl.h > 62) {
      const ah = 8 + hash2(Math.round(bl.x), Math.round(bl.z), 61) * 14;
      b.add('dark_metal', cylBase(0.12, 0.25, ah, 5, bl.x, roofY + 0.4, bl.z), mats);
      b.add('red_beacon', boxBase(0.34, 0.34, 0.34, bl.x, roofY + 0.4 + ah, bl.z), mats);
    }
    if (shop) {
      addShopFront(ctx, lod, shop, front, bl.x, bl.z, bl.w, bl.d, baseY, bl.h);
    } else {
      if (bl.storefront) {
        addStorefrontGlass(b, mats, front, bl.x, bl.z, bl.w, bl.d, baseY, Math.min(s.span * 0.72, 12));
        addAwning(b, mats, front, bl.x, bl.z, bl.w, bl.d, baseY + 3.45, Math.min(s.span * 0.8, 13), 1.7, bl.awning ?? 'awning_teal');
      } else if (bl.awning) {
        addAwning(b, mats, front, bl.x, bl.z, bl.w, bl.d, baseY + 3.4, Math.min(s.span * 0.72, 12), 1.6, bl.awning);
      }
      if (bl.sign) {
        addWallSign(ctx, lod, front, bl.x, bl.z, bl.w, bl.d, baseY + bl.h * 0.5 + 0.2 < 9 ? baseY + 4.6 : baseY + 5.2, bl.sign);
      }
    }
  }
}

function addTower(ctx: ChunkBuildContext, lod: Lod, x: number, z: number, w: number, d: number, h: number, style: string,
  options: { podium?: boolean; baseY?: number; antenna?: boolean } = {}): void {
  const baseY = options.baseY ?? BASE_Y;
  const b = ctx.bucket(lod);
  const mats = ctx.mats;
  let startY = baseY;
  if (options.podium) {
    const podStyle = style.startsWith('glass') ? 'deco_stone' : 'concrete';
    const podH = 9 + hash2(Math.round(x), Math.round(z), 5) * 4;
    addBuilding(ctx, lod, { x, z, w: w + 14, d: d + 14, h: podH, metaHeight: h, style: podStyle, baseY, front: 1, details: true });
    startY = baseY + podH;
  }
  const H = h - (startY - baseY);
  const s1 = H * (h > 140 ? 0.66 : 0.8);
  const s2 = H * 0.9;
  // Base tier (provides collision when there is no podium)
  addBuilding(ctx, lod, { x, z, w, d, h: s1, metaHeight: h, style, baseY: startY, noCollider: options.podium, details: true });
  // Setbacks (no collision needed above ground)
  addBuilding(ctx, lod, { x, z, w: w * 0.78, d: d * 0.78, h: s2 - s1, style, baseY: startY + s1, noCollider: true, details: false });
  addBuilding(ctx, lod, { x, z, w: w * 0.56, d: d * 0.56, h: H - s2, style, baseY: startY + s2, noCollider: true, details: false });
  const topY = startY + H;
  // Crown + spire
  const crownStyle = style.startsWith('glass') ? 'glass_dark' : 'deco_stone';
  addBuilding(ctx, lod, { x, z, w: w * 0.34, d: d * 0.34, h: 6, style: crownStyle, baseY: topY, noCollider: true, details: false });
  if (lod === 'high') {
    b.add('dark_metal', boxBase(w * 0.2, 0.5, d * 0.2, x, topY - 3.2, z), mats);
    const spireH = h > 160 ? 26 : 14;
    b.add('galvanized', cylBase(0.25, 1.1, spireH, 6, x, topY + 6, z), mats);
    b.add('red_beacon', boxBase(0.6, 0.6, 0.6, x, topY + 6 + spireH, z), mats);
    if (style.startsWith('glass')) {
      // Vertical neon accent strips on the base tier.
      const col = style === 'glass_blue' ? '#3ad9d0' : '#ff9a3c';
      const stripGeoms: THREE.BufferGeometry[] = [];
      const sw = w / 2 + 0.08, sd = d / 2 + 0.08;
      for (const sx of [-1, 1]) {
        for (const sz of [-1, 1]) {
          stripGeoms.push(boxC(0.22, Math.min(s1 - 2, 34), 0.22, x + sx * sw, startY + 2 + Math.min(s1 - 2, 34) / 2, z + sz * sd));
        }
      }
      // Merge strips into one neon mesh.
      for (const g of stripGeoms) ctx.high!.addMat(neonMat(col), g);
    }
  } else {
    b.add('dark_metal', cylBase(0.3, 0.8, h > 160 ? 16 : 10, 5, x, topY + 6, z), mats);
  }
  void b;
}

// ---------------------------------------------------------------------------
// Decorative city vegetation and street furniture
// ---------------------------------------------------------------------------

function addCityTree(ctx: ChunkBuildContext, lod: Lod, x: number, z: number, baseY: number, scale: number, seed: number, collide = true): void {
  const b = ctx.bucket(lod);
  const mats = ctx.mats;
  const trunkH = (2.7 + hash2(Math.round(x * 3), Math.round(z * 3), seed) * 1.1) * scale;
  const leafKey = hash2(Math.round(x * 7), Math.round(z * 7), seed + 5) < 0.5 ? 'leaf_broad_a' : 'leaf_broad_b';
  if (lod === 'high') {
    b.add('trunk', cylBase(0.17 * scale, 0.27 * scale, trunkH, 6, x, baseY, z), mats);
    const cy = baseY + trunkH + 1.25 * scale;
    b.add(leafKey, icoC(1.45 * scale, 0, x, cy, z, 1.0, 0.9, 1.0, seed * 0.7), mats);
    b.add(leafKey, icoC(1.05 * scale, 0, x + 0.65 * scale, cy + 0.55 * scale, z - 0.25 * scale, 1.0, 0.9, 1.0, seed), mats);
    b.add(leafKey, icoC(0.95 * scale, 0, x - 0.62 * scale, cy + 0.2 * scale, z + 0.45 * scale, 1.0, 0.9, 1.0, seed + 1), mats);
  } else {
    b.add('trunk', cylBase(0.18 * scale, 0.25 * scale, trunkH, 5, x, baseY, z), mats);
    b.add('leaf_broad_a', icoC(1.55 * scale, 0, x, baseY + trunkH + 1.3 * scale, z, 1.0, 0.95, 1.0), mats);
  }
  if (collide) ctx.addCollider(x - 0.35 * scale, z - 0.35 * scale, x + 0.35 * scale, z + 0.35 * scale, baseY, baseY + trunkH + 2.5, 'tree');
}

function addShrub(ctx: ChunkBuildContext, lod: Lod, x: number, z: number, baseY: number, scale: number, seed: number): void {
  const b = ctx.bucket(lod);
  if (lod === 'high') {
    b.add(seed % 3 === 0 ? 'dry_shrub' : 'shrub', icoC(0.65 * scale, 0, x, baseY + 0.45 * scale, z, 1.1, 0.75, 1.1, seed), ctx.mats);
    b.add(seed % 3 === 0 ? 'dry_shrub' : 'shrub', icoC(0.45 * scale, 0, x + 0.5 * scale, baseY + 0.35 * scale, z + 0.2 * scale, 1.0, 0.7, 1.0, seed + 2), ctx.mats);
  } else {
    b.add('shrub', icoC(0.7 * scale, 0, x, baseY + 0.5 * scale, z, 1.15, 0.75, 1.15), ctx.mats);
  }
}

function addStreetLamp(ctx: ChunkBuildContext, lod: Lod, x: number, z: number, baseY: number, dirX: number, dirZ: number, warm = 0xffd6a0): void {
  const b = ctx.bucket(lod);
  const mats = ctx.mats;
  const h = 7.2;
  b.add('lamp_pole', cylBase(0.09, 0.16, h, 6, x, baseY, z), mats);
  const hx = x + dirX * 1.7, hz = z + dirZ * 1.7;
  if (dirX !== 0) b.add('lamp_pole', boxC(1.8, 0.11, 0.11, x + dirX * 0.85, baseY + h - 0.1, z), mats);
  else b.add('lamp_pole', boxC(0.11, 0.11, 1.8, x, baseY + h - 0.1, z + dirZ * 0.85), mats);
  b.add('lamp_on', boxC(0.55, 0.16, 0.42, hx, baseY + h - 0.2, hz), mats);
  ctx.addLamp(hx, baseY + h - 0.4, hz, warm);
}

function addBench(ctx: ChunkBuildContext, lod: Lod, x: number, z: number, baseY: number, ry: number): void {
  if (lod !== 'high') return;
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  b.add('wood', boxC(1.8, 0.14, 0.55, x, baseY + 0.48, z, ry), m);
  b.add('wood', boxC(1.8, 0.5, 0.12, x - Math.cos(ry) * 0, baseY + 0.86, z - 0.26, ry), m);
  b.add('dark_metal', boxC(0.12, 0.48, 0.5, x - Math.cos(ry) * 0.72, baseY + 0.24, z + Math.sin(ry) * 0.72, ry), m);
  b.add('dark_metal', boxC(0.12, 0.48, 0.5, x + Math.cos(ry) * 0.72, baseY + 0.24, z - Math.sin(ry) * 0.72, ry), m);
}

function addSidewalkProps(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod, r: number): void {
  if (lod !== 'high') return;
  const bucket = ctx.high!;
  const m = ctx.mats;
  const inset = 1.6;
  // Hydrant
  if (r < 0.6) {
    const x = b.minX + inset + 0.5, z = b.minZ + SIDEWALK_PROPS_Z;
    bucket.add('awning_red', cylBase(0.14, 0.17, 0.62, 7, x, BASE_Y, z), m);
    bucket.add('awning_red', sphereC(0.17, 7, 5, x, BASE_Y + 0.66, z), m);
  }
  // Trash can
  if (r > 0.3) {
    const x = b.maxX - inset - 0.6, z = b.maxZ - 2.2;
    bucket.add('dark_metal', cylBase(0.34, 0.29, 0.92, 9, x, BASE_Y, z), m);
    bucket.add('galvanized', cylBase(0.37, 0.37, 0.08, 9, x, BASE_Y + 0.92, z), m);
  }
  // Planter boxes
  if (r > 0.55) {
    const x = b.maxX - inset - 2.0, z = b.minZ + 2.3;
    bucket.add('concrete', boxBase(2.2, 0.6, 0.9, x, BASE_Y, z), m);
    bucket.add('shrub', icoC(0.52, 0, x - 0.5, BASE_Y + 0.95, z, 1.0, 0.8, 1.0), m);
    bucket.add('shrub', icoC(0.48, 0, x + 0.42, BASE_Y + 0.92, z, 1.0, 0.8, 1.0), m);
  }
}

const SIDEWALK_PROPS_Z = 1.2;

// ---------------------------------------------------------------------------
// Block builders by district
// ---------------------------------------------------------------------------

const PARK_BLOCKS = new Set(['21,20', '22,20', '21,21', '22,21']);
const STADIUM_BLOCKS = new Set(['39,37']);
const OLDTOWN_LANDMARKS = new Set(['28,7']);
const CAMPUS_LANDMARKS = new Set(['38,7', '42,8']);
const MARISOL_SHOPS = [
  ['CAFÉ MARISOL', 'CAFE • PAN DULCE', '#4bd6c8'],
  ['BODEGA NO. 3', 'GROCERIES • 24 H', '#ffb347'],
  ['TIGER TATTOO', 'INK • PIERCING', '#ff5b9a'],
  ['LAUNDROMAT', 'WASH & FOLD', '#7bd3ff'],
  ['TACOS EL FARO', 'OPEN LATE', '#ffb347'],
  ['VINYL ROOM', 'RECORDS • TAPES', '#ff6b4a'],
  ['MARISOL BOOKS', 'USED & RARE', '#8be09b'],
  ['CUT & RUN', 'BARBER SHOP', '#ffd166'],
];
const MIDTOWN_SHOPS = [
  ['HALCYON BANK', 'CALIGO CENTER', '#7bd3ff'],
  ['ORBIT COFFEE', 'ESPRESSO BAR', '#ffb347'],
  ['CITY PHARMACY', 'OPEN 7 DAYS', '#5fe0b5'],
  ['ARCADE 88', 'TOKENS & PRIZES', '#ff5b9a'],
  ['PORT CALIGO NEWS', 'DAILY PRESS', '#f4e0ba'],
  ['MERIDIAN HOTEL', 'ROOMS • SUITES', '#ffb347'],
];
const HEIGHTS_SHOPS = [
  ['MERIDIAN GROCERY', 'FRESH DAILY', '#8be09b'],
  ['CORNER DELI', 'SANDWICHES', '#ffb347'],
  ['BLUE DOOR CAFE', 'COFFEE • BAKERY', '#7bd3ff'],
  ['CALIGO CLEANERS', 'DRY CLEANING', '#f4e0ba'],
];
const CINDER_SHOPS = [
  ['CINDER ARCADE', 'TOKENS • PRIZES', '#ff5b9a'],
  ['THE PALACE', 'LIVE MUSIC • FRI-SAT', '#ffb347'],
  ['LUCKY 8', 'CASINO • OPEN 24H', '#ffcf6b'],
  ['ORBIT CINEMA', 'NOW SHOWING', '#7bd3ff'],
  ['HOTEL CINDER', 'ROOMS • SUITES', '#ff6b4a'],
  ['NITRO KART', 'INDOOR RACING', '#4bd6c8'],
  ['STARLITE BOWL', 'LANES • BAR', '#8be09b'],
  ['MIDWAY GRILL', 'BURGERS • SHAKES', '#ffd166'],
];
const OLDTOWN_SHOPS = [
  ['ANTIQUES ROW', 'ESTATE FINDS', '#ffcf6b'],
  ['THE OLD BELL', 'PUB • LODGING', '#ffb347'],
  ['TOBACCONIST', 'NEWS • PIPES', '#f4e0ba'],
  ['MARISOL TAILOR', 'BESPOKE', '#7bd3ff'],
  ['QUILL & INK', 'BOOKS • MAPS', '#8be09b'],
  ['CAFE SANTIAGO', 'TEA • PASTRY', '#ff6b4a'],
];

function pickSign(list: string[][], seed: number): SignSpec {
  const e = pick(list, hash2(seed, seed * 3 + 1, 19));
  return { text: e[0], sub: e[1], accent: e[2], height: 1.5 };
}

function addStreetTreesAndLamps(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod, district: District): void {
  const r = hash2(b.i, b.j, 811);
  // Lamps: two per block, on opposite corners, arms reaching over the street.
  addStreetLamp(ctx, lod, b.minX + 0.95, b.minZ + 0.95, BASE_Y, -1, 0, 0xffd6a0);
  addStreetLamp(ctx, lod, b.maxX - 0.95, b.maxZ - 0.95, BASE_Y, 1, 0, 0xffd6a0);
  const count = district === 'downtown' || district === 'midtown' || district === 'marisol' || district === 'harbor'
    ? 2 : district === 'foundry' ? (r < 0.5 ? 1 : 0) : district === 'cinder' ? 1 : district === 'oldtown' ? 1 : 2;
  for (let k = 0; k < count; k++) {
    const side = Math.floor(hash2(b.i * 3 + k, b.j * 5 + k, 823) * 4);
    const t = 0.2 + hash2(b.i + k * 7, b.j + k * 11, 827) * 0.6;
    const off = 2.35;
    let x = 0, z = 0;
    if (side === 0) { x = lerp(b.minX, b.maxX, t); z = b.minZ + off; }
    else if (side === 1) { x = lerp(b.minX, b.maxX, t); z = b.maxZ - off; }
    else if (side === 2) { x = b.minX + off; z = lerp(b.minZ, b.maxZ, t); }
    else { x = b.maxX - off; z = lerp(b.minZ, b.maxZ, t); }
    // Keep trees clear of the special doors.
    addCityTree(ctx, lod, x, z, BASE_Y, 0.82 + hash2(k, b.i + b.j, 829) * 0.28, b.i * 31 + b.j * 17 + k, true);
  }
}

function buildParkBlock(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod): void {
  const bucket = ctx.bucket(lod);
  const m = ctx.mats;
  const lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ;
  bucket.add('lawn', planeTop(lw, ld, b.cx, BASE_Y + 0.01, b.cz, 6, 6), m);
  // Paths: cross through the lot connecting the four streets (the 2x2 park reads as one big green).
  bucket.add('park_path', planeTop(lw, 3.4, b.cx, BASE_Y + 0.025, b.cz, 3, 3), m);
  bucket.add('park_path', planeTop(3.4, ld, b.cx, BASE_Y + 0.028, b.cz, 3, 3), m);
  // Central fountain in the north-west park block.
  if (b.i === 21 && b.j === 20) {
    bucket.add('concrete', cylBase(5.4, 5.8, 0.7, 18, b.cx, BASE_Y, b.cz), m);
    bucket.add('pool_water', cylBase(4.7, 4.7, 0.14, 18, b.cx, BASE_Y + 0.66, b.cz), m);
    bucket.add('concrete', cylBase(0.9, 1.2, 2.0, 10, b.cx, BASE_Y, b.cz), m);
    bucket.add('white_trim', coneBase(0.55, 1.1, 8, b.cx, BASE_Y + 2.0, b.cz), m);
    bucket.add('pool_water', cylBase(0.12, 0.16, 2.6, 6, b.cx, BASE_Y + 2.2, b.cz), m);
    ctx.addCollider(b.cx - 5.6, b.cz - 5.6, b.cx + 5.6, b.cz + 5.6, BASE_Y, BASE_Y + 3.5, 'fountain');
  }
  // Trees, kept off the paths.
  const treeN = lod === 'high' ? 9 : 3;
  for (let k = 0; k < treeN; k++) {
    const qx = hash2(b.i * 13 + k, b.j * 7, 901);
    const qz = hash2(b.i * 5, b.j * 11 + k, 902);
    let x = lerp(b.lotMinX + 8, b.lotMaxX - 8, qx);
    let z = lerp(b.lotMinZ + 8, b.lotMaxZ - 8, qz);
    if (Math.abs(x - b.cx) < 4.5) x += x < b.cx ? -5 : 5;
    if (Math.abs(z - b.cz) < 4.5) z += z < b.cz ? -5 : 5;
    addCityTree(ctx, lod, x, z, BASE_Y + 0.02, 0.95 + qx * 0.4, 900 + k, k < 3 || lod === 'high');
  }
  if (lod === 'high') {
    for (let k = 0; k < 4; k++) {
      const s = k % 2 === 0 ? -1 : 1;
      const x = b.cx + s * 5.2;
      const z = b.cz + (k < 2 ? -5.8 : 5.8);
      addBench(ctx, lod, x, z, BASE_Y + 0.03, k < 2 ? 0 : Math.PI);
    }
    for (let k = 0; k < 4; k++) {
      addShrub(ctx, lod, b.lotMinX + 7 + k * 14, b.lotMinZ + 7, BASE_Y + 0.02, 0.9, k);
      addShrub(ctx, lod, b.lotMaxX - 7 - k * 14, b.lotMaxZ - 7, BASE_Y + 0.02, 0.9, k + 5);
    }
    // Flower beds at the corners
    for (const sx of [-1, 1]) for (const sz of [-1, 1]) {
      const fx = b.cx + sx * (lw / 2 - 12), fz = b.cz + sz * (ld / 2 - 12);
      bucket.add('wood_light', boxBase(3.2, 0.35, 3.2, fx, BASE_Y, fz), m);
      bucket.add('shrub', icoC(1.3, 0, fx - 0.6, BASE_Y + 0.65, fz, 1, 0.7, 1), m);
      bucket.add('shrub', icoC(1.1, 0, fx + 0.7, BASE_Y + 0.6, fz + 0.4, 1, 0.7, 1), m);
    }
  }
}

function isParkBlock(i: number, j: number): boolean {
  const key = `${i},${j}`;
  if (PARK_BLOCKS.has(key)) return true;
  if (STADIUM_BLOCKS.has(key) || OLDTOWN_LANDMARKS.has(key) || CAMPUS_LANDMARKS.has(key)) return false;
  if (specialSiteAtBlock(i, j)) return false;
  const b = blockBounds(i, j);
  const d = cityDistrict(b.cx, b.cz);
  if (d === 'downtown' || d === 'harbor' || d === 'foundry' || d === 'cinder') return false;
  return hash2(i, j, 421) < 0.03;
}

function buildDowntownBlock(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod): void {
  const m = ctx.mats;
  const bucket = ctx.bucket(lod);
  const lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ;
  bucket.add('plaza', planeTop(lw - 12, ld - 12, b.cx, BASE_Y + 0.006, b.cz, 5, 5), m);
  const r = hash2(b.i, b.j, 1101);
  const r2 = hash2(b.i, b.j, 1102);
  const r3 = hash2(b.i, b.j, 1103);
  const glassStyles = ['glass_dark', 'glass_blue', 'deco_stone', 'glass_dark', 'glass_blue', 'concrete'];
  if (r < 0.7) {
    const w = 56 + r2 * 22, d = 54 + r3 * 22;
    const h = 88 + hash2(b.i, b.j, 1104) * 128;
    const style = pick(glassStyles, hash2(b.i, b.j, 1105));
    addTower(ctx, lod, b.cx, b.cz, w, d, h, style, { podium: r2 > 0.35 });
    // Plaza dressing
    const n = lod === 'high' ? 3 : 2;
    for (let k = 0; k < n; k++) {
      const ang = (k / n) * Math.PI * 2 + 0.6;
      const tx = b.cx + Math.cos(ang) * (lw / 2 - 13);
      const tz = b.cz + Math.sin(ang) * (ld / 2 - 13);
      addCityTree(ctx, lod, tx, tz, BASE_Y + 0.01, 0.95, 1200 + k, k < 2 || lod === 'high');
      if (lod === 'high') {
        bucket.add('concrete', boxBase(3.4, 0.55, 3.4, tx + 2.2, BASE_Y, tz), m);
        bucket.add('shrub', icoC(1.2, 0, tx + 2.2, BASE_Y + 0.95, tz, 1, 0.8, 1), m);
      }
    }
  } else {
    const w = 42 + r2 * 14, d = 44 + r3 * 14;
    const h1 = 72 + hash2(b.i, b.j, 1110) * 80;
    const h2 = 62 + hash2(b.i, b.j, 1111) * 85;
    const st1 = pick(glassStyles, hash2(b.i, b.j, 1112));
    const st2 = pick(glassStyles, hash2(b.i, b.j, 1113));
    const ox = lw * 0.22, oz = ld * 0.2;
    addTower(ctx, lod, b.cx - ox, b.cz - oz, w, d, h1, st1, { podium: false });
    addTower(ctx, lod, b.cx + ox, b.cz + oz, w, d, h2, st2, { podium: r3 > 0.5 });
    if (lod === 'high') {
      addCityTree(ctx, lod, b.cx + ox - 4, b.cz - oz + 2, BASE_Y + 0.01, 0.9, 1310, false);
    }
  }
  // A billboard on one in four downtown blocks.
  if (lod === 'high' && ctx.high && ctx.billboardsUsed < 1 && r3 < 0.34) {
    const ads: Array<[string, string, 'sunset' | 'teal' | 'gold' | 'night']> = [
      ['CALIGO SPIRE', 'THE SKY IS YOUR ADDRESS', 'night'],
      ['VESPER', 'HAND-BUILT IN PORT CALIGO', 'sunset'],
      ['KESTREL RADIO 98.6', 'NIGHT DRIVE WITH JUNE VALE', 'teal'],
      ['RUSTWATER', 'THE DESERT IS OPEN', 'gold'],
    ];
    const [title, sub, mode] = ads[Math.floor(r * ads.length) % ads.length];
    const northEdge = r2 > 0.5;
    const bx = b.cx + (hash2(b.i, b.j, 1199) - 0.5) * lw * 0.4;
    const bz = northEdge ? b.lotMinZ + 8 : b.lotMaxZ - 8;
    const ry = northEdge ? Math.PI : 0;
    const by = BASE_Y + 17;
    if (ctx.high) {
      ctx.high.addExtra({ geom: quadVert(16, 8, bx, by, bz, ry), mat: billboardMat(title, sub, mode), castShadow: false, receiveShadow: false });
      bucket.add('dark_metal', boxBase(0.45, 13.2, 0.45, bx - 5.2, BASE_Y, bz), m);
      bucket.add('dark_metal', boxBase(0.45, 13.2, 0.45, bx + 5.2, BASE_Y, bz), m);
      bucket.add('dark_metal', boxBase(16.6, 0.4, 0.5, bx, by - 4.1, bz), m);
      bucket.add('dark_metal', boxBase(16.6, 0.4, 0.5, bx, by + 3.9, bz), m);
      ctx.billboardsUsed++;
    }
  }
}

// ---------------------------------------------------------------------------
// Special sites (doors, signs, landmarks)
// ---------------------------------------------------------------------------

function addDoorVisual(ctx: ChunkBuildContext, site: SpecialSite, lod: Lod, color: string, width = 1.9, height = 2.8): void {
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  const ry = Math.atan2(site.doorNX, site.doorNZ);
  const px = site.doorX + site.doorNX * 0.08;
  const pz = site.doorZ + site.doorNZ * 0.08;
  b.add('dark_metal', boxC(width, height, 0.18, px, BASE_Y + height / 2, pz, ry), m);
  b.add('glass_dark', boxC(width * 0.56, height * 0.42, 0.05, px + site.doorNX * 0.11, BASE_Y + height * 0.62, pz + site.doorNZ * 0.11, ry), m);
  b.add('chrome', boxC(0.08, 0.42, 0.08, px + site.doorNX * 0.2 + Math.cos(ry) * 0.62, BASE_Y + 1.28, pz + site.doorNZ * 0.2 - Math.sin(ry) * 0.62, ry), m);
  const tx = Math.cos(ry), tz = -Math.sin(ry);
  const stripH = height + 0.25;
  const g1 = boxC(0.09, stripH, 0.1, px + site.doorNX * 0.1 + tx * (width / 2 + 0.1), BASE_Y + stripH / 2, pz + site.doorNZ * 0.1 + tz * (width / 2 + 0.1), ry);
  const g2 = boxC(0.09, stripH, 0.1, px + site.doorNX * 0.1 - tx * (width / 2 + 0.1), BASE_Y + stripH / 2, pz + site.doorNZ * 0.1 - tz * (width / 2 + 0.1), ry);
  b.addMat(neonMat(color), g1);
  b.addMat(neonMat(color), g2);
}

function specialBuildingBox(ctx: ChunkBuildContext, lod: Lod, site: SpecialSite, styleOverride?: string, height?: number, roofDetails = true, noCollider = false): void {
  const w = site.maxX - site.minX, d = site.maxZ - site.minZ;
  const x = (site.minX + site.maxX) / 2, z = (site.minZ + site.maxZ) / 2;
  const style = styleOverride ?? site.style ?? 'brick_red';
  addBuilding(ctx, lod, { x, z, w, d, h: height ?? site.height, style, baseY: BASE_Y, noCollider, details: roofDetails, special: site });
}

function addSiteSign(ctx: ChunkBuildContext, site: SpecialSite, text: string, sub: string | undefined, width: number, height: number, y: number): void {
  if (!ctx.high) return;
  const w = site.maxX - site.minX, d = site.maxZ - site.minZ;
  const x = (site.minX + site.maxX) / 2, z = (site.minZ + site.maxZ) / 2;
  const side: FrontSide = Math.abs(site.doorNZ) > Math.abs(site.doorNX) ? (site.doorNZ < 0 ? 0 : 1) : (site.doorNX < 0 ? 2 : 3);
  const len = side === 0 || side === 1 ? w : d;
  const s = sideInfo(side, x, z, w, d);
  const geom = quadVert(width, height, s.px + s.nx * 0.18, y, s.pz + s.nz * 0.18, s.ry);
  ctx.high.addExtra({ geom, mat: signMat(text, { fg: '#fff3df', accent: site.signColor ?? '#ffb347', sub }), castShadow: false, receiveShadow: false });
  void len;
}

function buildSpecialBlock(ctx: ChunkBuildContext, b: BlockBounds, site: SpecialSite, lod: Lod): void {
  const m = ctx.mats;
  const bucket = ctx.bucket(lod);
  const lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ;
  const w = site.maxX - site.minX, d = site.maxZ - site.minZ;
  const sx = (site.minX + site.maxX) / 2, sz = (site.minZ + site.maxZ) / 2;

  if (site.kind === 'tower') {
    bucket.add('plaza', planeTop(lw, ld, b.cx, BASE_Y + 0.006, b.cz, 5, 5), m);
    const H = site.height;
    // Stepped glass tower
    addBuilding(ctx, lod, { x: sx, z: sz, w, d, h: 66, style: 'glass_dark', baseY: BASE_Y, details: true, front: 0, special: site });
    addBuilding(ctx, lod, { x: sx, z: sz, w: w * 0.82, d: d * 0.82, h: 78, style: 'glass_dark', baseY: BASE_Y + 66, noCollider: true, details: false });
    addBuilding(ctx, lod, { x: sx, z: sz, w: w * 0.66, d: d * 0.66, h: 84, style: 'deco_stone', baseY: BASE_Y + 144, noCollider: true, details: false });
    addBuilding(ctx, lod, { x: sx, z: sz, w: w * 0.46, d: d * 0.46, h: 38, style: 'glass_dark', baseY: BASE_Y + 228, noCollider: true, details: false });
    addBuilding(ctx, lod, { x: sx, z: sz, w: w * 0.26, d: d * 0.26, h: H - 266, style: 'glass_dark', baseY: BASE_Y + 266, noCollider: true, details: false });
    const crownY = BASE_Y + H;
    // Lobby canopy and door on the north face
    addBuilding(ctx, lod, { x: sx, z: site.minZ + 2.4, w: 30, d: 5.2, h: 6.4, style: 'deco_stone', baseY: BASE_Y, noCollider: true, details: false, front: 0 });
    bucket.add('dark_metal', boxC(16, 0.35, 7.5, sx, BASE_Y + 6.8, site.minZ - 1.0), m);
    bucket.add('white_trim', boxC(0.4, 6.8, 0.4, sx - 7, BASE_Y + 3.4, site.minZ - 4.6), m);
    bucket.add('white_trim', boxC(0.4, 6.8, 0.4, sx + 7, BASE_Y + 3.4, site.minZ - 4.6), m);
    // Vertical neon fins on the corners of the lower tiers
    if (ctx.high) {
      const fins: THREE.BufferGeometry[] = [];
      for (const sxn of [-1, 1]) for (const szn of [-1, 1]) {
        fins.push(boxC(0.45, 60, 0.45, sx + sxn * (w / 2 + 0.2), BASE_Y + 32, sz + szn * (d / 2 + 0.2)));
        fins.push(boxC(0.35, 70, 0.35, sx + sxn * (w * 0.41 + 0.15), BASE_Y + 66 + 36, sz + szn * (d * 0.41 + 0.15)));
      }
      for (const g of fins) ctx.high.addMat(neonMat('#ff9b3d'), g);
      // Spire
      bucket.add('galvanized', cylBase(0.35, 1.6, 32, 8, sx, crownY, sz), m);
      bucket.add('red_beacon', boxBase(0.8, 0.8, 0.8, sx, crownY + 32, sz), m);
      bucket.add('red_beacon', boxBase(0.55, 0.55, 0.55, sx - w * 0.2, BASE_Y + 144 + 84.4, sz - d * 0.2), m);
      bucket.add('red_beacon', boxBase(0.55, 0.55, 0.55, sx + w * 0.2, BASE_Y + 144 + 84.4, sz + d * 0.2), m);
    }
    addDoorVisual(ctx, site, lod, site.signColor ?? '#ff9b3d', 3.0, 3.6);
    addSiteSign(ctx, site, 'CALIGO SPIRE', 'P O R T   C A L I G O', 30, 6.2, BASE_Y + 13.5);
  } else {
    // Regular enterable buildings
    const lotMat = site.kind === 'garage' || site.kind === 'armory' ? 'parking_concrete' : site.kind === 'diner' ? 'parking_concrete' : 'plaza';
    bucket.add(lotMat, planeTop(lw, ld, b.cx, BASE_Y + 0.006, b.cz, 5, 5), m);
    // Feature panels per site
    if (site.kind === 'safehouse') {
      specialBuildingBox(ctx, lod, site, 'brownstone', site.height);
      addSiteSign(ctx, site, "RHEA'S", 'LITTLE MARISOL', 5.2, 1.3, BASE_Y + 3.8);
      // Stoops and planters
      if (lod === 'high') {
        bucket.add('concrete', boxBase(4.2, 0.28, 2.6, site.doorX, BASE_Y, site.doorZ - 1.2), m);
        bucket.add('concrete', boxBase(3.4, 0.56, 1.5, site.doorX, BASE_Y, site.doorZ - 1.9), m);
        addShrub(ctx, lod, site.doorX - 3.2, site.doorZ - 1.3, BASE_Y, 1.0, 11);
        addShrub(ctx, lod, site.doorX + 3.2, site.doorZ - 1.3, BASE_Y, 1.0, 12);
        addBench(ctx, lod, b.lotMaxX - 12, b.lotMinZ + 14, BASE_Y + 0.02, Math.PI / 2);
        addCityTree(ctx, lod, b.lotMaxX - 10, b.cz + 10, BASE_Y, 1.05, 1401, false);
        addCityTree(ctx, lod, b.lotMaxX - 24, b.lotMinZ + 18, BASE_Y, 0.95, 1402, false);
      } else {
        bucket.add('concrete', boxBase(4.2, 0.28, 2.6, site.doorX, BASE_Y, site.doorZ - 1.2), m);
      }
    } else if (site.kind === 'armory') {
      specialBuildingBox(ctx, lod, site, 'brick_red', site.height);
      addDoorVisual(ctx, site, lod, site.signColor ?? '#ffb347');
      addSiteSign(ctx, site, 'IRONWORKS', 'ARMORY • AMMUNITION', 11.5, 2.3, BASE_Y + 5.0);
      if (lod === 'high') {
        addAwning(bucket, m, 0, sx, sz, w, d, BASE_Y + 3.45, w * 0.5, 1.8, 'awning_orange');
        // Steel shutter details and crates by the door
        bucket.add('galvanized', boxBase(3.2, 0.65, 1.1, site.doorX - 6, BASE_Y, site.doorZ - 0.9), m);
        bucket.add('galvanized', boxBase(3.2, 0.65, 1.1, site.doorX - 6, BASE_Y + 0.65, site.doorZ - 0.9), m);
        bucket.add('dark_metal', boxBase(1.6, 0.6, 1.0, site.doorX + 6, BASE_Y, site.doorZ - 0.8), m);
        addCityTree(ctx, lod, b.lotMaxX - 9, b.lotMaxZ - 10, BASE_Y, 0.95, 1421, false);
        addBench(ctx, lod, b.lotMaxX - 16, b.lotMaxZ - 8, BASE_Y + 0.02, 0);
      }
    } else if (site.kind === 'diner') {
      specialBuildingBox(ctx, lod, site, 'stucco', site.height);
      addDoorVisual(ctx, site, lod, site.signColor ?? '#ffcf6b');
      addStorefrontGlass(bucket, m, 1, sx, sz, w, d, BASE_Y, w * 0.78);
      // Rooftop sign facing the bay / street (south)
      if (lod === 'high' && ctx.high) {
        const topY = BASE_Y + site.height;
        const signW = 15, signH = 3.3;
        const g = quadVert(signW, signH, sx, topY + 3.1, site.maxZ - 0.4, 0);
        ctx.high.addExtra({ geom: g, mat: signMat('HARBORLIGHT', { fg: '#fff4df', accent: '#ffb347', sub: 'DINER • OPEN LATE' }), castShadow: false, receiveShadow: false });
        // Sign frame posts
        bucket.add('dark_metal', boxBase(0.25, 4.0, 0.25, sx - 5.5, topY, site.maxZ - 0.6), m);
        bucket.add('dark_metal', boxBase(0.25, 4.0, 0.25, sx + 5.5, topY, site.maxZ - 0.6), m);
        // Chrome trim band
        bucket.add('chrome', boxC(w + 0.3, 0.25, 0.25, sx, BASE_Y + site.height - 0.2, site.maxZ + 0.15), m);
        addAwning(bucket, m, 1, sx, sz, w, d, BASE_Y + 3.5, w * 0.55, 1.7, 'awning_teal');
        // Picnic tables / planters
        for (let k = 0; k < 2; k++) {
          bucket.add('wood', boxBase(1.8, 0.12, 0.9, site.minX - 7 - k * 6, BASE_Y + 0.7, site.maxZ - 8), m);
          bucket.add('dark_metal', boxBase(0.12, 0.7, 0.8, site.minX - 7 - k * 6, BASE_Y, site.maxZ - 8), m);
        }
        addShrub(ctx, lod, site.minX - 3, site.maxZ - 4, BASE_Y, 1.1, 21);
        addShrub(ctx, lod, site.maxX + 3, site.maxZ - 4, BASE_Y, 1.1, 22);
      }
    } else if (site.kind === 'garage') {
      specialBuildingBox(ctx, lod, site, 'metal', site.height);
      // Big roll-up service bay
      bucket.add('galvanized', boxC(15, 5.4, 0.22, sx + 1.5, BASE_Y + 2.75, site.minZ - 0.08), m);
      for (let k = 0; k < 6; k++) {
        bucket.add('dark_metal', boxC(15.1, 0.09, 0.26, sx + 1.5, BASE_Y + 0.65 + k * 0.85, site.minZ - 0.13), m);
      }
      addDoorVisual(ctx, site, lod, '#4bd6c8');
      addSiteSign(ctx, site, 'CALLOWAY AUTO', 'REPAIR • RESPRAY', 14, 2.5, BASE_Y + 7.4);
      if (lod === 'high') {
        addAwning(bucket, m, 0, sx, sz, w, d, BASE_Y + 6.0, 16, 1.6, 'awning_teal');
        // Tire stacks and tool chests outside the bay
        for (let k = 0; k < 3; k++) {
          bucket.add('tire', cylBase(0.48, 0.48, 0.34, 10, site.maxX + 6, BASE_Y + k * 0.34, site.minZ - 4), m);
        }
        bucket.add('awning_red', boxBase(1.8, 1.0, 0.65, site.maxX + 9, BASE_Y, site.minZ - 3.2), m);
        addCityTree(ctx, lod, b.lotMaxX - 8, b.lotMinZ + 10, BASE_Y, 0.92, 1431, false);
      }
    } else if (site.kind === 'precinct') {
      specialBuildingBox(ctx, lod, site, 'deco_stone', site.height);
      addDoorVisual(ctx, site, lod, '#7bd3ff', 2.3, 3.1);
      addSiteSign(ctx, site, 'CALIGO PD', '3RD PRECINCT', 15, 3.1, BASE_Y + 7.0);
      if (lod === 'high') {
        // Steps, columns, blue lamps
        bucket.add('concrete', boxBase(15, 0.25, 4.0, sx, BASE_Y, site.minZ - 2.0), m);
        bucket.add('concrete', boxBase(17, 0.5, 2.2, sx, BASE_Y, site.minZ - 1.1), m);
        for (let k = 0; k < 4; k++) {
          const colX = sx - 12 + k * 8;
          bucket.add('white_trim', cylBase(0.5, 0.58, 10.5, 10, colX, BASE_Y + 0.5, site.minZ - 3.4), m);
        }
        bucket.add('concrete', boxBase(28, 0.8, 4.4, sx, BASE_Y + 11, site.minZ - 2.2), m);
        const lamps: THREE.BufferGeometry[] = [];
        lamps.push(boxC(0.3, 0.7, 0.3, sx - 6.4, BASE_Y + 1.6, site.minZ - 4.4));
        lamps.push(boxC(0.3, 0.7, 0.3, sx + 6.4, BASE_Y + 1.6, site.minZ - 4.4));
        for (const g of lamps) ctx.high!.addMat(neonMat('#7bd3ff'), g);
        addCityTree(ctx, lod, b.lotMaxX - 10, b.lotMinZ + 14, BASE_Y, 1.0, 1441, false);
      }
    } else {
      // Rustwater diner and any other special kind: generic enterable shell.
      specialBuildingBox(ctx, lod, site, site.style ?? 'adobe', site.height);
      addDoorVisual(ctx, site, lod, site.signColor ?? '#ff8a3c');
      addSiteSign(ctx, site, 'RUSTWATER DINER', 'PIE • COFFEE • SINCE 1957', 12, 2.4, BASE_Y + 4.2);
      if (lod === 'high') {
        addStorefrontGlass(bucket, m, 1, sx, sz, w, d, BASE_Y, w * 0.74);
        addAwning(bucket, m, 1, sx, sz, w, d, BASE_Y + 3.35, w * 0.7, 1.5, 'awning_orange');
      }
    }
  }
  // A couple of framing trees outside the footprint on the remaining lot.
  if (lod === 'high' && site.kind !== 'tower') {
    const spots = [
      { x: b.lotMaxX - 7, z: site.kind === 'diner' ? b.lotMinZ + 10 : b.lotMinZ + 8 },
      { x: b.lotMinX + 7, z: b.lotMaxZ - 9 },
    ];
    for (let k = 0; k < spots.length; k++) {
      const p = spots[k];
      if (p.x > site.minX - 3 && p.x < site.maxX + 3 && p.z > site.minZ - 3 && p.z < site.maxZ + 3) continue;
      addCityTree(ctx, lod, p.x, p.z, BASE_Y, 0.9, 1500 + k, false);
    }
  }
}

// ---------------------------------------------------------------------------
// District block builders
// ---------------------------------------------------------------------------

function buildMidtownBlock(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod): void {
  const m = ctx.mats;
  const bucket = ctx.bucket(lod);
  const lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ;
  const r = hash2(b.i, b.j, 2101), r2 = hash2(b.i, b.j, 2102), r3 = hash2(b.i, b.j, 2103);
  const styles = ['concrete', 'brick_red', 'glass_blue', 'deco_stone', 'brownstone', 'concrete', 'glass_dark'];
  bucket.add('plaza', planeTop(lw - 10, ld - 10, b.cx, BASE_Y + 0.006, b.cz, 5, 5), m);
  if (r < 0.16) {
    // Parking lot with a small kiosk
    bucket.add('lot_asphalt', planeTop(lw - 8, ld - 8, b.cx, BASE_Y + 0.01, b.cz, 8, 8), m);
    if (lod === 'high') {
      for (let k = 0; k < 7; k++) {
        const x = b.lotMinX + 14 + k * (lw - 24) / 6;
        bucket.add('marking_white', flatMark(x, b.lotMinZ + 14, x, b.lotMaxZ - 14, 0.13, BASE_Y + 0.03), m);
      }
    }
    addBuilding(ctx, lod, { x: b.lotMaxX - 10, z: b.lotMinZ + 10, w: 8, d: 7, h: 3.4, style: 'concrete', roof: 'flat', details: false });
    addCityTree(ctx, lod, b.lotMinX + 8, b.lotMinZ + 9, BASE_Y, 0.95, 2104, true);
    return;
  }
  if (r < 0.36) {
    const w = 46 + r2 * 16, d = 46 + r3 * 14;
    const h = 58 + r * 90;
    addTower(ctx, lod, b.cx, b.cz, w, d, h, pick(styles, hash2(b.i, b.j, 2105)), { podium: true });
    addCityTree(ctx, lod, b.lotMinX + 8, b.lotMinZ + 10, BASE_Y, 0.9, 2106, true);
    addCityTree(ctx, lod, b.lotMaxX - 8, b.lotMaxZ - 10, BASE_Y, 0.9, 2107, true);
    return;
  }
  // Two mixed-use buildings with a small courtyard.
  const x1 = b.lotMinX + lw * 0.33, z1 = b.lotMinZ + ld * 0.25;
  const x2 = b.lotMinX + lw * 0.68, z2 = b.lotMaxZ - ld * 0.25;
  const w1 = lw * 0.6, d1 = ld * 0.42, w2 = lw * 0.56, d2 = ld * 0.42;
  const h1 = 17 + r2 * 34, h2 = 15 + r3 * 31;
  const st1 = pick(styles, hash2(b.i, b.j, 2110)), st2 = pick(styles, hash2(b.i, b.j, 2111));
  const shop = hash2(b.i, b.j, 2112) < 0.62;
  addBuilding(ctx, lod, {
    x: x1, z: z1, w: w1, d: d1, h: h1, style: st1, front: 0,
    storefront: shop, awning: pick(['awning_teal', 'awning_red', 'awning_orange', 'awning_green'] as const, r2),
    sign: shop ? pickSign(MIDTOWN_SHOPS, b.i * 7 + b.j) : undefined,
  });
  addBuilding(ctx, lod, {
    x: x2, z: z2, w: w2, d: d2, h: h2, style: st2, front: 1,
    storefront: hash2(b.i, b.j, 2113) < 0.6, awning: pick(['awning_teal', 'awning_green', 'awning_orange', 'awning_cream'] as const, r3),
    sign: hash2(b.i, b.j, 2114) < 0.55 ? pickSign(MIDTOWN_SHOPS, b.i * 11 + b.j * 3) : undefined,
  });
  if (lod === 'high') {
    for (let k = 0; k < 2; k++) {
      addShrub(ctx, lod, b.cx - 5 + k * 10, b.cz, BASE_Y + 0.01, 1.1, 2120 + k);
    }
    addCityTree(ctx, lod, b.lotMinX + 9, b.lotMaxZ - 11, BASE_Y, 0.9, 2122, false);
  }
}

function buildMarisolBlock(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod): void {
  const m = ctx.mats;
  const bucket = ctx.bucket(lod);
  const lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ;
  const r = hash2(b.i, b.j, 3101), r2 = hash2(b.i, b.j, 3102), r3 = hash2(b.i, b.j, 3103);
  const styles = ['stucco', 'stucco_blue', 'stucco_coral', 'brick_red', 'brownstone', 'stucco', 'concrete'];
  bucket.add('plaza', planeTop(lw - 14, ld - 14, b.cx, BASE_Y + 0.006, b.cz, 5, 5), m);
  // North row (faces the north street) and south row (faces the south street)
  const hN = 11 + r * 11, hS = 11 + r2 * 12;
  const split = r3 > 0.45;
  const wN = split ? lw * 0.42 : lw * 0.76;
  const xN = b.lotMinX + lw * 0.25;
  const xS = b.lotMinX + lw * (split ? 0.68 : 0.62);
  const wS = split ? lw * 0.46 : lw * 0.66;
  const dRow = ld * 0.34;
  const zN = b.lotMinZ + dRow / 2, zS = b.lotMaxZ - dRow / 2;
  const awnings = ['awning_teal', 'awning_red', 'awning_orange', 'awning_green', 'awning_cream'];
  addBuilding(ctx, lod, {
    x: xN, z: zN, w: wN, d: dRow, h: hN, style: pick(styles, hash2(b.i, b.j, 3110)), front: 0,
    storefront: true, awning: pick(awnings, r2), sign: pickSign(MARISOL_SHOPS, b.i * 13 + b.j * 5),
  });
  if (split) {
    addBuilding(ctx, lod, {
      x: b.lotMinX + lw * 0.8, z: zN, w: lw * 0.32, d: dRow, h: 10 + r3 * 10, style: 'brick_red', front: 0,
      details: true,
    });
  }
  addBuilding(ctx, lod, {
    x: xS, z: zS, w: wS, d: dRow, h: hS, style: pick(styles, hash2(b.i, b.j, 3111)), front: 1,
    storefront: hash2(b.i, b.j, 3112) < 0.8, awning: pick(awnings, r3), sign: pickSign(MARISOL_SHOPS, b.i * 17 + b.j * 9),
  });
  // Small side building on the east or west edge
  const sideX = r > 0.5 ? b.lotMinX + lw * 0.86 : b.lotMinX + lw * 0.14;
  addBuilding(ctx, lod, {
    x: sideX, z: b.cz, w: lw * 0.24, d: ld * 0.22, h: 9 + r2 * 8, style: pick(styles, hash2(b.i, b.j, 3113)),
    front: r > 0.5 ? 3 : 2, details: true,
  });
  // Courtyard trees
  addCityTree(ctx, lod, b.cx - 6, b.cz + 2, BASE_Y, 0.85, 3120, true);
  addCityTree(ctx, lod, b.cx + 9, b.cz - 3, BASE_Y, 0.78, 3121, false);
  if (lod === 'high') {
    for (let k = 0; k < 3; k++) addShrub(ctx, lod, b.cx - 12 + k * 11, b.cz + 11, BASE_Y + 0.01, 0.9, 3130 + k);
    // String lights in the courtyard
    const lights: THREE.BufferGeometry[] = [];
    for (let k = 0; k < 7; k++) lights.push(sphereC(0.12, 6, 4, b.cx - 12 + k * 4, BASE_Y + 4.3 - Math.sin((k / 6) * Math.PI) * 0.6, b.cz + 10));
    for (const g of lights) ctx.high!.addMat(neonMat('#ffcf7a'), g);
  }
}

function buildHeightsBlock(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod): void {
  const m = ctx.mats;
  const bucket = ctx.bucket(lod);
  const lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ;
  const r = hash2(b.i, b.j, 4101), r2 = hash2(b.i, b.j, 4102), r3 = hash2(b.i, b.j, 4103);
  bucket.add('plaza', planeTop(lw - 12, ld - 12, b.cx, BASE_Y + 0.006, b.cz, 5, 5), m);
  if (r < 0.2) {
    addTower(ctx, lod, b.cx, b.cz, 44 + r2 * 10, 42 + r3 * 10, 62 + r * 160, 'glass_blue', { podium: true });
    addCityTree(ctx, lod, b.lotMinX + 9, b.lotMinZ + 9, BASE_Y, 0.9, 4110, true);
    addCityTree(ctx, lod, b.lotMaxX - 9, b.lotMaxZ - 9, BASE_Y, 0.9, 4111, true);
    return;
  }
  const brickStyles = ['brick_red', 'brownstone', 'concrete', 'brick_red', 'brownstone', 'deco_stone'];
  const shop = hash2(b.i, b.j, 4112) < 0.45;
  addBuilding(ctx, lod, {
    x: b.lotMinX + lw * 0.32, z: b.lotMinZ + ld * 0.25, w: lw * 0.58, d: ld * 0.42, h: 14 + r2 * 22,
    style: pick(brickStyles, r2), front: 0, storefront: shop, awning: shop ? pick(['awning_red', 'awning_green', 'awning_teal'] as const, r3) : undefined,
    sign: shop ? pickSign(HEIGHTS_SHOPS, b.i + b.j * 5) : undefined,
  });
  addBuilding(ctx, lod, {
    x: b.lotMinX + lw * 0.66, z: b.lotMaxZ - ld * 0.25, w: lw * 0.54, d: ld * 0.42, h: 14 + r3 * 20,
    style: pick(brickStyles, r3), front: 1, storefront: hash2(b.i, b.j, 4113) < 0.4,
    awning: 'awning_cream', sign: hash2(b.i, b.j, 4114) < 0.4 ? pickSign(HEIGHTS_SHOPS, b.i * 3 + b.j) : undefined,
  });
  addBuilding(ctx, lod, {
    x: b.lotMinX + lw * 0.86, z: b.cz, w: lw * 0.2, d: ld * 0.3, h: 11 + r * 12, style: pick(brickStyles, r),
    front: 3, details: true,
  });
  addCityTree(ctx, lod, b.cx - 4, b.cz + 3, BASE_Y, 0.9, 4120, true);
  addCityTree(ctx, lod, b.cx + 10, b.cz - 4, BASE_Y, 0.82, 4121, false);
}

function buildNorthgateBlock(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod): void {
  const m = ctx.mats;
  const bucket = ctx.bucket(lod);
  const lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ;
  const r = hash2(b.i, b.j, 5101);
  bucket.add('lawn', planeTop(lw - 8, ld - 8, b.cx, BASE_Y + 0.005, b.cz, 6, 6), m);
  if (r < 0.1) {
    // Neighbourhood pocket park
    buildParkBlock(ctx, b, lod);
    return;
  }
  if (r < 0.24) {
    // Strip mall / small school block
    const w = lw * 0.74, d = ld * 0.4;
    addBuilding(ctx, lod, {
      x: b.cx, z: b.lotMinZ + ld * 0.27, w, d, h: 7.2, style: 'brick_red', front: 0, storefront: true,
      awning: 'awning_green', sign: pickSign(HEIGHTS_SHOPS, b.i * 3 + b.j),
    });
    bucket.add('lot_asphalt', planeTop(lw - 16, ld * 0.34, b.cx, BASE_Y + 0.012, b.lotMaxZ - ld * 0.24, 8, 8), m);
    if (lod === 'high') {
      for (let k = 0; k < 5; k++) {
        const x = b.cx - (lw - 34) / 2 + k * (lw - 34) / 4;
        bucket.add('marking_white', flatMark(x, b.lotMaxZ - ld * 0.34, x, b.lotMaxZ - ld * 0.14, 0.13, BASE_Y + 0.035), m);
      }
    }
    addCityTree(ctx, lod, b.lotMinX + 9, b.lotMinZ + 10, BASE_Y, 0.95, 5110, true);
    addCityTree(ctx, lod, b.lotMaxX - 9, b.lotMinZ + 10, BASE_Y, 0.95, 5111, true);
    return;
  }
  // Four suburban houses with lawns, driveways and trees.
  const styles = ['house_blue', 'house_sage', 'house_cream', 'house_rose', 'brick_red'];
  const roofMats = ['roof_tile', 'roof_tile', 'roof', 'roof_metal'];
  for (let q = 0; q < 4; q++) {
    const qx = q % 2 === 0 ? 0.27 : 0.73;
    const qz = q < 2 ? 0.27 : 0.73;
    const h4 = hash2(b.i * 4 + q, b.j, 5120);
    const h5 = hash2(b.i, b.j * 4 + q, 5121);
    const h6 = hash2(b.i * 7 + q, b.j * 5 + q, 5122);
    const x = b.lotMinX + lw * (qx + (h4 - 0.5) * 0.06);
    const z = b.lotMinZ + ld * (qz + (h5 - 0.5) * 0.06);
    const w = 11 + h4 * 4.2, d = 10.5 + h5 * 3.8;
    const twoStory = h6 > 0.42;
    const wallH = twoStory ? 6.0 : 3.6;
    const front: FrontSide = q < 2 ? 0 : 1;
    const style = styles[q + Math.floor(h6 * 3 + q) % styles.length] ?? 'house_cream';
    addBuilding(ctx, lod, {
      x, z, w, d, h: wallH, style,
      roof: h6 > 0.7 ? 'pyramid' : 'gable', rise: 2.3 + h4 * 1.3,
      roofMat: roofMats[Math.min(roofMats.length - 1, q % roofMats.length)],
      details: true, front, chimney: h4 > 0.3,
      awning: twoStory ? undefined : 'awning_cream',
    });
    // Driveway from the street side to the house
    if (lod === 'high') {
      const dz = front === 0 ? z - d / 2 - 6.5 : z + d / 2 + 6.5;
      bucket.add('parking_concrete', planeTop(3.2, 9, x + w * 0.28, BASE_Y + 0.015, dz, 3, 3), m);
      // Porch slab and path
      const pz = front === 0 ? z - d / 2 - 1.6 : z + d / 2 + 1.6;
      bucket.add('wood_light', boxBase(4.0, 0.28, 2.6, x - 1.2, BASE_Y + 0.02, pz), m);
      bucket.add('white_trim', boxBase(0.24, 2.8, 0.24, x - 3.0, BASE_Y + 0.28, pz + (front === 0 ? -1.0 : 1.0)), m);
      bucket.add('white_trim', boxBase(0.24, 2.8, 0.24, x + 0.6, BASE_Y + 0.28, pz + (front === 0 ? -1.0 : 1.0)), m);
      // Yard shrubs and tree
      addShrub(ctx, lod, x - w * 0.5 - 2, z + (h4 - 0.5) * 5, BASE_Y + 0.02, 0.95, 5140 + q);
      addShrub(ctx, lod, x + w * 0.5 + 2.2, z - (h4 - 0.5) * 4, BASE_Y + 0.02, 0.85, 5144 + q);
    }
    const treeSide = q % 2 === 0 ? -1 : 1;
    addCityTree(ctx, lod, x + treeSide * (w / 2 + 8 + h6 * 4), z + (q < 2 ? 6 : -6), BASE_Y + 0.02, 0.95 + h4 * 0.35, 5130 + q, true);
  }
}

function buildVesperBlock(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod): void {
  const m = ctx.mats;
  const bucket = ctx.bucket(lod);
  const lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ;
  const r = hash2(b.i, b.j, 6101), r2 = hash2(b.i, b.j, 6102);
  bucket.add('lawn', planeTop(lw - 6, ld - 6, b.cx, BASE_Y + 0.006, b.cz, 6, 6), m);
  // Winding driveway across the lot
  bucket.add('parking_concrete', planeTop(5, ld - 16, b.lotMinX + 14, BASE_Y + 0.012, b.cz, 4, 4), m);
  const styles = ['stucco', 'house_cream', 'deco_stone', 'house_sage', 'brownstone'];
  for (let k = 0; k < 2; k++) {
    const h1 = hash2(b.i * 2 + k, b.j, 6110);
    const h2 = hash2(b.i, b.j * 2 + k, 6111);
    const x = b.lotMinX + lw * (k === 0 ? 0.3 : 0.72);
    const z = b.lotMinZ + ld * (k === 0 ? 0.32 : 0.7);
    const w = 18 + h1 * 6, d = 15 + h2 * 5;
    const h = 6.8 + (h1 > 0.45 ? 3.2 : 0);
    addBuilding(ctx, lod, {
      x, z, w, d, h, style: styles[(k * 2 + Math.floor(r * 5)) % styles.length],
      roof: h2 > 0.55 ? 'pyramid' : 'gable', rise: 2.4 + h1 * 1.2, roofMat: 'roof_tile',
      front: k === 0 ? 0 : 1, details: true, waterTank: false,
    });
    // Swimming pool in the opposite corner
    if (lod === 'high') {
      const px = k === 0 ? b.lotMaxX - 24 : b.lotMinX + 26;
      const pz = k === 0 ? b.lotMinZ + 22 : b.lotMaxZ - 20;
      bucket.add('plaza', planeTop(14, 7.5, px, BASE_Y + 0.02, pz, 4, 4), m);
      bucket.add('pool_water', planeTop(11.5, 5, px, BASE_Y + 0.035, pz, 4, 4), m);
      // Hedge walls
      for (let i = 0; i < 3; i++) {
        bucket.add('shrub', boxBase(10, 1.1, 1.0, px - 3 + i * 3.2, BASE_Y + 0.02, pz + 3.9), m);
      }
    }
    addCityTree(ctx, lod, b.lotMinX + lw * (k === 0 ? 0.66 : 0.3) + (h1 - 0.5) * 8, b.lotMinZ + ld * (k === 0 ? 0.2 : 0.82), BASE_Y + 0.02, 1.0, 6120 + k, true);
    addCityTree(ctx, lod, b.lotMinX + 8, b.lotMinZ + ld * (k === 0 ? 0.8 : 0.16), BASE_Y + 0.02, 0.9, 6124 + k, false);
  }
  // Cypress-like columnar trees
  if (lod === 'high') {
    for (let k = 0; k < 4; k++) {
      const x = b.lotMinX + 6 + k * 5, z = b.lotMaxZ - 5;
      bucket.add('leaf_pine_a', icoC(0.85, 0, x, BASE_Y + 3.2, z, 0.7, 2.6, 0.7, k), m);
    }
    void r2;
  }
}

function buildFoundryBlock(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod): void {
  const m = ctx.mats;
  const bucket = ctx.bucket(lod);
  const lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ;
  const r = hash2(b.i, b.j, 7101), r2 = hash2(b.i, b.j, 7102), r3 = hash2(b.i, b.j, 7103);
  bucket.add('lot_asphalt', planeTop(lw - 4, ld - 4, b.cx, BASE_Y + 0.008, b.cz, 8, 8), m);
  const w = lw * (0.56 + r * 0.1), d = ld * (0.5 + r2 * 0.12);
  const sx = b.lotMinX + lw * 0.36, sz = b.cz + (r3 - 0.5) * ld * 0.1;
  const h = 9 + r * 7;
  const styles = ['metal', 'brick_dark', 'concrete', 'brick_dark', 'metal'];
  addBuilding(ctx, lod, {
    x: sx, z: sz, w, d, h, style: pick(styles, r2),
    roof: r3 > 0.35 ? 'gable' : 'flat', rise: 2.2 + r3 * 2.2, roofMat: 'roof_metal', front: 1, details: true,
  });
  // Storage tanks / silos on the right side of the lot
  const tx = b.lotMaxX - 17, tz1 = b.lotMinZ + 22, tz2 = b.lotMinZ + 46;
  const tankStyle = r3 > 0.5 ? 'galvanized' : 'rust_metal';
  const tH = 14 + r2 * 8;
  bucket.add(tankStyle, cylBase(5.4, 5.4, tH, 14, tx, BASE_Y, tz1), m);
  bucket.add(tankStyle, cylBase(5.4, 5.4, tH, 14, b.lotMaxX - 30, BASE_Y, tz1), m);
  bucket.add('galvanized', cylBase(5.45, 5.45, 0.3, 14, tx, BASE_Y + tH, tz1), m);
  bucket.add('galvanized', cylBase(5.45, 5.45, 0.3, 14, b.lotMaxX - 30, BASE_Y + tH, tz1), m);
  ctx.addCollider(tx - 5.4, tz1 - 5.4, tx + 5.4, tz1 + 5.4, BASE_Y, BASE_Y + tH, 'tank');
  ctx.addCollider(b.lotMaxX - 35.4, tz1 - 5.4, b.lotMaxX - 24.6, tz1 + 5.4, BASE_Y, BASE_Y + tH, 'tank');
  // Pipe bridge between tanks
  bucket.add('rust_metal', boxC(9.6, 0.45, 0.45, b.lotMaxX - 23, BASE_Y + tH * 0.65, tz1), m);
  // Smokestack
  const stackX = b.lotMaxX - 16, stackZ = b.lotMaxZ - 16;
  const stackH = 36 + r * 20;
  bucket.add('concrete', cylBase(1.9, 2.7, stackH, 12, stackX, BASE_Y, stackZ), m);
  bucket.add('brick_plain', cylBase(1.98, 2.05, 3.2, 12, stackX, BASE_Y + stackH - 7, stackZ), m);
  bucket.add('white_trim', cylBase(1.92, 1.96, 2.0, 12, stackX, BASE_Y + stackH - 10.4, stackZ), m);
  bucket.add('red_beacon', cylBase(2.05, 2.05, 0.5, 12, stackX, BASE_Y + stackH, stackZ), m);
  ctx.addCollider(stackX - 2.6, stackZ - 2.6, stackX + 2.6, stackZ + 2.6, BASE_Y, BASE_Y + stackH, 'stack');
  // Pipes along the warehouse wall and crates
  if (lod === 'high') {
    bucket.add('rust_metal', boxC(w * 0.7, 0.5, 0.5, sx, BASE_Y + 5.2, sz + d / 2 + 0.5), m);
    bucket.add('rust_metal', boxC(0.5, 4.6, 0.5, sx - w * 0.3, BASE_Y, sz + d / 2 + 0.6), m);
    for (let k = 0; k < 3; k++) {
      bucket.add('galvanized', boxBase(2.6, 1.6, 2.2, b.lotMinX + 8 + k * 3.2, BASE_Y, b.lotMinZ + ld - 9), m);
    }
    // Chain-link fence posts at the front edge
    for (let k = 0; k < 9; k++) {
      const fx = b.lotMinX + 3 + k * (lw - 6) / 8;
      bucket.add('galvanized', cylBase(0.06, 0.06, 2.2, 5, fx, BASE_Y, b.lotMinZ + 5), m);
    }
  }
  void tz2;
}

function buildHarborBlock(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod): void {
  const m = ctx.mats;
  const bucket = ctx.bucket(lod);
  const lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ;
  const r = hash2(b.i, b.j, 8101), r2 = hash2(b.i, b.j, 8102), r3 = hash2(b.i, b.j, 8103);
  bucket.add('lot_asphalt', planeTop(lw - 4, ld - 4, b.cx, BASE_Y + 0.008, b.cz, 8, 8), m);
  // Warehouses
  const w = lw * 0.62, d = ld * 0.5, h = 8 + r * 6;
  const wx = b.lotMinX + lw * 0.35, wz = b.lotMinZ + ld * 0.32 + (r3 - 0.5) * 8;
  addBuilding(ctx, lod, {
    x: wx, z: wz, w, d, h, style: pick(['metal', 'brick_red', 'brick_dark', 'concrete', 'metal'] as const, r2),
    roof: 'gable', rise: 2.4 + r3 * 1.6, roofMat: 'roof_metal', front: 1, details: true,
  });
  // Container stacks (colorful boxes with corrugated look)
  const colors = ['container_blue', 'container_red', 'container_orange', 'container_teal', 'container_green'];
  const stacks = 2 + (r3 > 0.5 ? 1 : 0);
  for (let s = 0; s < stacks; s++) {
    const cx = b.lotMaxX - 9 - (s % 2) * 8;
    const cz = b.lotMinZ + 14 + s * 18 + r2 * 5;
    const levels = 1 + Math.floor(hash2(b.i * 3 + s, b.j, 8110) * 3);
    for (let l = 0; l < levels; l++) {
      const key = colors[(s + l + Math.floor(r * 5)) % colors.length];
      const along = hash2(b.i + s, b.j + l, 8111) > 0.5;
      if (along) bucket.add(key, boxBase(6.1, 2.58, 2.45, cx, BASE_Y + l * 2.6, cz), m);
      else bucket.add(key, boxBase(2.45, 2.58, 6.1, cx, BASE_Y + l * 2.6, cz), m);
    }
    ctx.addCollider(cx - 3.2, cz - 3.2, cx + 3.2, cz + 3.2, BASE_Y, BASE_Y + levels * 2.6, 'container');
  }
  if (lod === 'high') {
    // Second small container row along the south edge
    for (let k = 0; k < 3; k++) {
      bucket.add(colors[(k + 1) % colors.length], boxBase(6.1, 2.55, 2.45, b.lotMinX + 9 + k * 2.8, BASE_Y + (k === 1 ? 2.6 : 0), b.lotMaxZ - 8), m);
    }
    // Forklift-like crates
    bucket.add('wood_light', boxBase(1.6, 1.2, 1.4, wx + w / 2 + 3, BASE_Y, wz + d / 2 - 2), m);
    bucket.add('wood_light', boxBase(1.4, 1.1, 1.3, wx + w / 2 + 3.4, BASE_Y + 1.2, wz + d / 2 - 2.2), m);
    // Gantry crane silhouette on some harbor blocks
    if (r3 < 0.36) {
      const crX = b.lotMaxX - 12, crZ = b.lotMaxZ - 12;
      const crH = 26;
      const legs: THREE.BufferGeometry[] = [];
      legs.push(boxBase(0.7, crH, 0.7, crX - 6, BASE_Y, crZ - 3));
      legs.push(boxBase(0.7, crH, 0.7, crX + 6, BASE_Y, crZ - 3));
      legs.push(boxBase(0.7, crH, 0.7, crX - 6, BASE_Y, crZ + 3));
      legs.push(boxBase(0.7, crH, 0.7, crX + 6, BASE_Y, crZ + 3));
      legs.push(boxBase(34, 1.4, 1.4, crX + 7, BASE_Y + crH, crZ));
      legs.push(boxBase(1.2, 4.0, 1.2, crX - 6, BASE_Y + 6, crZ - 3));
      legs.push(boxBase(1.2, 4.0, 1.2, crX - 6, BASE_Y + 6, crZ + 3));
      for (const g of legs) bucket.add('awning_orange', g, m);
    }
  }
}

// ---------------------------------------------------------------------------
// Cinder Park: entertainment and stadium quarter
// ---------------------------------------------------------------------------

function buildStadium(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod): void {
  const m = ctx.mats;
  const bucket = ctx.bucket(lod);
  const lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ;
  const cx = b.cx, cz = b.cz;
  bucket.add('plaza', planeTop(lw, ld, cx, BASE_Y + 0.006, cz, 5, 5), m);
  // Pitch and markings
  const fw = Math.min(lw * 0.54, 80), fd = Math.min(ld * 0.42, 56);
  bucket.add('field_green', planeTop(fw, fd, cx, BASE_Y + 0.04, cz, 10, 10), m);
  const my = BASE_Y + 0.065;
  bucket.add('marking_white', flatMark(cx - fw * 0.44, cz, cx + fw * 0.44, cz, 0.28, my), m);
  bucket.add('marking_white', flatMark(cx, cz - fd * 0.44, cx, cz + fd * 0.44, 0.28, my), m);
  for (let k = 0; k < 18; k++) {
    const a0 = (k / 18) * Math.PI * 2, a1 = ((k + 1) / 18) * Math.PI * 2;
    const rr = fw * 0.14;
    bucket.add('marking_white', flatMark(cx + Math.cos(a0) * rr, cz + Math.sin(a0) * rr, cx + Math.cos(a1) * rr, cz + Math.sin(a1) * rr, 0.2, my), m);
  }
  // Stepped stands on all four sides
  const standH = 14;
  const tiers = lod === 'high' ? 4 : 2;
  const longW = fw + 10, longD = ld * 0.16;
  const endW = lw * 0.13, endD = fd + 5;
  const seatMats = ['fabric_red', 'fabric_blue', 'fabric_grey'];
  const stands: Array<{ x: number; z: number; w: number; d: number }> = [
    { x: cx, z: cz - fd / 2 - longD / 2 + 1.5, w: longW, d: longD },
    { x: cx, z: cz + fd / 2 + longD / 2 - 1.5, w: longW, d: longD },
    { x: cx - fw / 2 - endW / 2 + 1.5, z: cz, w: endW, d: endD },
    { x: cx + fw / 2 + endW / 2 - 1.5, z: cz, w: endW, d: endD },
  ];
  for (let s = 0; s < stands.length; s++) {
    const st = stands[s];
    for (let t = 0; t < tiers; t++) {
      const th = standH / tiers;
      const shrink = 1 - t * 0.1;
      const key = t === tiers - 1 ? seatMats[(s + t) % seatMats.length] : 'concrete_dark';
      bucket.add(key, boxBase(st.w * shrink, th, st.d * shrink, st.x, BASE_Y + t * th, st.z), m);
    }
    ctx.addCollider(st.x - st.w / 2, st.z - st.d / 2, st.x + st.w / 2, st.z + st.d / 2, BASE_Y, BASE_Y + standH, 'stadium');
  }
  // Canopy roof over the south stand
  const southZ = cz + fd / 2 + longD - 1.5;
  if (lod === 'high') {
    bucket.add('dark_metal', boxBase(longW + 2, 0.4, longD + 3, cx, BASE_Y + standH + 4.2, southZ), m);
    for (const sx of [-1, 1]) bucket.add('dark_metal', boxBase(0.4, 4.4, 0.4, cx + sx * (longW / 2), BASE_Y + standH, southZ), m);
  }
  // Floodlight masts at the corners
  for (const sx of [-1, 1]) for (const sz of [-1, 1]) {
    const px = cx + sx * (lw * 0.44), pz = cz + sz * (ld * 0.42);
    bucket.add('galvanized', cylBase(0.22, 0.42, 34, 6, px, BASE_Y, pz), m);
    bucket.add('dark_metal', boxBase(5.6, 0.5, 1.0, px - sx * 1.4, BASE_Y + 34, pz - sz * 1.4), m);
    bucket.add('lamp_on', boxBase(4.6, 0.9, 0.3, px - sx * 1.4, BASE_Y + 34.5, pz - sz * 1.4), m);
    bucket.add('red_beacon', boxBase(0.45, 0.45, 0.45, px, BASE_Y + 34.6, pz), m);
    ctx.addCollider(px - 0.5, pz - 0.5, px + 0.5, pz + 0.5, BASE_Y, BASE_Y + 34, 'mast');
    ctx.addLamp(px - sx * 1.4, BASE_Y + 34.6, pz - sz * 1.4, 0xfff0d0);
  }
  // Entrance arch with the stadium sign on the north street
  const az = cz - ld * 0.44;
  for (const sx of [-1, 1]) bucket.add('deco_stone', boxBase(1.6, 15, 1.6, cx + sx * 8.2, BASE_Y, az), m);
  bucket.add('deco_stone', boxBase(19.4, 2.0, 2.0, cx, BASE_Y + 15, az), m);
  if (lod === 'high' && ctx.high) {
    ctx.high.addExtra({
      geom: quadVert(15, 2.6, cx, BASE_Y + 16.6, az - 0.9, Math.PI),
      mat: signMat('CINDER PARK', { fg: '#fff1dc', accent: '#ff9b3d', sub: 'CALIGO STADIUM' }), castShadow: false, receiveShadow: false,
    });
    const strips: THREE.BufferGeometry[] = [];
    strips.push(boxC(12, 0.16, 0.14, cx, BASE_Y + 11.2, az - 0.86));
    strips.push(boxC(10, 0.16, 0.14, cx, BASE_Y + 5.6, az - 0.86));
    for (const g of strips) ctx.high.addMat(neonMat('#ff9b3d'), g);
  }
}

function buildCinderBlock(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod): void {
  const m = ctx.mats;
  const bucket = ctx.bucket(lod);
  const lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ;
  const r = hash2(b.i, b.j, 9101), r2 = hash2(b.i, b.j, 9102), r3 = hash2(b.i, b.j, 9103);
  bucket.add('plaza', planeTop(lw - 6, ld - 6, b.cx, BASE_Y + 0.006, b.cz, 5, 5), m);
  if (STADIUM_BLOCKS.has(`${b.i},${b.j}`)) {
    buildStadium(ctx, b, lod);
    return;
  }
  if (r < 0.22) {
    // Paid parking lot with a lit ticket kiosk
    bucket.add('lot_asphalt', planeTop(lw - 10, ld - 10, b.cx, BASE_Y + 0.01, b.cz, 8, 8), m);
    if (lod === 'high') {
      for (let k = 0; k < 7; k++) {
        const x = b.lotMinX + 14 + k * (lw - 24) / 6;
        bucket.add('marking_white', flatMark(x, b.lotMinZ + 14, x, b.lotMaxZ - 14, 0.13, BASE_Y + 0.03), m);
      }
    }
    addBuilding(ctx, lod, {
      x: b.lotMaxX - 12, z: b.lotMinZ + 12, w: 10, d: 8, h: 4.2, style: 'deco_stone', front: 0,
      details: true, sign: pickSign(CINDER_SHOPS, b.i * 3 + b.j),
    });
    addCityTree(ctx, lod, b.lotMinX + 9, b.lotMinZ + 10, BASE_Y, 0.9, 9104, true);
    return;
  }
  const styles = ['deco_stone', 'concrete', 'glass_dark', 'brick_dark'];
  const w1 = lw * 0.62, d1 = ld * 0.36, w2 = lw * 0.58, d2 = ld * 0.34;
  const z1 = b.lotMinZ + ld * 0.24, z2 = b.lotMaxZ - ld * 0.22;
  const h1 = 15 + r2 * 16, h2 = 16 + r3 * 22;
  addBuilding(ctx, lod, {
    x: b.cx, z: z1, w: w1, d: d1, h: h1, style: pick(styles, hash2(b.i, b.j, 9105)), front: 0,
    storefront: true, awning: 'awning_red', sign: pickSign(CINDER_SHOPS, b.i * 7 + b.j * 3),
  });
  addBuilding(ctx, lod, {
    x: b.cx, z: z2, w: w2, d: d2, h: h2, style: pick(styles, hash2(b.i, b.j, 9106)), front: 1,
    storefront: true, awning: 'awning_teal', sign: pickSign(CINDER_SHOPS, b.i * 11 + b.j * 5),
  });
  if (lod === 'high' && ctx.high) {
    // Neon marquee bands and bulb rows along both street fronts.
    const neonCols = ['#ff4fa3', '#ffb347', '#4bd6c8', '#ff5b4a'];
    for (let k = 0; k < 2; k++) {
      const zf = k === 0 ? z1 - d1 / 2 - 0.2 : z2 + d2 / 2 + 0.2;
      const wf = k === 0 ? w1 : w2;
      const strip = boxC(wf * 0.8, 0.22, 0.12, b.cx, BASE_Y + 4.6, zf);
      ctx.high.addMat(neonMat(neonCols[(b.i + b.j + k) % neonCols.length]), strip);
      const strip2 = boxC(wf * 0.8, 0.12, 0.1, b.cx, BASE_Y + 5.05, zf);
      ctx.high.addMat(neonMat(neonCols[(b.i + b.j + k + 1) % neonCols.length]), strip2);
      for (let q = 0; q < 8; q++) {
        const bx = b.cx - wf * 0.36 + (q / 7) * wf * 0.72;
        ctx.high.addMat(neonMat('#fff1c0'), sphereC(0.11, 6, 4, bx, BASE_Y + 3.95, zf + (k === 0 ? -0.22 : 0.22)));
      }
    }
    // Courtyard marquee arch
    for (const sx of [-1, 1]) bucket.add('dark_metal', boxBase(0.28, 5.2, 0.28, b.cx + sx * 4.2, BASE_Y, b.cz), m);
    bucket.add('dark_metal', boxBase(9.0, 0.4, 0.4, b.cx, BASE_Y + 5.2, b.cz), m);
    ctx.high.addMat(neonMat('#ffcf5a'), boxC(8.2, 0.6, 0.18, b.cx, BASE_Y + 4.5, b.cz));
    addCityTree(ctx, lod, b.cx - lw * 0.32, b.cz, BASE_Y, 0.95, 9110, true);
    addCityTree(ctx, lod, b.cx + lw * 0.32, b.cz, BASE_Y, 0.95, 9111, true);
  }
}

// ---------------------------------------------------------------------------
// Old Quarter: historic old town
// ---------------------------------------------------------------------------

function buildOldtownBlock(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod): void {
  const m = ctx.mats;
  const bucket = ctx.bucket(lod);
  const lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ;
  bucket.add('plaza', planeTop(lw, ld, b.cx, BASE_Y + 0.006, b.cz, 4, 4), m);
  if (OLDTOWN_LANDMARKS.has(`${b.i},${b.j}`)) {
    // Old Quarter church and market square
    const bx = b.cx, bz = b.cz - ld * 0.14;
    const cw = lw * 0.38, cd = ld * 0.42, ch = 11;
    addBuilding(ctx, lod, {
      x: bx, z: bz, w: cw, d: cd, h: ch, style: 'deco_stone', roof: 'gable', rise: 5.5, roofMat: 'roof_tile',
      front: 1, details: true,
    });
    const tx = bx + cw / 2 - 2.2, tz = bz + cd / 2 + 1.8;
    bucket.add('deco_stone', boxBase(4.4, 21, 4.4, tx, BASE_Y, tz), m);
    bucket.add('roof_tile', pyramidRoofGeom(4.4, 4.4, 5.2, tx, BASE_Y + 21, tz, 0.35), m);
    bucket.add('dark_metal', boxC(1.8, 2.2, 0.16, tx, BASE_Y + 17, tz + 2.3), m);
    bucket.add('red_beacon', boxBase(0.5, 0.5, 0.5, tx, BASE_Y + 25.6, tz), m);
    ctx.addCollider(tx - 2.2, tz - 2.2, tx + 2.2, tz + 2.2, BASE_Y, BASE_Y + 22, 'building');
    addBuilding(ctx, lod, {
      x: bx - cw * 0.78, z: bz + cd * 0.1, w: cw * 0.5, d: cd * 0.5, h: 6.5, style: 'brownstone',
      roof: 'gable', rise: 2.6, roofMat: 'roof_tile', front: 0, details: false,
    });
    if (lod === 'high') {
      // Market stalls with striped awnings on the south edge of the square
      for (let k = 0; k < 3; k++) {
        const sx2 = b.cx - lw * 0.28 + k * lw * 0.28;
        const sz2 = b.lotMaxZ - ld * 0.14;
        bucket.add('wood', boxBase(2.6, 0.9, 1.5, sx2, BASE_Y, sz2), m);
        addAwning(bucket, m, 1, sx2, sz2, 2.6, 1.5, BASE_Y + 2.2, 2.8, 1.0, k % 2 === 0 ? 'awning_red' : 'awning_cream');
        ctx.addCollider(sx2 - 1.4, sz2 - 0.8, sx2 + 1.4, sz2 + 0.8, BASE_Y, BASE_Y + 2.2, 'stall');
      }
      addBench(ctx, lod, b.cx - lw * 0.34, b.cz + ld * 0.3, BASE_Y, Math.PI / 2);
      addCityTree(ctx, lod, b.cx + lw * 0.3, b.cz + ld * 0.3, BASE_Y, 0.95, 9209, true);
      if (ctx.high) {
        ctx.high.addExtra({
          geom: quadVert(9.5, 1.5, bx, BASE_Y + 12.4, bz + cd / 2 + 0.2, 0),
          mat: signMat('OLD QUARTER', { fg: '#fff3df', accent: '#ffcf6b', sub: 'MARKET SQUARE' }), castShadow: false, receiveShadow: false,
        });
        ctx.signsUsed++;
      }
    }
    return;
  }
  // Rows of narrow historic houses along the north and south streets around a small mews.
  const styles = ['brownstone', 'brick_red', 'brick_dark', 'house_cream', 'house_sage', 'deco_stone'];
  const roofMats = ['roof_tile', 'roof_tile', 'roof_metal'];
  const rowD = ld * 0.3;
  const n = lod === 'high' ? 3 : 2;
  for (let k = 0; k < n; k++) {
    const rowW = (lw - 6) / n;
    const cx = b.lotMinX + 3 + rowW * (k + 0.5);
    const hN = 8 + hash2(b.i * 5 + k, b.j * 3, 9210) * 7;
    const hS = 8 + hash2(b.i * 7 + k, b.j * 5, 9211) * 8;
    const shopN = k === 1 && (b.i + b.j) % 2 === 0;
    const shopS = k === 1 && (b.i + b.j) % 2 === 1;
    addBuilding(ctx, lod, {
      x: cx, z: b.lotMinZ + rowD / 2, w: rowW * 0.86, d: rowD, h: hN,
      style: styles[(b.i + k * 2 + b.j) % styles.length],
      roof: (b.i + k) % 3 === 0 ? 'pyramid' : 'gable', rise: 2.2 + hash2(b.i + k, b.j, 9212) * 1.4,
      roofMat: pick(roofMats, hash2(b.i + k, b.j + 2, 9213)),
      front: 0, chimney: hash2(b.i * 3 + k, b.j, 9214) > 0.5,
      storefront: shopN, awning: shopN ? 'awning_cream' : undefined,
      sign: shopN ? pickSign(OLDTOWN_SHOPS, b.i * 5 + b.j * 3 + k) : undefined,
    });
    addBuilding(ctx, lod, {
      x: cx + (rowW * 0.1) * (k % 2 === 0 ? -1 : 1), z: b.lotMaxZ - rowD / 2, w: rowW * 0.86, d: rowD, h: hS,
      style: styles[(b.i + k + b.j * 2 + 2) % styles.length],
      roof: (b.i + k + 1) % 3 === 0 ? 'pyramid' : 'gable', rise: 2.2 + hash2(b.i, b.j + k, 9216) * 1.4,
      roofMat: pick(roofMats, hash2(b.i + k + 1, b.j + 3, 9217)),
      front: 1, chimney: hash2(b.i, b.j * 3 + k, 9218) > 0.5,
      storefront: shopS, awning: shopS ? 'awning_green' : undefined,
      sign: shopS ? pickSign(OLDTOWN_SHOPS, b.i * 7 + b.j + k) : undefined,
    });
  }
  // Mews: shared well, gas lamp and plane trees between the two rows
  if (lod === 'high') {
    bucket.add('deco_stone', cylBase(1.4, 1.6, 0.9, 12, b.cx, BASE_Y, b.cz), m);
    bucket.add('wood_dark', boxBase(2.4, 0.16, 0.16, b.cx, BASE_Y + 2.3, b.cz), m);
    for (const sx of [-1, 1]) bucket.add('wood_dark', boxBase(0.16, 2.3, 0.16, b.cx + sx * 1.1, BASE_Y, b.cz), m);
    ctx.addCollider(b.cx - 1.6, b.cz - 1.6, b.cx + 1.6, b.cz + 1.6, BASE_Y, BASE_Y + 2.4, 'well');
    addStreetLamp(ctx, lod, b.cx - lw * 0.28, b.cz + 2.5, BASE_Y, 1, 0, 0xffcf8a);
    addCityTree(ctx, lod, b.cx + lw * 0.3, b.cz - 2.5, BASE_Y, 0.85, 9220, true);
    addCityTree(ctx, lod, b.cx - lw * 0.3, b.cz - 2.5, BASE_Y, 0.8, 9221, false);
  }
}

// ---------------------------------------------------------------------------
// Larkfield Campus: hospital and university
// ---------------------------------------------------------------------------

function buildLarkfieldBlock(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod): void {
  const m = ctx.mats;
  const bucket = ctx.bucket(lod);
  const lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ;
  const r = hash2(b.i, b.j, 9301), r2 = hash2(b.i, b.j, 9302);
  bucket.add('lawn', planeTop(lw, ld, b.cx, BASE_Y + 0.008, b.cz, 6, 6), m);
  // Cross paths through the green
  bucket.add('park_path', planeTop(lw, 3.2, b.cx, BASE_Y + 0.022, b.cz, 3, 3), m);
  bucket.add('park_path', planeTop(3.2, ld, b.cx, BASE_Y + 0.025, b.cz, 3, 3), m);
  if (CAMPUS_LANDMARKS.has(`${b.i},${b.j}`)) {
    if (`${b.i},${b.j}` === '38,7') {
      // St. Orra Memorial Hospital: main block, bed wings, canopy, helipad, ambulance bay
      const w = lw * 0.6, d = ld * 0.44, h = 30;
      const mz = b.cz - ld * 0.1;
      addBuilding(ctx, lod, { x: b.cx, z: mz, w, d, h, style: 'deco_stone', front: 1, details: true });
      addBuilding(ctx, lod, { x: b.cx - w / 2 - lw * 0.09, z: mz + ld * 0.02, w: lw * 0.18, d: d * 0.68, h: 16, style: 'concrete', noCollider: true, details: false, front: 0 });
      addBuilding(ctx, lod, { x: b.cx + w / 2 + lw * 0.09, z: mz + ld * 0.02, w: lw * 0.18, d: d * 0.68, h: 16, style: 'concrete', noCollider: true, details: false, front: 0 });
      bucket.add('white_trim', boxBase(14, 0.5, 6.5, b.cx, BASE_Y + 4.6, mz + d / 2 + 2.8), m);
      for (const sx of [-5.6, 5.6]) bucket.add('white_trim', cylBase(0.28, 0.3, 4.6, 8, b.cx + sx, BASE_Y, mz + d / 2 + 4.8), m);
      if (lod === 'high') {
        ctx.high?.addMat(neonMat('#ff5b4a'), boxBase(1.6, 1.6, 0.2, b.cx, BASE_Y + 9.6, mz + d / 2 + 0.2));
        if (ctx.high) {
          ctx.high.addExtra({
            geom: quadVert(16, 2.4, b.cx, BASE_Y + 8.4, mz + d / 2 + 0.25, 0),
            mat: signMat('ST. ORRA MEMORIAL', { fg: '#fff3df', accent: '#ff5b4a', sub: 'HOSPITAL • EMERGENCY' }), castShadow: false, receiveShadow: false,
          });
          ctx.signsUsed++;
        }
        // Helipad on the roof
        bucket.add('concrete_dark', planeTop(16, 16, b.cx, BASE_Y + h + 0.02, mz, 4, 4), m);
        bucket.add('marking_yellow', flatMark(b.cx - 3.2, mz - 1.2, b.cx + 3.2, mz - 1.2, 0.5, BASE_Y + h + 0.06), m);
        bucket.add('marking_yellow', flatMark(b.cx - 3.2, mz - 1.2, b.cx - 3.2, mz + 1.2, 0.45, BASE_Y + h + 0.06), m);
        bucket.add('marking_yellow', flatMark(b.cx + 3.2, mz - 1.2, b.cx + 3.2, mz + 1.2, 0.45, BASE_Y + h + 0.06), m);
      }
      // Ambulance bay
      bucket.add('parking_concrete', planeTop(lw * 0.6, 10, b.cx, BASE_Y + 0.03, b.cz + ld * 0.36, 4, 4), m);
      for (let k = 0; k < 4; k++) {
        const lx = b.cx - lw * 0.26 + k * (lw * 0.52) / 3;
        bucket.add('marking_white', flatMark(lx, b.cz + ld * 0.36 - 4, lx, b.cz + ld * 0.36 + 4, 0.14, BASE_Y + 0.05), m);
      }
    } else {
      // Larkfield University: columned hall, wings and a quad
      const w = lw * 0.58, d = ld * 0.38, h = 20;
      const mz = b.cz - ld * 0.08;
      addBuilding(ctx, lod, { x: b.cx, z: mz, w, d, h, style: 'brick_red', front: 1, details: true });
      addBuilding(ctx, lod, { x: b.cx, z: mz + d / 2 + 3, w: w * 0.56, d: 5.5, h: 5.5, style: 'deco_stone', noCollider: true, details: false, front: 1 });
      if (lod === 'high') {
        for (let k = 0; k < 6; k++) {
          const cxp = b.cx - w * 0.24 + k * (w * 0.48) / 5;
          bucket.add('white_trim', cylBase(0.52, 0.6, 9.5, 10, cxp, BASE_Y, mz + d / 2 + 5.1), m);
        }
        bucket.add('deco_stone', boxBase(w * 0.62, 1.1, 6.4, b.cx, BASE_Y + 9.5, mz + d / 2 + 3.2), m);
        if (ctx.high) {
          ctx.high.addExtra({
            geom: quadVert(17, 2.2, b.cx, BASE_Y + 21.4, mz + d / 2 + 0.25, 0),
            mat: signMat('LARKFIELD UNIVERSITY', { fg: '#fff3df', accent: '#ffcf6b', sub: 'FOUNDED 1901' }), castShadow: false, receiveShadow: false,
          });
          ctx.signsUsed++;
        }
        for (let k = 0; k < 4; k++) addCityTree(ctx, lod, b.cx - lw * 0.3 + k * lw * 0.2, b.cz + ld * 0.33, BASE_Y + 0.02, 0.95, 9360 + k, false);
      }
    }
    return;
  }
  if (r < 0.24) {
    // Sports field with an oval track
    bucket.add('field_green', planeTop(lw * 0.62, ld * 0.46, b.cx, BASE_Y + 0.03, b.cz, 12, 12), m);
    if (lod === 'high') {
      const trx = lw * 0.35, trz = ld * 0.28;
      for (let k = 0; k < 24; k++) {
        const a0 = (k / 24) * Math.PI * 2, a1 = ((k + 1) / 24) * Math.PI * 2;
        bucket.add('marking_white', flatMark(b.cx + Math.cos(a0) * trx, b.cz + Math.sin(a0) * trz, b.cx + Math.cos(a1) * trx, b.cz + Math.sin(a1) * trz, 0.3, BASE_Y + 0.045), m);
      }
    }
    addCityTree(ctx, lod, b.lotMinX + 10, b.lotMinZ + 10, BASE_Y + 0.02, 0.95, 9304, true);
    addCityTree(ctx, lod, b.lotMaxX - 10, b.lotMaxZ - 10, BASE_Y + 0.02, 0.95, 9305, true);
    return;
  }
  if (r < 0.52) {
    // Lecture hall and dormitory pair
    addBuilding(ctx, lod, { x: b.lotMinX + lw * 0.34, z: b.lotMinZ + ld * 0.28, w: lw * 0.48, d: ld * 0.32, h: 13 + r2 * 12, style: 'brick_red', front: 0, details: true });
    addBuilding(ctx, lod, { x: b.lotMaxX - lw * 0.32, z: b.lotMaxZ - ld * 0.28, w: lw * 0.46, d: ld * 0.32, h: 12 + r2 * 14, style: pick(['concrete', 'deco_stone', 'brick_dark'] as const, r2), front: 1, details: true });
    addCityTree(ctx, lod, b.cx - 8, b.cz + 6, BASE_Y + 0.02, 0.95, 9306, true);
    addCityTree(ctx, lod, b.cx + 10, b.cz - 4, BASE_Y + 0.02, 0.9, 9307, false);
    if (lod === 'high') {
      for (let k = 0; k < 3; k++) addBench(ctx, lod, b.cx - 10 + k * 10, b.cz, BASE_Y + 0.02, Math.PI / 2);
    }
    return;
  }
  // Campus green: trees, benches and a small pavilion
  const treeN = lod === 'high' ? 8 : 4;
  for (let k = 0; k < treeN; k++) {
    const qx = hash2(b.i * 3 + k, b.j * 5, 9310), qz = hash2(b.i * 7 + k, b.j * 3, 9311);
    const tx = lerp(b.lotMinX + 10, b.lotMaxX - 10, qx);
    const tz = lerp(b.lotMinZ + 10, b.lotMaxZ - 10, qz);
    addCityTree(ctx, lod, tx, tz, BASE_Y + 0.02, 0.9 + qx * 0.4, 9320 + k, k < 3);
  }
  if (lod === 'high') {
    for (let k = 0; k < 4; k++) {
      const sx2 = b.cx + (k % 2 === 0 ? -1 : 1) * 5.2;
      const sz2 = b.cz + (k < 2 ? -5.5 : 5.5);
      addBench(ctx, lod, sx2, sz2, BASE_Y + 0.03, k < 2 ? 0 : Math.PI);
    }
    bucket.add('deco_stone', cylBase(2.6, 2.8, 0.4, 12, b.cx, BASE_Y, b.cz), m);
    for (let k = 0; k < 4; k++) {
      const a = (k / 4) * Math.PI * 2 + Math.PI / 4;
      bucket.add('white_trim', cylBase(0.16, 0.18, 3.1, 8, b.cx + Math.cos(a) * 2.0, BASE_Y + 0.4, b.cz + Math.sin(a) * 2.0), m);
    }
    bucket.add('roof_tile', new THREE.ConeGeometry(3.2, 1.5, 12).toNonIndexed().translate(b.cx, BASE_Y + 4.2, b.cz), m);
  }
}

function buildNormalBlock(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod, district: District): void {
  switch (district) {
    case 'downtown': buildDowntownBlock(ctx, b, lod); break;
    case 'midtown': buildMidtownBlock(ctx, b, lod); break;
    case 'marisol': buildMarisolBlock(ctx, b, lod); break;
    case 'heights': buildHeightsBlock(ctx, b, lod); break;
    case 'northgate': buildNorthgateBlock(ctx, b, lod); break;
    case 'vesper': buildVesperBlock(ctx, b, lod); break;
    case 'foundry': buildFoundryBlock(ctx, b, lod); break;
    case 'harbor': buildHarborBlock(ctx, b, lod); break;
    case 'cinder': buildCinderBlock(ctx, b, lod); break;
    case 'oldtown': buildOldtownBlock(ctx, b, lod); break;
    case 'larkfield': buildLarkfieldBlock(ctx, b, lod); break;
  }
}

function buildBlock(ctx: ChunkBuildContext, b: BlockBounds, lod: Lod): void {
  if (b.water) return;
  const bucket = ctx.bucket(lod);
  const m = ctx.mats;
  const W = b.maxX - b.minX, D = b.maxZ - b.minZ;
  // Sidewalk surface
  bucket.add('sidewalk', planeTop(W, D, b.cx, BASE_Y, b.cz, 4, 4), m);
  if (lod === 'high') {
    // Curbs around the block
    bucket.add('curb', boxC(W, 0.12, 0.32, b.cx, BASE_Y + 0.06, b.minZ + 0.16), m);
    bucket.add('curb', boxC(W, 0.12, 0.32, b.cx, BASE_Y + 0.06, b.maxZ - 0.16), m);
    bucket.add('curb', boxC(0.32, 0.12, D, b.minX + 0.16, BASE_Y + 0.06, b.cz), m);
    bucket.add('curb', boxC(0.32, 0.12, D, b.maxX - 0.16, BASE_Y + 0.06, b.cz), m);
    // Expansion joints line on the sidewalk are in the texture; add a few tree pits.
  }
  const special = specialSiteAtBlock(b.i, b.j);
  if (special) {
    buildSpecialBlock(ctx, b, special, lod);
    const sd = cityDistrict(b.cx, b.cz);
    if (special.kind !== 'tower') addStreetTreesAndLamps(ctx, b, lod, sd === 'heights' ? 'heights' : sd);
    addSidewalkProps(ctx, b, lod, hash2(b.i, b.j, 779));
    return;
  }
  if (PARK_BLOCKS.has(`${b.i},${b.j}`) || isParkBlock(b.i, b.j)) {
    buildParkBlock(ctx, b, lod);
    addStreetTreesAndLamps(ctx, b, lod, 'heights');
    addSidewalkProps(ctx, b, lod, hash2(b.i, b.j, 777));
    return;
  }
  const district = cityDistrict(b.cx, b.cz);
  buildNormalBlock(ctx, b, lod, district);
  addStreetTreesAndLamps(ctx, b, lod, district);
  addSidewalkProps(ctx, b, lod, hash2(b.i, b.j, 778));
}

export function buildCityChunk(ctx: ChunkBuildContext, lod: Lod): void {
  ensureMaps();
  buildCityRoads(ctx, lod);
  const blocks = blockMaps!.get(`${ctx.cx},${ctx.cz}`);
  if (!blocks) return;
  for (const [i, j] of blocks) {
    const b = blockBounds(i, j);
    buildBlock(ctx, b, lod);
  }
}

void cylC;
