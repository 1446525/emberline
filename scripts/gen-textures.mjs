// Generates original, seamless procedural PNG textures into public/textures/.
// Pure Node: no browser, no canvas, no third-party assets. Usage: node scripts/gen-textures.mjs
import { deflateSync } from 'node:zlib';
import { mkdirSync, writeFileSync, statSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const outDir = path.join(root, 'public/textures');
mkdirSync(outDir, { recursive: true });

// ---------------------------------------------------------------------------
// PNG encoder (8-bit RGB, adaptive row filters 0/1/2, zlib level 9)
// ---------------------------------------------------------------------------
const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    t[n] = c >>> 0;
  }
  return t;
})();
function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) c = CRC_TABLE[(c ^ buf[i]) & 255] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}
function chunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length, 0);
  const td = Buffer.concat([Buffer.from(type, 'ascii'), data]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(td), 0);
  return Buffer.concat([len, td, crc]);
}
function encodePNG(width, height, rgb) {
  const stride = width * 3;
  const raw = Buffer.alloc((stride + 1) * height);
  const cand = [Buffer.alloc(stride), Buffer.alloc(stride), Buffer.alloc(stride)];
  for (let y = 0; y < height; y++) {
    const o = y * stride;
    let s0 = 0, s1 = 0, s2 = 0;
    for (let i = 0; i < stride; i++) {
      const x = rgb[o + i];
      const a = i >= 3 ? rgb[o + i - 3] : 0;
      const up = y > 0 ? rgb[o - stride + i] : 0;
      const f0 = x, f1 = (x - a) & 255, f2 = (x - up) & 255;
      cand[0][i] = f0; cand[1][i] = f1; cand[2][i] = f2;
      s0 += f0 < 128 ? f0 : 256 - f0;
      s1 += f1 < 128 ? f1 : 256 - f1;
      s2 += f2 < 128 ? f2 : 256 - f2;
    }
    let best = 0;
    if (s1 < s0 && s1 <= s2) best = 1;
    else if (s2 < s0 && s2 < s1) best = 2;
    const ro = y * (stride + 1);
    raw[ro] = best;
    cand[best].copy(raw, ro + 1);
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0); ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8; ihdr[9] = 2; ihdr[10] = 0; ihdr[11] = 0; ihdr[12] = 0;
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk('IHDR', ihdr), chunk('IDAT', deflateSync(raw, { level: 9 })), chunk('IEND', Buffer.alloc(0)),
  ]);
}

// ---------------------------------------------------------------------------
// Tileable noise helpers (all periodic over [0,1) so textures wrap seamlessly)
// ---------------------------------------------------------------------------
function ihash(x, y, seed) {
  let h = (Math.imul(x, 374761393) + Math.imul(y, 668265263) + Math.imul(seed, 1442695041)) | 0;
  h = Math.imul(h ^ (h >>> 13), 1274126177) | 0;
  h ^= h >>> 16;
  return (h >>> 0) / 4294967296;
}
function wrap(i, n) { return ((i % n) + n) % n; }
function vnoise2(x, y, px, py, seed) {
  const xi = Math.floor(x), yi = Math.floor(y);
  const xf = x - xi, yf = y - yi;
  const u = xf * xf * (3 - 2 * xf), v = yf * yf * (3 - 2 * yf);
  const x0 = wrap(xi, px), x1 = wrap(xi + 1, px), y0 = wrap(yi, py), y1 = wrap(yi + 1, py);
  const a = ihash(x0, y0, seed), b = ihash(x1, y0, seed), c = ihash(x0, y1, seed), d = ihash(x1, y1, seed);
  return a + (b - a) * u + (c - a) * v + (a - b - c + d) * u * v;
}
function vnoise(u, v, cells, seed) { return vnoise2(u * cells, v * cells, cells, cells, seed); }
function fbmAniso(u, v, cx, cy, seed, oct = 4, gain = 0.5) {
  let val = 0, amp = 1, norm = 0;
  for (let o = 0; o < oct; o++) {
    val += amp * vnoise2(u * cx, v * cy, cx, cy, seed + o * 101);
    norm += amp; amp *= gain; cx *= 2; cy *= 2;
  }
  return val / norm;
}
function fbm(u, v, cells, oct = 4, seed = 1, gain = 0.5) { return fbmAniso(u, v, cells, cells, seed, oct, gain); }
const clamp01 = (x) => (x < 0 ? 0 : x > 1 ? 1 : x);
const clamp255 = (x) => (x < 0 ? 0 : x > 255 ? 255 : x);
const mix = (a, b, t) => a + (b - a) * t;
const mix3 = (a, b, t) => [mix(a[0], b[0], t), mix(a[1], b[1], t), mix(a[2], b[2], t)];
const sstep = (a, b, x) => { const t = clamp01((x - a) / (b - a)); return t * t * (3 - 2 * t); };
function crackMask(u, v, cells, seed) {
  const r = 1 - Math.abs(2 * fbm(u, v, cells, 4, seed) - 1);
  return sstep(0.986, 0.9985, r);
}

// ---------------------------------------------------------------------------
// Writers
// ---------------------------------------------------------------------------
const manifest = [];
function save(name, buf) {
  writeFileSync(path.join(outDir, name), buf);
  manifest.push({ name, bytes: buf.length });
}
function writeAlbedo(name, size, sample) {
  const rgb = new Uint8Array(size * size * 3);
  for (let y = 0; y < size; y++) {
    const v = (y + 0.5) / size;
    for (let x = 0; x < size; x++) {
      const c = sample((x + 0.5) / size, v);
      const i = (y * size + x) * 3;
      rgb[i] = Math.round(clamp255(c[0]));
      rgb[i + 1] = Math.round(clamp255(c[1]));
      rgb[i + 2] = Math.round(clamp255(c[2]));
    }
  }
  save(name, encodePNG(size, size, rgb));
}
function writeNormal(name, size, hf, strength) {
  const H = new Float32Array(size * size);
  for (let y = 0; y < size; y++) {
    const v = (y + 0.5) / size;
    for (let x = 0; x < size; x++) H[y * size + x] = hf((x + 0.5) / size, v);
  }
  const at = (x, y) => H[wrap(y, size) * size + wrap(x, size)];
  const rgb = new Uint8Array(size * size * 3);
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const dx = (at(x + 1, y) - at(x - 1, y)) * strength;
      const dy = (at(x, y + 1) - at(x, y - 1)) * strength;
      let nx = -dx, ny = dy, nz = 1;
      const len = Math.hypot(nx, ny, nz) || 1;
      nx /= len; ny /= len; nz /= len;
      const i = (y * size + x) * 3;
      rgb[i] = Math.round((nx * 0.5 + 0.5) * 255);
      rgb[i + 1] = Math.round((ny * 0.5 + 0.5) * 255);
      rgb[i + 2] = Math.round((nz * 0.5 + 0.5) * 255);
    }
  }
  save(name, encodePNG(size, size, rgb));
}
function writeGray(name, size, f) {
  const rgb = new Uint8Array(size * size * 3);
  for (let y = 0; y < size; y++) {
    const v = (y + 0.5) / size;
    for (let x = 0; x < size; x++) {
      const g = Math.round(clamp01(f((x + 0.5) / size, v)) * 255);
      const i = (y * size + x) * 3;
      rgb[i] = g; rgb[i + 1] = g; rgb[i + 2] = g;
    }
  }
  save(name, encodePNG(size, size, rgb));
}

// ---------------------------------------------------------------------------
// Asphalt
// ---------------------------------------------------------------------------
const asphaltTar = (u, v) => sstep(0.54, 0.63, fbm(u, v, 4, 4, 141));
const asphaltDust = (u, v) => sstep(0.52, 0.78, fbm(u, v, 2, 3, 151)) * 0.5;
const asphaltCrack = (u, v) => crackMask(u, v, 3, 161);
function asphaltSeam(u, v) {
  const su = Math.abs(u - 0.31), sv = Math.abs(v - 0.72);
  return clamp01(Math.max(1 - su / 0.0045, 1 - sv / 0.004) - Math.abs(fbm(u, v, 40, 2, 181) - 0.5) * 0.3);
}
function asphaltAlbedo(u, v) {
  const coarse = fbm(u, v, 3, 4, 111), fine = fbm(u, v, 96, 3, 123);
  const grain = vnoise(u, v, 512, 131), micro = vnoise(u, v, 1024, 137);
  const tar = asphaltTar(u, v), dust = asphaltDust(u, v), crack = asphaltCrack(u, v);
  let lum = 64 + (coarse - 0.5) * 26 + (fine - 0.5) * 44 + (grain - 0.5) * 46 + (micro - 0.5) * 30;
  const stone = vnoise(u, v, 320, 171);
  if (stone > 0.93) lum += (stone - 0.93) * 520;
  if (stone < 0.05) lum -= (0.05 - stone) * 380;
  let c = [lum, lum * 1.015, lum * 1.05];
  const t = tar * 0.78;
  c = mix3(c, [44 + (fine - 0.5) * 16, 45 + (fine - 0.5) * 16, 49 + (fine - 0.5) * 16], t);
  c = mix3(c, [96, 92, 86], clamp01(dust + (coarse - 0.5) * 0.4) * 0.38);
  c = mix3(c, [26, 26, 30], crack * 0.7);
  c = mix3(c, [34, 35, 39], asphaltSeam(u, v) * 0.45);
  return c;
}
const asphaltHeight = (u, v) =>
  0.5 + (fbm(u, v, 3, 4, 111) - 0.5) * 0.22 + (fbm(u, v, 96, 3, 123) - 0.5) * 0.5
  + (asphaltTar(u, v) - 0.5) * 0.08 - asphaltCrack(u, v) * 0.55 - asphaltSeam(u, v) * 0.18;
function asphaltRough(u, v) {
  return 0.9 - asphaltTar(u, v) * 0.27 - clamp01(asphaltDust(u, v)) * 0.06 + asphaltCrack(u, v) * 0.07
    + (fbm(u, v, 3, 4, 111) - 0.5) * 0.1 + (vnoise(u, v, 128, 177) - 0.5) * 0.05;
}

// ---------------------------------------------------------------------------
// Sidewalk (2 x 2 concrete slabs per tile, bevelled joints)
// ---------------------------------------------------------------------------
function sidewalkParts(u, v) {
  const sx = u * 2, sy = v * 2;
  const ix = Math.floor(sx), iy = Math.floor(sy);
  const px = (sx - ix) * 512, py = (sy - iy) * 512; // pixels within the 512 px slab (1024 tile)
  const ed = Math.min(px, 512 - px, py, 512 - py);
  return { ix, iy, ed };
}
function sidewalkAlbedo(u, v) {
  const { ix, iy, ed } = sidewalkParts(u, v);
  const joint = 1 - sstep(2.5, 8, ed);
  const bevel = 1 - sstep(8, 26, ed);
  const tone = (ihash(ix, iy, 211) - 0.5) * 15;
  const coarse = fbm(u, v, 4, 4, 221), fine = fbm(u, v, 128, 2, 223), grain = vnoise(u, v, 768, 227);
  const stain = sstep(0.54, 0.82, fbm(u, v, 3, 4, 231));
  const gum = sstep(0.976, 0.996, vnoise(u, v, 110, 233));
  const crack = crackMask(u, v, 4, 241) * 0.6;
  const g = 166 + tone + (coarse - 0.5) * 22 + (fine - 0.5) * 16 + (grain - 0.5) * 14 - bevel * 12;
  let c = [g, g * 0.985, g * 0.94];
  c = mix3(c, [g * 0.74 + 8, g * 0.7 + 4, g * 0.6], stain * 0.42);
  c = mix3(c, [68, 65, 60], gum * 0.72);
  c = mix3(c, [98, 94, 88], crack * 0.45);
  c = mix3(c, [214, 210, 200], (1 - sstep(6, 18, ed)) * (1 - joint) * 0.22);
  c = mix3(c, [88, 84, 76], joint * 0.88);
  return c;
}
function sidewalkHeight(u, v) {
  const { ed } = sidewalkParts(u, v);
  const joint = 1 - sstep(2.5, 8, ed);
  const bevel = 1 - sstep(8, 30, ed);
  return 0.62 - joint * 0.52 - bevel * 0.14 + (fbm(u, v, 128, 2, 223) - 0.5) * 0.14
    + (vnoise(u, v, 384, 225) - 0.5) * 0.08 - crackMask(u, v, 3, 241) * 0.22;
}

// ---------------------------------------------------------------------------
// Ground detail (neutral grey so terrain vertex colours set the region tint)
// ---------------------------------------------------------------------------
function groundAlbedo(u, v) {
  const n1 = fbm(u, v, 4, 4, 311), n2 = fbm(u, v, 48, 3, 313), n3 = vnoise(u, v, 512, 317);
  const peb = vnoise(u, v, 170, 319);
  let g = 0.69 + (n1 - 0.5) * 0.22 + (n2 - 0.5) * 0.2 + (n3 - 0.5) * 0.1;
  if (peb > 0.86) g += (peb - 0.86) * 1.25;
  if (peb < 0.1) g -= (0.1 - peb) * 1.0;
  g *= 255;
  return [g, g * 0.985, g * 0.945];
}
function groundHeight(u, v) {
  const peb = vnoise(u, v, 170, 319);
  return 0.5 + (fbm(u, v, 4, 4, 311) - 0.5) * 0.3 + (fbm(u, v, 48, 3, 313) - 0.5) * 0.35
    + (peb > 0.86 ? (peb - 0.86) * 1.6 : 0) - (peb < 0.1 ? (0.1 - peb) * 0.8 : 0);
}

// ---------------------------------------------------------------------------
// Concrete (formwork panels, tie holes, streaks, stains)
// ---------------------------------------------------------------------------
function concreteParts(u, v) {
  const fx = (u * 2) % 1, fy = (v * 2) % 1;
  const seam = 1 - sstep(0.004, 0.014, Math.min(fx, 1 - fx, fy, 1 - fy));
  const tx = (u * 8) % 1 - 0.5, ty = (v * 8) % 1 - 0.5;
  const hole = 1 - sstep(0.055, 0.095, Math.hypot(tx, ty));
  return { seam, hole };
}
function concreteAlbedo(u, v) {
  const { seam, hole } = concreteParts(u, v);
  const g = 152 + (fbm(u, v, 3, 4, 401) - 0.5) * 28 + (fbm(u, v, 96, 2, 403) - 0.5) * 16
    + (vnoise(u, v, 512, 405) - 0.5) * 10;
  let c = [g, g * 0.99, g * 0.955];
  const streak = sstep(0.5, 0.8, fbmAniso(u, v, 44, 3, 407, 4));
  c = mix3(c, [g * 0.72, g * 0.69, g * 0.63], streak * 0.5);
  const stain = sstep(0.55, 0.82, fbm(u, v, 3, 4, 411));
  c = mix3(c, [122, 115, 104], stain * 0.3);
  c = mix3(c, [74, 72, 68], seam * 0.6);
  c = mix3(c, [58, 56, 53], hole * 0.8);
  return c;
}
function concreteHeight(u, v) {
  const { seam, hole } = concreteParts(u, v);
  return 0.6 - seam * 0.42 - hole * 0.36 + (fbm(u, v, 64, 2, 413) - 0.5) * 0.2 - sstep(0.5, 0.8, fbmAniso(u, v, 44, 3, 407, 4)) * 0.06;
}

// ---------------------------------------------------------------------------
// Brick wall (running bond, 8 x 24 bricks, colour + mortar)
// ---------------------------------------------------------------------------
function brickParts(u, v) {
  const rows = 24, cols = 8;
  const rv = v * rows, row = Math.floor(rv), fy = rv - row;
  const bx = u * cols + (row % 2 ? 0.5 : 0), col = Math.floor(bx), fx = bx - col;
  const edgeX = Math.min(fx, 1 - fx), edgeY = Math.min(fy, 1 - fy);
  const mortar = Math.max(1 - sstep(0.03, 0.055, edgeX), 1 - sstep(0.075, 0.115, edgeY));
  return { row, col: wrap(col, cols), fx, fy, mortar, edgeX, edgeY };
}
function brickAlbedo(u, v) {
  const { row, col, mortar, edgeX, edgeY } = brickParts(u, v);
  const hb = ihash(col, row, 501), hb2 = ihash(col, row, 503);
  const mott = (fbm(u, v, 96, 2, 505) - 0.5) * 26;
  let r = 140 + hb * 34 + mott, g = 68 + hb2 * 24 + mott * 0.6, b = 54 + hb * 18 + mott * 0.5;
  if (hb2 > 0.84) { r *= 0.72; g *= 0.72; b *= 0.74; }
  if (hb < 0.08) { r = r * 0.8 + 18; g = g * 0.8 + 12; b = b * 0.85 + 14; }
  let c = [r, g, b];
  const mg = 174 + (fbm(u, v, 128, 2, 507) - 0.5) * 20;
  c = mix3(c, [mg, mg * 0.97, mg * 0.9], mortar);
  // soft contact shadow where brick meets mortar
  c = mix3(c, [38, 26, 22], (1 - mortar) * (1 - sstep(0.055, 0.13, Math.min(edgeX, edgeY))) * 0.35);
  return c;
}
function brickHeight(u, v) {
  const { row, col, mortar, edgeX, edgeY } = brickParts(u, v);
  const hb = ihash(col, row, 501);
  return 0.62 + (hb - 0.5) * 0.07 + (fbm(u, v, 128, 2, 509) - 0.5) * 0.12 - mortar * 0.46
    - (1 - mortar) * (1 - sstep(0.05, 0.14, Math.min(edgeX, edgeY))) * 0.1;
}

// ---------------------------------------------------------------------------
// Roof tiles (terracotta barrel tiles)
// ---------------------------------------------------------------------------
function tileParts(u, v) {
  const rows = 16, cols = 10;
  const rv = v * rows, row = Math.floor(rv), fy = rv - row;
  const bx = u * cols + (row % 2 ? 0.5 : 0), col = Math.floor(bx), fx = bx - col;
  return { row, col: wrap(col, cols), fx, fy };
}
function roofTileAlbedo(u, v) {
  const { row, col, fx, fy } = tileParts(u, v);
  const ht = ihash(col, row, 601);
  const barrel = Math.sin(Math.PI * fx);
  const rowShadow = 1 - sstep(0.0, 0.2, fy);
  const gap = 1 - sstep(0.0, 0.07, Math.min(fx, 1 - fx));
  const lum = 0.74 + 0.36 * barrel - rowShadow * 0.42;
  let c = [(146 + ht * 36) * lum, (74 + ht * 20) * lum, (54 + ht * 15) * lum];
  const moss = sstep(0.58, 0.82, fbm(u, v, 3, 4, 611)) * 0.4;
  c = mix3(c, [98, 96, 72], moss);
  c = mix3(c, [46, 30, 24], gap * 0.7);
  const g = (fbm(u, v, 96, 2, 613) - 0.5) * 22;
  return [c[0] + g, c[1] + g * 0.6, c[2] + g * 0.5];
}
function roofTileHeight(u, v) {
  const { row, col, fx, fy } = tileParts(u, v);
  const ht = ihash(col, row, 601);
  const barrel = Math.sin(Math.PI * fx);
  return 0.42 + barrel * 0.5 - (1 - sstep(0.0, 0.2, fy)) * 0.28 + (ht - 0.5) * 0.05
    + (fbm(u, v, 64, 2, 615) - 0.5) * 0.07;
}

// ---------------------------------------------------------------------------
// Roof metal (standing-seam panels)
// ---------------------------------------------------------------------------
function roofMetalParts(u) {
  const fx = (u * 8) % 1;
  const e = Math.min(fx, 1 - fx);
  const rib = Math.exp(-Math.pow(e / 0.045, 2));
  return { e, rib };
}
function roofMetalAlbedo(u, v) {
  const { e, rib } = roofMetalParts(u);
  const g = 116 + (fbmAniso(u, v, 64, 4, 701, 3) - 0.5) * 24 + (fbm(u, v, 3, 4, 703) - 0.5) * 20;
  let c = [g * 0.95, g * 0.99, g * 1.05];
  const rust = sstep(0.6, 0.82, fbm(u, v, 5, 4, 707)) * (0.35 + 0.65 * rib);
  c = mix3(c, [136, 78, 44], rust * 0.55);
  c = mix3(c, [176, 182, 188], (1 - sstep(0.0, 0.035, Math.abs(e - 0.045))) * 0.35);
  c = mix3(c, [50, 54, 58], (1 - sstep(0.0, 0.02, e)) * 0.5);
  return c;
}
function roofMetalHeight(u, v) {
  const { rib } = roofMetalParts(u);
  return 0.4 + rib * 0.55 + (fbm(u, v, 48, 2, 711) - 0.5) * 0.08;
}

// ---------------------------------------------------------------------------
// Wood planks (horizontal boards, grain along x, tinted by material colour)
// ---------------------------------------------------------------------------
function woodParts(u, v) {
  const planks = 8;
  const pv = v * planks, pi = Math.floor(pv), fy = pv - pi;
  return { pi, fy, gap: 1 - sstep(0.0, 0.07, Math.min(fy, 1 - fy)) };
}
function woodAlbedo(u, v) {
  const { pi, fy, gap } = woodParts(u, v);
  const pt = (ihash(pi, 0, 801) - 0.5) * 28;
  const grain = fbmAniso(u, v, 3, 64, 803, 4, 0.55);
  const ring = 1 - Math.abs(2 * grain - 1);
  const fine = vnoise2(u * 24, v * 220, 24, 220, 809);
  const g = 136 + pt + (grain - 0.5) * 46 - sstep(0.82, 1.0, ring) * 30 + (fine - 0.5) * 14 - (1 - sstep(0.03, 0.16, fy)) * 10;
  let c = [g * 1.08, g * 0.87, g * 0.67];
  c = mix3(c, [46, 34, 24], gap * 0.82);
  return c;
}
function woodHeight(u, v) {
  const { gap } = woodParts(u, v);
  const grain = fbmAniso(u, v, 3, 64, 803, 4, 0.55);
  return 0.56 - gap * 0.42 + (grain - 0.5) * 0.26 + (vnoise2(u * 24, v * 220, 24, 220, 809) - 0.5) * 0.1;
}

// ---------------------------------------------------------------------------
// Generate
// ---------------------------------------------------------------------------
const t0 = Date.now();
writeAlbedo('asphalt_albedo.png', 1024, asphaltAlbedo);
writeNormal('asphalt_normal.png', 512, asphaltHeight, 5.5);
writeGray('asphalt_rough.png', 256, asphaltRough);

writeAlbedo('sidewalk_albedo.png', 1024, sidewalkAlbedo);
writeNormal('sidewalk_normal.png', 512, sidewalkHeight, 6.0);

writeAlbedo('ground_albedo.png', 1024, groundAlbedo);
writeNormal('ground_normal.png', 512, groundHeight, 6.5);

writeAlbedo('concrete_albedo.png', 512, concreteAlbedo);
writeNormal('concrete_normal.png', 512, concreteHeight, 5.0);

writeAlbedo('brick_albedo.png', 512, brickAlbedo);
writeNormal('brick_normal.png', 512, brickHeight, 6.5);

writeAlbedo('rooftile_albedo.png', 512, roofTileAlbedo);
writeNormal('rooftile_normal.png', 512, roofTileHeight, 7.5);

writeAlbedo('roofmetal_albedo.png', 512, roofMetalAlbedo);
writeNormal('roofmetal_normal.png', 512, roofMetalHeight, 5.0);

writeAlbedo('wood_albedo.png', 512, woodAlbedo);
writeNormal('wood_normal.png', 512, woodHeight, 5.0);

let total = 0;
for (const m of manifest) {
  total += m.bytes;
  console.log(`${m.name.padEnd(24)} ${String(Math.round(m.bytes / 1024)).padStart(5)} kB`);
}
console.log(`[gen-textures] ${manifest.length} files, ${(total / 1048576).toFixed(2)} MB total, ${Date.now() - t0} ms`);
