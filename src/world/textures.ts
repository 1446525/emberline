// Procedural texture generation. Every texture is created at runtime on a canvas:
// no external texture downloads, no copyrighted assets, small app footprint.
import * as THREE from 'three';
import { hash2, hash3, mulberry32, valueNoise, clamp } from '../core/rng';
import { makeFacade, RECIPES } from './facadeTex';
import { assetTexture } from './textureAssets';

export interface FacadeInfo {
  texture: FacadeTextureId;
  tileW: number;
  tileH: number;
  rough: number;
  metal: number;
  lit: number;
  tint?: string;
}

export type FacadeTextureId =
  | 'brick_red' | 'brownstone' | 'deco_stone' | 'concrete' | 'glass_blue' | 'glass_dark'
  | 'stucco' | 'stucco_blue' | 'stucco_coral' | 'metal' | 'adobe' | 'house_siding' | 'brick_dark';

// Facade styles used by buildings. Tile dimensions are in metres; a texture tile
// contains 4 bays wide and 4 floors high.
export const FACADE_INFO: Record<string, FacadeInfo> = {
  brick_red: { texture: 'brick_red', tileW: 14, tileH: 12.8, rough: 0.78, metal: 0.03, lit: 0.34 },
  brick_dark: { texture: 'brick_dark', tileW: 14, tileH: 12.8, rough: 0.82, metal: 0.02, lit: 0.28 },
  brownstone: { texture: 'brownstone', tileW: 14.5, tileH: 13.2, rough: 0.8, metal: 0.02, lit: 0.38 },
  deco_stone: { texture: 'deco_stone', tileW: 15, tileH: 14, rough: 0.62, metal: 0.05, lit: 0.36 },
  concrete: { texture: 'concrete', tileW: 13, tileH: 12.8, rough: 0.84, metal: 0.03, lit: 0.32 },
  glass_blue: { texture: 'glass_blue', tileW: 15, tileH: 14.4, rough: 0.19, metal: 0.58, lit: 0.26 },
  glass_dark: { texture: 'glass_dark', tileW: 15, tileH: 14.4, rough: 0.17, metal: 0.62, lit: 0.3 },
  stucco: { texture: 'stucco', tileW: 14, tileH: 12.8, rough: 0.88, metal: 0.0, lit: 0.4 },
  stucco_blue: { texture: 'stucco_blue', tileW: 14, tileH: 12.8, rough: 0.88, metal: 0.0, lit: 0.4 },
  stucco_coral: { texture: 'stucco_coral', tileW: 14, tileH: 12.8, rough: 0.88, metal: 0.0, lit: 0.4 },
  metal: { texture: 'metal', tileW: 16, tileH: 12, rough: 0.52, metal: 0.55, lit: 0.16 },
  adobe: { texture: 'adobe', tileW: 14, tileH: 12, rough: 0.92, metal: 0.0, lit: 0.24 },
  house_siding: { texture: 'house_siding', tileW: 12, tileH: 10.6, rough: 0.8, metal: 0.02, lit: 0.42 },
  house_blue: { texture: 'house_siding', tileW: 12, tileH: 10.6, rough: 0.8, metal: 0.02, lit: 0.42, tint: '#9db7c9' },
  house_sage: { texture: 'house_siding', tileW: 12, tileH: 10.6, rough: 0.8, metal: 0.02, lit: 0.42, tint: '#a8bda0' },
  house_cream: { texture: 'house_siding', tileW: 12, tileH: 10.6, rough: 0.8, metal: 0.02, lit: 0.42, tint: '#efe3c8' },
  house_rose: { texture: 'house_siding', tileW: 12, tileH: 10.6, rough: 0.8, metal: 0.02, lit: 0.42, tint: '#d8aaa0' },
  wood_cabin: { texture: 'house_siding', tileW: 12, tileH: 10.6, rough: 0.86, metal: 0.0, lit: 0.34, tint: '#a37a58' },
  barn_wood: { texture: 'brick_dark', tileW: 14, tileH: 12.8, rough: 0.85, metal: 0.02, lit: 0.04, tint: '#b55b45' },
  trailer: { texture: 'metal', tileW: 16, tileH: 12, rough: 0.6, metal: 0.4, lit: 0.35, tint: '#d9d2c2' },
};

const STYLE_TINTS: Record<string, string> = {};

function makeCanvas(w: number, h: number): HTMLCanvasElement {
  const c = document.createElement('canvas');
  c.width = w;
  c.height = h;
  return c;
}

function canvasTex(c: HTMLCanvasElement, srgb: boolean, repeat = true): THREE.CanvasTexture {
  const t = new THREE.CanvasTexture(c);
  if (repeat) {
    t.wrapS = THREE.RepeatWrapping;
    t.wrapT = THREE.RepeatWrapping;
  }
  t.colorSpace = srgb ? THREE.SRGBColorSpace : THREE.NoColorSpace;
  t.anisotropy = 4;
  t.needsUpdate = true;
  return t;
}

function speckle(ctx: CanvasRenderingContext2D, w: number, h: number, count: number, colors: string[], seed: number, min = 1, max = 3): void {
  const rnd = mulberry32(seed);
  for (let i = 0; i < count; i++) {
    ctx.fillStyle = colors[Math.floor(rnd() * colors.length)];
    const s = min + rnd() * (max - min);
    ctx.fillRect(rnd() * w, rnd() * h, s, s);
  }
}

// Converts a height canvas (grayscale) into a tangent-space normal map.
function heightToNormalTexture(height: HTMLCanvasElement, strength: number): THREE.CanvasTexture {
  const w = height.width;
  const h = height.height;
  const src = height.getContext('2d')!.getImageData(0, 0, w, h).data;
  const out = makeCanvas(w, h);
  const octx = out.getContext('2d')!;
  const dst = octx.createImageData(w, h);
  const at = (x: number, y: number) => src[((((y % h) + h) % h) * w + (((x % w) + w) % w)) * 4] / 255;
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const dx = (at(x + 1, y) - at(x - 1, y)) * strength;
      const dy = (at(x, y + 1) - at(x, y - 1)) * strength;
      let nx = -dx;
      let ny = dy;
      let nz = 1;
      const len = Math.hypot(nx, ny, nz) || 1;
      nx /= len; ny /= len; nz /= len;
      const i = (y * w + x) * 4;
      dst.data[i] = Math.round((nx * 0.5 + 0.5) * 255);
      dst.data[i + 1] = Math.round((ny * 0.5 + 0.5) * 255);
      dst.data[i + 2] = Math.round((nz * 0.5 + 0.5) * 255);
      dst.data[i + 3] = 255;
    }
  }
  octx.putImageData(dst, 0, 0);
  const t = canvasTex(out, false, true);
  t.needsUpdate = true;
  return t;
}

function makeNoiseHeight(size: number, scale: number, seed: number, octaves = 4): HTMLCanvasElement {
  const c = makeCanvas(size, size);
  const ctx = c.getContext('2d')!;
  const img = ctx.createImageData(size, size);
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      // Tileable-ish noise using wrapped coordinates blended near the edges.
      const u = x / size;
      const v = y / size;
      const nx = Math.cos(u * Math.PI * 2) * 0.5;
      const ny = Math.sin(u * Math.PI * 2) * 0.5;
      const nz = Math.cos(v * Math.PI * 2) * 0.5;
      const nw = Math.sin(v * Math.PI * 2) * 0.5;
      let val = 0;
      let amp = 0.5;
      let freq = scale;
      for (let o = 0; o < octaves; o++) {
        val += amp * (0.5 * valueNoise(nx * freq + 17, ny * freq + nz * 7, seed + o * 7) + 0.5 * valueNoise(nz * freq + 3, nw * freq + nx * 5, seed + o * 13 + 5));
        amp *= 0.5;
        freq *= 2.0;
      }
      const g = clamp(Math.round(val * 255), 0, 255);
      const i = (y * size + x) * 4;
      img.data[i] = g; img.data[i + 1] = g; img.data[i + 2] = g; img.data[i + 3] = 255;
    }
  }
  ctx.putImageData(img, 0, 0);
  return c;
}

// ---------------------------------------------------------------------------
// Ground textures
// ---------------------------------------------------------------------------

function createGroundDetail(): { map: THREE.CanvasTexture; normalMap: THREE.CanvasTexture } {
  const size = 256;
  const c = makeCanvas(size, size);
  const ctx = c.getContext('2d')!;
  const height = makeNoiseHeight(size, 4, 501, 4);
  const hd = height.getContext('2d')!.getImageData(0, 0, size, size).data;
  const img = ctx.createImageData(size, size);
  for (let i = 0; i < size * size; i++) {
    const h = hd[i * 4] / 255;
    const g = clamp(Math.round((0.74 + h * 0.3) * 255), 0, 255);
    img.data[i * 4] = g;
    img.data[i * 4 + 1] = g;
    img.data[i * 4 + 2] = g;
    img.data[i * 4 + 3] = 255;
  }
  ctx.putImageData(img, 0, 0);
  speckle(ctx, size, size, 900, ['rgba(255,255,255,0.12)', 'rgba(0,0,0,0.12)', 'rgba(255,255,255,0.06)'], 17, 1, 3);
  return { map: canvasTex(c, true), normalMap: heightToNormalTexture(height, 2.2) };
}

function createAsphalt(): { map: THREE.CanvasTexture; normalMap: THREE.CanvasTexture } {
  const size = 512;
  const c = makeCanvas(size, size);
  const ctx = c.getContext('2d')!;
  ctx.fillStyle = '#2b2d31';
  ctx.fillRect(0, 0, size, size);
  // Large soft tar patches
  const rnd = mulberry32(42);
  for (let i = 0; i < 26; i++) {
    const x = rnd() * size, y = rnd() * size, r = 24 + rnd() * 70;
    const g = ctx.createRadialGradient(x, y, 0, x, y, r);
    const shade = rnd() > 0.5 ? 'rgba(60,62,68,0.28)' : 'rgba(16,17,20,0.32)';
    g.addColorStop(0, shade);
    g.addColorStop(1, 'rgba(0,0,0,0)');
    ctx.fillStyle = g;
    ctx.fillRect(x - r, y - r, r * 2, r * 2);
  }
  speckle(ctx, size, size, 9000, ['#3b3d42', '#222428', '#45474c', '#1d1e22', '#505257'], 43, 1, 2.4);
  // Cracks
  ctx.strokeStyle = 'rgba(10,10,12,0.55)';
  ctx.lineWidth = 1.2;
  for (let k = 0; k < 5; k++) {
    let x = rnd() * size, y = rnd() * size;
    ctx.beginPath();
    ctx.moveTo(x, y);
    for (let s = 0; s < 9; s++) {
      x += (rnd() - 0.5) * 44;
      y += 10 + rnd() * 30;
      ctx.lineTo(x, y);
    }
    ctx.stroke();
  }
  // Faint repair seams
  ctx.strokeStyle = 'rgba(12,12,14,0.35)';
  ctx.lineWidth = 3;
  ctx.strokeRect(0, 0, size, size);
  const height = makeCanvas(256, 256);
  const hctx = height.getContext('2d')!;
  hctx.fillStyle = '#888';
  hctx.fillRect(0, 0, 256, 256);
  speckle(hctx, 256, 256, 5000, ['#b0b0b0', '#606060', '#a0a0a0'], 44, 1, 2);
  return { map: canvasTex(c, true), normalMap: heightToNormalTexture(height, 1.4) };
}

function createSidewalk(): { map: THREE.CanvasTexture; normalMap: THREE.CanvasTexture } {
  const size = 512;
  const c = makeCanvas(size, size);
  const ctx = c.getContext('2d')!;
  ctx.fillStyle = '#9b9890';
  ctx.fillRect(0, 0, size, size);
  const rnd = mulberry32(99);
  for (let i = 0; i < 80; i++) {
    const x = rnd() * size, y = rnd() * size, r = 10 + rnd() * 60;
    ctx.fillStyle = rnd() > 0.5 ? 'rgba(255,255,250,0.045)' : 'rgba(30,28,24,0.06)';
    ctx.beginPath(); ctx.arc(x, y, r, 0, Math.PI * 2); ctx.fill();
  }
  speckle(ctx, size, size, 3500, ['#aeaba2', '#85827b', '#b9b6ad', '#77746e'], 100, 1, 2.2);
  // Slab joints: 2 x 2 slabs per tile.
  ctx.strokeStyle = 'rgba(40,38,35,0.7)';
  ctx.lineWidth = 4;
  for (let k = 0; k <= 2; k++) {
    ctx.beginPath(); ctx.moveTo(k * 256, 0); ctx.lineTo(k * 256, size); ctx.stroke();
    ctx.beginPath(); ctx.moveTo(0, k * 256); ctx.lineTo(size, k * 256); ctx.stroke();
  }
  ctx.strokeStyle = 'rgba(220,216,205,0.35)';
  ctx.lineWidth = 1.5;
  for (let k = 0; k <= 2; k++) {
    ctx.beginPath(); ctx.moveTo(k * 256 + 4, 0); ctx.lineTo(k * 256 + 4, size); ctx.stroke();
    ctx.beginPath(); ctx.moveTo(0, k * 256 + 4); ctx.lineTo(size, k * 256 + 4); ctx.stroke();
  }
  const height = makeCanvas(256, 256);
  const hctx = height.getContext('2d')!;
  hctx.fillStyle = '#909090'; hctx.fillRect(0, 0, 256, 256);
  hctx.fillStyle = '#404040';
  for (let k = 0; k <= 2; k++) { hctx.fillRect(k * 128 - 2, 0, 4, 256); hctx.fillRect(0, k * 128 - 2, 256, 4); }
  speckle(hctx, 256, 256, 1400, ['#a8a8a8', '#787878'], 101, 1, 2);
  return { map: canvasTex(c, true), normalMap: heightToNormalTexture(height, 2.0) };
}

function createRoofs(): { flat: THREE.CanvasTexture; tile: THREE.CanvasTexture; metal: THREE.CanvasTexture } {
  const flatC = makeCanvas(256, 256);
  const f = flatC.getContext('2d')!;
  f.fillStyle = '#4e4d4a'; f.fillRect(0, 0, 256, 256);
  speckle(f, 256, 256, 4000, ['#64635f', '#383836', '#74726c', '#2f2f2e'], 601, 1, 2.4);
  f.strokeStyle = 'rgba(20,20,20,0.35)'; f.lineWidth = 2;
  for (let k = 0; k < 4; k++) { f.beginPath(); f.moveTo(0, k * 64 + 10); f.lineTo(256, k * 64 + 10); f.stroke(); }
  f.fillStyle = 'rgba(30,28,25,0.18)';
  for (let k = 0; k < 9; k++) f.fillRect(20 + k * 27, 0, 8, 256);

  const tileC = makeCanvas(256, 256);
  const t = tileC.getContext('2d')!;
  t.fillStyle = '#7d3f2e'; t.fillRect(0, 0, 256, 256);
  for (let row = 0; row < 8; row++) {
    for (let col = 0; col < 8; col++) {
      const off = row % 2 === 0 ? 0 : 16;
      const x = col * 32 + off - 16, y = row * 32;
      const shade = hash2(col, row, 620);
      t.fillStyle = shade > 0.6 ? '#8f4a35' : shade > 0.3 ? '#743a2c' : '#6a3427';
      t.fillRect(x + 1, y + 1, 30, 30);
      t.fillStyle = 'rgba(20,12,8,0.35)';
      t.fillRect(x, y + 30, 32, 2);
    }
  }
  speckle(t, 256, 256, 900, ['rgba(255,200,150,0.1)', 'rgba(0,0,0,0.15)'], 621, 1, 2);

  const metalC = makeCanvas(256, 256);
  const m = metalC.getContext('2d')!;
  m.fillStyle = '#667078'; m.fillRect(0, 0, 256, 256);
  for (let x = 0; x < 256; x += 8) {
    m.fillStyle = x % 16 === 0 ? 'rgba(255,255,255,0.13)' : 'rgba(0,0,0,0.2)';
    m.fillRect(x, 0, 3, 256);
  }
  speckle(m, 256, 256, 500, ['rgba(140,80,40,0.25)', 'rgba(30,35,40,0.25)'], 630, 2, 7);
  return { flat: canvasTex(flatC, true), tile: canvasTex(tileC, true), metal: canvasTex(metalC, true) };
}

function createFieldTexture(): THREE.CanvasTexture {
  const c = makeCanvas(256, 256);
  const ctx = c.getContext('2d')!;
  ctx.fillStyle = '#c9b25a'; ctx.fillRect(0, 0, 256, 256);
  const rnd = mulberry32(777);
  for (let y = 0; y < 256; y += 16) {
    ctx.fillStyle = '#a98a3e'; ctx.fillRect(0, y, 256, 9);
    ctx.fillStyle = '#d8c267'; ctx.fillRect(0, y + 9, 256, 3);
    for (let x = 0; x < 256; x += 6) {
      ctx.fillStyle = rnd() > 0.5 ? 'rgba(255,235,150,0.35)' : 'rgba(110,90,30,0.3)';
      ctx.fillRect(x + rnd() * 3, y + 2 + rnd() * 5, 2, 4);
    }
  }
  return canvasTex(c, true);
}

function createGrassTuftTexture(): THREE.CanvasTexture {
  const c = makeCanvas(128, 128);
  const ctx = c.getContext('2d')!;
  ctx.clearRect(0, 0, 128, 128);
  ctx.strokeStyle = '#4f7a3a';
  ctx.lineWidth = 3;
  for (let i = 0; i < 22; i++) {
    const x = 20 + Math.random() * 88;
    ctx.beginPath();
    ctx.moveTo(x, 124);
    ctx.quadraticCurveTo(x + (Math.random() - 0.5) * 30, 60, x + (Math.random() - 0.5) * 46, 12 + Math.random() * 36);
    ctx.stroke();
  }
  return canvasTex(c, true, false);
}

// ---------------------------------------------------------------------------
// Facade textures
// ---------------------------------------------------------------------------

function createBillboardTexture(title: string, sub: string, mode: 'sunset' | 'teal' | 'gold' | 'night'): THREE.CanvasTexture {
  const W = 512, H = 256;
  const c = makeCanvas(W, H);
  const ctx = c.getContext('2d')!;
  const grads: Record<string, string[]> = {
    sunset: ['#3a1538', '#c24c2a', '#f2a541'],
    teal: ['#062a30', '#0f5c66', '#39c1b4'],
    gold: ['#2c1c08', '#9a6116', '#f2c14e'],
    night: ['#060a18', '#13264a', '#db5a2c'],
  };
  const g = ctx.createLinearGradient(0, 0, W, H);
  const cols = grads[mode];
  g.addColorStop(0, cols[0]); g.addColorStop(0.55, cols[1]); g.addColorStop(1, cols[2]);
  ctx.fillStyle = g; ctx.fillRect(0, 0, W, H);
  // Decorative shapes
  ctx.globalAlpha = 0.28;
  ctx.fillStyle = '#fff';
  ctx.beginPath(); ctx.arc(W * 0.82, H * 0.35, 86, 0, Math.PI * 2); ctx.fill();
  ctx.fillStyle = '#000';
  for (let i = 0; i < 12; i++) {
    const bw = 22 + ((i * 13) % 34);
    const bh = 40 + ((i * 37) % 110);
    ctx.fillRect(i * 42 + 6, H - bh, bw, bh);
  }
  ctx.globalAlpha = 1;
  ctx.fillStyle = 'rgba(0,0,0,0.48)';
  ctx.fillRect(0, H - 112, W, 112);
  ctx.fillStyle = '#fff7e8';
  ctx.font = '900 58px "Arial Black", "Helvetica Neue", Arial, sans-serif';
  ctx.textAlign = 'left'; ctx.textBaseline = 'middle';
  ctx.fillText(title, 26, H - 68, W - 52);
  ctx.font = '700 26px "Arial", "Helvetica Neue", sans-serif';
  ctx.fillStyle = '#ffcf7a';
  ctx.fillText(sub.toUpperCase(), 28, H - 24, W - 56);
  ctx.strokeStyle = '#ffb347'; ctx.lineWidth = 8; ctx.strokeRect(4, 4, W - 8, H - 8);
  return canvasTex(c, true, false);
}

function createSignTexture(text: string, opts: { fg?: string; bg?: string; sub?: string; accent?: string; vertical?: boolean } = {}): THREE.CanvasTexture {
  const vertical = !!opts.vertical;
  const W = vertical ? 128 : 512, H = vertical ? 512 : 128;
  const c = makeCanvas(W, H);
  const ctx = c.getContext('2d')!;
  ctx.fillStyle = opts.bg ?? '#0c161c';
  ctx.fillRect(0, 0, W, H);
  ctx.strokeStyle = opts.accent ?? '#ff9d3c';
  ctx.lineWidth = 6;
  ctx.strokeRect(4, 4, W - 8, H - 8);
  ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
  ctx.fillStyle = opts.fg ?? '#ffe9c7';
  if (vertical) {
    ctx.font = '900 64px "Arial Black", "Helvetica Neue", Arial, sans-serif';
    const chars = text.split('');
    const step = Math.min(76, (H - 40) / chars.length);
    chars.forEach((ch, i) => ctx.fillText(ch, W / 2, 34 + step * (i + 0.5)));
  } else {
    ctx.font = `${opts.sub ? 900 : 800} ${opts.sub ? 52 : 64}px "Arial Black", "Helvetica Neue", Arial, sans-serif`;
    ctx.fillText(text, W / 2, opts.sub ? H * 0.4 : H * 0.52, W - 36);
    if (opts.sub) {
      ctx.font = '700 28px "Arial", "Helvetica Neue", sans-serif';
      ctx.fillStyle = opts.accent ?? '#ffb347';
      ctx.fillText(opts.sub.toUpperCase(), W / 2, H * 0.76, W - 44);
    }
  }
  // Letter glow line
  ctx.fillStyle = opts.accent ?? '#ff9d3c';
  ctx.fillRect(W * 0.2, H - 16, W * 0.6, 4);
  return canvasTex(c, true, false);
}

function createGlowTexture(): THREE.CanvasTexture {
  const c = makeCanvas(64, 64);
  const ctx = c.getContext('2d')!;
  const g = ctx.createRadialGradient(32, 32, 0, 32, 32, 32);
  g.addColorStop(0, 'rgba(255,255,255,1)');
  g.addColorStop(0.3, 'rgba(255,255,255,0.55)');
  g.addColorStop(1, 'rgba(255,255,255,0)');
  ctx.fillStyle = g;
  ctx.fillRect(0, 0, 64, 64);
  return canvasTex(c, true, false);
}

// ---------------------------------------------------------------------------
// Texture library
// ---------------------------------------------------------------------------

export class TextureLibrary {
  groundDetail!: THREE.Texture;
  groundNormal!: THREE.Texture;
  asphalt!: THREE.Texture;
  asphaltNormal!: THREE.Texture;
  asphaltRough: THREE.Texture | null = null;
  sidewalk!: THREE.Texture;
  sidewalkNormal!: THREE.Texture;
  roofFlat!: THREE.Texture;
  roofTile!: THREE.Texture;
  roofTileNormal: THREE.Texture | null = null;
  roofMetal!: THREE.Texture;
  roofMetalNormal: THREE.Texture | null = null;
  concrete!: THREE.Texture;
  concreteNormal: THREE.Texture | null = null;
  brick!: THREE.Texture;
  brickNormal: THREE.Texture | null = null;
  wood!: THREE.Texture;
  woodNormal: THREE.Texture | null = null;
  field!: THREE.CanvasTexture;
  grassTuft!: THREE.CanvasTexture;
  roadNormal!: THREE.CanvasTexture;
  glow!: THREE.CanvasTexture;
  facades = new Map<FacadeTextureId, { map: THREE.Texture; emissive: THREE.Texture; normal: THREE.Texture }>();
  private signCache = new Map<string, THREE.CanvasTexture>();
  private billboardCache = new Map<string, THREE.CanvasTexture>();
  private ready = false;

  init(anisotropy: number): void {
    if (this.ready) return;
    this.ready = true;
    // Bundled PNG textures (public/textures) are preferred; procedural canvas versions are the fallback.
    const g = createGroundDetail();
    this.groundDetail = assetTexture('ground_albedo') ?? g.map;
    this.groundNormal = assetTexture('ground_normal') ?? g.normalMap;
    const a = createAsphalt();
    this.asphalt = assetTexture('asphalt_albedo') ?? a.map;
    this.asphaltNormal = assetTexture('asphalt_normal') ?? a.normalMap;
    this.asphaltRough = assetTexture('asphalt_rough');
    const sd = createSidewalk();
    this.sidewalk = assetTexture('sidewalk_albedo') ?? sd.map;
    this.sidewalkNormal = assetTexture('sidewalk_normal') ?? sd.normalMap;
    const r = createRoofs();
    this.roofFlat = r.flat;
    this.roofTile = assetTexture('rooftile_albedo') ?? r.tile;
    this.roofTileNormal = assetTexture('rooftile_normal');
    this.roofMetal = assetTexture('roofmetal_albedo') ?? r.metal;
    this.roofMetalNormal = assetTexture('roofmetal_normal');
    this.concrete = assetTexture('concrete_albedo') ?? g.map;
    this.concreteNormal = assetTexture('concrete_normal');
    this.brick = assetTexture('brick_albedo') ?? r.tile;
    this.brickNormal = assetTexture('brick_normal');
    this.wood = assetTexture('wood_albedo') ?? g.map;
    this.woodNormal = assetTexture('wood_normal');
    this.field = createFieldTexture();
    this.grassTuft = createGrassTuftTexture();
    this.glow = createGlowTexture();
    this.roadNormal = heightToNormalTexture(makeNoiseHeight(128, 5, 888, 3), 1.2);
    for (const key of Object.keys(RECIPES) as FacadeTextureId[]) {
      this.facades.set(key, makeFacade(key));
    }
    this.setAnisotropy(anisotropy);
  }

  setAnisotropy(a: number): void {
    const aniso = Math.max(1, Math.min(16, a));
    const list: Array<THREE.Texture | null> = [
      this.groundDetail, this.groundNormal, this.asphalt, this.asphaltNormal, this.asphaltRough,
      this.sidewalk, this.sidewalkNormal, this.roofFlat, this.roofTile, this.roofTileNormal,
      this.roofMetal, this.roofMetalNormal, this.concrete, this.concreteNormal, this.brick, this.brickNormal,
      this.wood, this.woodNormal, this.field, this.roadNormal,
    ];
    for (const t of list) {
      if (t) { t.anisotropy = aniso; t.needsUpdate = true; }
    }
    for (const f of this.facades.values()) {
      f.map.anisotropy = aniso; f.emissive.anisotropy = aniso; f.normal.anisotropy = aniso;
      f.map.needsUpdate = true; f.emissive.needsUpdate = true; f.normal.needsUpdate = true;
    }
  }

  sign(text: string, opts: { fg?: string; bg?: string; sub?: string; accent?: string; vertical?: boolean } = {}): THREE.CanvasTexture {
    const key = `${text}|${JSON.stringify(opts)}`;
    let t = this.signCache.get(key);
    if (!t) {
      t = createSignTexture(text, opts);
      t.anisotropy = 4;
      this.signCache.set(key, t);
    }
    return t;
  }

  billboard(title: string, sub: string, mode: 'sunset' | 'teal' | 'gold' | 'night'): THREE.CanvasTexture {
    const key = `${title}|${sub}|${mode}`;
    let t = this.billboardCache.get(key);
    if (!t) {
      t = createBillboardTexture(title, sub, mode);
      t.anisotropy = 4;
      this.billboardCache.set(key, t);
    }
    return t;
  }
}

export const TEX = new TextureLibrary();
export { STYLE_TINTS };
