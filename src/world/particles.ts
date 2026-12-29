// Lightweight CPU particle systems rendered as soft point sprites.
import * as THREE from 'three';
import { TEX } from './textures';

export interface EmitOptions {
  x: number; y: number; z: number;
  vx?: number; vy?: number; vz?: number;
  life?: number;
  size0?: number; size1?: number;
  color0?: THREE.Color | string;
  color1?: THREE.Color | string;
  alpha0?: number; alpha1?: number;
  gravity?: number; drag?: number;
  count?: number;
  spread?: number;
  speed?: number;
}

interface Particle {
  alive: boolean;
  x: number; y: number; z: number;
  vx: number; vy: number; vz: number;
  age: number; life: number;
  size0: number; size1: number;
  r0: number; g0: number; b0: number;
  r1: number; g1: number; b1: number;
  a0: number; a1: number;
  gravity: number; drag: number;
}

const _c0 = new THREE.Color();
const _c1 = new THREE.Color();

export class ParticleSystem {
  readonly points: THREE.Points;
  private particles: Particle[] = [];
  private max: number;
  private posAttr: THREE.BufferAttribute;
  private colAttr: THREE.BufferAttribute;
  private sizeAttr: THREE.BufferAttribute;
  private alphaAttr: THREE.BufferAttribute;
  private material: THREE.ShaderMaterial;
  private cursor = 0;
  private aliveCount = 0;

  constructor(scene: THREE.Object3D, max: number, additive: boolean) {
    this.max = max;
    this.particles = Array.from({ length: max }, () => ({
      alive: false, x: 0, y: 0, z: 0, vx: 0, vy: 0, vz: 0, age: 0, life: 0,
      size0: 1, size1: 1, r0: 1, g0: 1, b0: 1, r1: 1, g1: 1, b1: 1, a0: 1, a1: 0,
      gravity: 0, drag: 0,
    }));
    const geo = new THREE.BufferGeometry();
    this.posAttr = new THREE.BufferAttribute(new Float32Array(max * 3), 3);
    this.colAttr = new THREE.BufferAttribute(new Float32Array(max * 3), 3);
    this.sizeAttr = new THREE.BufferAttribute(new Float32Array(max), 1);
    this.alphaAttr = new THREE.BufferAttribute(new Float32Array(max), 1);
    this.posAttr.setUsage(THREE.DynamicDrawUsage);
    this.colAttr.setUsage(THREE.DynamicDrawUsage);
    this.sizeAttr.setUsage(THREE.DynamicDrawUsage);
    this.alphaAttr.setUsage(THREE.DynamicDrawUsage);
    geo.setAttribute('position', this.posAttr);
    geo.setAttribute('aColor', this.colAttr);
    geo.setAttribute('aSize', this.sizeAttr);
    geo.setAttribute('aAlpha', this.alphaAttr);
    // Points outside the view should not be culled incorrectly.
    const mat = new THREE.ShaderMaterial({
      uniforms: { uScale: { value: 600 }, uMap: { value: TEX.glow } },
      vertexShader: /* glsl */`
        attribute float aSize;
        attribute float aAlpha;
        attribute vec3 aColor;
        uniform float uScale;
        varying vec3 vColor;
        varying float vAlpha;
        void main() {
          vColor = aColor;
          vAlpha = aAlpha;
          vec4 mv = modelViewMatrix * vec4(position, 1.0);
          gl_PointSize = clamp(aSize * uScale / max(0.6, -mv.z), 1.0, 260.0);
          gl_Position = projectionMatrix * mv;
        }
      `,
      fragmentShader: /* glsl */`
        uniform sampler2D uMap;
        varying vec3 vColor;
        varying float vAlpha;
        void main() {
          vec4 tex = texture2D(uMap, gl_PointCoord);
          float a = tex.a * vAlpha;
          if (a < 0.008) discard;
          gl_FragColor = vec4(vColor, a);
          #include <tonemapping_fragment>
          #include <colorspace_fragment>
        }
      `,
      transparent: true,
      depthWrite: false,
      blending: additive ? THREE.AdditiveBlending : THREE.NormalBlending,
    });
    this.material = mat;
    this.points = new THREE.Points(geo, mat);
    this.points.frustumCulled = false;
    this.points.renderOrder = additive ? 12 : 11;
    scene.add(this.points);
  }

  setPixelScale(v: number): void {
    this.material.uniforms.uScale.value = v;
  }

  emit(o: EmitOptions): void {
    const count = o.count ?? 1;
    _c0.set(o.color0 ?? '#ffffff');
    _c1.set(o.color1 ?? o.color0 ?? '#ffffff');
    const spread = o.spread ?? 0.2;
    const speed = o.speed ?? 1;
    for (let n = 0; n < count; n++) {
      let p: Particle | null = null;
      // Find a dead particle starting at cursor.
      for (let tries = 0; tries < this.max; tries++) {
        const idx = (this.cursor + tries) % this.max;
        if (!this.particles[idx].alive) { p = this.particles[idx]; this.cursor = idx + 1; break; }
      }
      if (!p) { p = this.particles[this.cursor % this.max]; this.cursor++; }
      if (!p.alive) this.aliveCount++;
      p.alive = true;
      p.x = o.x + (Math.random() - 0.5) * spread;
      p.y = o.y + (Math.random() - 0.5) * spread;
      p.z = o.z + (Math.random() - 0.5) * spread;
      p.vx = (o.vx ?? 0) + (Math.random() - 0.5) * speed;
      p.vy = (o.vy ?? 0) + (Math.random() - 0.5) * speed * 0.6;
      p.vz = (o.vz ?? 0) + (Math.random() - 0.5) * speed;
      p.age = 0;
      p.life = (o.life ?? 1) * (0.75 + Math.random() * 0.5);
      p.size0 = (o.size0 ?? 0.5) * (0.8 + Math.random() * 0.4);
      p.size1 = (o.size1 ?? p.size0 * 1.5);
      p.r0 = _c0.r; p.g0 = _c0.g; p.b0 = _c0.b;
      p.r1 = _c1.r; p.g1 = _c1.g; p.b1 = _c1.b;
      p.a0 = o.alpha0 ?? 1;
      p.a1 = o.alpha1 ?? 0;
      p.gravity = o.gravity ?? 0;
      p.drag = o.drag ?? 0.6;
    }
  }

  update(dt: number): void {
    const pos = this.posAttr.array as Float32Array;
    const col = this.colAttr.array as Float32Array;
    const sizes = this.sizeAttr.array as Float32Array;
    const alphas = this.alphaAttr.array as Float32Array;
    let alive = 0;
    for (let i = 0; i < this.max; i++) {
      const p = this.particles[i];
      if (!p.alive) { alphas[i] = 0; sizes[i] = 0; continue; }
      p.age += dt;
      if (p.age >= p.life) {
        p.alive = false;
        alphas[i] = 0;
        sizes[i] = 0;
        continue;
      }
      alive++;
      const drag = Math.exp(-p.drag * dt);
      p.vx *= drag; p.vz *= drag; p.vy = p.vy * drag + p.gravity * dt;
      p.x += p.vx * dt; p.y += p.vy * dt; p.z += p.vz * dt;
      const t = p.age / p.life;
      const idx = i * 3;
      pos[idx] = p.x; pos[idx + 1] = p.y; pos[idx + 2] = p.z;
      col[idx] = p.r0 + (p.r1 - p.r0) * t;
      col[idx + 1] = p.g0 + (p.g1 - p.g0) * t;
      col[idx + 2] = p.b0 + (p.b1 - p.b0) * t;
      sizes[i] = p.size0 + (p.size1 - p.size0) * t;
      alphas[i] = p.a0 + (p.a1 - p.a0) * t;
    }
    this.aliveCount = alive;
    this.posAttr.needsUpdate = true;
    this.colAttr.needsUpdate = true;
    this.sizeAttr.needsUpdate = true;
    this.alphaAttr.needsUpdate = true;
  }

  clear(): void {
    for (const p of this.particles) p.alive = false;
    this.aliveCount = 0;
  }

  get count(): number { return this.aliveCount; }
}
