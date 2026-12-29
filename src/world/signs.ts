// Cached sign, billboard and neon materials for buildings and landmarks.
import * as THREE from 'three';
import { TEX } from './textures';

const signCache = new Map<string, THREE.MeshBasicMaterial>();
const billboardCache = new Map<string, THREE.MeshBasicMaterial>();
const neonCache = new Map<string, THREE.MeshBasicMaterial>();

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
