// Analytic terrain height, water, bridges, tunnels and region helpers.
// The same functions drive terrain meshes, physics and population.
import { AIRSTRIP, BRIDGE, CITY, FARMS, HARBOR, LAKE, PIERS, PINEHAVEN, REFINERY, RUSTWATER, TUNNEL, WORLD } from '../config';
import { fbm, lerp, smoothstep } from '../core/rng';
import { bayBridgeProjection, inHarborWater } from './layout';

export const WATER_LEVEL = -0.6;

function rectDist(x: number, z: number, minX: number, maxX: number, minZ: number, maxZ: number): number {
  const dx = Math.max(minX - x, 0, x - maxX);
  const dz = Math.max(minZ - z, 0, z - maxZ);
  return Math.hypot(dx, dz);
}

function blendRect(h: number, target: number, x: number, z: number, minX: number, maxX: number, minZ: number, maxZ: number, blend: number): number {
  const d = rectDist(x, z, minX, maxX, minZ, maxZ);
  if (d >= blend) return h;
  const f = 1 - smoothstep(0, blend, d);
  return lerp(h, target, f);
}

function desertBase(x: number, z: number): number {
  let h = 0.35 + 1.3 * fbm(x * 0.0017 + 2.3, z * 0.0017 + 9.1, 4, 31);
  h += 0.55 * fbm(x * 0.006 + 1.1, z * 0.006 + 4.2, 3, 77);
  // Rolling hills near the eastern and southern rim.
  const east = smoothstep(WORLD.half - 520, WORLD.half - 40, x);
  const south = smoothstep(WORLD.half - 520, WORLD.half - 20, z);
  h += east * east * (16 + 22 * fbm(x * 0.0015, z * 0.0015, 3, 121));
  h += south * south * (12 + 16 * fbm(x * 0.0016 + 5, z * 0.0016 + 2, 3, 131));
  // Rustwater town, airstrip and refinery sit on near-flat ground.
  const rwX0 = RUSTWATER.xs[0] - 80, rwX1 = RUSTWATER.xs[RUSTWATER.xs.length - 1] + 80;
  const rwZ0 = RUSTWATER.zs[0] - 80, rwZ1 = RUSTWATER.zs[RUSTWATER.zs.length - 1] + 80;
  h = blendRect(h, RUSTWATER_ZONE_Y, x, z, rwX0, rwX1, rwZ0, rwZ1, 130);
  h = blendRect(h, AIRSTRIP.y, x, z, AIRSTRIP.minX - 30, AIRSTRIP.maxX + 30, AIRSTRIP.minZ - 30, AIRSTRIP.maxZ + 30, 90);
  h = blendRect(h, REFINERY.y, x, z, REFINERY.minX - 30, REFINERY.maxX + 30, REFINERY.minZ - 30, REFINERY.maxZ + 30, 90);
  // A ridge pierced by the Frontier Tunnel.
  const zMask = smoothstep(2310, 2395, z) * (1 - smoothstep(2685, 2770, z));
  if (zMask > 0.001) {
    const dx = Math.abs(x - TUNNEL.x);
    const ridge = smoothstep(TUNNEL.halfW, 115, dx);
    h += ridge * zMask * (42 + 7 * fbm(x * 0.02, z * 0.02, 2, 9));
  }
  return h;
}

const RUSTWATER_ZONE_Y = 0.15;
const PINEHAVEN_ZONE_Y = 3.2;

function countrysideBase(x: number, z: number): number {
  let h = 5.5 + 9.5 * fbm(x * 0.00085 + 3.1, z * 0.00085 + 7.7, 4, 211);
  h += 3.8 * fbm(x * 0.0032 + 1.7, z * 0.0032 + 2.2, 3, 223);
  // Northern mountains and the north-west ridges.
  const north = smoothstep(-WORLD.half + 1420, -WORLD.half + 80, z);
  const mNoise = 0.45 + 0.55 * fbm(x * 0.0011 + 4.0, z * 0.0011 + 1.3, 4, 241);
  h += north * north * (58 + 96 * mNoise);
  const westRidge = smoothstep(-WORLD.half + 750, -WORLD.half + 20, x) * smoothstep(-WORLD.half + 2250, -WORLD.half + 700, z);
  h += westRidge * (32 + 46 * fbm(x * 0.0016, z * 0.0016, 3, 251));
  // Pinehaven town plateau.
  const px0 = PINEHAVEN.xs[0] - 50, px1 = PINEHAVEN.xs[PINEHAVEN.xs.length - 1] + 50;
  const pz0 = PINEHAVEN.zs[0] - 50, pz1 = PINEHAVEN.zs[PINEHAVEN.zs.length - 1] + 50;
  h = blendRect(h, PINEHAVEN_ZONE_Y, x, z, px0, px1, pz0, pz1, 130);
  // Farms sit on gentle flats.
  for (const f of FARMS) {
    h = blendRect(h, f.height, x, z, f.x - f.w / 2 - 24, f.x + f.w / 2 + 24, f.z - f.d / 2 - 24, f.z + f.d / 2 + 24, 95);
  }
  // Lake Sable: gentle shores with the lakebed well below the water plane.
  const d = Math.hypot(x - LAKE.x, z - LAKE.z);
  if (d < 820) {
    const nearShore = 1 - smoothstep(600, 820, d);
    h = lerp(h, 1.0, nearShore * 0.92);
    const dep = 1 - smoothstep(430, 560, d);
    h = lerp(h, -4.6, dep);
  }
  // Flatten the terrain around both ends of the Sable Bridge.
  const dA = Math.hypot(x - BRIDGE.ax, z - BRIDGE.az);
  const dB = Math.hypot(x - BRIDGE.bx, z - BRIDGE.bz);
  const endBlend = Math.max(1 - smoothstep(0, 115, dA), 1 - smoothstep(0, 115, dB));
  if (endBlend > 0) h = lerp(h, BRIDGE.y, endBlend * 0.96);
  return h;
}

export function regionAt(x: number, z: number): 'city' | 'countryside' | 'desert' {
  if (x > CITY.maxX && z >= CITY.minZ) return 'desert';
  if (z < CITY.minZ) return 'countryside';
  if (x >= CITY.minX && x <= CITY.maxX && z >= CITY.minZ && z <= CITY.maxZ) return 'city';
  if (x > CITY.maxX) return 'desert';
  return 'countryside';
}

export function terrainHeight(x: number, z: number): number {
  // Outside the 14 km x 14 km region, the ocean floor drops away.
  if (x < -WORLD.half - 30 || x > WORLD.half + 30 || z < -WORLD.half - 30 || z > WORLD.half + 30) {
    return -5;
  }
  if (inHarborWater(x, z)) return HARBOR.floorY;
  if (regionAt(x, z) === 'city') return 0;
  if (regionAt(x, z) === 'desert') {
    // The tunnel lane itself is cut flat through the ridge.
    if (Math.abs(x - TUNNEL.x) < TUNNEL.halfW + 2 && z > TUNNEL.minZ - 10 && z < TUNNEL.maxZ + 10) {
      return 0;
    }
    return desertBase(x, z);
  }
  return countrysideBase(x, z);
}

export function terrainNormal(x: number, z: number, eps = 1.2): { nx: number; ny: number; nz: number } {
  const hL = terrainHeight(x - eps, z);
  const hR = terrainHeight(x + eps, z);
  const hD = terrainHeight(x, z - eps);
  const hU = terrainHeight(x, z + eps);
  const nx = hL - hR;
  const nz = hD - hU;
  const ny = 2 * eps;
  const len = Math.hypot(nx, ny, nz) || 1;
  return { nx: nx / len, ny: ny / len, nz: nz / len };
}

export interface PierHit {
  x: number;
  z: number;
  y: number;
  endZ: number;
}

export function pierAt(x: number, z: number, margin = 0): PierHit | null {
  for (const p of PIERS) {
    const z0 = p.z0 ?? HARBOR.minZ;
    const z1 = z0 + p.length;
    if (Math.abs(x - p.x) <= p.width / 2 + margin && z >= z0 - margin && z <= z1 + margin) {
      return { x: p.x, z: p.z0 ?? HARBOR.minZ, y: p.y, endZ: z1 };
    }
  }
  return null;
}

// Returns true when the location is over the deck of the Sable Bridge.
export function onSableBridge(x: number, z: number, margin = 0): boolean {
  const b = bayBridgeProjection(x, z);
  return b.along >= -6 - margin && b.along <= b.length + 6 + margin && Math.abs(b.lateral) <= BRIDGE.width / 2 + margin;
}

// The drivable road surface height. For bridge-aware entity grounding use groundHeightAt().
export function roadSurfaceHeight(x: number, z: number): number {
  if (onSableBridge(x, z, 0)) return BRIDGE.y;
  return terrainHeight(x, z);
}

// Height of the walkable/drivable surface for an entity.
// entityY lets entities under the bridge (boats, swimmers) stay on the water.
export function groundHeightAt(x: number, z: number, entityY = 999): number {
  const b = bayBridgeProjection(x, z);
  if (Math.abs(b.lateral) <= BRIDGE.width / 2 + 0.5 && b.along >= -8 && b.along <= b.length + 8) {
    if (entityY > BRIDGE.y - 1.4) return BRIDGE.y;
  }
  const pier = pierAt(x, z, 0);
  if (pier && entityY > pier.y - 1.1 && entityY < BRIDGE.y - 1.2) return pier.y;
  return terrainHeight(x, z);
}

export function isUnderwaterGround(x: number, z: number): boolean {
  return terrainHeight(x, z) < WATER_LEVEL - 1.2;
}

export function waterDepthAt(x: number, z: number): number {
  return WATER_LEVEL - terrainHeight(x, z);
}

// Used by vehicles to choose surface grip and spray effects.
export function surfaceTypeAt(x: number, z: number): 'asphalt' | 'dirt' | 'grass' | 'sand' | 'water' | 'bridge' {
  if (onSableBridge(x, z, 0)) return 'bridge';
  if (terrainHeight(x, z) < WATER_LEVEL - 0.2) return 'water';
  const r = regionAt(x, z);
  if (r === 'desert') return 'sand';
  if (r === 'countryside') return 'grass';
  return 'asphalt';
}
