// Geometry construction helpers and chunk geometry buckets.
import * as THREE from 'three';
import { mergeGeometries } from 'three/examples/jsm/utils/BufferGeometryUtils.js';
import type { GameMaterials } from './materials';

export type Vec3 = [number, number, number];

export function nonIndexed(g: THREE.BufferGeometry): THREE.BufferGeometry {
  return g.index ? g.toNonIndexed() : g;
}

export function mergeGeoms(geoms: THREE.BufferGeometry[]): THREE.BufferGeometry | null {
  if (geoms.length === 0) return null;
  if (geoms.length === 1) return geoms[0];
  const merged = mergeGeometries(geoms, false);
  if (!merged) {
    // Fallback: merge manually if attributes differ.
    console.warn('mergeGeometries returned null; returning first geometry');
    return geoms[0];
  }
  for (const g of geoms) g.dispose();
  return merged;
}

// Transform a geometry (non-indexed clone): scale, rotate X/Y/Z, translate.
export function xf(geom: THREE.BufferGeometry, x: number, y: number, z: number,
  rx = 0, ry = 0, rz = 0, sx = 1, sy = 1, sz = 1): THREE.BufferGeometry {
  const g = nonIndexed(geom);
  if (sx !== 1 || sy !== 1 || sz !== 1) g.scale(sx, sy, sz);
  if (rx) g.rotateX(rx);
  if (ry) g.rotateY(ry);
  if (rz) g.rotateZ(rz);
  g.translate(x, y, z);
  return g;
}

// Box whose base sits at baseY.
export function boxBase(w: number, h: number, d: number, x: number, baseY: number, z: number, ry = 0): THREE.BufferGeometry {
  const g = nonIndexed(new THREE.BoxGeometry(w, h, d));
  if (ry) g.rotateY(ry);
  g.translate(x, baseY + h / 2, z);
  return g;
}

// Box centred at (x, y, z).
export function boxC(w: number, h: number, d: number, x: number, y: number, z: number, ry = 0, rx = 0, rz = 0): THREE.BufferGeometry {
  const g = nonIndexed(new THREE.BoxGeometry(w, h, d));
  if (rx) g.rotateX(rx);
  if (ry) g.rotateY(ry);
  if (rz) g.rotateZ(rz);
  g.translate(x, y, z);
  return g;
}

export function cylBase(rTop: number, rBottom: number, h: number, seg: number, x: number, baseY: number, z: number, rx = 0, ry = 0, rz = 0): THREE.BufferGeometry {
  const g = nonIndexed(new THREE.CylinderGeometry(rTop, rBottom, h, seg, 1, false));
  if (rx) g.rotateX(rx);
  if (ry) g.rotateY(ry);
  if (rz) g.rotateZ(rz);
  g.translate(x, baseY + h / 2, z);
  return g;
}

export function cylC(rTop: number, rBottom: number, h: number, seg: number, x: number, y: number, z: number, rx = 0, ry = 0, rz = 0): THREE.BufferGeometry {
  const g = nonIndexed(new THREE.CylinderGeometry(rTop, rBottom, h, seg, 1, false));
  if (rx) g.rotateX(rx);
  if (ry) g.rotateY(ry);
  if (rz) g.rotateZ(rz);
  g.translate(x, y, z);
  return g;
}

export function coneBase(r: number, h: number, seg: number, x: number, baseY: number, z: number, ry = 0): THREE.BufferGeometry {
  const g = nonIndexed(new THREE.ConeGeometry(r, h, seg, 1, false));
  if (ry) g.rotateY(ry);
  g.translate(x, baseY + h / 2, z);
  return g;
}

export function sphereC(r: number, wSeg: number, hSeg: number, x: number, y: number, z: number, sx = 1, sy = 1, sz = 1): THREE.BufferGeometry {
  const g = nonIndexed(new THREE.SphereGeometry(r, wSeg, hSeg));
  if (sx !== 1 || sy !== 1 || sz !== 1) g.scale(sx, sy, sz);
  g.translate(x, y, z);
  return g;
}

export function icoC(r: number, detail: number, x: number, y: number, z: number, sx = 1, sy = 1, sz = 1, ry = 0): THREE.BufferGeometry {
  let g: THREE.BufferGeometry = new THREE.IcosahedronGeometry(r, detail);
  g = nonIndexed(g);
  if (sx !== 1 || sy !== 1 || sz !== 1) g.scale(sx, sy, sz);
  if (ry) g.rotateY(ry);
  g.translate(x, y, z);
  g.computeVertexNormals();
  return g;
}

// A plane on the XZ ground plane with world-scaled UVs. Faces +Y.
export function planeTop(w: number, d: number, x: number, y: number, z: number, uMeters = 4, vMeters = uMeters, ry = 0): THREE.BufferGeometry {
  const g = nonIndexed(new THREE.PlaneGeometry(w, d, 1, 1));
  const uv = g.attributes.uv as THREE.BufferAttribute;
  for (let i = 0; i < uv.count; i++) uv.setXY(i, (uv.getX(i) * w) / uMeters, (uv.getY(i) * d) / vMeters);
  g.rotateX(-Math.PI / 2);
  if (ry) g.rotateY(ry);
  g.translate(x, y, z);
  return g;
}

// Vertical quad facing +Z before rotation. Useful for signs and windows.
export function quadVert(w: number, h: number, x: number, y: number, z: number, ry = 0): THREE.BufferGeometry {
  const g = nonIndexed(new THREE.PlaneGeometry(w, h, 1, 1));
  if (ry) g.rotateY(ry);
  g.translate(x, y, z);
  return g;
}

// Flat ribbon between two XZ points with optional different heights. Faces +Y.
export function stripQuad(x1: number, z1: number, x2: number, z2: number, width: number, y1: number, y2: number): THREE.BufferGeometry {
  const dx = x2 - x1;
  const dz = z2 - z1;
  const len = Math.hypot(dx, dz) || 1;
  const nx = -dz / len;
  const nz = dx / len;
  const hw = width / 2;
  const ax = x1 + nx * hw, az = z1 + nz * hw;
  const bx = x1 - nx * hw, bz = z1 - nz * hw;
  const cx = x2 - nx * hw, cz = z2 - nz * hw;
  const ex = x2 + nx * hw, ez = z2 + nz * hw;
  const pos = new Float32Array([
    ax, y1, az, bx, y1, bz, cx, y2, cz,
    ax, y1, az, cx, y2, cz, ex, y2, ez,
  ]);
  const uLen = len / 6;
  const uW = width / 6;
  const uv = new Float32Array([
    0, 0, 0, uW, uLen, uW,
    0, 0, uLen, uW, uLen, 0,
  ]);
  const nor = new Float32Array([
    0, 1, 0, 0, 1, 0, 0, 1, 0,
    0, 1, 0, 0, 1, 0, 0, 1, 0,
  ]);
  const g = new THREE.BufferGeometry();
  g.setAttribute('position', new THREE.BufferAttribute(pos, 3));
  g.setAttribute('normal', new THREE.BufferAttribute(nor, 3));
  g.setAttribute('uv', new THREE.BufferAttribute(uv, 2));
  return g;
}

// Flat road marking strip that follows the ground; faces +Y.
export function flatMark(x1: number, z1: number, x2: number, z2: number, width: number, y: number): THREE.BufferGeometry {
  const g = stripQuad(x1, z1, x2, z2, width, y, y);
  return g;
}

// Extrudes a box body with different top and bottom footprints. Base sits on y=0.
// Ideal for car cabins, bonnets, boat hulls and wedges.
export function frustumGeo(wB: number, dB: number, wT: number, dT: number, h: number, topOffsetX = 0, topOffsetZ = 0): THREE.BufferGeometry {
  const b0: Vec3 = [-wB / 2, 0, -dB / 2];
  const b1: Vec3 = [wB / 2, 0, -dB / 2];
  const b2: Vec3 = [wB / 2, 0, dB / 2];
  const b3: Vec3 = [-wB / 2, 0, dB / 2];
  const ox = topOffsetX, oz = topOffsetZ;
  const t0: Vec3 = [-wT / 2 + ox, h, -dT / 2 + oz];
  const t1: Vec3 = [wT / 2 + ox, h, -dT / 2 + oz];
  const t2: Vec3 = [wT / 2 + ox, h, dT / 2 + oz];
  const t3: Vec3 = [-wT / 2 + ox, h, dT / 2 + oz];
  const tris: Vec3[][] = [
    // -z back
    [b0, b1, t1], [b0, t1, t0],
    // +z front
    [b3, b2, t2], [b3, t2, t3],
    // +x right
    [b2, b1, t1], [b2, t1, t2],
    // -x left
    [b0, b3, t3], [b0, t3, t0],
    // +y top
    [t3, t2, t1], [t3, t1, t0],
    // -y bottom
    [b0, b1, b2], [b0, b2, b3],
  ];
  const pos: number[] = [];
  const uv: number[] = [];
  for (const tri of tris) {
    for (let i = 0; i < 3; i++) {
      const v = tri[i];
      pos.push(v[0], v[1], v[2]);
      uv.push((v[0] + v[2] * 0.3) * 0.35, (v[1] + v[2] * 0.2) * 0.35);
    }
  }
  const g = new THREE.BufferGeometry();
  g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
  g.setAttribute('uv', new THREE.Float32BufferAttribute(uv, 2));
  g.computeVertexNormals();
  return g;
}

// A gabled roof with ridge running along local X; slopes fall toward +Z and -Z.
export function gableRoofGeom(w: number, d: number, rise: number, x: number, baseY: number, z: number,
  ry = 0, overhang = 0.45, thickness = 0): THREE.BufferGeometry {
  const hw = w / 2 + overhang;
  const hd = d / 2 + overhang;
  const A: Vec3 = [-hw, 0, -hd];
  const B: Vec3 = [hw, 0, -hd];
  const C: Vec3 = [hw, 0, hd];
  const D: Vec3 = [-hw, 0, hd];
  const R1: Vec3 = [-hw, rise, 0];
  const R2: Vec3 = [hw, rise, 0];
  const tris: Vec3[][] = [
    [A, R1, R2], [A, R2, B],       // -z slope
    [C, R2, R1], [C, R1, D],       // +z slope
    [C, B, R2],                    // +x gable
    [A, D, R1],                    // -x gable
  ];
  const pos: number[] = [];
  const uv: number[] = [];
  for (const tri of tris) {
    for (const v of tri) {
      pos.push(v[0], v[1], v[2]);
      uv.push(v[0] * 0.28, (v[2] + v[1]) * 0.28);
    }
  }
  const g = new THREE.BufferGeometry();
  g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
  g.setAttribute('uv', new THREE.Float32BufferAttribute(uv, 2));
  g.computeVertexNormals();
  if (ry) g.rotateY(ry);
  g.translate(x, baseY, z);
  void thickness;
  return g;
}

// Four-sided pyramid roof (aligned to world axes) with eaves.
export function pyramidRoofGeom(w: number, d: number, rise: number, x: number, baseY: number, z: number, overhang = 0.5): THREE.BufferGeometry {
  const ww = w + overhang * 2;
  const dd = d + overhang * 2;
  const g = new THREE.ConeGeometry(Math.SQRT1_2, 1, 4, 1, false).toNonIndexed();
  g.rotateY(Math.PI / 4);
  g.scale(ww, rise, dd);
  g.computeVertexNormals();
  g.translate(x, baseY + rise / 2, z);
  return g;
}

// Box split into facade side faces (UVs scaled to the facade tile) and a roof top face.
export function facadeFaces(w: number, h: number, d: number, x: number, baseY: number, z: number,
  tileW: number, tileH: number, roofTile = 8): { sides: THREE.BufferGeometry; top: THREE.BufferGeometry; bottom: THREE.BufferGeometry } {
  const src = new THREE.BoxGeometry(w, h, d).toNonIndexed();
  const pos = src.attributes.position as THREE.BufferAttribute;
  const nor = src.attributes.normal as THREE.BufferAttribute;
  const uv = src.attributes.uv as THREE.BufferAttribute;
  // BoxGeometry face order: +x, -x, +y, -y, +z, -z. Six vertices per face.
  for (let face = 0; face < 6; face++) {
    for (let k = 0; k < 6; k++) {
      const i = face * 6 + k;
      let u = uv.getX(i);
      let v = uv.getY(i);
      if (face === 0 || face === 1) { u *= d / tileW; v *= h / tileH; }
      else if (face === 2) { u *= w / roofTile; v *= d / roofTile; }
      else if (face === 3) { u *= w / tileW; v *= d / tileW; }
      else { u *= w / tileW; v *= h / tileH; }
      uv.setXY(i, u, v);
    }
  }
  const takeFaces = (faces: number[]): THREE.BufferGeometry => {
    const p: number[] = [], n: number[] = [], u: number[] = [];
    for (const f of faces) {
      for (let k = 0; k < 6; k++) {
        const i = f * 6 + k;
        p.push(pos.getX(i), pos.getY(i), pos.getZ(i));
        n.push(nor.getX(i), nor.getY(i), nor.getZ(i));
        u.push(uv.getX(i), uv.getY(i));
      }
    }
    const g = new THREE.BufferGeometry();
    g.setAttribute('position', new THREE.Float32BufferAttribute(p, 3));
    g.setAttribute('normal', new THREE.Float32BufferAttribute(n, 3));
    g.setAttribute('uv', new THREE.Float32BufferAttribute(u, 2));
    g.translate(x, baseY + h / 2, z);
    return g;
  };
  const sides = takeFaces([0, 1, 4, 5]);
  const top = takeFaces([2]);
  const bottom = takeFaces([3]);
  src.dispose();
  return { sides, top, bottom };
}

// Low-poly rock: an irregular icosahedron with noise displacement and flat normals.
export function rockGeom(r: number, x: number, baseY: number, z: number, sx = 1, sy = 0.8, sz = 1, seed = 1, colorize?: string): THREE.BufferGeometry {
  const g = new THREE.IcosahedronGeometry(r, 1).toNonIndexed();
  const pos = g.attributes.position as THREE.BufferAttribute;
  for (let i = 0; i < pos.count; i++) {
    const px = pos.getX(i), py = pos.getY(i), pz = pos.getZ(i);
    const n = 0.82 + 0.36 * Math.abs(Math.sin(px * 1.7 + seed * 3.1) * Math.cos(pz * 1.3 + py * 1.9 + seed));
    pos.setXYZ(i, px * n * sx, (py * n * 0.5 + 0.46) * r * sy + baseY, pz * n * sz);
  }
  if (colorize) {
    const c = new THREE.Color(colorize);
    const cols = new Float32Array(pos.count * 3);
    for (let i = 0; i < pos.count; i++) { cols[i * 3] = c.r; cols[i * 3 + 1] = c.g; cols[i * 3 + 2] = c.b; }
    g.setAttribute('color', new THREE.BufferAttribute(cols, 3));
  }
  g.computeVertexNormals();
  g.translate(x, 0, z);
  return g;
}

export function setVertexColor(g: THREE.BufferGeometry, color: THREE.Color | string): THREE.BufferGeometry {
  const c = color instanceof THREE.Color ? color : new THREE.Color(color);
  const count = g.attributes.position.count;
  const arr = new Float32Array(count * 3);
  for (let i = 0; i < count; i++) { arr[i * 3] = c.r; arr[i * 3 + 1] = c.g; arr[i * 3 + 2] = c.b; }
  if (g.attributes.color) g.deleteAttribute('color');
  g.setAttribute('color', new THREE.BufferAttribute(arr, 3));
  return g;
}

// ---------------------------------------------------------------------------
// Bucket collector
// ---------------------------------------------------------------------------

export interface ExtraMeshSpec {
  geom: THREE.BufferGeometry;
  mat: THREE.Material;
  castShadow?: boolean;
  receiveShadow?: boolean;
  renderOrder?: number;
}

export class GeoBucket {
  private map = new Map<string, { mat: THREE.Material; list: THREE.BufferGeometry[] }>();
  private ownMats: Array<{ mat: THREE.Material; list: THREE.BufferGeometry[] }> = [];
  extras: ExtraMeshSpec[] = [];

  add(key: string, geom: THREE.BufferGeometry, mats: GameMaterials): void {
    let b = this.map.get(key);
    if (!b) {
      b = { mat: mats.get(key), list: [] };
      this.map.set(key, b);
    }
    b.list.push(geom);
  }

  addMat(mat: THREE.Material, geom: THREE.BufferGeometry): void {
    this.ownMats.push({ mat, list: [geom] });
  }

  addExtra(spec: ExtraMeshSpec): void {
    this.extras.push(spec);
  }

  get empty(): boolean {
    return this.map.size === 0 && this.ownMats.length === 0 && this.extras.length === 0;
  }

  // Merges everything into meshes inside a new group.
  buildGroup(name: string, opts: { castShadow: boolean; receiveShadow: boolean }): THREE.Group {
    const group = new THREE.Group();
    group.name = name;
    for (const [key, b] of this.map) {
      if (b.list.length === 0) continue;
      const merged = mergeGeoms(b.list);
      if (!merged) continue;
      merged.computeBoundingSphere();
      const mesh = new THREE.Mesh(merged, b.mat);
      mesh.name = key;
      mesh.castShadow = opts.castShadow && !['ground', 'asphalt', 'marking_white', 'marking_yellow', 'sidewalk', 'dirt_road', 'grass_tuft'].includes(key);
      mesh.receiveShadow = opts.receiveShadow;
      mesh.matrixAutoUpdate = false;
      group.add(mesh);
    }
    for (const o of this.ownMats) {
      const merged = mergeGeoms(o.list);
      if (!merged) continue;
      const mesh = new THREE.Mesh(merged, o.mat);
      mesh.castShadow = opts.castShadow;
      mesh.receiveShadow = opts.receiveShadow;
      mesh.matrixAutoUpdate = false;
      group.add(mesh);
    }
    for (const ex of this.extras) {
      const mesh = new THREE.Mesh(ex.geom, ex.mat);
      mesh.castShadow = ex.castShadow ?? opts.castShadow;
      mesh.receiveShadow = ex.receiveShadow ?? opts.receiveShadow;
      if (ex.renderOrder !== undefined) mesh.renderOrder = ex.renderOrder;
      mesh.matrixAutoUpdate = false;
      group.add(mesh);
    }
    return group;
  }
}

// Dispose all geometry inside a group but never shared materials.
export function disposeGroup(group: THREE.Object3D): void {
  group.traverse((obj) => {
    const m = obj as THREE.Mesh;
    if (m.geometry) m.geometry.dispose();
  });
}

// A mutable spatial bucket for building primitive props in local space.
export class PartList {
  geoms: THREE.BufferGeometry[] = [];
  push(g: THREE.BufferGeometry): void { this.geoms.push(g); }
  addBox(w: number, h: number, d: number, x: number, baseY: number, z: number, ry = 0): void {
    this.geoms.push(boxBase(w, h, d, x, baseY, z, ry));
  }
  flush(bucket: GeoBucket, key: string, mats: GameMaterials): void {
    for (const g of this.geoms) bucket.add(key, g, mats);
    this.geoms = [];
  }
}
