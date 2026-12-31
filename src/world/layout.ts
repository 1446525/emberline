// City grid geometry, water checks, special sites and points of interest.
import { CITY, HARBOR, BRIDGE, LAKE, WORLD } from '../config';

export interface Bounds { minX: number; maxX: number; minZ: number; maxZ: number }

export function cityXLine(k: number): number {
  return CITY.x0 + k * CITY.step;
}

export function cityZLine(k: number): number {
  return CITY.z0 + k * CITY.step;
}

// Half width of a city grid road. axis 'x' = road running north-south at an x line,
// axis 'z' = road running east-west at a z line.
export function cityRoadHalf(k: number, axis: 'x' | 'z'): number {
  if (axis === 'x' && k === CITY.lines) return CITY.highwayHalf; // Frontier Highway
  if (axis === 'z' && k === 0) return CITY.highwayHalf; // Northern Highway
  if (k % CITY.avenueEvery === 0) return CITY.avenueHalf;
  return CITY.streetHalf;
}

export function isAvenueLine(k: number): boolean {
  return k % CITY.avenueEvery === 0;
}

export function inHarborWater(x: number, z: number): boolean {
  return x >= HARBOR.minX && x <= HARBOR.maxX && z >= HARBOR.minZ && z <= HARBOR.maxZ;
}

export function inCityBounds(x: number, z: number): boolean {
  return x >= CITY.minX && x <= CITY.maxX && z >= CITY.minZ && z <= CITY.maxZ;
}

export function cityNodeExists(i: number, j: number): boolean {
  if (i < 0 || j < 0 || i > CITY.lines || j > CITY.lines) return false;
  const x = cityXLine(i);
  const z = cityZLine(j);
  // Nodes inside the bay water are removed. The quay boulevard at z = 6420 (j = 45) stays.
  if (inHarborWater(x, z)) return false;
  if (inHarborWater(x - 14, z) && inHarborWater(x + 14, z)) return false;
  return true;
}

export interface BlockBounds {
  i: number;
  j: number;
  cx: number;
  cz: number;
  minX: number;
  maxX: number;
  minZ: number;
  maxZ: number;
  lotMinX: number;
  lotMaxX: number;
  lotMinZ: number;
  lotMaxZ: number;
  water: boolean;
}

export const SIDEWALK_W = 5;

export function blockBounds(i: number, j: number): BlockBounds {
  const xl = cityXLine(i);
  const xr = cityXLine(i + 1);
  const zt = cityZLine(j);
  const zb = cityZLine(j + 1);
  const minX = xl + cityRoadHalf(i, 'x');
  const maxX = xr - cityRoadHalf(i + 1, 'x');
  const minZ = zt + cityRoadHalf(j, 'z');
  const maxZ = zb - cityRoadHalf(j + 1, 'z');
  const cx = (minX + maxX) / 2;
  const cz = (minZ + maxZ) / 2;
  return {
    i, j, cx, cz, minX, maxX, minZ, maxZ,
    lotMinX: minX + SIDEWALK_W,
    lotMaxX: maxX - SIDEWALK_W,
    lotMinZ: minZ + SIDEWALK_W,
    lotMaxZ: maxZ - SIDEWALK_W,
    water: inHarborWater(cx, cz),
  };
}

export function bayBridgeProjection(x: number, z: number): { along: number; lateral: number; length: number } {
  const dx = BRIDGE.bx - BRIDGE.ax;
  const dz = BRIDGE.bz - BRIDGE.az;
  const length = Math.hypot(dx, dz);
  const ux = dx / length;
  const uz = dz / length;
  const px = x - BRIDGE.ax;
  const pz = z - BRIDGE.az;
  const along = px * ux + pz * uz;
  const lateral = px * -uz + pz * ux;
  return { along, lateral, length };
}

export function lakeDistance(x: number, z: number): number {
  return Math.hypot(x - LAKE.x, z - LAKE.z);
}

export function worldToChunk(x: number, z: number): { cx: number; cz: number } {
  return {
    cx: Math.floor((x + WORLD.half) / WORLD.chunk),
    cz: Math.floor((z + WORLD.half) / WORLD.chunk),
  };
}

export function chunkKey(cx: number, cz: number): string {
  return `${cx},${cz}`;
}

export interface SpecialSite {
  id: string;
  blockI: number;
  blockJ: number;
  name: string;
  kind: 'safehouse' | 'armory' | 'diner' | 'garage' | 'precinct' | 'tower';
  // Footprint (world meters)
  minX: number;
  maxX: number;
  minZ: number;
  maxZ: number;
  height: number;
  // Door position on the ground and the outward normal direction (dx, dz)
  doorX: number;
  doorZ: number;
  doorNX: number;
  doorNZ: number;
  interiorId?: string;
  exitX?: number;
  exitZ?: number;
  signColor?: string;
  style?: string;
}

// Compute sites from block bounds so the buildings always line up with sidewalks.
function bsite(id: string, i: number, j: number, name: string, kind: SpecialSite['kind'],
  fx0: number, fx1: number, fz0: number, fz1: number, height: number,
  doorSide: 'n' | 's' | 'e' | 'w', doorOffset: number,
  interiorId?: string, signColor?: string, style?: string): SpecialSite {
  const b = blockBounds(i, j);
  const lw = b.lotMaxX - b.lotMinX;
  const ld = b.lotMaxZ - b.lotMinZ;
  const minX = b.lotMinX + fx0 * lw;
  const maxX = b.lotMinX + fx1 * lw;
  const minZ = b.lotMinZ + fz0 * ld;
  const maxZ = b.lotMinZ + fz1 * ld;
  let doorX = (minX + maxX) / 2;
  let doorZ = minZ;
  let doorNX = 0;
  let doorNZ = -1;
  if (doorSide === 'n') {
    doorZ = minZ; doorNX = 0; doorNZ = -1; doorX = minX + doorOffset * (maxX - minX);
    // exit stands on the sidewalk just outside the door
  } else if (doorSide === 's') {
    doorZ = maxZ; doorNX = 0; doorNZ = 1; doorX = minX + doorOffset * (maxX - minX);
  } else if (doorSide === 'e') {
    doorX = maxX; doorNX = 1; doorNZ = 0; doorZ = minZ + doorOffset * (maxZ - minZ);
  } else {
    doorX = minX; doorNX = -1; doorNZ = 0; doorZ = minZ + doorOffset * (maxZ - minZ);
  }
  const exitX = doorX + doorNX * 2.2;
  const exitZ = doorZ + doorNZ * 2.2;
  return {
    id, blockI: i, blockJ: j, name, kind, minX, maxX, minZ, maxZ, height,
    doorX, doorZ, doorNX, doorNZ, interiorId, exitX, exitZ, signColor, style,
  };
}

export const SPECIAL_SITES: SpecialSite[] = [
  // Rhea's apartment, Little Marisol, block (38,22) west side, door faces the north street.
  bsite('safehouse', 38, 22, "Rhea's Apartment", 'safehouse', 0.05, 0.5, 0.06, 0.52, 13.5, 'n', 0.45, 'safehouse', '#ff9d3c', 'brownstone'),
  // Ironworks Armory, block north of the apartment, door faces north.
  bsite('armory', 38, 21, 'Ironworks Armory', 'armory', 0.06, 0.56, 0.06, 0.5, 12.5, 'n', 0.5, 'armory', '#ffb347', 'brick_red'),
  // Harborlight Diner on the harbor waterfront, door faces south toward Docklands Blvd and the bay.
  bsite('dinerHarbor', 12, 44, 'Harborlight Diner', 'diner', 0.16, 0.66, 0.38, 0.97, 8.5, 's', 0.5, 'dinerHarbor', '#ffcf6b', 'stucco'),
  // Calloway Auto, block (39,22), big roll-up bay and a pedestrian door facing north.
  bsite('garage', 39, 22, 'Calloway Auto', 'garage', 0.08, 0.86, 0.1, 0.62, 10.5, 'n', 0.22, 'garage', '#4bd6c8', 'metal'),
  // Caligo PD 3rd Precinct, block (27,21), door faces north.
  bsite('precinct', 27, 21, 'Caligo PD — 3rd Precinct', 'precinct', 0.1, 0.8, 0.08, 0.6, 16.5, 'n', 0.5, 'precinct', '#7bd3ff', 'deco_stone'),
  // Caligo Spire landmark tower, block (19,23), door faces north toward Ember Avenue.
  bsite('spire', 19, 23, 'Caligo Spire', 'tower', 0.2, 0.8, 0.16, 0.8, 278, 'n', 0.5, undefined, '#ffb347', 'glass_dark'),
  // Rustwater Diner in the desert town (computed by hand; not a city block).
  {
    id: 'dinerRustwater', blockI: -1, blockJ: -1, name: 'Rustwater Diner', kind: 'diner',
    minX: 3248, maxX: 3312, minZ: 1256, maxZ: 1310, height: 5.4,
    doorX: 3284, doorZ: 1310, doorNX: 0.2, doorNZ: 0.98, interiorId: 'dinerRustwater',
    exitX: 3285, exitZ: 1313.5, signColor: '#ff8a3c', style: 'adobe',
  },
];

export function specialSiteAtBlock(i: number, j: number): SpecialSite | undefined {
  return SPECIAL_SITES.find((s) => s.blockI === i && s.blockJ === j);
}

export function specialSiteById(id: string): SpecialSite {
  const s = SPECIAL_SITES.find((x) => x.id === id);
  if (!s) throw new Error(`Unknown special site ${id}`);
  return s;
}

// Useful, reachable world points.
export const POI = {
  safehouseDoor: { x: SPECIAL_SITES[0].doorX, z: SPECIAL_SITES[0].doorZ, exitX: SPECIAL_SITES[0].exitX!, exitZ: SPECIAL_SITES[0].exitZ! },
  armoryDoor: { x: SPECIAL_SITES[1].doorX, z: SPECIAL_SITES[1].doorZ, exitX: SPECIAL_SITES[1].exitX!, exitZ: SPECIAL_SITES[1].exitZ! },
  dinerDoor: { x: SPECIAL_SITES[2].doorX, z: SPECIAL_SITES[2].doorZ, exitX: SPECIAL_SITES[2].exitX!, exitZ: SPECIAL_SITES[2].exitZ! },
  garageDoor: { x: SPECIAL_SITES[3].doorX, z: SPECIAL_SITES[3].doorZ, exitX: SPECIAL_SITES[3].exitX!, exitZ: SPECIAL_SITES[3].exitZ! },
  garageService: { x: -56, z: 2362 },
  precinctDoor: { x: SPECIAL_SITES[4].doorX, z: SPECIAL_SITES[4].doorZ, exitX: SPECIAL_SITES[4].exitX!, exitZ: SPECIAL_SITES[4].exitZ! },
  spireDoor: { x: SPECIAL_SITES[5].doorX, z: SPECIAL_SITES[5].doorZ, exitX: SPECIAL_SITES[5].exitX!, exitZ: SPECIAL_SITES[5].exitZ! },
  rustwaterDinerDoor: { x: 3284, z: 1310, exitX: 3285, exitZ: 1314.5 },
  // Road / lot markers used by missions and activities
  // Vanta Logistics yard frontage sits on 33rd Street in Foundry Row (open roadway).
  vantaYard: { x: -6420, z: 4308 },
  vantaDock: { x: -6395, z: 4312 },
  courierVan: { x: -6410, z: 4311, heading: -Math.PI / 2 },
  pier4: { x: -5620, z: 6418 },
  harborBoatPier: { x: -5220, z: 6452 },
  harborBoatStart: { x: -5228.5, z: 6490, heading: 0 },
  harborBoatTarget: { x: -4820, z: 6780 },
  harborBarge: { x: -4785, z: 6786 },
  lakeBoatStart: { x: -669, z: -2624, heading: Math.PI },
  rustwaterCenter: { x: 3300, z: 1360 },
  airstripPickup: { x: 4645, z: 800, heading: Math.PI / 2 },
  refineryDrop: { x: 4585, z: 2500 },
  overlook: { x: -1500, z: -4300 },
  pinehaven: { x: 900, z: -2500 },
  hospital: { x: -312, z: -268 },
  riverVista: { x: -480, z: 1200 },
} as const;

export interface CollectibleDef {
  id: string;
  name: string;
  hint: string;
  x: number;
  z: number;
  y?: number;
  inside?: boolean;
}

export const COLLECTIBLES: CollectibleDef[] = [
  { id: 'ember-01', name: 'Ember Cache: Marisol Alley', hint: 'Behind the apartment block in Little Marisol', x: -170, z: 2515 },
  { id: 'ember-02', name: 'Ember Cache: Spire Plaza', hint: 'At the foot of the Caligo Spire', x: -3639, z: 2565 },
  { id: 'ember-03', name: 'Ember Cache: Pier 4', hint: 'At the far end of the long harbor pier', x: -5620, z: 6516, y: 0.42 },
  { id: 'ember-04', name: 'Ember Cache: Sable Bridge', hint: 'On the great orange bridge over Lake Sable', x: -900, z: -3000, y: 5.0 },
  { id: 'ember-05', name: 'Ember Cache: Timberline Church', hint: 'Beside the Pinehaven chapel', x: 705, z: -2648 },
  { id: 'ember-06', name: 'Ember Cache: Old Mill Overlook', hint: 'At the end of Old Mill Road', x: -1490, z: -4294 },
  { id: 'ember-07', name: 'Ember Cache: Rustwater Water Tower', hint: 'Under the Rustwater water tower', x: 3410, z: 1630 },
  { id: 'ember-08', name: 'Ember Cache: Airstrip Hangar', hint: 'Behind the hangar at the desert airstrip', x: 4672, z: 756 },
  { id: 'ember-09', name: 'Ember Cache: Refinery Gate', hint: 'Inside the old refinery perimeter', x: 4600, z: 2690 },
  { id: 'ember-10', name: 'Ember Cache: Mesa Shadow', hint: 'At the foot of a desert mesa', x: 3940, z: 3340 },
];

export function clampToWorld(x: number, z: number, margin = 40): { x: number; z: number } {
  const lim = WORLD.half - margin;
  return { x: Math.max(-lim, Math.min(lim, x)), z: Math.max(-lim, Math.min(lim, z)) };
}
