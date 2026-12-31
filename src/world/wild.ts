// Countryside and desert builder: terrain meshes, rural roads, towns, farms,
// the Sable Bridge, Frontier Tunnel, piers, airstrip, refinery and vegetation.
import * as THREE from 'three';
import {
  AIRSTRIP, BRIDGE, CITY, FARMS, HARBOR, LAKE, PIERS, PINEHAVEN, REFINERY, RUSTWATER, TUNNEL, WORLD,
  type TownDef,
} from '../config';
import { fbm, hash2, lerp, clamp, smoothstep } from '../core/rng';
import { COLLECTIBLES, POI, worldToChunk, bayBridgeProjection } from './layout';
import { FACADE_INFO } from './textures';
import type { GameMaterials } from './materials';
import type { ChunkBuildContext, Lod } from './chunkTypes';
import type { GeoBucket } from './geometry';
import type { RoadEdge } from './roads';
import { ROADS } from './roads';
import { regionAt, terrainHeight, terrainNormal } from './terrain';
import {
  boxBase, boxC, cylBase, facadeFaces, flatMark, gableRoofGeom, icoC, planeTop, pyramidRoofGeom, quadVert, rockGeom, stripQuad,
} from './geometry';
import { neonMat, signMat } from './signs';

const BASE = 0.06;

function chunkMin(c: number): number { return -WORLD.half + c * WORLD.chunk; }
function chunkMid(c: number): number { return chunkMin(c) + WORLD.chunk / 2; }

// ---------------------------------------------------------------------------
// Oriented beam helper (used for bridge cables, rails, struts)
// ---------------------------------------------------------------------------

const _dir = new THREE.Vector3();
const _zAxis = new THREE.Vector3(0, 0, 1);
const _q = new THREE.Quaternion();
const _m = new THREE.Matrix4();

function beam(b: GeoBucket, key: string, x1: number, y1: number, z1: number, x2: number, y2: number, z2: number,
  w: number, h: number, mats: GameMaterials): void {
  const dx = x2 - x1, dy = y2 - y1, dz = z2 - z1;
  const len = Math.hypot(dx, dy, dz);
  if (len < 0.05) return;
  _dir.set(dx / len, dy / len, dz / len);
  _q.setFromUnitVectors(_zAxis, _dir);
  const g = new THREE.BoxGeometry(w, h, len).toNonIndexed();
  g.translate(0, 0, len / 2);
  _m.makeRotationFromQuaternion(_q);
  _m.setPosition(x1, y1, z1);
  g.applyMatrix4(_m);
  b.add(key, g, mats);
}

// ---------------------------------------------------------------------------
// Terrain
// ---------------------------------------------------------------------------

function terrainColorAt(x: number, z: number, h: number, out: THREE.Color): void {
  const region = regionAt(x, z);
  const n = terrainNormal(x, z, 2);
  const slope = clamp((0.93 - n.ny) / 0.28, 0, 1);
  const v = fbm(x * 0.0026 + 5.1, z * 0.0026 + 2.7, 3, 703);
  const v2 = fbm(x * 0.011 + 1.3, z * 0.011 + 8.4, 2, 709);
  if (x >= HARBOR.minX && x <= HARBOR.maxX && z >= HARBOR.minZ && z <= HARBOR.maxZ) {
    // Vertex colours feed a linear-space material, so authored sRGB values are converted before use.
    out.setRGB(0.2, 0.22, 0.2).convertSRGBToLinear();
    return;
  }
  if (region === 'city') {
    out.setRGB(0.42 + v2 * 0.05, 0.4 + v2 * 0.04, 0.36 + v2 * 0.04).convertSRGBToLinear();
    return;
  }
  if (region === 'countryside') {
    // Grass, dry meadow, forest floor, rock on steep slopes, snow on peaks.
    const grassA = new THREE.Color(0.32, 0.44, 0.23);
    const grassB = new THREE.Color(0.52, 0.56, 0.3);
    const dry = new THREE.Color(0.58, 0.53, 0.36);
    const c = grassA.clone().lerp(grassB, clamp(v * 1.15 + v2 * 0.25 - 0.1, 0, 1));
    const dryMix = clamp((v2 - 0.52) * 2.2 + (fbm(x * 0.0007, z * 0.0007, 2, 771) - 0.5), 0, 0.6);
    c.lerp(dry, dryMix);
    // Lake shore sand
    const lakeD = Math.hypot(x - LAKE.x, z - LAKE.z);
    if (lakeD < 640) {
      const shore = 1 - smoothstep(540, 640, lakeD);
      c.lerp(new THREE.Color(0.68, 0.6, 0.44), shore * 0.75);
    }
    // Rock at higher ground
    const rockMix = clamp(slope * 1.1 + smoothstep(64, 120, h) * 0.75, 0, 1);
    c.lerp(new THREE.Color(0.48, 0.45, 0.41), rockMix);
    // Snow caps
    const snow = smoothstep(132, 178, h) * (1 - slope * 0.6);
    c.lerp(new THREE.Color(0.86, 0.89, 0.92), clamp(snow, 0, 1));
    out.copy(c).convertSRGBToLinear();
    return;
  }
  // Desert
  const sandA = new THREE.Color(0.69, 0.51, 0.33);
  const sandB = new THREE.Color(0.79, 0.62, 0.42);
  const red = new THREE.Color(0.63, 0.39, 0.27);
  const c = sandA.clone().lerp(sandB, clamp(v * 1.3 + v2 * 0.3 - 0.15, 0, 1));
  c.lerp(red, clamp((fbm(x * 0.0011 + 3.3, z * 0.0011 + 9.7, 3, 733) - 0.52) * 2.6, 0, 0.65));
  const rockMix = clamp(slope * 1.25, 0, 1);
  c.lerp(new THREE.Color(0.55, 0.37, 0.27), rockMix);
  out.copy(c).convertSRGBToLinear();
}

function buildTerrainMesh(ctx: ChunkBuildContext, lod: Lod): void {
  const minX = chunkMin(ctx.cx), minZ = chunkMin(ctx.cz);
  const SEG = 25; // 20 m cells
  const geo = new THREE.PlaneGeometry(WORLD.chunk, WORLD.chunk, SEG, SEG);
  geo.rotateX(-Math.PI / 2);
  geo.translate(minX + WORLD.chunk / 2, 0, minZ + WORLD.chunk / 2);
  const pos = geo.attributes.position as THREE.BufferAttribute;
  const uv = geo.attributes.uv as THREE.BufferAttribute;
  const col = new Float32Array(pos.count * 3);
  const c = new THREE.Color();
  for (let i = 0; i < pos.count; i++) {
    const x = pos.getX(i), z = pos.getZ(i);
    const h = terrainHeight(x, z);
    pos.setY(i, h - 0.03);
    uv.setXY(i, x / 22, z / 22);
    terrainColorAt(x, z, h, c);
    col[i * 3] = c.r; col[i * 3 + 1] = c.g; col[i * 3 + 2] = c.b;
  }
  geo.setAttribute('color', new THREE.BufferAttribute(col, 3));
  geo.computeVertexNormals();
  const nonIdx = geo.toNonIndexed();
  geo.dispose();
  ctx.bucket(lod).add('ground', nonIdx, ctx.mats);
}

// ---------------------------------------------------------------------------
// Wild road strip rendering
// ---------------------------------------------------------------------------

function isWildEdge(e: RoadEdge): boolean {
  if (e.bridge) return false;
  if (e.kind === 'rural' || e.kind === 'dirt' || e.kind === 'town' || e.kind === 'bridge') return true;
  const na = ROADS.nodes[e.a];
  const nb = ROADS.nodes[e.b];
  return na.cityI === undefined || nb.cityI === undefined;
}

let wildEdges: RoadEdge[] | null = null;

function getWildEdges(): RoadEdge[] {
  if (!wildEdges) wildEdges = ROADS.edges.filter(isWildEdge);
  return wildEdges;
}

function roadMatFor(e: RoadEdge): 'asphalt' | 'dirt_road' {
  if (e.width <= 8.6) return 'dirt_road';
  return 'asphalt';
}

function buildWildRoads(ctx: ChunkBuildContext, lod: Lod): void {
  const b = ctx.bucket(lod);
  const mats = ctx.mats;
  const minX = chunkMin(ctx.cx), minZ = chunkMin(ctx.cz);
  const maxX = minX + WORLD.chunk, maxZ = minZ + WORLD.chunk;
  const high = lod === 'high';
  for (const e of getWildEdges()) {
    const pts = e.points;
    if (pts.length < 2) continue;
    const key = roadMatFor(e);
    // Quick reject by bounding box.
    let bx0 = Infinity, bx1 = -Infinity, bz0 = Infinity, bz1 = -Infinity;
    for (const p of pts) { if (p.x < bx0) bx0 = p.x; if (p.x > bx1) bx1 = p.x; if (p.z < bz0) bz0 = p.z; if (p.z > bz1) bz1 = p.z; }
    if (bx1 < minX - 20 || bx0 > maxX + 20 || bz1 < minZ - 20 || bz0 > maxZ + 20) continue;
    const half = e.width / 2;
    for (let i = 1; i < pts.length; i++) {
      const p = pts[i - 1], q = pts[i];
      const segLen = Math.hypot(q.x - p.x, q.z - p.z);
      if (segLen < 0.01) continue;
      const steps = Math.max(1, Math.ceil(segLen / 10));
      for (let s = 0; s < steps; s++) {
        const t0 = s / steps, t1 = (s + 1) / steps;
        const ax = lerp(p.x, q.x, t0), az = lerp(p.z, q.z, t0);
        const cx = lerp(p.x, q.x, t1), cz = lerp(p.z, q.z, t1);
        const mx = (ax + cx) / 2, mz = (az + cz) / 2;
        if (mx < minX || mx >= maxX || mz < minZ || mz >= maxZ) continue;
        const ya = (e.tunnel ? 0.05 : terrainHeight(ax, az)) + BASE;
        const yb = (e.tunnel ? 0.05 : terrainHeight(cx, cz)) + BASE;
        b.add(key, stripQuad(ax, az, cx, cz, e.width, ya, yb), mats);
        // Dashed centre line for paved roads
        if (high && key === 'asphalt' && (s % 2 === 0)) {
          const dx = cx - ax, dz = cz - az;
          const len = Math.hypot(dx, dz) || 1;
          const s0 = 0.12, s1 = 0.62;
          const lx0 = ax + dx * s0, lz0 = az + dz * s0, lx1 = ax + dx * s1, lz1 = az + dz * s1;
          const ly0 = lerp(ya, yb, s0) + 0.035, ly1 = lerp(ya, yb, s1) + 0.035;
          if (e.width >= 22) {
            const nx = -dz / len, nz = dx / len;
            for (const off of [-0.22, 0.22]) {
              b.add('marking_yellow', stripQuad(lx0 + nx * off, lz0 + nz * off, lx1 + nx * off, lz1 + nz * off, 0.16, ly0, ly1), mats);
            }
          } else {
            b.add('marking_yellow', stripQuad(lx0, lz0, lx1, lz1, 0.15, ly0, ly1), mats);
          }
        }
        void half;
      }
    }
  }
}

// ---------------------------------------------------------------------------
// Sable Bridge (suspension bridge over Lake Sable)
// ---------------------------------------------------------------------------

function buildBridge(ctx: ChunkBuildContext, lod: Lod): void {
  const b = ctx.bucket(lod);
  const mats = ctx.mats;
  const minX = chunkMin(ctx.cx), minZ = chunkMin(ctx.cz);
  const maxX = minX + WORLD.chunk, maxZ = minZ + WORLD.chunk;
  const dx = BRIDGE.bx - BRIDGE.ax;
  const dz = BRIDGE.bz - BRIDGE.az;
  const L = Math.hypot(dx, dz);
  const ux = dx / L, uz = dz / L;
  const nx = -uz, nz = ux;
  const pos = (along: number, lat: number) => ({ x: BRIDGE.ax + ux * along + nx * lat, z: BRIDGE.az + uz * along + nz * lat });
  const ry = Math.atan2(ux, uz);
  const inChunk = (x: number, z: number, pad = 0) => x >= minX - pad && x < maxX + pad && z >= minZ - pad && z < maxZ + pad;
  void ry;

  const a1 = L * 0.22, a2 = L * 0.78;
  const towerTop = 41;
  const cableY = (along: number): number => {
    if (along <= a1) {
      const s = clamp(along / a1, 0, 1);
      return lerp(9.0, towerTop, s) - 2.2 * Math.sin(Math.PI * s);
    }
    if (along >= a2) {
      const s = clamp((along - a2) / (L - a2), 0, 1);
      return lerp(towerTop, 9.0, s) - 2.2 * Math.sin(Math.PI * s);
    }
    const t = (along - a1) / (a2 - a1);
    return towerTop - 25.5 * (1 - (2 * t - 1) ** 2);
  };

  const STEP = 20;
  for (let a = 0; a < L; a += STEP) {
    const e = Math.min(L, a + STEP);
    const m = pos((a + e) / 2, 0);
    if (!inChunk(m.x, m.z)) continue;
    const p0 = pos(a, 0), p1 = pos(e, 0);
    const left0 = pos(a, -8.75), left1 = pos(e, -8.75);
    const right0 = pos(a, 8.75), right1 = pos(e, 8.75);

    // Deck and lane markings
    b.add('asphalt', stripQuad(p0.x, p0.z, p1.x, p1.z, BRIDGE.width, BRIDGE.y - 0.04, BRIDGE.y - 0.04), mats);
    b.add('marking_yellow', stripQuad(p0.x + nx * -0.22, p0.z + nz * -0.22, p1.x + nx * -0.22, p1.z + nz * -0.22, 0.16, BRIDGE.y + 0.012, BRIDGE.y + 0.012), mats);
    b.add('marking_yellow', stripQuad(p0.x + nx * 0.22, p0.z + nz * 0.22, p1.x + nx * 0.22, p1.z + nz * 0.22, 0.16, BRIDGE.y + 0.012, BRIDGE.y + 0.012), mats);
    for (const off of [-4.4, 4.4]) {
      const q0 = pos(a + 4, off), q1 = pos(a + 10, off);
      b.add('marking_white', flatMark(q0.x, q0.z, q1.x, q1.z, 0.14, BRIDGE.y + 0.014), mats);
      const r0 = pos(e - 10, off), r1 = pos(e - 4, off);
      b.add('marking_white', flatMark(r0.x, r0.z, r1.x, r1.z, 0.14, BRIDGE.y + 0.014), mats);
    }
    // Curbs and railings
    for (const side of [-1, 1]) {
      const l0 = side < 0 ? left0 : right0, l1 = side < 0 ? left1 : right1;
      beam(b, 'concrete', l0.x, BRIDGE.y + 0.14, l0.z, l1.x, BRIDGE.y + 0.14, l1.z, 0.55, 0.34, mats);
      beam(b, 'awning_orange', l0.x, BRIDGE.y + 1.28, l0.z, l1.x, BRIDGE.y + 1.28, l1.z, 0.14, 0.14, mats);
      for (let k = 0; k < 5; k++) {
        const along = a + (k / 4) * (e - a);
        const q = pos(along, side * 8.75);
        beam(b, 'awning_orange', q.x, BRIDGE.y + 0.3, q.z, q.x, BRIDGE.y + 1.28, q.z, 0.1, 0.1, mats);
      }
    }
    // Main suspension cables
    for (const side of [-1, 1]) {
      const c0 = pos(a, side * 9.35), c1 = pos(e, side * 9.35);
      beam(b, 'awning_orange', c0.x, cableY(a), c0.z, c1.x, cableY(e), c1.z, 0.36, 0.36, mats);
      // Vertical suspender at mid part
      const q = pos(a + STEP / 2, side * 8.95);
      const cy = cableY(a + STEP / 2);
      if (cy > BRIDGE.y + 8.2) beam(b, 'galvanized', q.x, BRIDGE.y + 1.3, q.z, q.x, cy, q.z, 0.09, 0.09, mats);
    }
  }

  // Towers
  for (const ta of [a1, a2]) {
    const c = pos(ta, 0);
    if (!inChunk(c.x, c.z)) continue;
    for (const side of [-1, 1]) {
      const t = pos(ta, side * 9.8);
      b.add('awning_orange', boxBase(3.2, towerTop + 6, 3.2, t.x, -6, t.z, ry), mats);
      b.add('white_trim', boxBase(3.5, 1.0, 3.5, t.x, BRIDGE.y - 0.2, t.z, ry), mats);
      b.add('red_beacon', boxBase(0.7, 0.7, 0.7, t.x, towerTop - 0.6, t.z), mats);
      ctx.addCollider(t.x - 2.4, t.z - 2.4, t.x + 2.4, t.z + 2.4, -2, towerTop, 'bridge');
    }
    for (const by of [BRIDGE.y + 9, BRIDGE.y + 27, towerTop + 1.4]) {
      const l = pos(ta, -11.4), r = pos(ta, 11.4);
      beam(b, 'awning_orange', l.x, by, l.z, r.x, by, r.z, 1.9, 1.3, mats);
    }
  }
  // Anchor blocks at both ends
  for (const [aa, inPos] of [[0, -4], [L, 4]] as Array<[number, number]>) {
    for (const side of [-1, 1]) {
      const q = pos(aa + inPos, side * 9.6);
      if (!inChunk(q.x, q.z)) continue;
      b.add('concrete', boxBase(5.5, 7.5, 5.5, q.x, BRIDGE.y - 1.0, q.z, ry), mats);
    }
  }
  // Bridge lamps
  for (let i = 0; i < 20; i++) {
    const along = 35 + i * ((L - 70) / 19);
    const side = i % 2 === 0 ? 1 : -1;
    const q = pos(along, side * 8.1);
    if (!inChunk(q.x, q.z)) continue;
    b.add('lamp_pole', cylBase(0.09, 0.15, 5.2, 6, q.x, BRIDGE.y, q.z), mats);
    const hx = q.x - nx * side * 0.9, hz = q.z - nz * side * 0.9;
    beam(b, 'lamp_pole', q.x, BRIDGE.y + 5.1, q.z, hx, BRIDGE.y + 5.35, hz, 0.1, 0.1, mats);
    b.add('lamp_on', boxC(0.5, 0.16, 0.4, hx, BRIDGE.y + 5.3, hz, ry), mats);
    ctx.addLamp(hx, BRIDGE.y + 5.1, hz, 0xffd9a8);
  }
}

// ---------------------------------------------------------------------------
// Frontier Tunnel
// ---------------------------------------------------------------------------

function buildTunnelFull(ctx: ChunkBuildContext, lod: Lod): void {
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  const x = TUNNEL.x;
  const z0 = TUNNEL.minZ - 6, z1 = TUNNEL.maxZ + 6;
  const len = z1 - z0, zc = (z0 + z1) / 2;
  const halfRoad = 30;
  // Roof slab
  b.add('concrete_dark', boxBase(halfRoad * 2 + 12, 2.6, len, x, 7.0, zc), m);
  b.add('concrete', boxBase(halfRoad * 2 + 14, 0.5, len + 1, x, 9.6, zc), m);
  // Side walls and colliders
  for (const side of [-1, 1]) {
    const wx = x + side * (halfRoad + 2);
    b.add('concrete', boxBase(4, 9.6, len, wx, -0.4, zc), m);
    b.add('concrete_dark', boxBase(0.4, 3.0, len, x + side * (halfRoad - 0.1), 0.0, zc), m);
    ctx.addCollider(wx - 2, z0, wx + 2, z1, 0, 10, 'tunnel');
  }
  // Bright wall stripe + ceiling lights
  for (const side of [-1, 1]) {
    b.add('white_trim', boxBase(0.12, 0.5, len - 4, x + side * (halfRoad - 0.05), 0.95, zc), m);
  }
  const lightGeoms: THREE.BufferGeometry[] = [];
  for (let z = z0 + 14; z < z1 - 8; z += 14) {
    b.add('lamp_on', boxBase(5.2, 0.16, 0.9, x, 6.88, z), m);
    b.add('lamp_on', boxBase(5.2, 0.16, 0.9, x - 18, 6.88, z + 4), m);
    b.add('lamp_on', boxBase(5.2, 0.16, 0.9, x + 18, 6.88, z + 4), m);
    void lightGeoms;
  }
  for (let k = 0; k < 7; k++) {
    ctx.addLamp(x, 6.5, z0 + 30 + k * ((len - 60) / 6), 0xffe2b8);
  }
  // Portals
  for (const [zp, sgn] of [[TUNNEL.minZ, -1], [TUNNEL.maxZ, 1]] as Array<[number, number]>) {
    const pz = zp - sgn * 3;
    // Pylons and lintel
    for (const side of [-1, 1]) {
      b.add('concrete', boxBase(9, 12.5, 4, x + side * (halfRoad + 5), -0.3, pz), m);
      b.add('concrete_dark', boxBase(10, 1.0, 5, x + side * (halfRoad + 5), 12.2, pz), m);
    }
    b.add('concrete', boxBase(halfRoad * 2 + 20, 4.4, 4.4, x, 8.3, pz), m);
    b.add('concrete_dark', boxBase(halfRoad * 2 + 22, 0.7, 5.2, x, 12.4, pz), m);
    const neon = sideStrip(x - halfRoad - 1, 8.6, pz + sgn * 2.3, 30, sgn);
    ctx.high?.addMat(neonMat('#ff9b3d'), neon);
    if (ctx.high) {
      const g = quadVert(22, 2.6, x, 10.5, pz + sgn * 2.45, sgn > 0 ? 0 : Math.PI);
      ctx.high.addExtra({ geom: g, mat: signMat('FRONTIER TUNNEL', { fg: '#fff1da', accent: '#ff9b3d', sub: 'PORT CALIGO — RUSTWATER' }), castShadow: false, receiveShadow: false });
    }
    // Wing walls
    for (const side of [-1, 1]) {
      b.add('concrete', boxBase(8, 5.0, 6, x + side * (halfRoad + 12), 0, pz + sgn * 2), m);
    }
  }
  void lod;
}

function sideStrip(x: number, y: number, z: number, len: number, sgn: number): THREE.BufferGeometry {
  // Horizontal neon strip along the tunnel portal facing out
  const g = new THREE.BoxGeometry(len, 0.28, 0.35).toNonIndexed();
  g.translate(x + len / 2, y, z + sgn * 0.0);
  return g;
}

// ---------------------------------------------------------------------------
// Piers
// ---------------------------------------------------------------------------

function buildPiersForChunk(ctx: ChunkBuildContext, lod: Lod): void {
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  for (const p of PIERS) {
    const z0 = p.z0 ?? HARBOR.minZ;
    const z1 = z0 + p.length;
    const lake = p.z0 !== undefined;
    const ch = worldToChunk(p.x, (z0 + z1) / 2);
    if (ch.cx !== ctx.cx || ch.cz !== ctx.cz) continue;
    // Quick reject: pier must intersect this chunk
    if (p.x + p.width / 2 < chunkMin(ctx.cx) || p.x - p.width / 2 > chunkMin(ctx.cx) + WORLD.chunk) continue;
    if (z1 < chunkMin(ctx.cz) || z0 > chunkMin(ctx.cz) + WORLD.chunk) continue;
    const deckMat = lake ? 'wood_light' : 'concrete';
    b.add(deckMat, boxBase(p.width, 0.3, p.length, p.x, p.y - 0.3, z0 + p.length / 2), m);
    if (lake) {
      for (let z = z0 + 2; z < z1; z += 4) {
        b.add('wood_dark', boxBase(p.width, 0.03, 0.09, p.x, p.y, z), m);
      }
    }
    b.add(lake ? 'wood' : 'curb', boxBase(p.width, 0.2, 0.3, p.x, p.y - 0.02, z1 - 0.15), m);
    b.add(lake ? 'wood' : 'curb', boxBase(p.width, 0.2, 0.3, p.x, p.y - 0.02, z0 + 0.15), m);
    // Pilings
    const floor = lake ? terrainHeight(p.x, (z0 + z1) / 2) : HARBOR.floorY;
    for (let z = z0 + 3; z < z1; z += 9.5) {
      for (const sx of [-1, 1]) {
        const px = p.x + sx * (p.width / 2 - 0.6);
        b.add('wood_dark', cylBase(0.26, 0.32, p.y - floor, 7, px, floor, z), m);
        b.add('wood_dark', cylBase(0.2, 0.24, 1.4, 6, px, p.y - 0.2, z), m);
      }
    }
    // Lamp posts
    let k = 0;
    for (let z = z0 + 10; z < z1 - 4; z += 24) {
      const sx = k % 2 === 0 ? 1 : -1;
      const lx = p.x + sx * (p.width / 2 - 0.5);
      b.add('lamp_pole', cylBase(0.08, 0.13, 4.6, 6, lx, p.y, z), m);
      const hx = lx - sx * 0.8;
      beam(b, 'lamp_pole', lx, p.y + 4.55, z, hx, p.y + 4.8, z, 0.09, 0.09, m);
      b.add('lamp_on', boxBase(0.45, 0.14, 0.45, hx, p.y + 4.7, z), m);
      ctx.addLamp(hx, p.y + 4.5, z, 0xffd6a0);
      k++;
    }
    // Bollards along the edges
    for (let z = z0 + 5; z < z1 - 2; z += 11) {
      for (const sx of [-1, 1]) {
        b.add('dark_metal', cylBase(0.16, 0.18, 0.75, 7, p.x + sx * (p.width / 2 - 0.45), p.y, z), m);
      }
    }
    // Crane / cargo on the big harbor piers (high detail)
    if (!lake && lod === 'high' && p.length > 85) {
      b.add('rust_metal', boxBase(2.4, 2.2, 3.2, p.x - p.width * 0.24, p.y, z1 - 15), m);
      b.add('galvanized', boxBase(2.0, 1.7, 2.6, p.x - p.width * 0.24, p.y, z1 - 22), m);
      b.add('awning_orange', boxBase(2.6, 0.35, 1.2, p.x - p.width * 0.24, p.y + 2.25, z1 - 15.2), m);
    }
  }
}

// ---------------------------------------------------------------------------
// Towns (Pinehaven and Rustwater)
// ---------------------------------------------------------------------------

type TownId = 'pine' | 'rust';
interface TownBlock {
  town: TownId; ix: number; iz: number; minX: number; maxX: number; minZ: number; maxZ: number;
  kind: 'normal' | 'chapel' | 'diner' | 'watertower'; ground: number;
}

let townBlocksByChunk: Map<string, TownBlock[]> | null = null;

function townDef(t: TownId): TownDef { return t === 'pine' ? PINEHAVEN : RUSTWATER; }

function ensureTownBlocks(): Map<string, TownBlock[]> {
  if (townBlocksByChunk) return townBlocksByChunk;
  townBlocksByChunk = new Map();
  for (const town of ['pine', 'rust'] as TownId[]) {
    const d = townDef(town);
    const xHalf = (ix: number) => d.roadHalf;
    const zHalf = (iz: number) => (d.zs[iz] === d.mainZ ? d.mainHalf : d.roadHalf);
    for (let ix = 0; ix < d.xs.length - 1; ix++) {
      for (let iz = 0; iz < d.zs.length - 1; iz++) {
        const minX = d.xs[ix] + xHalf(ix), maxX = d.xs[ix + 1] - xHalf(ix + 1);
        const minZ = d.zs[iz] + zHalf(iz), maxZ = d.zs[iz + 1] - zHalf(iz + 1);
        const cx = (minX + maxX) / 2, cz = (minZ + maxZ) / 2;
        let kind: TownBlock['kind'] = 'normal';
        if (town === 'pine' && ix === 0 && iz === 0) kind = 'chapel';
        if (town === 'rust' && ix === 2 && iz === 1) kind = 'diner';
        if (town === 'rust' && ix === 3 && iz === 4) kind = 'watertower';
        const block: TownBlock = { town, ix, iz, minX, maxX, minZ, maxZ, kind, ground: terrainHeight(cx, cz) + 0.05 };
        const ch = worldToChunk(cx, cz);
        const key = `${ch.cx},${ch.cz}`;
        const arr = townBlocksByChunk.get(key);
        if (arr) arr.push(block); else townBlocksByChunk.set(key, [block]);
      }
    }
  }
  return townBlocksByChunk;
}

function addTownBuilding(ctx: ChunkBuildContext, lod: Lod, x: number, z: number, w: number, d: number, h: number,
  style: string, ground: number, front: 0 | 1 | 2 | 3, opts: { roof?: 'flat' | 'gable' | 'pyramid'; roofMat?: string; rise?: number; awning?: string; sign?: { text: string; sub?: string; accent?: string; width?: number; height?: number }; storefront?: boolean; details?: boolean } = {}): void {
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  const st = FACADE_INFO[style] ? style : 'stucco';
  const info = FACADE_INFO[st];
  const { sides, top } = facadeFaces(w, h, d, x, ground, z, info.tileW, info.tileH, 6);
  b.add(`facade_${st}`, sides, m);
  const roof = opts.roof ?? 'flat';
  const topY = ground + h;
  if (roof === 'flat') b.add('roof', top, m);
  else if (roof === 'gable') {
    const rise = opts.rise ?? Math.min(w, d) * 0.26;
    const gm = opts.roofMat ?? 'roof_metal';
    if (w >= d) b.add(gm, gableRoofGeom(w, d, rise, x, topY, z, 0, 0.55), m);
    else b.add(gm, gableRoofGeom(d, w, rise, x, topY, z, Math.PI / 2, 0.55), m);
  } else {
    b.add(opts.roofMat ?? 'roof_tile', pyramidRoofGeom(w, d, opts.rise ?? Math.min(w, d) * 0.24, x, topY, z, 0.6), m);
  }
  ctx.addCollider(x - w / 2, z - d / 2, x + w / 2, z + d / 2, ground, topY + 3, 'building');

  if (lod !== 'high' || opts.details === false) return;
  // Front wall helper
  let px = x, pz = z, nx = 0, nz = 1, ry = 0, span = w;
  if (front === 0) { pz = z - d / 2; nx = 0; nz = -1; ry = Math.PI; span = w; }
  else if (front === 2) { px = x - w / 2; nx = -1; nz = 0; ry = -Math.PI / 2; span = d; }
  else if (front === 3) { px = x + w / 2; nx = 1; nz = 0; ry = Math.PI / 2; span = d; }
  const horiz = front === 0 || front === 1;
  if (roof === 'flat') {
    b.add('concrete_dark', boxC(w + 0.15, 0.5, 0.32, x, topY + 0.25, z - d / 2 + 0.16), m);
    b.add('concrete_dark', boxC(w + 0.15, 0.5, 0.32, x, topY + 0.25, z + d / 2 - 0.16), m);
    if (w > 9) b.add('galvanized', boxBase(2.2, 1.1, 1.8, x + w * 0.2, topY, z), m);
  }
  if (opts.storefront) {
    const gw = Math.min(span * 0.5, 5.2);
    if (horiz) {
      b.add('glass_dark', boxC(gw, 2.1, 0.12, px + nx * 0.08, ground + 1.9, pz + nz * 0.08), m);
      b.add('lamp_on', boxC(gw * 0.9, 0.14, 0.08, px + nx * 0.14, ground + 3.02, pz + nz * 0.14), m);
    } else {
      b.add('glass_dark', boxC(0.12, 2.1, gw, px + nx * 0.08, ground + 1.9, pz + nz * 0.08), m);
      b.add('lamp_on', boxC(0.08, 0.14, gw * 0.9, px + nx * 0.14, ground + 3.02, pz + nz * 0.14), m);
    }
  }
  if (opts.awning) {
    const aw = Math.min(span * 0.66, 7.5), ad = 1.5;
    const cxA = px + nx * (ad / 2 + 0.05), czA = pz + nz * (ad / 2 + 0.05);
    if (horiz) {
      b.add(opts.awning, boxC(aw, 0.2, ad, cxA, ground + 3.3, czA), m);
      b.add(opts.awning, boxC(aw, 0.38, 0.1, cxA, ground + 3.08, czA + nz * (ad / 2 - 0.04)), m);
    } else {
      b.add(opts.awning, boxC(ad, 0.2, aw, cxA, ground + 3.3, czA), m);
      b.add(opts.awning, boxC(0.1, 0.38, aw, cxA + nx * (ad / 2 - 0.04), ground + 3.08, czA), m);
    }
  }
  // Door
  b.add('dark_metal', boxC(1.5, 2.35, 0.14, px + nx * 0.1, ground + 1.18, pz + nz * 0.1, ry), m);
  b.add('chrome', boxC(0.07, 0.3, 0.08, px + nx * 0.2 + Math.cos(ry) * 0.48, ground + 1.15, pz + nz * 0.2 - Math.sin(ry) * 0.48, ry), m);
  if (opts.sign && ctx.high && ctx.signsUsed < 6) {
    const sw = Math.min(opts.sign.width ?? 0, span * 0.7);
    ctx.high.addExtra({
      geom: quadVert(sw, opts.sign.height ?? 0.95, px + nx * 0.17, ground + h * 0.62 + 0.2, pz + nz * 0.17, ry),
      mat: signMat(opts.sign.text, { fg: '#fff1dc', accent: opts.sign.accent ?? '#ffb347', sub: opts.sign.sub }),
      castShadow: false, receiveShadow: false,
    });
    ctx.signsUsed++;
  }
}

// opts.sign needs optional width/height; declare via helper type above (TS structural typing allows extra fields through a const).

function addTownTree(ctx: ChunkBuildContext, lod: Lod, x: number, z: number, ground: number, scale: number, seed: number, kind: 'pine' | 'broad' | 'palm' | 'shrub'): void {
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  if (kind === 'shrub') {
    b.add(seed % 2 === 0 ? 'dry_shrub' : 'shrub', icoC(0.7 * scale, 0, x, ground + 0.5 * scale, z, 1.15, 0.78, 1.15, seed), m);
    return;
  }
  if (kind === 'palm') {
    const th = 5.5 * scale;
    b.add('palm_trunk', cylBase(0.18 * scale, 0.3 * scale, th, 6, x, ground, z), m);
    const n = lod === 'high' ? 8 : 5;
    for (let i = 0; i < n; i++) {
      const a = (i / n) * Math.PI * 2 + seed * 0.3;
      const cx = Math.cos(a), cz = Math.sin(a);
      const frond = new THREE.BoxGeometry(0.75 * scale, 0.05, 3.2 * scale).toNonIndexed();
      frond.translate(0, 0, 1.5 * scale);
      frond.rotateX(0.42);
      frond.rotateY(a);
      frond.translate(x, ground + th, z);
      b.add('leaf_palm', frond, m);
      void cx; void cz;
    }
    ctx.addCollider(x - 0.35 * scale, z - 0.35 * scale, x + 0.35 * scale, z + 0.35 * scale, ground, ground + th, 'tree');
    return;
  }
  if (kind === 'pine') {
    const th = (2.2 + hash2(Math.round(x * 3), Math.round(z * 3), seed) * 1.6) * scale;
    const leaf = seed % 2 === 0 ? 'leaf_pine_a' : 'leaf_pine_b';
    b.add('trunk', cylBase(0.16 * scale, 0.3 * scale, th, 6, x, ground, z), m);
    if (lod === 'high') {
      const tiers = 3;
      for (let t = 0; t < tiers; t++) {
        const r = (2.1 - t * 0.52) * scale, hh = (3.2 - t * 0.35) * scale;
        b.add(leaf, new THREE.ConeGeometry(r, hh, 7).toNonIndexed().translate(x, ground + th + hh / 2 + t * 1.55 * scale, z), m);
      }
    } else {
      b.add(leaf, new THREE.ConeGeometry(2.4 * scale, 6.4 * scale, 6).toNonIndexed().translate(x, ground + th + 2.8 * scale, z), m);
    }
    ctx.addCollider(x - 0.36 * scale, z - 0.36 * scale, x + 0.36 * scale, z + 0.36 * scale, ground, ground + th + 3, 'tree');
    return;
  }
  // Broadleaf
  const th = (2.6 + hash2(Math.round(x * 3), Math.round(z * 3), seed) * 1.4) * scale;
  const leaf = seed % 2 === 0 ? 'leaf_broad_a' : 'leaf_broad_b';
  b.add('trunk', cylBase(0.22 * scale, 0.34 * scale, th, 6, x, ground, z), m);
  if (lod === 'high') {
    b.add(leaf, icoC(2.0 * scale, 0, x, ground + th + 1.6 * scale, z, 1.0, 0.85, 1.0, seed * 0.4), m);
    b.add(leaf, icoC(1.35 * scale, 0, x + 0.9 * scale, ground + th + 2.4 * scale, z - 0.4 * scale, 1.0, 0.85, 1.0), m);
    b.add(leaf, icoC(1.25 * scale, 0, x - 0.85 * scale, ground + th + 2.1 * scale, z + 0.6 * scale, 1.0, 0.85, 1.0), m);
  } else {
    b.add(leaf, icoC(2.2 * scale, 0, x, ground + th + 1.8 * scale, z, 1.0, 0.9, 1.0), m);
  }
  ctx.addCollider(x - 0.4 * scale, z - 0.4 * scale, x + 0.4 * scale, z + 0.4 * scale, ground, ground + th + 2.5, 'tree');
}

const PINE_SHOPS = [
  ['GENERAL STORE', 'PINEHAVEN', '#8be09b'], ['TIMBER & TACK', 'HARDWARE', '#ffb347'], ['THE PINES CAFE', 'PIE • COFFEE', '#ffcf6b'],
];
const RUST_SHOPS = [
  ["SOL'S DINER", 'HOME COOKING', '#ff8a3c'], ['RUSTWATER TRADING POST', 'SUPPLIES • FUEL', '#ffb347'], ['MOTEL RUSTWATER', 'VACANCY', '#4bd6c8'],
  ["RAY'S REPAIR", 'TIRES • TOWING', '#ffcf6b'],
];

function shopAt(town: TownId, seed: number): { text: string; sub: string; accent: string; width: number; height: number } {
  const list = town === 'pine' ? PINE_SHOPS : RUST_SHOPS;
  const e = list[Math.floor(hash2(seed, 7, 313) * list.length) % list.length];
  return { text: e[0], sub: e[1], accent: e[2], width: 4.6, height: 1.05 };
}

function buildTownBlock(ctx: ChunkBuildContext, blk: TownBlock, lod: Lod): void {
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  const pine = blk.town === 'pine';
  const g = blk.ground;
  const W = blk.maxX - blk.minX, D = blk.maxZ - blk.minZ;
  const cx = (blk.minX + blk.maxX) / 2, cz = (blk.minZ + blk.maxZ) / 2;
  // Base ground
  const baseKey = blk.kind === 'diner' || blk.kind === 'watertower' ? (pine ? 'parking_concrete' : 'sand_lot') : pine ? 'sidewalk' : 'parking_concrete';
  b.add(baseKey, planeTop(W + 1, D + 1, cx, g, cz, 5, 5), m);

  if (blk.kind === 'chapel') {
    const bx = 696, bz = -2668, bw = 13, bd = 17, bh = 5.2;
    addTownBuilding(ctx, lod, bx, bz, bw, bd, bh, 'house_cream', g, 1, {
      roof: 'gable', roofMat: 'roof_tile', rise: 4.6, details: false,
    });
    b.add('roof_tile', gableRoofGeom(bw, bd, 4.6, bx, g + bh, bz, 0, 0.7), m);
    // Steeple
    b.add('white_trim', boxBase(3.4, 9.6, 3.4, bx, g, bz + bd / 2 + 1.2), m);
    b.add('roof_metal', pyramidRoofGeom(3.4, 3.4, 5.2, bx, g + 9.6, bz + bd / 2 + 1.2, 0.35), m);
    b.add('dark_metal', boxBase(1.6, 2.4, 0.2, bx, g + 10.2, bz + bd / 2 + 2.95), m);
    ctx.addCollider(bx - 1.8, bz + bd / 2 - 0.6, bx + 1.8, bz + bd / 2 + 3.0, g, g + 14, 'building');
    if (lod === 'high') {
      // Tall arched windows on the south face
      for (let k = 0; k < 3; k++) {
        b.add('window_dark', boxC(1.3, 2.8, 0.14, bx - 4 + k * 4, g + 2.6, bz + bd / 2 + 0.08), m);
      }
      b.add('dark_metal', boxC(1.6, 2.5, 0.16, bx, g + 1.25, bz + bd / 2 + 0.1), m);
      // Gravestones east of the chapel
      for (let k = 0; k < 9; k++) {
        const gx = 707 + (k % 3) * 2.4, gz = -2670 + Math.floor(k / 3) * 3.0;
        if (Math.hypot(gx - 705, gz + 2648) < 2.6) continue;
        b.add('concrete', boxBase(0.62, 0.92, 0.16, gx, g, gz, (hash2(k, 3, 41) - 0.5) * 0.3), m);
      }
      // Wooden fence around the yard
      for (let k = 0; k < 12; k++) {
        const fx = blk.minX + 3 + k * (W - 6) / 11;
        b.add('wood_dark', boxBase(0.14, 1.25, 0.14, fx, g, blk.minZ + 2.5), m);
        if (k % 4 === 0) b.add('wood_dark', boxBase(0.16, 1.25, 0.16, blk.maxX - 2.5, g, blk.minZ + 3 + k * (D - 6) / 11), m);
      }
      ctx.high?.addExtra({
        geom: quadVert(7.5, 1.25, bx, g + 6.8, bz + bd / 2 + 0.4, 0),
        mat: signMat('TIMBERLINE CHAPEL', { fg: '#fff2dc', accent: '#ffcf6b', sub: 'EST. 1889' }), castShadow: false, receiveShadow: false,
      });
      ctx.signsUsed++;
    }
    addTownTree(ctx, lod, 724, -2670, g, 0.95, 411, 'pine');
    addTownTree(ctx, lod, 684, -2648, g, 0.8, 412, 'pine');
    return;
  }

  if (blk.kind === 'diner') {
    // Rustwater Diner (footprint from special site)
    const dx0 = 3248, dx1 = 3312, dz0 = 1256, dz1 = 1310;
    const dw = dx1 - dx0, dd = dz1 - dz0;
    const bx = (dx0 + dx1) / 2, bz = (dz0 + dz1) / 2, bh = 5.4;
    const info = FACADE_INFO['stucco'];
    const { sides, top } = facadeFaces(dw, bh, dd, bx, g, bz, info.tileW, info.tileH, 6);
    b.add('facade_stucco', sides, m);
    b.add('roof', top, m);
    ctx.addCollider(dx0, dz0, dx1, dz1, g, g + bh + 2, 'building');
    if (lod === 'high') {
      // Storefront glazing and awning on the south face
      b.add('glass_dark', boxC(dw * 0.8, 2.3, 0.14, bx, g + 2.0, dz1 + 0.08), m);
      b.add('lamp_on', boxC(dw * 0.76, 0.16, 0.08, bx, g + 3.18, dz1 + 0.16), m);
      b.add('chrome', boxC(dw + 0.3, 0.24, 0.24, bx, g + bh - 0.2, dz1 + 0.12), m);
      b.add('awning_orange', boxC(dw * 0.72, 0.22, 1.9, bx, g + 3.6, dz1 + 1.0), m);
      b.add('awning_orange', boxC(dw * 0.72, 0.42, 0.1, bx, g + 3.36, dz1 + 1.92), m);
      for (const sx of [-1, 1]) {
        b.add('dark_metal', boxBase(0.25, 4.4, 0.25, bx + sx * 6.2, g + bh, dz1 - 0.7), m);
      }
      if (ctx.high) {
        ctx.high.addExtra({
          geom: quadVert(15.5, 3.3, bx, g + bh + 2.4, dz1 - 0.4, 0),
          mat: signMat('RUSTWATER DINER', { fg: '#fff4df', accent: '#ff8a3c', sub: 'PIE • COFFEE • SINCE 1957' }), castShadow: false, receiveShadow: false,
        });
        ctx.signsUsed++;
      }
      // Door with neon frame
      b.add('dark_metal', boxC(2.0, 2.7, 0.2, 3284, g + 1.35, 1310.1), m);
      b.add('glass_dark', boxC(1.2, 1.2, 0.06, 3284, g + 1.7, 1310.24), m);
      if (ctx.high) {
        const g1 = boxC(0.09, 2.95, 0.1, 3282.95, g + 1.5, 1310.2);
        const g2 = boxC(0.09, 2.95, 0.1, 3285.05, g + 1.5, 1310.2);
        const g3 = boxC(2.2, 0.09, 0.1, 3284, g + 3.0, 1310.2);
        ctx.high.addMat(neonMat('#ff8a3c'), g1);
        ctx.high.addMat(neonMat('#ff8a3c'), g2);
        ctx.high.addMat(neonMat('#ff8a3c'), g3);
      }
      // Picnic tables and planters west of the diner
      for (let k = 0; k < 2; k++) {
        const txp = 3238 + k * 5, tzp = 1330;
        b.add('wood', boxBase(2.0, 0.1, 0.95, txp, g + 0.72, tzp), m);
        b.add('dark_metal', boxBase(0.12, 0.72, 0.85, txp, g, tzp), m);
        b.add('wood', boxBase(2.0, 0.08, 0.36, txp, g + 0.42, tzp - 0.72), m);
        b.add('wood', boxBase(2.0, 0.08, 0.36, txp, g + 0.42, tzp + 0.72), m);
      }
    }
    addTownTree(ctx, lod, 3340, 1270, g, 0.95, 427, 'palm');
    addTownTree(ctx, lod, 3236, 1296, g, 0.85, 428, 'palm');
    addTownTree(ctx, lod, 3342, 1340, g, 0.8, 429, 'shrub');
    return;
  }

  if (blk.kind === 'watertower') {
    const tx = 3410, tz = 1630;
    const legBase = g;
    for (const sx of [-1, 1]) for (const sz of [-1, 1]) {
      const lx = tx + sx * 2.9, lz = tz + sz * 2.9;
      b.add('rust_metal', cylBase(0.2, 0.33, 11.5, 7, lx, legBase, lz), m);
      ctx.addCollider(lx - 0.4, lz - 0.4, lx + 0.4, lz + 0.4, legBase, legBase + 12, 'tower');
    }
    // Braces
    for (let lvl = 0; lvl < 3; lvl++) {
      const y = legBase + 2.5 + lvl * 3.6;
      beam(b, 'rust_metal', tx - 2.9, y, tz - 2.9, tx + 2.9, y + 1.0, tz - 2.9, 0.12, 0.12, m);
      beam(b, 'rust_metal', tx - 2.9, y, tz + 2.9, tx + 2.9, y + 1.0, tz + 2.9, 0.12, 0.12, m);
      beam(b, 'rust_metal', tx - 2.9, y, tz - 2.9, tx - 2.9, y + 1.0, tz + 2.9, 0.12, 0.12, m);
      beam(b, 'rust_metal', tx + 2.9, y, tz - 2.9, tx + 2.9, y + 1.0, tz + 2.9, 0.12, 0.12, m);
    }
    // Tank
    b.add('concrete', cylBase(5.4, 5.4, 0.4, 14, tx, legBase + 11.4, tz), m);
    b.add('rust_metal', cylBase(4.7, 4.9, 5.8, 16, tx, legBase + 11.8, tz), m);
    b.add('white_trim', cylBase(4.95, 4.95, 0.55, 16, tx, legBase + 14.2, tz), m);
    b.add('roof_metal', new THREE.ConeGeometry(5.1, 2.2, 16).toNonIndexed().translate(tx, legBase + 18.7, tz), m);
    b.add('galvanized', cylBase(0.12, 0.16, 3.0, 6, tx, legBase + 19.6, tz), m);
    addTownBuilding(ctx, lod, 3458, 1672, 6, 5, 3.2, 'metal', g, 1, { roof: 'flat', details: false });
    if (lod === 'high' && ctx.high) {
      ctx.high.addExtra({
        geom: quadVert(4.8, 2.2, tx, legBase + 14.4, tz + 4.98, 0),
        mat: signMat('RUSTWATER', { fg: '#fff1da', accent: '#ff8a3c', sub: 'POP. 1,204' }), castShadow: false, receiveShadow: false,
      });
      ctx.signsUsed++;
    }
    addTownTree(ctx, lod, 3378, 1616, g, 0.9, 431, 'palm');
    addTownTree(ctx, lod, 3448, 1622, g, 0.8, 432, 'shrub');
    addTownTree(ctx, lod, 3380, 1690, g, 0.85, 433, 'shrub');
    return;
  }

  // --- Normal town block ---
  if (pine) {
    // Small-town buildings along the edges, with a front lawn.
    b.add('lawn', planeTop(W - 14, D - 14, cx, g + 0.012, cz, 5, 5), m);
    const h = (k: number) => hash2(blk.ix * 7 + k, blk.iz * 11 + k, 4311);
    const styles = ['house_sage', 'house_blue', 'house_cream', 'wood_cabin', 'stucco', 'house_rose', 'brick_red'];
    const mainRow = blk.iz === 1;
    const mainRowS = blk.iz === 2;
    // North-side building
    {
      const w = 11 + h(1) * 4, d = 9.5 + h(2) * 3, bh = 3.5 + (h(3) > 0.55 ? 2.6 : 0);
      const bx = blk.minX + 5 + w / 2 + h(4) * 8, bz = blk.minZ + 6 + d / 2;
      addTownBuilding(ctx, lod, bx, bz, w, d, bh, styles[Math.floor(h(5) * styles.length)], g, 0, {
        roof: h(6) > 0.45 ? 'gable' : 'pyramid', roofMat: 'roof_tile', rise: 2.4 + h(7) * 1.2,
        storefront: mainRow, awning: mainRow ? 'awning_green' : undefined, sign: mainRow ? shopAt('pine', blk.ix * 3 + blk.iz) : undefined,
      });
      void mainRowS;
    }
    // South-side building
    {
      const w = 10 + h(11) * 4, d = 9 + h(12) * 3, bh = 3.4 + (h(13) > 0.6 ? 2.5 : 0);
      const bx = blk.maxX - 6 - w / 2 - h(14) * 8, bz = blk.maxZ - 6 - d / 2;
      addTownBuilding(ctx, lod, bx, bz, w, d, bh, styles[Math.floor(h(15) * styles.length)], g, 1, {
        roof: h(16) > 0.5 ? 'gable' : 'pyramid', roofMat: 'roof_metal', rise: 2.2 + h(17) * 1.1,
        storefront: blk.iz === 2, awning: blk.iz === 2 ? 'awning_red' : undefined, sign: blk.iz === 2 ? shopAt('pine', blk.ix * 5 + blk.iz) : undefined,
      });
    }
    // Optional outbuilding
    if (h(21) < 0.45) {
      const bx = blk.minX + 12 + h(22) * (W - 40), bz = blk.maxZ - 16 - h(23) * 12;
      addTownBuilding(ctx, lod, bx, bz, 6.5, 5.5, 2.9, 'barn_wood', g, 1, { roof: 'gable', roofMat: 'roof_metal', rise: 1.6, details: false });
    }
    addTownTree(ctx, lod, blk.minX + W * 0.5 + (h(24) - 0.5) * 12, blk.minZ + D * 0.55, g, 0.95 + h(25) * 0.3, 4400 + blk.ix * 9 + blk.iz, h(26) > 0.35 ? 'broad' : 'pine');
    addTownTree(ctx, lod, blk.minX + 9, blk.maxZ - 9, g, 0.75, 4410 + blk.ix * 9 + blk.iz, 'shrub');
    // Wooden fence along the north edge
    if (lod === 'high' && h(27) < 0.5) {
      for (let k = 0; k < 7; k++) {
        b.add('wood_light', boxBase(0.14, 1.0, 0.14, blk.minX + 8 + k * (W - 40) / 6, g, blk.minZ + 3.5), m);
      }
    }
  } else {
    // Rustwater: sand/gravel lots with adobe shops, trailers, abandoned structures.
    const h = (k: number) => hash2(blk.ix * 13 + k, blk.iz * 17 + k, 5311);
    const styles = ['adobe', 'stucco', 'stucco_coral', 'stucco_blue', 'trailer', 'brick_red', 'adobe'];
    const empty = h(0) < 0.18 && blk.iz !== 1 && blk.iz !== 2;
    const mainN = blk.iz === 1, mainS = blk.iz === 2;
    if (empty) {
      // Abandoned lot: wreck fence, dead tree, wreck decor.
      addTownBuilding(ctx, lod, cx + 8 + h(1) * 8, cz + 4, 10 + h(2) * 3, 3.6, 2.4, 'trailer', g, 1, { roof: 'flat', details: false });
      addTownTree(ctx, lod, cx - 16, cz + 8, g, 0.8, 5320 + blk.ix, 'shrub');
      addTownTree(ctx, lod, cx - 8, cz - 14, g, 0.95, 5321 + blk.iz, 'shrub');
      for (let k = 0; k < 5; k++) b.add('rust_metal', boxBase(0.12, 1.6, 0.12, blk.minX + 6 + k * 3.2, g, blk.minZ + 4), m);
    } else {
      const shopN = mainN || (h(3) < 0.3 && blk.iz !== 2);
      const shopS = mainS || (h(4) < 0.3 && blk.iz !== 1);
      {
        const w = 14 + h(5) * 6, d = 11 + h(6) * 4, bh = 4.2 + h(7) * 2.2;
        const bx = blk.minX + 6 + w / 2 + h(8) * 6, bz = blk.minZ + 6 + d / 2;
        addTownBuilding(ctx, lod, bx, bz, w, d, bh, styles[Math.floor(h(9) * styles.length)], g, 0, {
          roof: h(10) > 0.35 ? 'flat' : 'gable', roofMat: 'roof_metal', rise: 1.9,
          storefront: shopN, awning: shopN ? ['awning_orange', 'awning_red', 'awning_teal'][Math.floor(h(11) * 3) % 3] : undefined,
          sign: shopN ? shopAt('rust', blk.ix * 3 + blk.iz) : undefined,
        });
      }
      if (h(12) < 0.82) {
        const w = 13 + h(13) * 7, d = 10 + h(14) * 4, bh = 3.9 + h(15) * 2.0;
        const bx = blk.maxX - 6 - w / 2 - h(16) * 6, bz = blk.maxZ - 6 - d / 2;
        addTownBuilding(ctx, lod, bx, bz, w, d, bh, styles[Math.floor(h(17) * styles.length)], g, 1, {
          roof: 'flat', storefront: shopS, awning: shopS ? ['awning_orange', 'awning_red', 'awning_cream'][Math.floor(h(18) * 3) % 3] : undefined,
          sign: shopS ? shopAt('rust', blk.ix * 7 + blk.iz) : undefined,
        });
      }
      // Old gas station canopy on the main street corner block
      if (blk.ix === 4 && blk.iz === 2) {
        const gx = blk.maxX - 16, gz = blk.minZ + 14;
        for (const sx of [-1, 1]) for (const sz of [-1, 1]) {
          b.add('white_trim', cylBase(0.22, 0.24, 4.4, 7, gx + sx * 4.2, g, gz + sz * 2.6), m);
          ctx.addCollider(gx + sx * 4.2 - 0.3, gz + sz * 2.6 - 0.3, gx + sx * 4.2 + 0.3, gz + sz * 2.6 + 0.3, g, g + 4.5, 'post');
        }
        b.add('awning_red', boxBase(11.5, 0.7, 7, gx, g + 4.4, gz), m);
        b.add('white_trim', boxBase(11.9, 0.25, 7.4, gx, g + 5.1, gz), m);
        if (lod === 'high' && ctx.high) {
          ctx.high.addExtra({
            geom: quadVert(6.5, 1.3, gx, g + 5.9, gz + 0.2, 0),
            mat: signMat('LAST CHANCE FUEL', { fg: '#fff1da', accent: '#ff8a3c', sub: 'SELF SERVE' }), castShadow: false, receiveShadow: false,
          });
          ctx.signsUsed++;
          for (const sx of [-2.2, 2.2]) {
            b.add('rust_metal', boxBase(0.9, 1.6, 0.6, gx + sx, g, gz), m);
            b.add('glass_dark', boxBase(0.6, 0.5, 0.1, gx + sx, g + 1.1, gz + 0.31), m);
          }
        }
      }
    }
    // Palm / dry vegetation and an old wreck
    addTownTree(ctx, lod, blk.minX + 10 + h(21) * 8, blk.maxZ - 12 - h(22) * 6, g, 0.9 + h(23) * 0.25, 5400 + blk.ix * 5 + blk.iz, 'palm');
    addTownTree(ctx, lod, blk.maxX - 10, blk.maxZ - 10, g, 0.85, 5410 + blk.ix, 'shrub');
    addTownTree(ctx, lod, blk.minX + 8, blk.minZ + D * 0.55, g, 0.8, 5411 + blk.iz, 'shrub');
    if (lod === 'high' && h(24) < 0.4) {
      // Fuel barrels / crates in the lot
      for (let k = 0; k < 3; k++) b.add('rust_metal', cylBase(0.42, 0.42, 1.05, 8, cx - 4 + k * 1.3, g, cz - 6), m);
    }
  }
}


// ---------------------------------------------------------------------------
// Farms
// ---------------------------------------------------------------------------

interface FarmChunkInfo {
  fields: FarmCfg[];
  fences: Array<{ x1: number; z1: number; x2: number; z2: number; height: number }>;
  buildings: Array<{ farm: FarmCfg; hx: number; hz: number; hw: number; hd: number; h: number; style: string; roof: 'gable'; roofMat: string; rise: number; sign?: { text: string; sub?: string; accent?: string } }>;
  trees: Array<{ x: number; z: number; scale: number; seed: number; kind: 'broad' | 'pine' }>;
}
type FarmCfg = typeof FARMS[number];

let farmChunks: Map<string, FarmChunkInfo> | null = null;

function ensureFarmChunks(): Map<string, FarmChunkInfo> {
  if (farmChunks) return farmChunks;
  farmChunks = new Map();
  const get = (cx: number, cz: number): FarmChunkInfo => {
    const k = `${cx},${cz}`;
    let v = farmChunks!.get(k);
    if (!v) { v = { fields: [], fences: [], buildings: [], trees: [] }; farmChunks!.set(k, v); }
    return v;
  };
  for (const f of FARMS) {
    const ch = worldToChunk(f.x, f.z);
    get(ch.cx, ch.cz).fields.push(f);
    // Fence perimeter, split into 12 m segments
    const x0 = f.x - f.w / 2, x1 = f.x + f.w / 2, z0 = f.z - f.d / 2, z1 = f.z + f.d / 2;
    const addFence = (ax: number, az: number, bx: number, bz: number) => {
      const len = Math.hypot(bx - ax, bz - az);
      const n = Math.max(1, Math.round(len / 12));
      for (let i = 0; i < n; i++) {
        const t0 = i / n, t1 = (i + 1) / n;
        const sx = lerp(ax, bx, t0), sz = lerp(az, bz, t0), ex = lerp(ax, bx, t1), ez = lerp(az, bz, t1);
        const mx = (sx + ex) / 2, mz = (sz + ez) / 2;
        if (ROADS.isNearRoad(mx, mz, 1)) continue;
        const c = worldToChunk(mx, mz);
        get(c.cx, c.cz).fences.push({ x1: sx, z1: sz, x2: ex, z2: ez, height: f.height });
      }
    };
    addFence(x0, z0, x1, z0); addFence(x0, z1, x1, z1); addFence(x0, z0, x0, z1); addFence(x1, z0, x1, z1);

    // Building placement: try the four sides of the field, avoiding roads.
    const sides: Array<{ hx: number; hz: number; front: 0 | 1 | 2 | 3 }> = [
      { hx: f.x - f.w * 0.2, hz: z0 - 20, front: 1 },
      { hx: f.x + f.w * 0.2, hz: z1 + 20, front: 0 },
      { hx: x0 - 20, hz: f.z, front: 3 },
      { hx: x1 + 20, hz: f.z, front: 2 },
    ];
    const placed: Array<{ x: number; z: number; r: number }> = [];
    let sideIdx = 0;
    for (let tries = 0; tries < 4 && sideIdx < 4; tries++) {
      const s = sides[sideIdx];
      if (ROADS.isNearRoad(s.hx, s.hz, 22) || ROADS.isNearRoad(s.hx + (s.front === 1 ? -14 : s.front === 0 ? 14 : 0), s.hz + (s.front === 2 ? -12 : s.front === 3 ? 12 : 0), 22)) { sideIdx++; tries--; continue; }
      if (placed.some((p) => Math.hypot(p.x - s.hx, p.z - s.hz) < p.r + 28)) { sideIdx++; tries--; continue; }
      // Barn
      const bw = 20, bd = 13, bh = 6.4;
      const bx = s.hx, bz = s.hz;
      const c1 = worldToChunk(bx, bz);
      get(c1.cx, c1.cz).buildings.push({
        farm: f, hx: bx, hz: bz, hw: bw, hd: bd, h: bh, style: 'barn_wood', roof: 'gable', roofMat: 'roof_metal', rise: 4.2,
        sign: { text: f.name.toUpperCase(), sub: f.id === 'farm-a' ? 'EST. 1962' : 'FAMILY FARM', accent: '#ffcf6b' },
      });
      placed.push({ x: bx, z: bz, r: 18 });
      // Farmhouse beside the barn, nudged along the field edge
      const tx = s.front === 0 || s.front === 1 ? bx + 24 : bx;
      const tz = s.front === 0 || s.front === 1 ? bz : bz + 22;
      if (!ROADS.isNearRoad(tx, tz, 18)) {
        const c2 = worldToChunk(tx, tz);
        get(c2.cx, c2.cz).buildings.push({
          farm: f, hx: tx, hz: tz, hw: 11.5, hd: 9.5, h: 3.6, style: 'house_cream', roof: 'gable', roofMat: 'roof_tile', rise: 2.9,
        });
        placed.push({ x: tx, z: tz, r: 12 });
        // Silo
        const sx = tx - 9.5, sz = tz + 6;
        const c3 = worldToChunk(sx, sz);
        get(c3.cx, c3.cz).buildings.push({
          farm: f, hx: sx, hz: sz, hw: 5.2, hd: 5.2, h: 15, style: 'silo', roof: 'gable', roofMat: 'roof_metal', rise: 0,
        });
      }
      break;
    }
    // Trees around the farm border band
    for (let k = 0; k < 14; k++) {
      const qx = hash2(f.x + k * 7, f.z + k * 3, 8011), qz = hash2(f.x + k * 5, f.z + k * 11, 8012);
      const band = 16 + hash2(f.x + k, f.z - k, 8013) * 22;
      let tx: number, tz: number;
      const side = k % 4;
      if (side === 0) { tx = f.x + (qx - 0.5) * (f.w + 60); tz = z0 - band; }
      else if (side === 1) { tx = f.x + (qx - 0.5) * (f.w + 60); tz = z1 + band; }
      else if (side === 2) { tx = x0 - band; tz = f.z + (qz - 0.5) * (f.d + 60); }
      else { tx = x1 + band; tz = f.z + (qz - 0.5) * (f.d + 60); }
      if (ROADS.isNearRoad(tx, tz, 4)) continue;
      if (placed.some((p) => Math.hypot(p.x - tx, p.z - tz) < p.r + 4)) continue;
      const c = worldToChunk(tx, tz);
      get(c.cx, c.cz).trees.push({ x: tx, z: tz, scale: 0.85 + qx * 0.45, seed: 8000 + k, kind: side % 2 === 0 ? 'broad' : 'pine' });
    }
  }
  return farmChunks;
}

function buildFarmsForChunk(ctx: ChunkBuildContext, lod: Lod): void {
  const info = ensureFarmChunks().get(`${ctx.cx},${ctx.cz}`);
  if (!info) return;
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  for (const f of info.fields) {
    const cropKey = f.crop === 'wheat' ? 'field_wheat' : f.crop === 'green' ? 'field_green' : 'field_soil';
    b.add(cropKey, planeTop(f.w, f.d, f.x, f.height + 0.12, f.z, 14, 14), m);
    // Furrow lines / irrigation posts at the corners (high only)
    if (lod === 'high') {
      for (const sx of [-1, 1]) for (const sz of [-1, 1]) {
        b.add('wood_dark', boxBase(0.22, 1.6, 0.22, f.x + sx * (f.w / 2 - 1), f.height, f.z + sz * (f.d / 2 - 1)), m);
      }
    }
  }
  for (const fc of info.fences) {
    const p1 = { x: fc.x1, z: fc.z1 }, p2 = { x: fc.x2, z: fc.z2 };
    const y = fc.height + 0.1;
    if (lod === 'high') {
      // Posts + two rails (short beams)
      b.add('wood_dark', boxBase(0.16, 1.35, 0.16, p1.x, fc.height, p1.z), m);
      b.add('wood_light', boxBase(0.16, 1.35, 0.16, p2.x, fc.height, p2.z), m);
      beam(b, 'wood_light', p1.x, y + 0.55, p1.z, p2.x, y + 0.55, p2.z, 0.09, 0.13, m);
      beam(b, 'wood_light', p1.x, y + 1.05, p1.z, p2.x, y + 1.05, p2.z, 0.09, 0.13, m);
    } else {
      beam(b, 'wood_light', p1.x, y + 0.8, p1.z, p2.x, y + 0.8, p2.z, 0.16, 0.5, m);
    }
  }
  for (const bl of info.buildings) {
    const gy = bl.farm.height + 0.1;
    if (bl.style === 'silo') {
      b.add('galvanized', cylBase(2.5, 2.5, 14, 12, bl.hx, gy, bl.hz), m);
      b.add('roof_metal', new THREE.ConeGeometry(2.8, 2.4, 12).toNonIndexed().translate(bl.hx, gy + 15.2, bl.hz), m);
      b.add('rust_metal', cylBase(2.54, 2.54, 0.5, 12, bl.hx, gy + 9.5, bl.hz), m);
      ctx.addCollider(bl.hx - 2.6, bl.hz - 2.6, bl.hx + 2.6, bl.hz + 2.6, gy, gy + 16, 'silo');
      continue;
    }
    const infoF = FACADE_INFO[bl.style] ?? FACADE_INFO.barn_wood;
    const { sides, top } = facadeFaces(bl.hw, bl.h, bl.hd, bl.hx, gy, bl.hz, infoF.tileW, infoF.tileH, 6);
    b.add(`facade_${bl.style}`, sides, m);
    if (bl.roof === 'gable') {
      if (bl.hw >= bl.hd) b.add(bl.roofMat, gableRoofGeom(bl.hw, bl.hd, bl.rise, bl.hx, gy + bl.h, bl.hz, 0, 0.7), m);
      else b.add(bl.roofMat, gableRoofGeom(bl.hd, bl.hw, bl.rise, bl.hx, gy + bl.h, bl.hz, Math.PI / 2, 0.7), m);
    } else {
      b.add('roof', top, m);
    }
    ctx.addCollider(bl.hx - bl.hw / 2, bl.hz - bl.hd / 2, bl.hx + bl.hw / 2, bl.hz + bl.hd / 2, gy, gy + bl.h + bl.rise + 1, 'building');
    if (lod === 'high') {
      if (bl.style === 'barn_wood') {
        // Barn doors and X brace on the south face
        const fz = bl.hz + bl.hd / 2 + 0.1;
        b.add('wood_dark', boxC(bl.hw * 0.36, bl.h * 0.72, 0.18, bl.hx, gy + bl.h * 0.36, fz), m);
        b.add('white_trim', boxC(bl.hw * 0.36, 0.2, 0.24, bl.hx, gy + bl.h * 0.72, fz), m);
        b.add('red_beacon', boxBase(0.28, 0.28, 0.24, bl.hx, gy + bl.h + bl.rise - 0.3, fz - 0.2), m);
        if (bl.sign && ctx.high && ctx.signsUsed < 6) {
          ctx.high.addExtra({
            geom: quadVert(Math.min(bl.hw * 0.7, 13), 2.2, bl.hx, gy + bl.h + bl.rise * 0.55, bl.hz + bl.hd * 0.33, 0),
            mat: signMat(bl.sign.text, { fg: '#fff4e2', accent: bl.sign.accent ?? '#ffcf6b', sub: bl.sign.sub }), castShadow: false, receiveShadow: false,
          });
          ctx.signsUsed++;
        }
      } else {
        // Farmhouse porch, chimney, windows
        const fz = bl.hz + bl.hd / 2;
        b.add('wood_light', boxBase(bl.hw * 0.8, 0.25, 2.2, bl.hx, gy, fz + 1.0), m);
        b.add('brick_plain', boxBase(0.9, bl.h + bl.rise + 1.2, 0.9, bl.hx + bl.hw * 0.28, gy, bl.hz - bl.hd * 0.15), m);
        b.add('lamp_on', boxBase(0.35, 0.35, 0.1, bl.hx - bl.hw * 0.28, gy + 2.3, fz + 0.1), m);
        // Windmill (decorative) near the house
        const wx = bl.hx - 9, wz = bl.hz - 8;
        b.add('galvanized', cylBase(0.12, 0.2, 9, 5, wx, gy, wz), m);
        b.add('rust_metal', boxBase(0.25, 0.25, 0.25, wx, gy + 9, wz), m);
        const wheelR = 1.6;
        const wheel = new THREE.TorusGeometry(wheelR, 0.09, 5, 14).toNonIndexed();
        wheel.rotateY(Math.PI / 2);
        wheel.translate(wx + 0.35, gy + 9, wz);
        b.add('galvanized', wheel, m);
        for (let k = 0; k < 6; k++) {
          const a = (k / 6) * Math.PI;
          beam(b, 'galvanized', wx + 0.36, gy + 9 - Math.sin(a) * wheelR, wz - Math.cos(a) * wheelR, wx + 0.36, gy + 9 + Math.sin(a) * wheelR, wz + Math.cos(a) * wheelR, 0.06, 0.14, m);
        }
      }
    }
  }
  for (const t of info.trees) {
    const gy = terrainHeight(t.x, t.z);
    addTownTree(ctx, lod, t.x, t.z, gy, t.scale, t.seed, t.kind);
  }
}

// ---------------------------------------------------------------------------
// Airstrip and Refinery landmarks
// ---------------------------------------------------------------------------

const AIRSTRIP_CHUNK = worldToChunk(AIRSTRIP.runwayX, (AIRSTRIP.minZ + AIRSTRIP.maxZ) / 2);
const REFINERY_CHUNK = worldToChunk((REFINERY.minX + REFINERY.maxX) / 2, (REFINERY.minZ + REFINERY.maxZ) / 2);
const TUNNEL_CHUNK = worldToChunk(TUNNEL.x, (TUNNEL.minZ + TUNNEL.maxZ) / 2);

function buildAirstrip(ctx: ChunkBuildContext, lod: Lod): void {
  if (ctx.cx !== AIRSTRIP_CHUNK.cx || ctx.cz !== AIRSTRIP_CHUNK.cz) return;
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  const y = AIRSTRIP.y + 0.14;
  const rx = AIRSTRIP.runwayX;
  const runZ = (AIRSTRIP.minZ + AIRSTRIP.maxZ) / 2;
  // Runway (asphalt) and markings
  b.add('asphalt', planeTop(34, 580, rx, y, runZ, 8, 8), m);
  b.add('parking_concrete', planeTop(10, 460, rx - 34, y, runZ, 6, 6), m);
  b.add('asphalt', planeTop(26, 520, rx - 20, y - 0.01, runZ, 8, 8), m);
  b.add('parking_concrete', planeTop(170, 150, rx - 130, y - 0.005, 720, 6, 6), m);
  b.add('dirt_road', planeTop(50, 22, rx - 158, y - 0.02, runZ, 6, 6), m);
  if (lod === 'high') {
    // Centre line dashes
    for (let z = 560; z < 1050; z += 30) {
      b.add('marking_white', flatMark(rx, z, rx, z + 14, 0.55, y + 0.02), m);
      b.add('marking_white', flatMark(rx - 20, z, rx - 20, z + 14, 0.5, y + 0.015), m);
    }
    // Threshold bars
    for (const z of [516, 523, 1070, 1077]) {
      for (let k = -3; k <= 3; k++) {
        if (k === 0 && z < 700) continue;
        b.add('marking_white', flatMark(rx + k * 3.3, z, rx + k * 3.3, z + 3.6, 1.6, y + 0.022), m);
      }
    }
    // Taxiway lines
    for (let z = 600; z < 1000; z += 26) {
      b.add('marking_yellow', flatMark(rx - 34, z, rx - 34, z + 11, 0.22, y + 0.02), m);
    }
  }
  // Hangar, metal with curved look roof
  {
    const hx = rx - 175, hz = 640, hw = 44, hd = 26, hh = 8.5;
    const info = FACADE_INFO.metal;
    const { sides, top } = facadeFaces(hw, hh, hd, hx, y, hz, info.tileW, info.tileH, 6);
    b.add('facade_metal', sides, m);
    b.add('roof_metal', top, m);
    b.add('roof_metal', gableRoofGeom(hw, hd, 4.2, hx, y + hh, hz, 0, 0.9), m);
    ctx.addCollider(hx - hw / 2, hz - hd / 2, hx + hw / 2, hz + hd / 2, y, y + hh + 4, 'hangar');
    // Big front doors on the north wall (-z)
    b.add('galvanized', boxC(16, 6.2, 0.25, hx, y + 3.2, hz - hd / 2 - 0.1), m);
    for (let k = 0; k < 5; k++) b.add('dark_metal', boxC(16.1, 0.1, 0.3, hx, y + 0.9 + k * 1.25, hz - hd / 2 - 0.16), m);
    if (lod === 'high' && ctx.high) {
      ctx.high.addExtra({
        geom: quadVert(20, 2.6, hx, y + hh + 1.6, hz - hd / 2 + 2.2, Math.PI + 0),
        mat: signMat('RUSTWATER AIRSTRIP', { fg: '#fff1da', accent: '#ffb347', sub: 'CALIGO COUNTY • FIELD 3' }), castShadow: false, receiveShadow: false,
      });
      ctx.signsUsed++;
    }
  }
  // Control tower
  {
    const tx = rx - 90, tz = 905;
    b.add('concrete', boxBase(6.4, 14, 6.4, tx, y, tz), m);
    b.add('glass_dark', boxBase(9.5, 4.0, 9.5, tx, y + 14, tz), m);
    b.add('white_trim', boxBase(10.2, 0.5, 10.2, tx, y + 18, tz), m);
    b.add('awning_orange', boxBase(10.0, 0.35, 10.0, tx, y + 14.0, tz), m);
    b.add('galvanized', cylBase(0.1, 0.16, 6.5, 5, tx, y + 18.5, tz), m);
    b.add('red_beacon', boxBase(0.4, 0.4, 0.4, tx, y + 24.9, tz), m);
    ctx.addCollider(tx - 3.3, tz - 3.3, tx + 3.3, tz + 3.3, y, y + 20, 'tower');
  }
  // Fuel tanks
  for (const [tx, tz] of [[rx - 54, 646], [rx - 54, 660]] as Array<[number, number]>) {
    b.add('galvanized', cylBase(2.6, 2.6, 6.2, 12, tx, y, tz), m);
    b.add('white_trim', cylBase(2.65, 2.65, 0.3, 12, tx, y + 6.2, tz), m);
    ctx.addCollider(tx - 2.7, tz - 2.7, tx + 2.7, tz + 2.7, y, y + 7, 'tank');
  }
  // Small static propeller plane parked on the apron
  {
    const px = rx - 118, pz = 724, py = y;
    const fus = new THREE.CylinderGeometry(0.75, 0.45, 8.6, 10).toNonIndexed();
    fus.rotateX(Math.PI / 2);
    fus.scale(1, 1, 1.0);
    fus.translate(px, py + 1.75, pz);
    b.add('white_trim', fus, m);
    b.add('white_trim', new THREE.ConeGeometry(0.75, 1.6, 10).toNonIndexed().rotateX(Math.PI / 2).translate(px, py + 1.75, pz + 5.1), m);
    b.add('fabric_red', boxC(11.5, 0.2, 1.7, px, py + 2.25, pz + 0.4), m);
    b.add('white_trim', boxC(4.0, 0.14, 1.1, px, py + 2.0, pz - 3.9), m);
    b.add('fabric_red', boxC(0.18, 1.9, 1.5, px, py + 3.1, pz - 3.95), m);
    for (const sx of [-1, 1]) {
      b.add('dark_metal', boxBase(0.14, 2.0, 0.14, px + sx * 1.5, py, pz + 1.6), m);
      b.add('dark_metal', cylBase(0.28, 0.28, 0.22, 8, px + sx * 1.7, py + 0.24, pz + 1.6, 0, 0, Math.PI / 2), m);
    }
    // Propeller
    b.add('dark_metal', cylBase(0.14, 0.14, 0.4, 6, px, py + 1.75, pz + 5.95, Math.PI / 2), m);
    b.add('dark_metal', boxC(0.22, 1.5, 0.08, px, py + 2.35, pz + 6.16), m);
    ctx.addCollider(px - 5.6, pz - 4.8, px + 5.6, pz + 5.6, py, py + 3.8, 'plane');
  }
  // Windsock
  b.add('galvanized', cylBase(0.08, 0.12, 7, 6, rx - 28, y, 862), m);
  const sock = new THREE.ConeGeometry(0.42, 2.2, 8, 1, true).toNonIndexed();
  sock.rotateZ(Math.PI / 2);
  sock.translate(rx - 26.7, y + 6.7, 862);
  b.add('awning_orange', sock, m);
  // Fence posts around the strip
  for (let k = 0; k < 12; k++) {
    b.add('galvanized', boxBase(0.09, 1.7, 0.09, AIRSTRIP.minX + 5, y, 540 + k * 34), m);
    b.add('galvanized', boxBase(0.09, 1.7, 0.09, AIRSTRIP.maxX - 4, y, 540 + k * 34), m);
  }
  if (lod === 'high') {
    // Small terminal/trailer west of the hangar
    addTownBuilding(ctx, lod, AIRSTRIP.minX + 10, 880, 9, 6, 3.1, 'trailer', y, 1, { roof: 'flat', details: false });
  }
}

function buildRefinery(ctx: ChunkBuildContext, lod: Lod): void {
  if (ctx.cx !== REFINERY_CHUNK.cx || ctx.cz !== REFINERY_CHUNK.cz) return;
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  const y = REFINERY.y + 0.08;
  b.add('parking_concrete', planeTop(356, 366, 4705, y, 2540, 10, 10), m);
  b.add('lot_asphalt', planeTop(250, 220, 4700, y + 0.005, 2560, 10, 10), m);
  // Perimeter wall with a west gate gap at z 2488..2512
  const wallH = 2.5, wallT = 0.7;
  const segs: Array<[number, number, number, number]> = [
    [4540, 2366, 4870, 2366], [4540, 2714, 4870, 2714], [4870, 2366, 4870, 2714],
    [4540, 2366, 4540, 2488], [4540, 2512, 4540, 2714],
  ];
  for (const [x1, z1, x2, z2] of segs) {
    const horizontal = Math.abs(x2 - x1) > Math.abs(z2 - z1);
    const cx = (x1 + x2) / 2, cz = (z1 + z2) / 2;
    const w = horizontal ? Math.abs(x2 - x1) : wallT, d = horizontal ? wallT : Math.abs(z2 - z1);
    b.add('concrete_dark', boxBase(w, wallH, d, cx, y, cz), m);
    if (horizontal) ctx.addCollider(x1, z1 - wallT / 2, x2, z1 + wallT / 2, y, y + wallH, 'wall');
    else ctx.addCollider(x1 - wallT / 2, z1, x1 + wallT / 2, z2, y, y + wallH, 'wall');
    if (lod === 'high') {
      b.add('rust_metal', boxBase(horizontal ? w : 0.95, 0.18, horizontal ? 0.95 : d, cx, y + wallH, cz), m);
    }
  }
  // Gate pylons and sign
  for (const gz of [2486, 2514]) {
    b.add('concrete', boxBase(2.6, 7.5, 2.6, 4540, y, gz), m);
    ctx.addCollider(4538.7, gz - 1.3, 4541.3, gz + 1.3, y, y + 7.5, 'wall');
  }
  if (lod === 'high' && ctx.high) {
    b.add('concrete', boxBase(2.8, 1.5, 32, 4540, y + 7.4, 2500), m);
    ctx.high.addExtra({
      geom: quadVert(24, 3.2, 4538.5, y + 10.2, 2500, -Math.PI / 2),
      mat: signMat('CALIGO REFINING CO.', { fg: '#fff1da', accent: '#ff9b3d', sub: 'RUSTWATER WORKS • EST. 1948' }), castShadow: false, receiveShadow: false,
    });
    ctx.signsUsed++;
  }
  // Main processing hall
  {
    const hx = 4700, hz = 2590, hw = 46, hd = 64, hh = 13;
    const info = FACADE_INFO.metal;
    const { sides, top } = facadeFaces(hw, hh, hd, hx, y, hz, info.tileW, info.tileH, 6);
    b.add('facade_metal', sides, m);
    b.add('roof_metal', top, m);
    b.add('roof_metal', gableRoofGeom(hw, hd, 3.6, hx, y + hh, hz, Math.PI / 2, 0.6), m);
    ctx.addCollider(hx - hw / 2, hz - hd / 2, hx + hw / 2, hz + hd / 2, y, y + hh + 4, 'building');
    if (lod === 'high') {
      b.add('rust_metal', boxBase(0.8, hh + 2, 0.8, hx + hw / 2 + 0.4, y, hz - hd / 2 + 2), m);
      b.add('galvanized', boxBase(4.5, 4.8, 0.3, hx + hw / 2 + 0.2, y, hz + 8), m);
      b.add('lamp_on', boxBase(0.6, 0.2, 0.6, hx + hw / 2 + 1.2, y + 8.5, hz - 20), m);
      b.add('lamp_on', boxBase(0.6, 0.2, 0.6, hx + hw / 2 + 1.2, y + 8.5, hz + 14), m);
    }
  }
  // Cracking towers
  const towers: Array<[number, number, number, number]> = [[4802, 2572, 4.2, 46], [4824, 2608, 3.6, 54], [4792, 2636, 3.8, 40]];
  for (const [tx, tz, r, hh] of towers) {
    b.add('galvanized', cylBase(r, r * 1.08, hh, 14, tx, y, tz), m);
    b.add('rust_metal', cylBase(r * 1.04, r * 1.04, 2.2, 14, tx, y + hh * 0.42, tz), m);
    b.add('white_trim', cylBase(r * 1.04, r * 1.04, 1.4, 14, tx, y + hh * 0.7, tz), m);
    b.add('dark_metal', cylBase(r * 0.72, r * 0.8, 2.0, 12, tx, y + hh, tz), m);
    b.add('red_beacon', boxBase(0.5, 0.5, 0.5, tx, y + hh + 2.0, tz), m);
    ctx.addCollider(tx - r, tz - r, tx + r, tz + r, y, y + hh, 'tower');
    // Catwalk rings
    if (lod === 'high') {
      b.add('dark_metal', cylBase(r + 0.9, r + 0.9, 0.18, 14, tx, y + hh * 0.42 + 1.4, tz), m);
      b.add('dark_metal', cylBase(r + 0.9, r + 0.9, 0.18, 14, tx, y + hh * 0.7 + 1.6, tz), m);
    }
  }
  // Piping between towers and hall (high only for detail, low keeps main pipes)
  for (const [px, pz, len, alongZ] of [[4760, 2572, 42, false], [4792, 2572, 74, true], [4824, 2608, 60, true]] as Array<[number, number, number, boolean]>) {
    if (alongZ) {
      b.add('rust_metal', boxC(0.7, 0.7, len, px, y + 5.5, pz - len / 2), m);
      b.add('galvanized', boxC(0.45, 0.45, len, px + 1.2, y + 4.2, pz - len / 2), m);
      if (lod === 'high') {
        for (let k = 0; k <= 4; k++) {
          b.add('dark_metal', boxBase(0.25, 5.6, 0.25, px, y, pz - k * len / 4), m);
        }
      }
    } else {
      b.add('rust_metal', boxC(len, 0.7, 0.7, px + len / 2, y + 5.5, pz), m);
      if (lod === 'high') {
        for (let k = 0; k <= 3; k++) b.add('dark_metal', boxBase(0.25, 5.6, 0.25, px + k * len / 3, y, pz), m);
      }
    }
  }
  // Sphere tank
  {
    const sx = 4760, sz = 2684, r = 8;
    b.add('galvanized', icoC(r, 2, sx, y + 11.5, sz, 1, 1, 1, 0.4), m);
    b.add('white_trim', cylBase(r + 0.15, r + 0.15, 0.6, 20, sx, y + 11.2, sz), m);
    for (const a of [0, Math.PI / 2, Math.PI, Math.PI * 1.5]) {
      const lx = sx + Math.cos(a) * 6.2, lz = sz + Math.sin(a) * 6.2;
      b.add('dark_metal', cylBase(0.35, 0.45, 8.5, 7, lx, y, lz), m);
    }
    ctx.addCollider(sx - r, sz - r, sx + r, sz + r, y, y + 20, 'tank');
  }
  // Storage tanks
  for (const [tx, tz, r, hh] of [[4646, 2636, 6.2, 9.5], [4664, 2650, 5.2, 8.6]] as Array<[number, number, number, number]>) {
    b.add('galvanized', cylBase(r, r, hh, 16, tx, y, tz), m);
    b.add('white_trim', cylBase(r + 0.06, r + 0.06, 0.35, 16, tx, y + hh, tz), m);
    b.add('rust_metal', cylBase(r + 0.05, r + 0.05, 0.6, 16, tx, y + hh * 0.55, tz), m);
    ctx.addCollider(tx - r, tz - r, tx + r, tz + r, y, y + hh + 1, 'tank');
  }
  // Flare stack
  {
    const fx = 4840, fz = 2676, fh = 62;
    b.add('dark_metal', cylBase(0.85, 1.6, fh, 8, fx, y, fz), m);
    b.add('red_beacon', boxBase(0.7, 0.7, 0.7, fx, y + fh * 0.55, fz), m);
    const flame = new THREE.ConeGeometry(1.5, 5.5, 8).toNonIndexed().translate(fx, y + fh + 2.6, fz);
    (lod === 'high' && ctx.high ? ctx.high : b).addMat(neonMat('#ff8a2a'), flame);
    ctx.addCollider(fx - 1.8, fz - 1.8, fx + 1.8, fz + 1.8, y, y + fh, 'stack');
  }
  // Office / warehouse near the north-west (clear of the drop point at POI.refineryDrop)
  addTownBuilding(ctx, lod, 4630, 2418, 20, 11, 5.4, 'brick_red', y, 1, { roof: 'flat', details: false });
  addTownBuilding(ctx, lod, 4596, 2402, 9, 6, 3.2, 'trailer', y, 1, { roof: 'flat', details: false });
  // Loading shed east of drop zone
  addTownBuilding(ctx, lod, 4674, 2456, 15, 10, 4.8, 'metal', y, 1, { roof: 'gable', roofMat: 'roof_metal', rise: 2.0, details: false });
  // Barrels near the drop zone (kept clear of the road)
  for (const [bx, bz] of [[4588, 2508], [4578, 2492], [4594, 2520], [4700, 2706], [4740, 2700]] as Array<[number, number]>) {
    b.add('rust_metal', cylBase(0.46, 0.46, 1.12, 9, bx, terrainHeight(bx, bz) + 0.1, bz), m);
    b.add('dark_metal', cylBase(0.47, 0.47, 0.08, 9, bx, terrainHeight(bx, bz) + 1.22, bz), m);
  }
  // Light poles inside the yard
  for (const [lx, lz] of [[4600, 2560], [4600, 2640], [4740, 2520], [4800, 2700]] as Array<[number, number]>) {
    b.add('lamp_pole', cylBase(0.12, 0.2, 9.5, 6, lx, y, lz), m);
    b.add('lamp_on', boxBase(1.6, 0.24, 0.6, lx + 0.8, y + 9.5, lz), m);
    ctx.addLamp(lx + 1.2, y + 9.4, lz, 0xffe0b0);
  }
  void smoothstep;
}

// ---------------------------------------------------------------------------
// Scatter: countryside vegetation and desert features
// ---------------------------------------------------------------------------

function rectContains(minX: number, maxX: number, minZ: number, maxZ: number, x: number, z: number, pad: number): boolean {
  return x >= minX - pad && x <= maxX + pad && z >= minZ - pad && z <= maxZ + pad;
}

const KEEP_CLEAR: Array<{ x: number; z: number; r: number }> = [
  ...COLLECTIBLES.map((c) => ({ x: c.x, z: c.z, r: 12 })),
  { x: POI.overlook.x, z: POI.overlook.z, r: 14 },
];

function nearKeepClear(x: number, z: number, extra = 0): boolean {
  for (const k of KEEP_CLEAR) if (Math.hypot(x - k.x, z - k.z) < k.r + extra) return true;
  return false;
}

const TOWN_RECTS = [
  { minX: PINEHAVEN.xs[0] - 20, maxX: PINEHAVEN.xs[PINEHAVEN.xs.length - 1] + 20, minZ: PINEHAVEN.zs[0] - 20, maxZ: PINEHAVEN.zs[PINEHAVEN.zs.length - 1] + 20 },
  { minX: RUSTWATER.xs[0] - 20, maxX: RUSTWATER.xs[RUSTWATER.xs.length - 1] + 20, minZ: RUSTWATER.zs[0] - 20, maxZ: RUSTWATER.zs[RUSTWATER.zs.length - 1] + 20 },
];
const FEATURE_RECTS = [
  { minX: AIRSTRIP.minX, maxX: AIRSTRIP.maxX, minZ: AIRSTRIP.minZ, maxZ: AIRSTRIP.maxZ },
  { minX: REFINERY.minX, maxX: REFINERY.maxX, minZ: REFINERY.minZ, maxZ: REFINERY.maxZ },
  { minX: TUNNEL.x - 75, maxX: TUNNEL.x + 75, minZ: TUNNEL.minZ - 50, maxZ: TUNNEL.maxZ + 50 },
];

function inBlockedZone(x: number, z: number, pad = 14): boolean {
  for (const r of TOWN_RECTS) if (rectContains(r.minX, r.maxX, r.minZ, r.maxZ, x, z, pad)) return true;
  for (const r of FEATURE_RECTS) if (rectContains(r.minX, r.maxX, r.minZ, r.maxZ, x, z, pad)) return true;
  for (const f of FARMS) if (rectContains(f.x - f.w / 2, f.x + f.w / 2, f.z - f.d / 2, f.z + f.d / 2, x, z, 34)) return true;
  return false;
}

function addPine(ctx: ChunkBuildContext, lod: Lod, x: number, z: number, ground: number, scale: number, seed: number): void {
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  const th = (2.0 + hash2(Math.round(x * 3), Math.round(z * 3), seed) * 1.8) * scale;
  const leaf = seed % 2 === 0 ? 'leaf_pine_a' : 'leaf_pine_b';
  b.add('trunk', cylBase(0.17 * scale, 0.32 * scale, th, 6, x, ground, z), m);
  if (lod === 'high') {
    for (let t = 0; t < 3; t++) {
      const r = (2.3 - t * 0.58) * scale, hh = (3.5 - t * 0.4) * scale;
      b.add(leaf, new THREE.ConeGeometry(r, hh, 7).toNonIndexed().translate(x, ground + th + hh / 2 + t * 1.7 * scale, z), m);
    }
  } else {
    b.add(leaf, new THREE.ConeGeometry(2.5 * scale, 6.8 * scale, 6).toNonIndexed().translate(x, ground + th + 3.0 * scale, z), m);
  }
  ctx.addCollider(x - 0.38 * scale, z - 0.38 * scale, x + 0.38 * scale, z + 0.38 * scale, ground, ground + th + 4, 'tree');
}

function addBroadleaf(ctx: ChunkBuildContext, lod: Lod, x: number, z: number, ground: number, scale: number, seed: number): void {
  addTownTree(ctx, lod, x, z, ground, scale, seed, 'broad');
}

function addCactus(ctx: ChunkBuildContext, lod: Lod, x: number, z: number, ground: number, scale: number, seed: number): void {
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  const h = (2.4 + hash2(Math.round(x * 3), Math.round(z * 3), seed) * 2.2) * scale;
  b.add('cactus', cylBase(0.24 * scale, 0.32 * scale, h, 7, x, ground, z), m);
  b.add('cactus', icoC(0.24 * scale, 0, x, ground + h, z, 1, 0.9, 1), m);
  if (lod === 'high') {
    const armY = ground + h * (0.35 + hash2(seed, 3, 41) * 0.2);
    const side = seed % 2 === 0 ? 1 : -1;
    const reach = 0.72 * scale;
    b.add('cactus', cylBase(0.15 * scale, 0.17 * scale, reach, 6, x + side * reach * 0.5, armY, z, 0, 0, Math.PI / 2 * -side), m);
    b.add('cactus', cylBase(0.15 * scale, 0.17 * scale, 1.15 * scale, 6, x + side * reach, armY - 0.1, z), m);
    if (hash2(seed, 5, 43) < 0.6) {
      b.add('cactus', cylBase(0.13 * scale, 0.15 * scale, 0.55 * scale, 6, x - side * 0.32 * scale, armY + 0.55 * scale, z, 0, 0, Math.PI / 2 * side), m);
      b.add('cactus', cylBase(0.13 * scale, 0.15 * scale, 0.85 * scale, 6, x - side * 0.62 * scale, armY + 0.45 * scale, z), m);
    }
  }
  ctx.addCollider(x - 0.34 * scale, z - 0.34 * scale, x + 0.34 * scale, z + 0.34 * scale, ground, ground + h, 'cactus');
}

function addDesertRock(ctx: ChunkBuildContext, lod: Lod, x: number, z: number, ground: number, r: number, seed: number, key: 'rock' | 'rock_red' | 'rock_dark', collide: boolean): void {
  const b = ctx.bucket(lod);
  const g = rockGeom(r, x, ground - r * 0.25, z, 1 + hash2(seed, 1, 51) * 0.5, 0.7 + hash2(seed, 2, 53) * 0.5, 1 + hash2(seed, 3, 55) * 0.4, seed, undefined);
  b.add(key, g, ctx.mats);
  if (collide) ctx.addCollider(x - r * 0.85, z - r * 0.85, x + r * 0.85, z + r * 0.85, ground - 0.5, ground + r * 0.9, 'rock');
}

function scatterCountryside(ctx: ChunkBuildContext, lod: Lod): void {
  const minX = chunkMin(ctx.cx), minZ = chunkMin(ctx.cz);
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  const seedBase = ctx.cx * 131 + ctx.cz * 977;
  // --- Pines (denser in forest noise zones) ---
  const tries = 110;
  for (let k = 0; k < tries; k++) {
    const hx = hash2(seedBase + k, k * 7 + 1, 9001);
    const hz = hash2(k * 3 + 2, seedBase + k, 9002);
    const x = minX + 4 + hx * (WORLD.chunk - 8);
    const z = minZ + 4 + hz * (WORLD.chunk - 8);
    if (z > CITY.minZ - 32) continue;
    if (regionAt(x, z) !== 'countryside') continue;
    const h = terrainHeight(x, z);
    if (h < 0.2) continue;
    if (inBlockedZone(x, z, 10)) continue;
    if (Math.hypot(x - LAKE.x, z - LAKE.z) < 570) continue;
    const forest = fbm(x * 0.0032 + 11.3, z * 0.0032 + 4.7, 3, 444) + smoothstep(20, 70, h) * 0.35 - smoothstep(120, 170, h) * 0.6;
    const prob = clamp((forest - 0.38) * 2.4, 0.04, 0.92);
    if (hash2(seedBase + k, k, 9003) > prob) continue;
    if (ROADS.isNearRoad(x, z, 4.5)) continue;
    if (nearKeepClear(x, z, 2)) continue;
    const n = terrainNormal(x, z, 2.5);
    if (n.ny < 0.78) continue;
    addPine(ctx, lod, x, z, h, 0.85 + hash2(k, seedBase, 9004) * 0.7, 9000 + k + ctx.cx * 7);
  }
  // --- Broadleaf trees (lower, flatter ground, fewer) ---
  for (let k = 0; k < 36; k++) {
    const x = minX + 6 + hash2(seedBase + k, 17 + k, 9011) * (WORLD.chunk - 12);
    const z = minZ + 6 + hash2(908 + k, seedBase + k, 9012) * (WORLD.chunk - 12);
    if (z > CITY.minZ - 40 || regionAt(x, z) !== 'countryside') continue;
    if (inBlockedZone(x, z, 12)) continue;
    if (Math.hypot(x - LAKE.x, z - LAKE.z) < 585) continue;
    const h = terrainHeight(x, z);
    if (h < 1.2 || h > 62) continue;
    if (hash2(seedBase + k, k, 9013) > 0.55) continue;
    if (ROADS.isNearRoad(x, z, 5)) continue;
    if (nearKeepClear(x, z, 2)) continue;
    if (terrainNormal(x, z, 2.5).ny < 0.82) continue;
    addBroadleaf(ctx, lod, x, z, h, 0.85 + hash2(k, 5, 9014) * 0.55, 9100 + k);
  }
  // --- Bushes ---
  for (let k = 0; k < 30; k++) {
    const x = minX + 5 + hash2(seedBase + k, 31 + k, 9021) * (WORLD.chunk - 10);
    const z = minZ + 5 + hash2(77 + k, seedBase + k, 9022) * (WORLD.chunk - 10);
    if (z > CITY.minZ - 30 || regionAt(x, z) !== 'countryside') continue;
    if (inBlockedZone(x, z, 6)) continue;
    if (Math.hypot(x - LAKE.x, z - LAKE.z) < 545) continue;
    if (hash2(seedBase + k, k, 9023) > 0.6) continue;
    if (ROADS.isNearRoad(x, z, 3)) continue;
    if (nearKeepClear(x, z, 0)) continue;
    const h = terrainHeight(x, z);
    if (h > 95) continue;
    const s = 0.7 + hash2(k, 3, 9024) * 0.7;
    b.add(k % 3 === 0 ? 'dry_shrub' : 'shrub', icoC(0.78 * s, 0, x, h + 0.5 * s, z, 1.15, 0.72, 1.15, k), m);
    if (lod === 'high') b.add(k % 3 === 0 ? 'dry_shrub' : 'shrub', icoC(0.55 * s, 0, x + 0.6 * s, h + 0.38 * s, z + 0.25 * s, 1.1, 0.7, 1.1, k + 1), m);
  }
  // --- Rocks ---
  for (let k = 0; k < 8; k++) {
    const x = minX + 8 + hash2(seedBase + k, 41 + k, 9031) * (WORLD.chunk - 16);
    const z = minZ + 8 + hash2(93 + k, seedBase + k, 9032) * (WORLD.chunk - 16);
    if (z > CITY.minZ - 32 || regionAt(x, z) !== 'countryside') continue;
    if (inBlockedZone(x, z, 8)) continue;
    if (Math.hypot(x - LAKE.x, z - LAKE.z) < 555) continue;
    if (ROADS.isNearRoad(x, z, 4)) continue;
    if (nearKeepClear(x, z, 1)) continue;
    const r = 0.7 + hash2(k, 7, 9033) * 1.9;
    addDesertRock(ctx, lod, x, z, terrainHeight(x, z) + 0.2, r, 9300 + k, k % 2 === 0 ? 'rock' : 'rock_dark', r > 1.25);
  }
  // --- Occasional log cabin near a road ---
  const cabinRoll = hash2(ctx.cx * 3 + 1, ctx.cz * 5 + 2, 9041);
  if (cabinRoll < 0.14 && ctx.cz <= 10) {
    for (let attempt = 0; attempt < 6; attempt++) {
      const x = minX + 60 + hash2(seedBase + attempt, 57, 9042) * (WORLD.chunk - 120);
      const z = minZ + 60 + hash2(59, seedBase + attempt, 9043) * (WORLD.chunk - 120);
      if (z > CITY.minZ - 70 || inBlockedZone(x, z, 24) || Math.hypot(x - LAKE.x, z - LAKE.z) < 600) continue;
      if (ROADS.isNearRoad(x, z, 12)) continue;
      if (nearKeepClear(x, z, 14)) continue;
      if (terrainNormal(x, z, 3).ny < 0.9) continue;
      const gy = terrainHeight(x, z);
      const hh = { hx: x, hz: z, hw: 9, hd: 7.5, h: 3.2, style: 'wood_cabin', roof: 'gable' as const, roofMat: 'roof_metal', rise: 2.2 };
      const info = FACADE_INFO.wood_cabin;
      const { sides, top } = facadeFaces(hh.hw, hh.h, hh.hd, x, gy, z, info.tileW, info.tileH, 6);
      b.add('facade_wood_cabin', sides, m);
      b.add('roof_metal', gableRoofGeom(hh.hw, hh.hd, hh.rise, x, gy + hh.h, z, 0, 0.6), m);
      void top;
      ctx.addCollider(x - 4.5, z - 3.75, x + 4.5, z + 3.75, gy, gy + 6, 'cabin');
      if (lod === 'high') {
        b.add('brick_plain', boxBase(0.8, 6.2, 0.8, x + 2.4, gy, z - 1.4), m);
        b.add('dark_metal', boxC(1.2, 2.2, 0.14, x, gy + 1.1, z + 3.83), m);
        b.add('glass_dark', boxC(2.4, 1.1, 0.12, x, gy + 2.9, z + 3.82), m);
        b.add('lamp_on', boxBase(0.3, 0.3, 0.1, x - 2.2, gy + 2.3, z + 3.86), m);
      }
      break;
    }
  }
}

function scatterDesert(ctx: ChunkBuildContext, lod: Lod): void {
  const minX = chunkMin(ctx.cx), minZ = chunkMin(ctx.cz);
  const maxX = minX + WORLD.chunk, maxZ = minZ + WORLD.chunk;
  const b = ctx.bucket(lod);
  const m = ctx.mats;
  const seedBase = ctx.cx * 173 + ctx.cz * 1013;
  // Skip chunks that are fully inside the city region (the desert starts at x > 400 or so).
  if (regionAt(minX + 20, minZ + 20) !== 'desert' && regionAt(maxX - 20, maxZ - 20) !== 'desert' &&
      regionAt(maxX - 20, minZ + 20) !== 'desert' && regionAt(minX + 20, maxZ - 20) !== 'desert') return;

  // --- Mesas ---
  const mesaSpots: Array<{ x: number; z: number; r: number }> = [];
  if (ctx.cx === 21 && ctx.cz === 20) {
    mesaSpots.push({ x: 3985, z: 3395, r: 34 });
  } else if (hash2(ctx.cx * 7 + 3, ctx.cz * 11 + 5, 9201) < 0.42) {
    const mx = minX + 110 + hash2(seedBase + 3, 71, 9202) * (WORLD.chunk - 220);
    const mz = minZ + 110 + hash2(73, seedBase + 3, 9203) * (WORLD.chunk - 220);
    const r = 26 + hash2(seedBase, 5, 9204) * 18;
    if (regionAt(mx, mz) === 'desert' && !inBlockedZone(mx, mz, 70) && !ROADS.isNearRoad(mx, mz, 48) && !nearKeepClear(mx, mz, 70)) {
      mesaSpots.push({ x: mx, z: mz, r });
    }
  }
  for (const ms of mesaSpots) {
    const gy = terrainHeight(ms.x, ms.z);
    const h1 = 15 + hash2(Math.round(ms.x), Math.round(ms.z), 9210) * 13;
    const h2 = 9 + hash2(Math.round(ms.x), Math.round(ms.z), 9211) * 9;
    const h3 = 3 + hash2(Math.round(ms.x), Math.round(ms.z), 9212) * 4;
    const r1 = ms.r, r2 = ms.r * 0.72, r3 = ms.r * 0.48;
    const rot = hash2(Math.round(ms.x), Math.round(ms.z), 9213) * 3;
    const key = (Math.round(ms.x + ms.z) % 2 === 0) ? 'rock_red' : 'rock';
    b.add(key, cylBase(r2 * 0.94, r1, h1, 11, ms.x, gy - 3, ms.z, 0, rot), m);
    b.add(key, cylBase(r3 * 1.02, r2, h2, 10, ms.x + 2, gy - 3 + h1, ms.z - 1.5, 0, rot + 0.5), m);
    b.add(key, cylBase(r3 * 0.7, r3, h3, 9, ms.x + 2, gy - 3 + h1 + h2, ms.z - 1.5, 0, rot + 1.1), m);
    ctx.addCollider(ms.x - r1 * 0.86, ms.z - r1 * 0.86, ms.x + r1 * 0.86, ms.z + r1 * 0.86, gy - 2, gy + h1 + h2 + h3, 'mesa');
    // Rubble at the base
    for (let k = 0; k < 5; k++) {
      const a = (k / 5) * Math.PI * 2 + rot;
      const rx = ms.x + Math.cos(a) * (r1 + 4 + k * 1.5), rz = ms.z + Math.sin(a) * (r1 + 4 + k * 1.5);
      if (ROADS.isNearRoad(rx, rz, 4) || nearKeepClear(rx, rz, 2)) continue;
      addDesertRock(ctx, lod, rx, rz, terrainHeight(rx, rz) + 0.1, 2.2 + (k % 3) * 1.1, 9220 + k, 'rock_red', true);
    }
  }

  // --- Cacti, dry shrubs, rocks, desert trees ---
  const tryPoint = (seed: number, kind: number): void => {
    const x = minX + 8 + hash2(seedBase + seed, seed * 5 + 1, 9301) * (WORLD.chunk - 16);
    const z = minZ + 8 + hash2(seed * 3 + 2, seedBase + seed, 9302) * (WORLD.chunk - 16);
    if (regionAt(x, z) !== 'desert') return;
    if (inBlockedZone(x, z, 12)) return;
    if (ROADS.isNearRoad(x, z, kind === 3 ? 8 : 4)) return;
    if (nearKeepClear(x, z, kind === 3 ? 10 : 2)) return;
    for (const ms of mesaSpots) if (Math.hypot(x - ms.x, z - ms.z) < ms.r + 10) return;
    const h = terrainHeight(x, z);
    const ny = terrainNormal(x, z, 2.5).ny;
    if (kind === 0) {
      // Cactus
      if (ny < 0.9) return;
      addCactus(ctx, lod, x, z, h, 0.85 + hash2(seed, seedBase, 9303) * 0.55, 9300 + seed);
    } else if (kind === 1) {
      // Dry shrub cluster
      const s = 0.65 + hash2(seed, 7, 9304) * 0.75;
      b.add('dry_shrub', icoC(0.8 * s, 0, x, h + 0.45 * s, z, 1.2, 0.65, 1.2, seed), m);
      if (lod === 'high') {
        b.add('dry_shrub', icoC(0.55 * s, 0, x + 0.65 * s, h + 0.34 * s, z - 0.3 * s, 1.15, 0.7, 1.15, seed + 2), m);
        b.add('dry_shrub', icoC(0.45 * s, 0, x - 0.55 * s, h + 0.3 * s, z + 0.4 * s, 1.1, 0.7, 1.1, seed + 3), m);
      }
    } else if (kind === 2) {
      // Rock pile
      const r = 0.6 + hash2(seed, 11, 9305) * 1.6;
      addDesertRock(ctx, lod, x, z, h + 0.15, r, 9400 + seed, seed % 3 === 0 ? 'rock_dark' : 'rock_red', r > 1.1);
      if (lod === 'high') addDesertRock(ctx, lod, x + r * 0.9, z + r * 0.5, h + 0.1, r * 0.55, 9450 + seed, 'rock_red', false);
    } else {
      // Desert tree (palo verde / mesquite) or palm oasis
      if (ny < 0.92) return;
      addTownTree(ctx, lod, x, z, h, 0.8 + hash2(seed, 13, 9306) * 0.35, 9500 + seed, seed % 3 === 0 ? 'palm' : 'broad');
    }
  };
  for (let k = 0; k < 26; k++) { if (hash2(seedBase + k, k, 9307) < 0.72) tryPoint(k, 0); }
  for (let k = 0; k < 40; k++) { if (hash2(seedBase + k, k + 50, 9308) < 0.7) tryPoint(k + 100, 1); }
  for (let k = 0; k < 16; k++) { if (hash2(seedBase + k, k + 90, 9309) < 0.75) tryPoint(k + 200, 2); }
  for (let k = 0; k < 6; k++) { if (hash2(seedBase + k, k + 130, 9310) < 0.4) tryPoint(k + 300, 3); }

  // --- Abandoned shack (rare) ---
  if (hash2(ctx.cx * 3 + 5, ctx.cz * 7 + 1, 9601) < 0.16) {
    for (let attempt = 0; attempt < 5; attempt++) {
      const x = minX + 70 + hash2(seedBase + attempt, 21, 9602) * (WORLD.chunk - 140);
      const z = minZ + 70 + hash2(23, seedBase + attempt, 9603) * (WORLD.chunk - 140);
      if (regionAt(x, z) !== 'desert' || inBlockedZone(x, z, 25)) continue;
      if (ROADS.isNearRoad(x, z, 12) || nearKeepClear(x, z, 14)) continue;
      if (mesaSpots.some((ms) => Math.hypot(x - ms.x, z - ms.z) < ms.r + 18)) continue;
      if (terrainNormal(x, z, 3).ny < 0.93) continue;
      const gy = terrainHeight(x, z) - 0.1;
      addTownBuilding(ctx, lod, x, z, 8.5, 5.5, 2.8, 'trailer', gy, 1, {
        roof: 'gable', roofMat: 'roof_metal', rise: 1.2, details: false,
      });
      // Broken roof panel / leaned sheet
      if (lod === 'high') {
        b.add('rust_metal', boxC(4.2, 0.1, 2.2, x + 4.6, gy + 1.7, z + 1.2, 0.4, 0.0, 0.5), m);
        b.add('wood_dark', boxBase(0.16, 1.9, 0.16, x - 5.5, gy, z + 2), m);
        b.add('wood_dark', boxBase(0.16, 1.9, 0.16, x - 5.5, gy, z - 1.6), m);
      }
      break;
    }
  }
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

export function buildWildChunk(ctx: ChunkBuildContext, lod: Lod): void {
  buildTerrainMesh(ctx, lod);
  buildWildRoads(ctx, lod);
  buildBridge(ctx, lod);
  if (ctx.cx === TUNNEL_CHUNK.cx && ctx.cz === TUNNEL_CHUNK.cz) buildTunnelFull(ctx, lod);
  buildPiersForChunk(ctx, lod);

  const tblocks = ensureTownBlocks().get(`${ctx.cx},${ctx.cz}`);
  if (tblocks) {
    for (const blk of tblocks) buildTownBlock(ctx, blk, lod);
  }
  buildFarmsForChunk(ctx, lod);
  buildAirstrip(ctx, lod);
  buildRefinery(ctx, lod);

  // Scatter by region (chunks can touch more than one region; use chunk centre)
  const ccx = chunkMid(ctx.cx), ccz = chunkMid(ctx.cz);
  const region = regionAt(ccx, ccz);
  if (region === 'countryside') scatterCountryside(ctx, lod);
  else if (region === 'desert') scatterDesert(ctx, lod);
}

void bayBridgeProjection; void clamp;
