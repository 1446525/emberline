// Interactive street furniture: vending machines, food carts, benches, payphones, ATMs,
// parking meters, mailboxes, dumpsters and trash cans. Placements are deterministic per
// block and stream in and out with their chunk; props expose usable state, cooldowns and
// topple physics while sharing a small set of merged templates.
import * as THREE from 'three';
import { CITY, WORLD } from '../config';
import { hash2, lerp } from '../core/rng';
import type { AABB, CollisionWorld } from '../world/collision';
import type { GameMaterials } from '../world/materials';
import { blockBounds, SPECIAL_SITES, type BlockBounds } from '../world/layout';
import { cityDistrict, districtLabel, type District } from '../world/city';
import { boxBase, boxC, coneBase, cylBase, cylC, mergeGeoms } from '../world/geometry';

export type StreetPropKind =
  | 'vending' | 'foodcart' | 'bench' | 'payphone' | 'atm'
  | 'meter' | 'mailbox' | 'dumpster' | 'trashcan';

export interface StreetPropDef {
  id: string;
  kind: StreetPropKind;
  x: number;
  z: number;
  ry: number;
  district: District;
  blockI: number;
  blockJ: number;
}

export interface TaxiDestination {
  id: District;
  label: string;
  x: number;
  z: number;
}

export interface PropSpec {
  interact: number;
  inset: number;
  height: number;
  footW: number;
  footD: number;
  placeRadius: number;
}

export const STREET_PROP_SPECS: Record<StreetPropKind, PropSpec> = {
  vending: { interact: 2.6, inset: 2.0, height: 2.05, footW: 1.1, footD: 0.82, placeRadius: 0.52 },
  foodcart: { interact: 3.0, inset: 2.2, height: 3.2, footW: 2.0, footD: 1.12, placeRadius: 0.72 },
  bench: { interact: 2.3, inset: 1.65, height: 1.08, footW: 1.9, footD: 0.64, placeRadius: 0.66 },
  payphone: { interact: 2.4, inset: 1.7, height: 2.1, footW: 0.72, footD: 0.46, placeRadius: 0.42 },
  atm: { interact: 2.6, inset: 1.9, height: 2.28, footW: 0.98, footD: 0.74, placeRadius: 0.56 },
  meter: { interact: 2.0, inset: 0.85, height: 1.6, footW: 0.24, footD: 0.22, placeRadius: 0.26 },
  mailbox: { interact: 2.3, inset: 1.1, height: 1.42, footW: 0.68, footD: 0.58, placeRadius: 0.42 },
  dumpster: { interact: 3.0, inset: 2.15, height: 1.62, footW: 2.02, footD: 1.16, placeRadius: 0.85 },
  trashcan: { interact: 2.2, inset: 1.25, height: 1.08, footW: 0.64, footD: 0.64, placeRadius: 0.42 },
};

export const STREET_COOLDOWN: Record<StreetPropKind, number> = {
  vending: 25,
  foodcart: 30,
  bench: 6,
  payphone: 18,
  atm: 5,
  meter: 45,
  mailbox: 45,
  dumpster: 55,
  trashcan: 45,
};

export const STREET_KIND_LABELS: Record<StreetPropKind, string> = {
  vending: 'Vending machine',
  foodcart: 'Food cart',
  bench: 'Bench',
  payphone: 'Payphone',
  atm: 'ATM',
  meter: 'Parking meter',
  mailbox: 'Mailbox',
  dumpster: 'Dumpster',
  trashcan: 'Trash can',
};

// Every district stocks all street furniture types; the extra entries set the local flavour.
const DISTRICT_POOLS: Record<District, StreetPropKind[]> = {
  downtown: [
    'vending', 'foodcart', 'bench', 'payphone', 'atm', 'meter', 'mailbox', 'dumpster', 'trashcan',
    'atm', 'atm', 'payphone', 'meter', 'vending', 'trashcan', 'foodcart',
  ],
  midtown: [
    'vending', 'foodcart', 'bench', 'payphone', 'atm', 'meter', 'mailbox', 'dumpster', 'trashcan',
    'atm', 'vending', 'meter', 'mailbox', 'trashcan', 'foodcart',
  ],
  marisol: [
    'vending', 'foodcart', 'bench', 'payphone', 'atm', 'meter', 'mailbox', 'dumpster', 'trashcan',
    'foodcart', 'foodcart', 'vending', 'trashcan', 'bench',
  ],
  harbor: [
    'vending', 'foodcart', 'bench', 'payphone', 'atm', 'meter', 'mailbox', 'dumpster', 'trashcan',
    'dumpster', 'dumpster', 'trashcan', 'payphone',
  ],
  foundry: [
    'vending', 'foodcart', 'bench', 'payphone', 'atm', 'meter', 'mailbox', 'dumpster', 'trashcan',
    'dumpster', 'dumpster', 'payphone', 'trashcan',
  ],
  vesper: [
    'vending', 'foodcart', 'bench', 'payphone', 'atm', 'meter', 'mailbox', 'dumpster', 'trashcan',
    'bench', 'bench', 'mailbox',
  ],
  northgate: [
    'vending', 'foodcart', 'bench', 'payphone', 'atm', 'meter', 'mailbox', 'dumpster', 'trashcan',
    'mailbox', 'bench', 'trashcan',
  ],
  heights: [
    'vending', 'foodcart', 'bench', 'payphone', 'atm', 'meter', 'mailbox', 'dumpster', 'trashcan',
    'bench', 'bench', 'mailbox', 'atm',
  ],
  cinder: [
    'vending', 'foodcart', 'bench', 'payphone', 'atm', 'meter', 'mailbox', 'dumpster', 'trashcan',
    'foodcart', 'foodcart', 'vending', 'bench', 'atm',
  ],
  oldtown: [
    'vending', 'foodcart', 'bench', 'payphone', 'atm', 'meter', 'mailbox', 'dumpster', 'trashcan',
    'foodcart', 'foodcart', 'bench', 'mailbox', 'payphone',
  ],
  larkfield: [
    'vending', 'foodcart', 'bench', 'payphone', 'atm', 'meter', 'mailbox', 'dumpster', 'trashcan',
    'bench', 'bench', 'vending', 'atm',
  ],
};

function pickPool(pool: StreetPropKind[], v: number): StreetPropKind {
  return pool[Math.floor(v * pool.length) % pool.length];
}

function nearSpecialSite(x: number, z: number): boolean {
  for (const s of SPECIAL_SITES) {
    if (Math.hypot(x - s.doorX, z - s.doorZ) < 5.5) return true;
    if (s.exitX !== undefined && s.exitZ !== undefined && Math.hypot(x - s.exitX, z - s.exitZ) < 5.5) return true;
  }
  return false;
}

/** Deterministic street furniture placed around one city block's sidewalks. */
export function streetPropsForBlock(i: number, j: number): StreetPropDef[] {
  const b = blockBounds(i, j);
  if (b.water) return [];
  const district = cityDistrict(b.cx, b.cz);
  const pool = DISTRICT_POOLS[district];
  const roll = hash2(i, j, 6101);
  const count = roll < 0.48 ? 0 : roll < 0.92 ? 1 : 2;
  const out: StreetPropDef[] = [];
  const used: StreetPropKind[] = [];
  for (let k = 0; k < count; k++) {
    let kind = pickPool(pool, hash2(i * 7 + k * 13, j * 5 + k * 3, 6103));
    if (used.includes(kind)) {
      kind = pickPool(pool, hash2(i * 11 + k * 17, j * 3 + k * 7, 6105));
      if (used.includes(kind)) continue;
    }
    for (let attempt = 0; attempt < 3; attempt++) {
      const side = Math.floor(hash2(i + k * 5 + attempt * 11, j + k * 3 + attempt * 13, 6113) * 4) % 4;
      const t = 0.16 + hash2(i * 3 + k * 9 + attempt * 17, j * 7 + k * 5 + attempt * 11, 6121) * 0.68;
      const inset = STREET_PROP_SPECS[kind].inset + (hash2(i + k, j + attempt, 6127) - 0.5) * 0.3;
      let x: number;
      let z: number;
      let ry: number;
      if (side === 0) {
        x = lerp(b.minX + 6, b.maxX - 6, t); z = b.minZ + inset; ry = Math.PI;
      } else if (side === 1) {
        x = lerp(b.minX + 6, b.maxX - 6, t); z = b.maxZ - inset; ry = 0;
      } else if (side === 2) {
        x = b.minX + inset; z = lerp(b.minZ + 6, b.maxZ - 6, t); ry = -Math.PI / 2;
      } else {
        x = b.maxX - inset; z = lerp(b.minZ + 6, b.maxZ - 6, t); ry = Math.PI / 2;
      }
      if (nearSpecialSite(x, z)) continue;
      if (out.some((o) => Math.hypot(o.x - x, o.z - z) < 4.0)) continue;
      out.push({
        id: `${i}_${j}_${k}_${kind}`, kind, x, z, ry, district, blockI: i, blockJ: j,
      });
      used.push(kind);
      break;
    }
  }
  return out;
}

let cachedPropsByChunk: Map<string, StreetPropDef[]> | null = null;

const ANCHOR_KINDS: StreetPropKind[] = [
  'vending', 'foodcart', 'bench', 'payphone', 'atm', 'meter', 'mailbox', 'dumpster', 'trashcan',
];

function anchorPropForBlock(b: BlockBounds, i: number, j: number, kind: StreetPropKind,
  ccx: number, ccz: number, existing: StreetPropDef[]): StreetPropDef | null {
  const district = cityDistrict(b.cx, b.cz);
  const inset = STREET_PROP_SPECS[kind].inset;
  for (let attempt = 0; attempt < 6; attempt++) {
    const side = Math.floor(hash2(i * 5 + ccx * 13 + attempt * 7, j * 7 + ccz * 11 + attempt * 5, 6153) * 4) % 4;
    const t = 0.18 + hash2(i * 11 + attempt * 17, j * 13 + ccz + attempt * 3, 6157) * 0.64;
    let x: number;
    let z: number;
    let ry: number;
    if (side === 0) {
      x = lerp(b.minX + 6, b.maxX - 6, t); z = b.minZ + inset; ry = Math.PI;
    } else if (side === 1) {
      x = lerp(b.minX + 6, b.maxX - 6, t); z = b.maxZ - inset; ry = 0;
    } else if (side === 2) {
      x = b.minX + inset; z = lerp(b.minZ + 6, b.maxZ - 6, t); ry = -Math.PI / 2;
    } else {
      x = b.maxX - inset; z = lerp(b.minZ + 6, b.maxZ - 6, t); ry = Math.PI / 2;
    }
    if (nearSpecialSite(x, z)) continue;
    if (existing.some((o) => Math.hypot(o.x - x, o.z - z) < 3.5)) continue;
    return { id: `${i}_${j}_a_${kind}`, kind, x, z, ry, district, blockI: i, blockJ: j };
  }
  return null;
}

/** Street furniture belonging to one 500 m chunk (mapped like the rest of its block dressing). */
export function streetPropsForChunk(cx: number, cz: number): StreetPropDef[] {
  if (!cachedPropsByChunk) {
    cachedPropsByChunk = new Map();
    const firstBlock = new Map<string, { i: number; j: number; cx: number; cz: number }>();
    for (let i = 0; i < CITY.lines; i++) {
      for (let j = 0; j < CITY.lines; j++) {
        const b = blockBounds(i, j);
        if (b.water) continue;
        const ccx = Math.floor((b.cx + WORLD.half) / WORLD.chunk);
        const ccz = Math.floor((b.cz + WORLD.half) / WORLD.chunk);
        const key = `${ccx},${ccz}`;
        if (!firstBlock.has(key)) firstBlock.set(key, { i, j, cx: ccx, cz: ccz });
        const defs = streetPropsForBlock(i, j);
        if (!defs.length) continue;
        let list = cachedPropsByChunk.get(key);
        if (!list) { list = []; cachedPropsByChunk.set(key, list); }
        list.push(...defs);
      }
    }
    // One deterministic anchor per city chunk cycles through all nine kinds across any 3x3 chunk
    // neighbourhood, so every loaded area stocks usable street furniture of each type.
    for (const [key, bi] of firstBlock) {
      const kind = ANCHOR_KINDS[(((bi.cx + 3 * bi.cz) % 9) + 9) % 9];
      let list = cachedPropsByChunk.get(key);
      if (!list) { list = []; cachedPropsByChunk.set(key, list); }
      const b = blockBounds(bi.i, bi.j);
      const anchor = anchorPropForBlock(b, bi.i, bi.j, kind, bi.cx, bi.cz, list);
      if (anchor) list.push(anchor);
    }
  }
  return cachedPropsByChunk.get(`${cx},${cz}`) ?? [];
}

let cachedDestinations: TaxiDestination[] | null = null;

/** Safe sidewalk destinations (one per district) used by payphone taxis. */
export function taxiDestinations(): TaxiDestination[] {
  if (cachedDestinations) return cachedDestinations;
  const wanted: District[] = [
    'downtown', 'midtown', 'marisol', 'harbor', 'foundry', 'vesper', 'northgate', 'heights', 'cinder', 'oldtown', 'larkfield',
  ];
  const sums: Record<string, { x: number; z: number; n: number }> = {};
  for (let i = 0; i < CITY.lines; i++) {
    for (let j = 0; j < CITY.lines; j++) {
      const b = blockBounds(i, j);
      if (b.water) continue;
      const d = cityDistrict(b.cx, b.cz);
      let s = sums[d];
      if (!s) { s = { x: 0, z: 0, n: 0 }; sums[d] = s; }
      s.x += b.cx; s.z += b.cz; s.n++;
    }
  }
  cachedDestinations = wanted.map((d) => {
    const s = sums[d];
    const tx = s && s.n ? s.x / s.n : 0;
    const tz = s && s.n ? s.z / s.n : 0;
    let best: { i: number; j: number } | null = null;
    let bd = Infinity;
    for (let i = 0; i < CITY.lines; i++) {
      for (let j = 0; j < CITY.lines; j++) {
        const b = blockBounds(i, j);
        if (b.water || cityDistrict(b.cx, b.cz) !== d) continue;
        const dd = (b.cx - tx) ** 2 + (b.cz - tz) ** 2;
        if (dd < bd) { bd = dd; best = { i, j }; }
      }
    }
    const b = best ? blockBounds(best.i, best.j) : blockBounds(0, 0);
    return { id: d, label: districtLabel(d), x: b.minX + 2.5, z: b.minZ + 2.5 };
  });
  return cachedDestinations;
}

// ---------------------------------------------------------------------------
// Shared geometry templates and runtime props
// ---------------------------------------------------------------------------

const UNIT_BOX = new THREE.BoxGeometry(1, 1, 1);
const UNIT_CYL = new THREE.CylinderGeometry(1, 1, 1, 10);
const UNIT_SPHERE = new THREE.SphereGeometry(1, 8, 6);

const templateCache = new Map<StreetPropKind, Array<{ mat: string; geom: THREE.BufferGeometry }>>();

function pushGeom(map: Map<string, THREE.BufferGeometry[]>, mat: string, g: THREE.BufferGeometry): void {
  let arr = map.get(mat);
  if (!arr) { arr = []; map.set(mat, arr); }
  arr.push(g);
}

function buildPropTemplate(kind: StreetPropKind): Array<{ mat: string; geom: THREE.BufferGeometry }> {
  const map = new Map<string, THREE.BufferGeometry[]>();
  switch (kind) {
    case 'vending':
      pushGeom(map, 'container_red', boxBase(1.15, 1.95, 0.82, 0, 0.08, 0));
      pushGeom(map, 'dark_metal', boxBase(1.22, 0.08, 0.9, 0, 0, 0));
      pushGeom(map, 'dark_metal', boxC(0.06, 1.95, 0.86, 0.56, 1.055, 0));
      pushGeom(map, 'glass_dark', boxC(0.62, 0.95, 0.05, -0.17, 1.28, 0.43));
      pushGeom(map, 'fabric_orange', boxC(0.5, 0.13, 0.04, -0.17, 1.57, 0.4));
      pushGeom(map, 'fabric_teal', boxC(0.5, 0.13, 0.04, -0.17, 1.34, 0.4));
      pushGeom(map, 'fabric_yellow', boxC(0.5, 0.13, 0.04, -0.17, 1.11, 0.4));
      pushGeom(map, 'chrome', boxC(0.08, 0.22, 0.05, 0.3, 1.05, 0.45));
      pushGeom(map, 'black_metal', boxC(0.5, 0.13, 0.06, 0, 0.38, 0.43));
      break;
    case 'foodcart':
      pushGeom(map, 'wood_dark', boxBase(2.0, 0.95, 1.05, 0, 0.52, 0));
      pushGeom(map, 'white_trim', boxBase(2.12, 0.08, 1.16, 0, 1.47, 0));
      pushGeom(map, 'galvanized', boxBase(0.62, 0.2, 0.5, -0.55, 1.55, 0));
      pushGeom(map, 'fabric_orange', boxBase(0.16, 0.24, 0.16, 0.5, 1.55, 0.05));
      pushGeom(map, 'fabric_teal', boxBase(0.14, 0.2, 0.14, 0.72, 1.55, -0.05));
      for (const wx of [-1.0, 1.0]) {
        for (const wz of [-0.34, 0.34]) {
          pushGeom(map, 'dark_metal', cylC(0.28, 0.28, 0.14, 10, wx, 0.28, wz, 0, 0, Math.PI / 2));
        }
      }
      pushGeom(map, 'dark_metal', cylBase(0.05, 0.05, 1.45, 6, 0, 1.55, 0));
      pushGeom(map, 'awning_red', coneBase(1.55, 0.55, 10, 0, 3.0, 0));
      pushGeom(map, 'awning_cream', coneBase(0.95, 0.34, 10, 0, 3.32, 0));
      break;
    case 'bench':
      for (const z of [-0.18, 0, 0.18]) pushGeom(map, 'wood', boxC(1.9, 0.07, 0.15, 0, 0.48, z));
      pushGeom(map, 'wood', boxC(1.9, 0.13, 0.06, 0, 0.82, -0.28));
      pushGeom(map, 'wood', boxC(1.9, 0.13, 0.06, 0, 1.0, -0.3));
      for (const x of [-0.78, 0.78]) {
        pushGeom(map, 'dark_metal', boxBase(0.12, 0.46, 0.5, x, 0, 0));
        pushGeom(map, 'dark_metal', boxBase(0.08, 0.52, 0.08, x, 0.46, -0.28));
        pushGeom(map, 'dark_metal', boxC(0.08, 0.06, 0.54, x, 0.68, -0.02));
      }
      break;
    case 'payphone':
      pushGeom(map, 'dark_metal', boxBase(0.22, 1.12, 0.22, 0, 0, 0));
      pushGeom(map, 'dark_metal', boxBase(0.62, 0.88, 0.34, 0, 1.1, 0.04));
      pushGeom(map, 'dark_metal', boxBase(0.92, 0.08, 0.56, 0, 2.0, 0));
      pushGeom(map, 'black_metal', boxC(0.5, 0.64, 0.05, 0, 1.54, 0.23));
      pushGeom(map, 'chrome', boxC(0.2, 0.24, 0.04, 0.11, 1.44, 0.265));
      pushGeom(map, 'chrome', boxC(0.12, 0.1, 0.04, 0.12, 1.72, 0.265));
      pushGeom(map, 'black_metal', boxC(0.18, 0.06, 0.04, -0.11, 1.44, 0.265));
      break;
    case 'atm':
      pushGeom(map, 'dark_metal', boxBase(0.95, 1.95, 0.72, 0, 0, 0));
      pushGeom(map, 'black_metal', boxC(0.78, 1.46, 0.06, 0, 1.13, 0.37));
      pushGeom(map, 'chrome', boxC(0.36, 0.26, 0.05, 0, 1.12, 0.41));
      pushGeom(map, 'chrome', boxC(0.2, 0.05, 0.05, 0, 1.36, 0.41));
      pushGeom(map, 'black_metal', boxC(0.34, 0.07, 0.05, 0, 0.76, 0.41));
      pushGeom(map, 'container_blue', boxBase(1.05, 0.3, 0.82, 0, 1.95, 0));
      pushGeom(map, 'white_trim', boxC(0.06, 1.1, 0.04, -0.33, 1.35, 0.41));
      break;
    case 'meter':
      pushGeom(map, 'galvanized', cylBase(0.045, 0.06, 1.22, 8, 0, 0, 0));
      pushGeom(map, 'galvanized', cylBase(0.12, 0.15, 0.08, 8, 0, 0, 0));
      pushGeom(map, 'dark_metal', boxBase(0.24, 0.34, 0.2, 0, 1.2, 0));
      pushGeom(map, 'dark_metal', boxBase(0.28, 0.05, 0.24, 0, 1.54, 0));
      pushGeom(map, 'chrome', boxC(0.06, 0.08, 0.03, 0.08, 1.44, 0.11));
      break;
    case 'mailbox':
      pushGeom(map, 'dark_metal', boxBase(0.72, 0.08, 0.64, 0, 0, 0));
      pushGeom(map, 'container_blue', boxBase(0.62, 1.05, 0.56, 0, 0.1, 0));
      pushGeom(map, 'container_blue', boxBase(0.66, 0.16, 0.6, 0, 1.15, 0));
      pushGeom(map, 'white_trim', boxC(0.44, 0.1, 0.04, 0, 1.1, 0.3));
      pushGeom(map, 'dark_metal', boxC(0.56, 0.06, 0.06, 0, 0.78, 0.3));
      break;
    case 'dumpster':
      pushGeom(map, 'container_green', boxBase(2.0, 1.25, 1.15, 0, 0.2, 0));
      pushGeom(map, 'dark_metal', boxC(2.06, 0.1, 0.14, 0, 1.46, 0.58));
      pushGeom(map, 'dark_metal', boxC(2.06, 0.1, 0.14, 0, 1.46, -0.58));
      for (const sx of [-1, 1]) {
        pushGeom(map, 'dark_metal', boxC(0.12, 1.2, 0.12, sx * 0.86, 0.85, 0.58));
        pushGeom(map, 'dark_metal', boxC(0.12, 1.2, 0.12, sx * 0.86, 0.85, -0.58));
      }
      for (const wx of [-0.72, 0.72]) {
        for (const wz of [-0.42, 0.42]) {
          pushGeom(map, 'black_metal', cylC(0.14, 0.14, 0.12, 8, wx, 0.14, wz, 0, 0, Math.PI / 2));
        }
      }
      break;
    case 'trashcan':
      pushGeom(map, 'galvanized', cylBase(0.32, 0.28, 0.9, 10, 0, 0, 0));
      pushGeom(map, 'dark_metal', cylBase(0.34, 0.34, 0.07, 10, 0, 0, 0));
      pushGeom(map, 'dark_metal', cylBase(0.35, 0.35, 0.06, 10, 0, 0.88, 0));
      break;
  }
  const out: Array<{ mat: string; geom: THREE.BufferGeometry }> = [];
  for (const [mat, list] of map) {
    const merged = mergeGeoms(list);
    if (merged) out.push({ mat, geom: merged });
  }
  templateCache.set(kind, out);
  return out;
}

function getPropTemplate(kind: StreetPropKind): Array<{ mat: string; geom: THREE.BufferGeometry }> {
  return templateCache.get(kind) ?? buildPropTemplate(kind);
}

export interface StreetPropVisuals {
  indicator?: THREE.Mesh;
  screen?: THREE.Mesh;
  sign?: THREE.Mesh;
  display?: THREE.Mesh;
  lid?: THREE.Object3D;
  handset?: THREE.Object3D;
  flag?: THREE.Object3D;
  door?: THREE.Object3D;
  bag?: THREE.Object3D;
}

export interface StreetProp {
  def: StreetPropDef;
  root: THREE.Group;
  tilt: THREE.Group;
  visual: StreetPropVisuals;
  collider: AABB | null;
  colliderAdded: boolean;
  state: 'ready' | 'cooldown';
  timer: number;
  toppled: boolean;
  searched: boolean;
  occupied: boolean;
  flashT: number;
  seed: number;
  tiltState: {
    angle: number; vel: number; target: number;
    axis: 'x' | 'z'; half: number; dir: number;
    active: boolean; bounces: number;
  };
}

export function streetPropPrompt(prop: StreetProp): { prompt: string; label: string } {
  const secs = Math.max(1, Math.ceil(prop.timer));
  const kind = prop.def.kind;
  if (kind === 'bench') {
    if (prop.occupied) return { prompt: 'Stand up from the bench', label: 'STAND' };
    if (prop.state === 'cooldown') return { prompt: `Bench · recently used (${secs}s)`, label: 'WAIT' };
    return { prompt: 'Sit on the bench', label: 'SIT' };
  }
  if (prop.state === 'cooldown') {
    switch (kind) {
      case 'vending': return { prompt: `Vending machine restocking (${secs}s)`, label: 'WAIT' };
      case 'foodcart': return { prompt: `Food cart restocking (${secs}s)`, label: 'WAIT' };
      case 'payphone': return { prompt: `Payphone recharging (${secs}s)`, label: 'WAIT' };
      case 'atm': return { prompt: `ATM processing (${secs}s)`, label: 'WAIT' };
      case 'meter': return { prompt: `Parking meter ${prop.toppled ? 'smashed' : 'busy'} (${secs}s)`, label: 'WAIT' };
      case 'mailbox': return { prompt: `Mailbox ${prop.toppled ? 'smashed' : 'busy'} (${secs}s)`, label: 'WAIT' };
      case 'dumpster': return { prompt: prop.toppled ? `Dumpster knocked over (${secs}s)` : `Dumpster emptied (${secs}s)`, label: 'WAIT' };
      case 'trashcan': return { prompt: prop.toppled ? `Trash can knocked over (${secs}s)` : `Trash can emptied (${secs}s)`, label: 'WAIT' };
    }
  }
  switch (kind) {
    case 'vending': return { prompt: 'Buy snacks or a drink', label: 'BUY' };
    case 'foodcart': return { prompt: 'Order from the food cart', label: 'ORDER' };
    case 'payphone': return { prompt: 'Use payphone · call a taxi', label: 'CALL' };
    case 'atm': return { prompt: 'Use ATM', label: 'ATM' };
    case 'meter': return { prompt: 'Inspect parking meter', label: 'METER' };
    case 'mailbox': return { prompt: 'Inspect mailbox', label: 'MAIL' };
    case 'dumpster': return { prompt: 'Search dumpster', label: 'SEARCH' };
    case 'trashcan': return { prompt: 'Search trash can', label: 'SEARCH' };
  }
  return { prompt: 'Inspect', label: 'USE' };
}

export class StreetManager {
  readonly root = new THREE.Group();
  onToppleImpact: ((prop: StreetProp, strength: number) => void) | null = null;
  private chunkEntries = new Map<string, { group: THREE.Group; props: StreetProp[] }>();
  private props: StreetProp[] = [];
  private byId = new Map<string, StreetProp>();

  constructor(
    private scene: THREE.Scene,
    private mats: GameMaterials,
    private collision: CollisionWorld,
  ) {
    this.root.name = 'streetProps';
    this.scene.add(this.root);
  }

  get loadedCount(): number { return this.props.length; }
  get loadedChunkCount(): number { return this.chunkEntries.size; }

  getProp(id: string): StreetProp | null {
    return this.byId.get(id) ?? null;
  }

  getDebugState(): Record<string, unknown> {
    return {
      loaded: this.props.length,
      chunks: this.chunkEntries.size,
      props: this.props.map((p) => ({
        id: p.def.id, kind: p.def.kind, district: p.def.district,
        x: +p.def.x.toFixed(1), z: +p.def.z.toFixed(1),
        state: p.state, timer: +p.timer.toFixed(1), toppled: p.toppled, searched: p.searched,
        occupied: p.occupied, flashT: +p.flashT.toFixed(1),
      })),
    };
  }

  loadChunk(cx: number, cz: number): void {
    const key = `${cx},${cz}`;
    if (this.chunkEntries.has(key)) return;
    const defs = streetPropsForChunk(cx, cz);
    const group = new THREE.Group();
    group.name = `street_${key}`;
    const props: StreetProp[] = [];
    for (const def of defs) {
      const spec = STREET_PROP_SPECS[def.kind];
      const hit = this.collision.resolveCircle(def.x, def.z, spec.placeRadius, 0.4, 1.6);
      if (hit.hit && Math.hypot(hit.x - def.x, hit.z - def.z) > 0.25) continue;
      const prop = this.createProp(def);
      group.add(prop.root);
      props.push(prop);
      this.props.push(prop);
      this.byId.set(def.id, prop);
      this.addCollider(prop);
    }
    this.root.add(group);
    this.chunkEntries.set(key, { group, props });
  }

  unloadChunk(cx: number, cz: number): void {
    const key = `${cx},${cz}`;
    const entry = this.chunkEntries.get(key);
    if (!entry) return;
    for (const prop of entry.props) {
      this.removeCollider(prop);
      const idx = this.props.indexOf(prop);
      if (idx >= 0) this.props.splice(idx, 1);
      this.byId.delete(prop.def.id);
      entry.group.remove(prop.root);
    }
    this.root.remove(entry.group);
    this.chunkEntries.delete(key);
  }

  update(dt: number): void {
    for (const p of this.props) {
      if (p.flashT > 0) {
        p.flashT = Math.max(0, p.flashT - dt);
        if (p.flashT === 0) this.applyVisual(p);
      }
      if (p.state === 'cooldown') {
        p.timer -= dt;
        if (p.timer <= 0) this.resetProp(p);
      }
      const ts = p.tiltState;
      if (ts.active) {
        ts.vel += 12 * dt;
        ts.angle += ts.vel * dt;
        if (ts.angle >= ts.target) {
          ts.angle = ts.target;
          if (ts.bounces < 2 && Math.abs(ts.vel) > 1.6) {
            ts.vel = -ts.vel * 0.26;
            ts.bounces++;
            this.onToppleImpact?.(p, 0.45);
          } else {
            ts.vel = 0;
            ts.active = false;
            this.onToppleImpact?.(p, 1.0);
          }
        }
      } else if (Math.abs(ts.angle - ts.target) > 0.001) {
        ts.angle += (ts.target - ts.angle) * Math.min(1, dt * 6);
        if (Math.abs(ts.angle - ts.target) < 0.004) ts.angle = ts.target;
      }
      if (ts.angle > 0.001 || ts.target !== 0) {
        p.tilt.rotation.set(
          ts.axis === 'x' ? ts.angle * ts.dir : 0,
          0,
          ts.axis === 'z' ? ts.angle * ts.dir : 0,
        );
        p.tilt.position.y = Math.sin(Math.min(Math.PI / 2, Math.abs(ts.angle))) * ts.half;
      } else {
        p.tilt.rotation.set(0, 0, 0);
        p.tilt.position.y = 0;
      }
    }
  }

  nearestProp(x: number, z: number, y: number): StreetProp | null {
    let best: StreetProp | null = null;
    let bestD = Infinity;
    for (const prop of this.props) {
      if (Math.abs(y - 0.1) > 3.2) continue;
      const reach = STREET_PROP_SPECS[prop.def.kind].interact;
      const d = Math.hypot(prop.def.x - x, prop.def.z - z);
      if (d <= reach && d < bestD) { bestD = d; best = prop; }
    }
    return best;
  }

  startCooldown(prop: StreetProp, seconds: number): void {
    if (prop.state !== 'ready') return;
    prop.state = 'cooldown';
    prop.timer = seconds;
    this.applyVisual(prop);
  }

  flash(prop: StreetProp, seconds: number): void {
    prop.flashT = Math.max(prop.flashT, seconds);
    this.applyVisual(prop);
  }

  setOccupied(prop: StreetProp, occupied: boolean): void {
    prop.occupied = occupied;
    this.applyVisual(prop);
  }

  search(prop: StreetProp, seconds: number): void {
    if (prop.state !== 'ready') return;
    prop.state = 'cooldown';
    prop.timer = seconds;
    prop.searched = true;
    this.applyVisual(prop);
  }

  smash(prop: StreetProp, seconds: number): void {
    if (prop.state !== 'ready') return;
    prop.state = 'cooldown';
    prop.timer = seconds;
    prop.toppled = true;
    const ts = prop.tiltState;
    if (prop.def.kind === 'mailbox') { ts.axis = 'x'; ts.half = 0.31; ts.target = 1.3; }
    else { ts.axis = 'z'; ts.half = 0.15; ts.target = 1.42; }
    ts.dir = prop.seed < 0.5 ? 1 : -1;
    ts.angle = 0; ts.vel = 1.2; ts.bounces = 0; ts.active = true;
    this.removeCollider(prop);
    this.applyVisual(prop);
  }

  topple(prop: StreetProp, seconds: number): void {
    if (prop.state !== 'ready') return;
    prop.state = 'cooldown';
    prop.timer = seconds;
    prop.toppled = true;
    const ts = prop.tiltState;
    if (prop.def.kind === 'dumpster') { ts.axis = 'x'; ts.half = 0.58; ts.target = 1.3; }
    else { ts.axis = 'z'; ts.half = 0.32; ts.target = 1.48; }
    ts.dir = prop.seed < 0.5 ? 1 : -1;
    ts.angle = 0; ts.vel = 1.15; ts.bounces = 0; ts.active = true;
    this.removeCollider(prop);
    this.applyVisual(prop);
  }

  private resetProp(prop: StreetProp): void {
    prop.state = 'ready';
    prop.timer = 0;
    prop.toppled = false;
    prop.searched = false;
    prop.flashT = 0;
    prop.occupied = false;
    const ts = prop.tiltState;
    ts.target = 0; ts.vel = 0; ts.active = false; ts.bounces = 0;
    this.addCollider(prop);
    this.applyVisual(prop);
  }

  private addCollider(prop: StreetProp): void {
    if (prop.colliderAdded || !prop.collider) return;
    this.collision.add(prop.collider);
    prop.colliderAdded = true;
  }

  private removeCollider(prop: StreetProp): void {
    if (!prop.colliderAdded || !prop.collider) return;
    this.collision.remove(prop.collider);
    prop.colliderAdded = false;
  }

  private applyVisual(p: StreetProp): void {
    const v = p.visual;
    const ready = p.state === 'ready';
    const flashing = p.flashT > 0;
    switch (p.def.kind) {
      case 'vending':
        if (v.screen) v.screen.material = this.mats.get(ready || flashing ? 'neon_teal' : 'window_dark');
        if (v.indicator) v.indicator.material = this.mats.get(ready || flashing ? 'neon_teal' : 'neon_red');
        break;
      case 'foodcart':
        if (v.sign) v.sign.material = this.mats.get(ready ? 'neon_orange' : 'window_dark');
        if (v.indicator) v.indicator.material = this.mats.get(ready ? 'lamp_on' : 'lamp_off');
        break;
      case 'payphone':
        if (v.indicator) v.indicator.material = this.mats.get(ready ? 'neon_teal' : 'neon_red');
        if (v.handset) v.handset.rotation.z = ready ? 0 : 0.35;
        break;
      case 'atm':
        if (v.screen) v.screen.material = this.mats.get(ready || flashing ? 'neon_teal' : 'neon_orange');
        if (v.indicator) v.indicator.material = this.mats.get(ready ? 'neon_teal' : 'neon_orange');
        break;
      case 'meter':
        if (v.display) v.display.material = this.mats.get(flashing ? 'neon_teal' : ready ? 'lamp_on' : 'window_dark');
        break;
      case 'mailbox':
        if (v.door) v.door.rotation.x = p.toppled ? -1.25 : 0;
        if (v.flag) v.flag.rotation.z = flashing || p.toppled ? -0.95 : 0;
        break;
      case 'dumpster':
        if (v.lid) v.lid.rotation.x = p.toppled ? -0.5 : p.searched ? -1.15 : 0;
        if (v.bag) v.bag.visible = p.searched || p.toppled;
        break;
      case 'trashcan':
        if (v.lid) v.lid.visible = !p.searched && !p.toppled;
        if (v.bag) v.bag.visible = p.searched || p.toppled;
        break;
      case 'bench':
        if (v.indicator) v.indicator.material = this.mats.get(p.occupied ? 'neon_teal' : ready ? 'lamp_off' : 'neon_orange');
        break;
    }
  }

  private dynMesh(parent: THREE.Object3D, matKey: string, shape: 'box' | 'cyl' | 'sph',
    sx: number, sy: number, sz: number, x: number, y: number, z: number,
    ry = 0, rx = 0, rz = 0): THREE.Mesh {
    const geo = shape === 'box' ? UNIT_BOX : shape === 'cyl' ? UNIT_CYL : UNIT_SPHERE;
    const m = new THREE.Mesh(geo, this.mats.get(matKey));
    m.scale.set(sx, sy, sz);
    m.position.set(x, y, z);
    m.rotation.set(rx, ry, rz);
    m.castShadow = true;
    m.receiveShadow = false;
    parent.add(m);
    return m;
  }

  private createProp(def: StreetPropDef): StreetProp {
    const root = new THREE.Group();
    root.name = `street_${def.id}`;
    root.position.set(def.x, 0.1, def.z);
    root.rotation.y = def.ry;
    const tilt = new THREE.Group();
    root.add(tilt);
    const template = getPropTemplate(def.kind);
    for (const part of template) {
      const m = new THREE.Mesh(part.geom, this.mats.get(part.mat));
      m.castShadow = true;
      m.receiveShadow = true;
      tilt.add(m);
    }
    const visual: StreetPropVisuals = {};
    switch (def.kind) {
      case 'vending':
        visual.screen = this.dynMesh(tilt, 'lamp_on', 'box', 0.34, 0.26, 0.05, 0.27, 1.3, 0.45);
        visual.indicator = this.dynMesh(tilt, 'neon_teal', 'box', 0.88, 0.08, 0.05, 0, 1.96, 0.44);
        break;
      case 'foodcart':
        visual.sign = this.dynMesh(tilt, 'neon_orange', 'box', 0.9, 0.22, 0.06, 0, 1.95, 0.56);
        visual.indicator = this.dynMesh(tilt, 'lamp_on', 'box', 0.24, 0.12, 0.24, 0.62, 1.58, -0.15);
        break;
      case 'payphone':
        visual.handset = this.dynMesh(tilt, 'black_metal', 'box', 0.1, 0.38, 0.12, -0.2, 1.52, 0.28);
        visual.indicator = this.dynMesh(tilt, 'neon_teal', 'box', 0.18, 0.08, 0.05, 0, 1.84, 0.27);
        break;
      case 'atm':
        visual.screen = this.dynMesh(tilt, 'lamp_on', 'box', 0.52, 0.34, 0.05, 0, 1.6, 0.41);
        visual.indicator = this.dynMesh(tilt, 'neon_teal', 'box', 0.7, 0.08, 0.05, 0, 2.1, 0.42);
        break;
      case 'meter':
        visual.display = this.dynMesh(tilt, 'lamp_on', 'box', 0.17, 0.1, 0.04, 0, 1.38, 0.11);
        break;
      case 'mailbox': {
        const door = new THREE.Group();
        door.position.set(0, 1.02, 0.31);
        tilt.add(door);
        this.dynMesh(door, 'dark_metal', 'box', 0.5, 0.52, 0.05, 0, -0.26, 0);
        visual.door = door;
        visual.flag = this.dynMesh(tilt, 'neon_red', 'box', 0.04, 0.3, 0.14, 0.35, 1.08, 0.02);
        break;
      }
      case 'dumpster': {
        const lid = new THREE.Group();
        lid.position.set(0, 1.48, -0.58);
        tilt.add(lid);
        this.dynMesh(lid, 'dark_metal', 'box', 2.05, 0.1, 1.2, 0, 0.05, 0.58);
        visual.lid = lid;
        const bag = new THREE.Group();
        bag.visible = false;
        tilt.add(bag);
        this.dynMesh(bag, 'fabric_dark', 'sph', 0.42, 0.35, 0.42, -0.35, 1.5, 0.1);
        this.dynMesh(bag, 'fabric_grey', 'sph', 0.36, 0.3, 0.36, 0.3, 1.47, -0.15);
        this.dynMesh(bag, 'fabric_black', 'sph', 0.3, 0.26, 0.3, 0, 1.52, 0.25);
        visual.bag = bag;
        break;
      }
      case 'trashcan': {
        visual.lid = this.dynMesh(tilt, 'dark_metal', 'cyl', 0.36, 0.07, 0.36, 0, 1.0, 0);
        const bag = this.dynMesh(tilt, 'fabric_dark', 'sph', 0.26, 0.22, 0.26, 0, 0.96, 0);
        bag.visible = false;
        visual.bag = bag;
        break;
      }
      case 'bench':
        visual.indicator = this.dynMesh(tilt, 'lamp_off', 'box', 0.07, 0.05, 0.14, 0.78, 0.74, -0.02);
        break;
    }
    const spec = STREET_PROP_SPECS[def.kind];
    const c = Math.abs(Math.cos(def.ry));
    const s = Math.abs(Math.sin(def.ry));
    const hx = (spec.footW * c + spec.footD * s) / 2;
    const hz = (spec.footW * s + spec.footD * c) / 2;
    const collider: AABB = {
      minX: def.x - hx, maxX: def.x + hx, minZ: def.z - hz, maxZ: def.z + hz,
      minY: 0.1, maxY: 0.1 + spec.height, kind: 'street',
    };
    const prop: StreetProp = {
      def, root, tilt, visual, collider, colliderAdded: false,
      state: 'ready', timer: 0, toppled: false, searched: false, occupied: false, flashT: 0,
      seed: hash2(def.blockI * 31 + def.x, def.blockJ * 17 + def.z, 6199),
      tiltState: { angle: 0, vel: 0, target: 0, axis: 'x', half: 0.3, dir: 1, active: false, bounces: 0 },
    };
    this.applyVisual(prop);
    return prop;
  }
}
