// Cached sign, billboard and neon materials for buildings and landmarks.
import * as THREE from 'three';
import { TEX } from './textures';

const signCache = new Map<string, THREE.MeshBasicMaterial>();
const billboardCache = new Map<string, THREE.MeshBasicMaterial>();
const neonCache = new Map<string, THREE.MeshBasicMaterial>();
let plaqueMat: THREE.MeshBasicMaterial | null = null;

export interface SignOpts { fg?: string; bg?: string; sub?: string; accent?: string; vertical?: boolean }

export function signMat(text: string, opts: SignOpts = {}): THREE.MeshBasicMaterial {
  const key = text + '|' + JSON.stringify(opts);
  let m = signCache.get(key);
  if (!m) {
    const tex = TEX.sign(text, opts);
    m = new THREE.MeshBasicMaterial({ map: tex, toneMapped: false, side: THREE.DoubleSide });
    m.name = `sign:${text}`;
    signCache.set(key, m);
  }
  return m;
}

export function billboardMat(title: string, sub: string, mode: 'sunset' | 'teal' | 'gold' | 'night'): THREE.MeshBasicMaterial {
  const key = `${title}|${sub}|${mode}`;
  let m = billboardCache.get(key);
  if (!m) {
    m = new THREE.MeshBasicMaterial({ map: TEX.billboard(title, sub, mode), toneMapped: false, side: THREE.DoubleSide });
    billboardCache.set(key, m);
  }
  return m;
}

export function neonMat(color: string | number): THREE.MeshBasicMaterial {
  const key = String(color);
  let m = neonCache.get(key);
  if (!m) {
    m = new THREE.MeshBasicMaterial({ color: new THREE.Color(color), toneMapped: false, side: THREE.DoubleSide });
    neonCache.set(key, m);
  }
  return m;
}

/** Shared digit-atlas material for the small address plaques beside building doors. */
export function plaqueAtlasMat(): THREE.MeshBasicMaterial {
  if (plaqueMat) return plaqueMat;
  const c = document.createElement('canvas');
  c.width = 512; c.height = 64;
  const ctx = c.getContext('2d')!;
  ctx.clearRect(0, 0, 512, 64);
  ctx.fillStyle = '#ffe3b0';
  ctx.font = '700 46px "Arial Black", Arial, sans-serif';
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  for (let i = 0; i < 10; i++) ctx.fillText(String(i), i * 48 + 24, 34);
  const tex = new THREE.CanvasTexture(c);
  tex.colorSpace = THREE.SRGBColorSpace;
  tex.anisotropy = 4;
  tex.needsUpdate = true;
  const m = new THREE.MeshBasicMaterial({ map: tex, transparent: true, alphaTest: 0.15, toneMapped: false, side: THREE.DoubleSide });
  m.name = 'plaque_atlas';
  plaqueMat = m;
  return m;
}

/** Geometry for a short address number using the shared digit atlas, facing +Z before rotation. */
export function plaqueTextGeometry(text: string, charH: number, x: number, y: number, z: number, ry = 0): THREE.BufferGeometry {
  const digits = text.replace(/[^0-9]/g, '');
  const charW = charH * 0.56;
  const total = Math.max(1, digits.length) * charW;
  const pos: number[] = [];
  const uv: number[] = [];
  const nor: number[] = [];
  const c = Math.cos(ry), s = Math.sin(ry);
  const nx = s, nz = c;
  const put = (lx: number, ly: number, lz: number, u: number, v: number) => {
    pos.push(lx * c + lz * s + x, ly + y, -lx * s + lz * c + z);
    uv.push(u, v);
    nor.push(nx, 0, nz);
  };
  for (let i = 0; i < digits.length; i++) {
    const d = digits.charCodeAt(i) - 48;
    if (d < 0 || d > 9) continue;
    const lx0 = i * charW - total / 2;
    const lx1 = lx0 + charW;
    const ly0 = -charH / 2, ly1 = charH / 2;
    const u0 = (d * 48) / 512, u1 = ((d + 1) * 48) / 512;
    const v0 = 0.08, v1 = 0.92;
    put(lx0, ly0, 0, u0, v0); put(lx1, ly0, 0, u1, v0); put(lx1, ly1, 0, u1, v1);
    put(lx0, ly0, 0, u0, v0); put(lx1, ly1, 0, u1, v1); put(lx0, ly1, 0, u0, v1);
  }
  const g = new THREE.BufferGeometry();
  g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
  g.setAttribute('normal', new THREE.Float32BufferAttribute(nor, 3));
  g.setAttribute('uv', new THREE.Float32BufferAttribute(uv, 2));
  return g;
}
