// High-resolution procedural facade textures: albedo, lit-window emissive map and a normal map.
// Every facade tile is 4 bays wide and 4 floors high (1024 x 1024 px), with brick/stone relief,
// bevelled frames, sills, blinds, AC units, rain streaks and night lighting.
import * as THREE from 'three';
import { hash3, mulberry32 } from '../core/rng';
import type { FacadeTextureId } from './textures';

interface FacadeRecipe {
  wall: string;
  wall2: string;
  trim: string;
  glass: string;
  glass2: string;
  pattern: 'brick' | 'stone' | 'glass' | 'plaster' | 'metal' | 'siding' | 'adobe';
  padX: number;
  padTop: number;
  padBottom: number;
  warmBias: number;
}

export const RECIPES: Record<FacadeTextureId, FacadeRecipe> = {
  brick_red: { wall: '#7a3f32', wall2: '#663127', trim: '#c8b99d', glass: '#16242c', glass2: '#324b58', pattern: 'brick', padX: 22, padTop: 22, padBottom: 28, warmBias: 0.35 },
  brick_dark: { wall: '#493632', wall2: '#3a2925', trim: '#948b7e', glass: '#142027', glass2: '#2a3e4a', pattern: 'brick', padX: 24, padTop: 24, padBottom: 30, warmBias: 0.3 },
  brownstone: { wall: '#7d5c46', wall2: '#6b4b38', trim: '#c9b497', glass: '#182328', glass2: '#314955', pattern: 'stone', padX: 24, padTop: 18, padBottom: 26, warmBias: 0.45 },
  deco_stone: { wall: '#b6aa92', wall2: '#9f927a', trim: '#ded3ba', glass: '#1d3038', glass2: '#456371', pattern: 'stone', padX: 30, padTop: 18, padBottom: 20, warmBias: 0.4 },
  concrete: { wall: '#8a8b86', wall2: '#777873', trim: '#b9b8b0', glass: '#1a2a33', glass2: '#395460', pattern: 'plaster', padX: 26, padTop: 24, padBottom: 28, warmBias: 0.35 },
  glass_blue: { wall: '#31546a', wall2: '#274659', trim: '#a9c0cf', glass: '#3f7ea0', glass2: '#24526b', pattern: 'glass', padX: 4, padTop: 4, padBottom: 8, warmBias: 0.25 },
  glass_dark: { wall: '#18262d', wall2: '#111c22', trim: '#7d8e95', glass: '#2f5668', glass2: '#16313f', pattern: 'glass', padX: 4, padTop: 4, padBottom: 8, warmBias: 0.3 },
  stucco: { wall: '#d5c1a2', wall2: '#c5af8f', trim: '#f1e5d2', glass: '#1d2b32', glass2: '#3e5762', pattern: 'plaster', padX: 26, padTop: 22, padBottom: 30, warmBias: 0.5 },
  stucco_blue: { wall: '#7ca7b4', wall2: '#6a95a3', trim: '#f0e8d8', glass: '#182a32', glass2: '#33525f', pattern: 'plaster', padX: 26, padTop: 22, padBottom: 30, warmBias: 0.5 },
  stucco_coral: { wall: '#c98774', wall2: '#b57362', trim: '#f4e8d6', glass: '#19282f', glass2: '#365361', pattern: 'plaster', padX: 26, padTop: 22, padBottom: 30, warmBias: 0.5 },
  metal: { wall: '#747c80', wall2: '#5f676b', trim: '#9ba3a6', glass: '#142127', glass2: '#2c4049', pattern: 'metal', padX: 34, padTop: 42, padBottom: 46, warmBias: 0.2 },
  adobe: { wall: '#b78860', wall2: '#a2764f', trim: '#e1c8a6', glass: '#1b262a', glass2: '#3b5258', pattern: 'adobe', padX: 28, padTop: 28, padBottom: 36, warmBias: 0.45 },
  house_siding: { wall: '#e5e2d8', wall2: '#d6d3c8', trim: '#f7f4ea', glass: '#1a2830', glass2: '#3e5a68', pattern: 'siding', padX: 30, padTop: 22, padBottom: 30, warmBias: 0.65 },
};

function makeCanvas(w: number, h: number): HTMLCanvasElement {
  const c = document.createElement('canvas');
  c.width = w;
  c.height = h;
  return c;
}

function canvasTex(c: HTMLCanvasElement, srgb: boolean): THREE.CanvasTexture {
  const t = new THREE.CanvasTexture(c);
  t.wrapS = THREE.RepeatWrapping;
  t.wrapT = THREE.RepeatWrapping;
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

// Height canvas (grayscale) -> tangent-space normal map texture.
function heightToNormalTexture(height: HTMLCanvasElement, strength: number): THREE.CanvasTexture {
  const w = height.width, h = height.height;
  const src = height.getContext('2d', { willReadFrequently: true })!.getImageData(0, 0, w, h).data;
  const out = makeCanvas(w, h);
  const octx = out.getContext('2d')!;
  const dst = octx.createImageData(w, h);
  const at = (x: number, y: number) => src[((((y % h) + h) % h) * w + (((x % w) + w) % w)) * 4] / 255;
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const dx = (at(x + 1, y) - at(x - 1, y)) * strength;
      const dy = (at(x, y + 1) - at(x, y - 1)) * strength;
      let nx = -dx, ny = dy, nz = 1;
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
  const t = canvasTex(out, false);
  t.needsUpdate = true;
  return t;
}

export function makeFacade(style: FacadeTextureId): { map: THREE.CanvasTexture; emissive: THREE.CanvasTexture; normal: THREE.CanvasTexture } {
  const r = RECIPES[style];
  const S = 1024, cell = 256, HS = 256, hs = HS / S;
  const c = makeCanvas(S, S), ctx = c.getContext('2d')!;
  const e = makeCanvas(S, S), ectx = e.getContext('2d')!;
  const h = makeCanvas(HS, HS), hctx = h.getContext('2d', { willReadFrequently: true })!;
  ctx.fillStyle = r.wall; ctx.fillRect(0, 0, S, S);
  ectx.fillStyle = '#000'; ectx.fillRect(0, 0, S, S);
  hctx.fillStyle = '#6e6e6e'; hctx.fillRect(0, 0, HS, HS);
  const seed = style.split('').reduce((s, ch) => s + ch.charCodeAt(0), 0);
  const rnd = mulberry32(seed);
  const hfill = (gray: string, x: number, y: number, w: number, hh: number) => {
    hctx.fillStyle = gray;
    hctx.fillRect(x * hs, y * hs, Math.max(1, w * hs), Math.max(1, hh * hs));
  };

  // -------------------------------------------------------------------------
  // Wall pattern (colour + height relief)
  // -------------------------------------------------------------------------
  if (r.pattern === 'brick') {
    for (let y = 0, br = 0; y < S; y += 11, br++) {
      const off = (br % 2) * 13;
      for (let x = -26; x < S; x += 26) {
        const bx = x + off;
        const sh = rnd();
        ctx.fillStyle = sh > 0.72 ? 'rgba(255,224,198,0.10)' : sh > 0.4 ? r.wall : r.wall2;
        ctx.fillRect(bx + 1, y + 1, 24, 9);
        hfill(sh > 0.5 ? '#a6a6a6' : '#989898', bx + 1, y + 1, 24, 9);
      }
    }
    ctx.fillStyle = 'rgba(208,194,174,0.22)';
    for (let y = 0; y < S; y += 11) ctx.fillRect(0, y, S, 1.2);
  } else if (r.pattern === 'stone') {
    for (let y = 0, row = 0; y < S; y += 64, row++) {
      const off = row % 2 ? 64 : 0;
      for (let x = -128; x < S; x += 128) {
        const bx = x + off;
        const sh = rnd();
        ctx.fillStyle = sh > 0.66 ? 'rgba(255,242,224,0.10)' : sh > 0.33 ? 'rgba(0,0,0,0)' : 'rgba(28,20,12,0.11)';
        ctx.fillRect(bx + 2, y + 2, 124, 60);
        ctx.fillStyle = 'rgba(255,245,230,0.11)'; ctx.fillRect(bx + 2, y + 2, 124, 2);
        ctx.fillStyle = 'rgba(20,14,8,0.17)'; ctx.fillRect(bx + 2, y + 60, 124, 2);
        hfill(sh > 0.5 ? '#a4a4a4' : '#979797', bx + 2, y + 2, 124, 60);
      }
    }
    ctx.fillStyle = 'rgba(30,22,14,0.32)';
    for (let y = 0; y < S; y += 64) ctx.fillRect(0, y, S, 2);
    for (let row = 0; row < 16; row++) {
      const off = row % 2 ? 64 : 0;
      for (let x = -128 + off; x < S; x += 128) ctx.fillRect(x, row * 64, 2, 64);
    }
    if (style === 'deco_stone' || style === 'brownstone') {
      for (let k = 0; k < 4; k++) {
        ctx.fillStyle = r.trim; ctx.globalAlpha = 0.5;
        ctx.fillRect(k * cell - 6, 0, 16, S); ctx.fillRect(k * cell + cell - 10, 0, 16, S);
        ctx.globalAlpha = 1;
        hfill('#b8b8b8', k * cell - 6, 0, 16, S); hfill('#b8b8b8', k * cell + cell - 10, 0, 16, S);
      }
    }
  } else if (r.pattern === 'glass') {
    const g0 = ctx.createLinearGradient(0, 0, S, S);
    g0.addColorStop(0, r.glass); g0.addColorStop(0.5, r.glass2); g0.addColorStop(1, r.glass);
    ctx.fillStyle = g0; ctx.fillRect(0, 0, S, S);
    for (let k = 0; k < 9; k++) {
      const y = k * 120;
      const gg = ctx.createLinearGradient(0, y, S, y + 150);
      gg.addColorStop(0, 'rgba(255,255,255,0)'); gg.addColorStop(0.45, 'rgba(190,225,255,0.10)');
      gg.addColorStop(0.55, 'rgba(255,255,255,0.03)'); gg.addColorStop(1, 'rgba(0,0,0,0)');
      ctx.fillStyle = gg; ctx.fillRect(0, y, S, 110);
    }
    hfill('#5c5c5c', 0, 0, S, S);
  } else if (r.pattern === 'plaster') {
    for (let i = 0; i < 260; i++) {
      ctx.fillStyle = rnd() > 0.5 ? 'rgba(255,250,240,0.05)' : 'rgba(30,25,20,0.055)';
      ctx.fillRect(rnd() * S, rnd() * S, 30 + rnd() * 130, 12 + rnd() * 70);
    }
    ctx.strokeStyle = 'rgba(40,32,25,0.22)'; ctx.lineWidth = 1.2;
    for (let k = 0; k < 7; k++) {
      let x = rnd() * S, y = rnd() * S;
      ctx.beginPath(); ctx.moveTo(x, y);
      for (let s = 0; s < 12; s++) { x += (rnd() - 0.5) * 40; y += 14 + rnd() * 30; ctx.lineTo(x, y); }
      ctx.stroke();
    }
    speckle(hctx, HS, HS, 9000, ['rgba(255,255,255,0.10)', 'rgba(0,0,0,0.10)'], seed + 5, 1, 2);
  } else if (r.pattern === 'metal') {
    for (let x = 0; x < S; x += 16) {
      ctx.fillStyle = x % 32 === 0 ? 'rgba(255,255,255,0.12)' : 'rgba(0,0,0,0.20)';
      ctx.fillRect(x, 0, 6, S);
      hfill(x % 32 === 0 ? '#b0b0b0' : '#5a5a5a', x, 0, 6, S);
    }
    ctx.fillStyle = 'rgba(0,0,0,0.25)';
    for (let y = 0; y < S; y += cell) ctx.fillRect(0, y + 168, S, 5);
    speckle(ctx, S, S, 700, ['rgba(140,75,35,0.3)', 'rgba(30,35,40,0.25)', 'rgba(220,220,220,0.12)'], seed + 4, 3, 12);
  } else if (r.pattern === 'siding') {
    for (let y = 0; y < S; y += 12) {
      const sh = rnd();
      ctx.fillStyle = sh > 0.7 ? 'rgba(255,255,255,0.06)' : sh < 0.25 ? 'rgba(0,0,0,0.045)' : 'rgba(0,0,0,0)';
      ctx.fillRect(0, y, S, 12);
      ctx.fillStyle = 'rgba(30,30,30,0.26)'; ctx.fillRect(0, y, S, 2.2);
      ctx.fillStyle = 'rgba(255,255,255,0.22)'; ctx.fillRect(0, y + 2.2, S, 2.2);
      hfill('#707070', 0, y, S, 2.4); hfill('#a2a2a2', 0, y + 2.4, S, 9.6);
    }
  } else if (r.pattern === 'adobe') {
    for (let i = 0; i < 120; i++) {
      ctx.fillStyle = rnd() > 0.5 ? 'rgba(255,230,200,0.07)' : 'rgba(70,40,20,0.08)';
      ctx.beginPath();
      ctx.ellipse(rnd() * S, rnd() * S, 30 + rnd() * 110, 14 + rnd() * 44, rnd() * 3, 0, Math.PI * 2);
      ctx.fill();
    }
    ctx.strokeStyle = 'rgba(60,38,22,0.24)'; ctx.lineWidth = 1.4;
    for (let k = 0; k < 6; k++) {
      let x = rnd() * S, y = rnd() * S;
      ctx.beginPath(); ctx.moveTo(x, y);
      for (let s = 0; s < 10; s++) { x += (rnd() - 0.5) * 50; y += 10 + rnd() * 36; ctx.lineTo(x, y); }
      ctx.stroke();
    }
    speckle(hctx, HS, HS, 10000, ['rgba(255,255,255,0.10)', 'rgba(0,0,0,0.10)'], seed + 6, 1, 2);
  }

  // Fine grain and rain streaks over the wall.
  speckle(ctx, S, S, 14000, ['rgba(255,255,255,0.05)', 'rgba(0,0,0,0.055)'], seed + 1, 1, 3);
  speckle(hctx, HS, HS, 5000, ['rgba(255,255,255,0.08)', 'rgba(0,0,0,0.08)'], seed + 2, 1, 2);
  for (let i = 0; i < 26; i++) {
    const x = rnd() * S, y = rnd() * S * 0.6, len = 90 + rnd() * 320, wd = 6 + rnd() * 22;
    const g = ctx.createLinearGradient(0, y, 0, y + len);
    g.addColorStop(0, 'rgba(0,0,0,0)'); g.addColorStop(0.25, 'rgba(18,14,10,0.12)'); g.addColorStop(1, 'rgba(0,0,0,0)');
    ctx.fillStyle = g; ctx.fillRect(x, y, wd, len);
  }

  // Floor bands (string courses) between storeys.
  if (r.pattern !== 'glass' && r.pattern !== 'siding') {
    for (let row = 0; row < 4; row++) {
      ctx.fillStyle = 'rgba(20,15,10,0.20)'; ctx.fillRect(0, row * cell + cell - 7, S, 7);
      ctx.fillStyle = 'rgba(255,245,230,0.08)'; ctx.fillRect(0, row * cell + cell - 10, S, 3);
      hfill('#909090', 0, row * cell + cell - 7, S, 7);
    }
  }

  // -------------------------------------------------------------------------
  // Windows + emissive windows
  // -------------------------------------------------------------------------
  for (let row = 0; row < 4; row++) {
    for (let col = 0; col < 4; col++) {
      const x0 = col * cell + r.padX * 2, y0 = row * cell + r.padTop * 2;
      const w = cell - r.padX * 4, hh = cell - r.padTop * 2 - r.padBottom * 2;
      const isGlass = r.pattern === 'glass';
      const litRoll = hash3(seed, row, col, 71);
      const litChance = r.pattern === 'metal' ? 0.18 : r.pattern === 'adobe' ? 0.28 : 0.5;
      const lit = litRoll < litChance;
      const warm = hash3(seed + 9, row, col, 74) < (r.warmBias + 0.25);
      const offLevel = hash3(seed + 11, row, col, 75);
      const litColor = warm ? '#ffd58a' : '#bfe0ff';

      if (isGlass) {
        // Spandrel band under the glazing of each bay.
        ctx.fillStyle = r.wall2; ctx.fillRect(x0 - 2, y0 + hh * 0.72, w + 4, hh * 0.28);
        hfill('#8c8c8c', x0 - 2, y0 + hh * 0.72, w + 4, hh * 0.28);
      } else {
        ctx.fillStyle = 'rgba(0,0,0,0.20)'; ctx.fillRect(x0 - 8, y0 - 8, w + 16, hh + 16);
      }

      // Outer frame (raised).
      const fr = isGlass ? 5 : 9;
      ctx.fillStyle = r.trim; ctx.fillRect(x0 - fr, y0 - fr, w + fr * 2, hh + fr * 2);
      ctx.fillStyle = 'rgba(255,255,255,0.30)'; ctx.fillRect(x0 - fr, y0 - fr, w + fr * 2, 2);
      ctx.fillStyle = 'rgba(0,0,0,0.28)'; ctx.fillRect(x0 - fr, y0 + hh + fr - 2, w + fr * 2, 2);
      hfill('#c4c4c4', x0 - fr, y0 - fr, w + fr * 2, hh + fr * 2);
      // Reveal shadow inside the opening.
      ctx.fillStyle = 'rgba(0,0,0,0.22)'; ctx.fillRect(x0, y0, w, 5); ctx.fillRect(x0, y0, 4, hh);
      hfill('#565656', x0, y0, w, hh);

      if (isGlass) {
        const gw = (w - 10) / 2, gh = (hh - 10) / 2;
        for (let pr = 0; pr < 2; pr++) {
          for (let pc = 0; pc < 2; pc++) {
            const gx = x0 + 3 + pc * (gw + 4), gy = y0 + 3 + pr * (gh + 4);
            const ph = hash3(seed + 23, row * 2 + pr, col * 2 + pc, 77);
            const gg = ctx.createLinearGradient(gx, gy, gx + gw * (0.35 + ph * 0.5), gy + gh);
            gg.addColorStop(0, ph > 0.55 ? r.glass : r.glass2);
            gg.addColorStop(0.5, r.glass);
            gg.addColorStop(1, r.glass2);
            ctx.fillStyle = gg; ctx.fillRect(gx, gy, gw, gh);
            ctx.save(); ctx.beginPath(); ctx.rect(gx, gy, gw, gh); ctx.clip();
            ctx.fillStyle = `rgba(200,230,255,${(0.05 + ph * 0.09).toFixed(3)})`;
            ctx.beginPath();
            ctx.moveTo(gx + gw * (0.05 + ph * 0.3), gy); ctx.lineTo(gx + gw * (0.35 + ph * 0.3), gy);
            ctx.lineTo(gx + gw * (0.05 + ph * 0.3), gy + gh); ctx.lineTo(gx - gw * 0.1, gy + gh);
            ctx.closePath(); ctx.fill();
            ctx.restore();
            if (lit) {
              ectx.globalAlpha = 0.35 + offLevel * 0.45;
              ectx.fillStyle = litColor; ectx.fillRect(gx, gy, gw, gh);
              ectx.globalAlpha = 1;
              ctx.fillStyle = warm ? 'rgba(255,205,130,0.10)' : 'rgba(180,220,255,0.09)';
              ctx.fillRect(gx, gy, gw, gh);
            }
          }
        }
        ctx.fillStyle = r.trim;
        ctx.fillRect(x0 + w / 2 - 2, y0, 4, hh);
        ctx.fillRect(x0, y0 + hh * 0.5 - 2, w, 4);
        hfill('#b0b0b0', x0 + w / 2 - 2, y0, 4, hh);
        hfill('#b0b0b0', x0, y0 + hh * 0.5 - 2, w, 4);
        continue;
      }

      // --- domestic / masonry window ---
      const blind = hash3(seed + 17, row, col, 76);
      const ggrad = ctx.createLinearGradient(x0, y0, x0 + w, y0 + hh);
      ggrad.addColorStop(0, r.glass2); ggrad.addColorStop(0.45, r.glass); ggrad.addColorStop(1, r.glass2);
      ctx.fillStyle = ggrad; ctx.fillRect(x0, y0, w, hh);
      ctx.save(); ctx.beginPath(); ctx.rect(x0, y0, w, hh); ctx.clip();
      ctx.fillStyle = 'rgba(205,232,255,0.10)';
      ctx.beginPath();
      ctx.moveTo(x0 + w * 0.1, y0); ctx.lineTo(x0 + w * 0.42, y0);
      ctx.lineTo(x0 + w * 0.05, y0 + hh); ctx.lineTo(x0 - w * 0.27, y0 + hh);
      ctx.closePath(); ctx.fill();
      ctx.restore();

      // Blinds, curtains, furniture silhouettes.
      if (blind > 0.55) {
        const bh = hh * (0.22 + blind * 0.34);
        ctx.fillStyle = 'rgba(226,214,190,0.30)'; ctx.fillRect(x0, y0, w, bh);
        ctx.fillStyle = 'rgba(0,0,0,0.16)';
        for (let ly = y0 + 6; ly < y0 + bh; ly += 9) ctx.fillRect(x0, ly, w, 1.5);
      }
      if (blind < 0.32) {
        ctx.fillStyle = 'rgba(12,10,10,0.40)'; ctx.fillRect(x0 + w * 0.64, y0, w * 0.36, hh);
        ctx.fillStyle = 'rgba(210,190,160,0.16)'; ctx.fillRect(x0 + w * 0.60, y0, 3, hh);
      }
      if (blind > 0.2 && blind < 0.42) {
        ctx.fillStyle = 'rgba(8,8,10,0.45)';
        ctx.beginPath(); ctx.ellipse(x0 + w * 0.26, y0 + hh * 0.82, w * 0.10, hh * 0.12, 0, 0, Math.PI * 2); ctx.fill();
      }
      // Mullions.
      ctx.fillStyle = r.trim;
      ctx.fillRect(x0 + w / 2 - 2.5, y0, 5, hh);
      ctx.fillRect(x0, y0 + hh * 0.44, w, 5);
      ctx.fillStyle = 'rgba(0,0,0,0.25)';
      ctx.fillRect(x0 + w / 2 + 2.5, y0, 1.5, hh);
      // Sill (raised, with a cast shadow below).
      ctx.fillStyle = r.trim; ctx.fillRect(x0 - 14, y0 + hh + fr, w + 28, 11);
      ctx.fillStyle = 'rgba(255,255,255,0.35)'; ctx.fillRect(x0 - 14, y0 + hh + fr, w + 28, 2);
      ctx.fillStyle = 'rgba(0,0,0,0.30)'; ctx.fillRect(x0 - 14, y0 + hh + fr + 11, w + 28, 8);
      hfill('#c8c8c8', x0 - 14, y0 + hh + fr, w + 28, 11);
      if (r.pattern === 'adobe') {
        ctx.fillStyle = '#5d4028'; ctx.fillRect(x0 - 16, y0 - 22, w + 32, 7);
        ctx.fillStyle = '#4a3220'; ctx.fillRect(x0 - 12, y0 - 15, 7, 7); ctx.fillRect(x0 + w + 5, y0 - 15, 7, 7);
        hfill('#b8b8b8', x0 - 16, y0 - 22, w + 32, 7);
      }
      // Occasional wall-mounted AC unit.
      if ((r.pattern === 'brick' || r.pattern === 'plaster' || r.pattern === 'siding') && hash3(seed + 31, row, col, 79) > 0.78) {
        const aw = w * 0.42, ah = 34, ax = x0 + w * 0.54, ay = y0 + hh * 0.62;
        ctx.fillStyle = 'rgba(0,0,0,0.28)'; ctx.fillRect(ax + 4, ay + 5, aw, ah);
        ctx.fillStyle = '#9a9c9a'; ctx.fillRect(ax, ay, aw, ah);
        ctx.fillStyle = '#c2c4c0'; ctx.fillRect(ax, ay, aw, 3);
        ctx.fillStyle = 'rgba(40,42,44,0.55)';
        for (let ly = ay + 7; ly < ay + ah - 4; ly += 6) ctx.fillRect(ax + 5, ly, aw - 10, 2);
        hfill('#d0d0d0', ax, ay, aw, ah);
      }
      // Emissive lighting for this window at night.
      if (lit) {
        ectx.globalAlpha = 0.42 + offLevel * 0.5;
        ectx.fillStyle = litColor; ectx.fillRect(x0, y0, w, hh);
        ectx.globalAlpha = (0.42 + offLevel * 0.5) * 0.55;
        ectx.fillStyle = '#1b130b';
        if (blind > 0.5) ectx.fillRect(x0, y0, w, hh * 0.26);
        if (blind < 0.34) ectx.fillRect(x0 + w * 0.66, y0, w * 0.34, hh);
        ectx.globalAlpha = (0.42 + offLevel * 0.5) * 0.7;
        ectx.fillStyle = warm ? '#fff1c9' : '#eef7ff';
        ectx.beginPath();
        ectx.ellipse(x0 + w * (0.25 + blind * 0.5), y0 + hh * 0.44, w * 0.12, hh * 0.2, 0, 0, Math.PI * 2);
        ectx.fill();
        ectx.globalAlpha = 1;
        ctx.fillStyle = warm ? 'rgba(255,205,130,0.13)' : 'rgba(180,220,255,0.11)';
        ctx.fillRect(x0, y0, w, hh);
      }
    }
  }

  // Ground grime gradient (kept subtle so the texture tiles on tall towers).
  const grime = ctx.createLinearGradient(0, S - 180, 0, S);
  grime.addColorStop(0, 'rgba(0,0,0,0)');
  grime.addColorStop(1, 'rgba(0,0,0,0.28)');
  ctx.fillStyle = grime;
  ctx.fillRect(0, S - 180, S, 180);

  return { map: canvasTex(c, true), emissive: canvasTex(e, true), normal: heightToNormalTexture(h, 2.3) };
}
