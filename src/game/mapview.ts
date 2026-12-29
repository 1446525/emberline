// Map renderer: HUD minimap and the full Port Caligo world map (canvas 2D).
import { BRIDGE, CITY, HARBOR, LAKE, WORLD } from '../config';
import { bayBridgeProjection, cityNodeExists, cityRoadHalf, cityXLine, cityZLine, inHarborWater } from '../world/layout';
import { ROADS } from '../world/roads';

export type MarkerKind = 'mission' | 'side' | 'target' | 'safehouse' | 'shop' | 'garage' | 'precinct' | 'police' | 'vehicle' | 'npc' | 'cache' | 'custom' | 'boat';

export interface MapMarker {
  x: number; z: number; kind: MarkerKind; label?: string; color?: string; icon?: string;
}

interface Poly { pts: number[]; width: number; bridge: boolean; kind: string }

let wildPolys: Poly[] | null = null;
function getWildPolys(): Poly[] {
  if (wildPolys) return wildPolys;
  wildPolys = [];
  for (const e of ROADS.edges) {
    const na = ROADS.nodes[e.a], nb = ROADS.nodes[e.b];
    const grid = na.cityI !== undefined && nb.cityI !== undefined;
    if (grid) continue;
    const pts: number[] = [];
    for (const p of e.points) pts.push(p.x, p.z);
    wildPolys.push({ pts, width: e.width, bridge: e.bridge, kind: e.kind });
  }
  return wildPolys;
}

const MARKER_COLORS: Record<MarkerKind, string> = {
  mission: '#ff9b2e', side: '#2ce4d4', target: '#ff4141', safehouse: '#ffb347', shop: '#ffd166', garage: '#4bd6c8',
  precinct: '#7bd3ff', police: '#ff5252', vehicle: '#f3f0e8', npc: '#8be09b', cache: '#ff7a2a', custom: '#ffd166', boat: '#7bd3ff',
};

function drawMarker(c: CanvasRenderingContext2D, x: number, y: number, m: MapMarker, size: number, pulse = 0): void {
  const col = m.color ?? MARKER_COLORS[m.kind];
  c.save();
  c.translate(x, y);
  c.lineWidth = Math.max(1.4, size * 0.22);
  c.strokeStyle = 'rgba(0,0,0,0.72)';
  c.fillStyle = col;
  if (m.kind === 'mission' || m.kind === 'side' || m.kind === 'target') {
    const r = size * (1.15 + pulse * 0.22);
    c.beginPath();
    c.moveTo(0, -r); c.lineTo(r * 0.82, 0); c.lineTo(0, r); c.lineTo(-r * 0.82, 0); c.closePath();
    c.stroke(); c.fill();
    c.fillStyle = '#1a0f05';
    c.beginPath(); c.arc(0, 0, r * 0.28, 0, Math.PI * 2); c.fill();
  } else if (m.kind === 'cache') {
    c.beginPath(); c.moveTo(0, -size); c.lineTo(size * 0.7, size * 0.75); c.lineTo(-size * 0.7, size * 0.75); c.closePath();
    c.stroke(); c.fill();
  } else {
    c.beginPath(); c.arc(0, 0, size * 0.78, 0, Math.PI * 2); c.stroke(); c.fill();
    c.fillStyle = '#0c1016';
    c.beginPath(); c.arc(0, 0, size * 0.3, 0, Math.PI * 2); c.fill();
  }
  c.restore();
}

function regionFill(x: number, z: number): string {
  if (inHarborWater(x, z)) return '#173a4d';
  if (x > CITY.maxX && z >= CITY.minZ) return '#3a2f24';
  if (z < CITY.minZ) return '#22301f';
  return '#1c222b';
}

/** Draw the circular HUD minimap. Canvas should be sized in device pixels (e.g. 360x360). */
export function drawMinimap(canvas: HTMLCanvasElement, px: number, pz: number, heading: number, radiusMeters: number, markers: MapMarker[], time: number, interior = false): void {
  const c = canvas.getContext('2d');
  if (!c) return;
  const S = canvas.width;
  const half = S / 2;
  const scale = half / radiusMeters;
  const sx = (x: number) => half + (x - px) * scale;
  const sy = (z: number) => half + (z - pz) * scale;
  c.save();
  c.clearRect(0, 0, S, S);
  c.beginPath();
  c.arc(half, half, half - 2, 0, Math.PI * 2);
  c.clip();
  if (interior) {
    // Interior floor plan: plain floor, room bounds and markers
    c.fillStyle = '#1b1f27';
    c.fillRect(0, 0, S, S);
    const door = markers.find((m) => m.kind === 'custom' && m.label === 'Door');
    const roomCX = door ? door.x : px;
    const rx0 = sx(roomCX - 9.6), rx1 = sx(roomCX + 9.6), rz0 = sy(-6.6), rz1 = sy(6.6);
    c.fillStyle = '#262b35';
    c.fillRect(rx0, rz0, rx1 - rx0, rz1 - rz0);
    c.strokeStyle = 'rgba(255,255,255,0.06)'; c.lineWidth = 1;
    for (let g = Math.ceil((roomCX - 9.6) / 2) * 2; g < roomCX + 9.6; g += 2) {
      c.beginPath(); c.moveTo(sx(g), rz0); c.lineTo(sx(g), rz1); c.stroke();
    }
    for (let g = -6; g < 6.6; g += 2) {
      c.beginPath(); c.moveTo(rx0, sy(g)); c.lineTo(rx1, sy(g)); c.stroke();
    }
    c.strokeStyle = 'rgba(255, 196, 130, 0.75)'; c.lineWidth = Math.max(2, S * 0.014);
    c.strokeRect(rx0, rz0, rx1 - rx0, rz1 - rz0);
    c.strokeStyle = '#ff9b3d'; c.lineWidth = Math.max(3, S * 0.022);
    c.beginPath(); c.moveTo(sx(roomCX - 1.3), rz1); c.lineTo(sx(roomCX + 1.3), rz1); c.stroke();
    for (const m of markers) {
      if (m.kind === 'custom' && m.label === 'Door') continue;
      const mx = sx(m.x), my = sy(m.z);
      if (mx < 0 || my < 0 || mx > S || my > S) continue;
      drawMarker(c, mx, my, m, (S / 360) * 11);
    }
    c.save();
    c.translate(half, half); c.rotate(Math.PI - heading);
    c.fillStyle = '#fff6e6'; c.strokeStyle = '#0b0d11'; c.lineWidth = S * 0.012;
    c.beginPath(); c.moveTo(0, -S * 0.048); c.lineTo(S * 0.036, S * 0.04); c.lineTo(0, S * 0.02); c.lineTo(-S * 0.036, S * 0.04); c.closePath(); c.stroke(); c.fill();
    c.restore();
    c.restore();
    c.save();
    c.beginPath(); c.arc(half, half, half - 2, 0, Math.PI * 2);
    c.lineWidth = S * 0.022; c.strokeStyle = 'rgba(8,11,17,0.85)'; c.stroke();
    c.lineWidth = S * 0.009; c.strokeStyle = 'rgba(255,190,120,0.75)'; c.stroke();
    c.restore();
    return;
  }
  // Background
  c.fillStyle = '#1c222b';
  c.fillRect(0, 0, S, S);
  // Region tint blocks
  if (pz + radiusMeters > CITY.minZ) {
    c.fillStyle = '#1c222b'; c.fillRect(0, 0, S, S);
  }
  if (pz - radiusMeters < CITY.minZ) {
    c.fillStyle = '#22301f';
    c.fillRect(0, 0, S, Math.max(0, sy(CITY.minZ)));
  }
  const cxScreen = sx(CITY.maxX);
  if (cxScreen < S) {
    c.fillStyle = '#3a2f24';
    c.fillRect(Math.max(0, cxScreen), Math.max(0, sy(CITY.minZ)), S, S);
  }

  const minX = px - radiusMeters - 30, maxX = px + radiusMeters + 30, minZ = pz - radiusMeters - 30, maxZ = pz + radiusMeters + 30;

  // City grid roads (analytic)
  if (maxZ > CITY.minZ && minX < CITY.maxX && maxX > CITY.minX && minZ < CITY.maxZ) {
    c.lineCap = 'butt';
    for (let pass = 0; pass < 2; pass++) {
      for (let j = 1; j <= CITY.lines; j++) {
        const z = cityZLine(j);
        if (z < minZ || z > maxZ) continue;
        const isMajor = j % CITY.avenueEvery === 0 || j === CITY.lines;
        if ((pass === 0) !== !isMajor) continue;
        const w = Math.max(1.4, cityRoadHalf(j, 'z') * 2 * scale);
        c.strokeStyle = pass === 0 ? '#737d8b' : '#4c5562';
        c.lineWidth = w;
        c.beginPath();
        // Split around the harbor for east-west roads at the quay
        for (let i = 0; i < CITY.lines; i++) {
          if (!cityNodeExists(i, j) || !cityNodeExists(i + 1, j)) continue;
          const x1 = cityXLine(i), x2 = cityXLine(i + 1);
          if (x2 < minX || x1 > maxX) continue;
          c.moveTo(sx(x1), sy(z)); c.lineTo(sx(x2), sy(z));
        }
        c.stroke();
      }
      for (let i = 0; i <= CITY.lines; i++) {
        const x = cityXLine(i); const k = i;
        if (x < minX || x > maxX) continue;
        const isMajor = k % CITY.avenueEvery === 0 || k === CITY.lines;
        if ((pass === 0) !== !isMajor) continue;
        const w = Math.max(1.4, cityRoadHalf(i, 'x') * 2 * scale);
        c.strokeStyle = pass === 0 ? '#8a7a55' : '#4c5562';
        c.lineWidth = w;
        c.beginPath();
        let started = false;
        for (let j = 0; j <= CITY.lines; j++) {
          if (!cityNodeExists(i, j)) { started = false; continue; }
          const z = cityZLine(j);
          if (z < minZ || z > maxZ) { started = false; continue; }
          if (!started) { c.moveTo(sx(x), sy(z)); started = true; } else c.lineTo(sx(x), sy(z));
        }
        c.stroke();
      }
    }
  }

  // Wild roads / bridge / towns
  c.lineJoin = 'round'; c.lineCap = 'round';
  for (const p of getWildPolys()) {
    let bMinX = Infinity, bMaxX = -Infinity, bMinZ = Infinity, bMaxZ = -Infinity;
    for (let i = 0; i < p.pts.length; i += 2) {
      const x = p.pts[i], z = p.pts[i + 1];
      if (x < bMinX) bMinX = x; if (x > bMaxX) bMaxX = x; if (z < bMinZ) bMinZ = z; if (z > bMaxZ) bMaxZ = z;
    }
    if (bMaxX < minX || bMinX > maxX || bMaxZ < minZ || bMinZ > maxZ) continue;
    c.strokeStyle = p.bridge ? '#ff9b3d' : p.kind === 'town' ? '#6d7785' : '#8a7a5c';
    c.lineWidth = Math.max(1.6, p.width * scale * (p.bridge ? 1.1 : 0.95));
    c.beginPath();
    for (let i = 0; i < p.pts.length; i += 2) {
      if (i === 0) c.moveTo(sx(p.pts[i]), sy(p.pts[i + 1])); else c.lineTo(sx(p.pts[i]), sy(p.pts[i + 1]));
    }
    c.stroke();
  }

  // Water on top hides submerged roads
  c.fillStyle = '#163c52';
  if (inHarborWater(px, pz) || (maxX > HARBOR.minX && minX < HARBOR.maxX && maxZ > HARBOR.minZ && minZ < HARBOR.maxZ)) {
    c.fillRect(sx(HARBOR.minX), sy(HARBOR.minZ), (HARBOR.maxX - HARBOR.minX) * scale, (HARBOR.maxZ - HARBOR.minZ) * scale);
  }
  // Lake Sable
  if (Math.hypot(px - LAKE.x, pz - LAKE.z) < radiusMeters + LAKE.r + 40) {
    c.beginPath();
    c.arc(sx(LAKE.x), sy(LAKE.z), LAKE.r * 0.94 * scale, 0, Math.PI * 2);
    c.fill();
    c.strokeStyle = 'rgba(120,190,220,0.3)'; c.lineWidth = 2; c.stroke();
  }
  // Water outside the world edge
  c.fillStyle = '#122433';
  if (px - radiusMeters < -WORLD.half) c.fillRect(0, 0, Math.max(0, sx(-WORLD.half)), S);
  if (px + radiusMeters > WORLD.half) c.fillRect(Math.min(S, sx(WORLD.half)), 0, S, S);
  if (pz - radiusMeters < -WORLD.half) c.fillRect(0, 0, S, Math.max(0, sy(-WORLD.half)));
  if (pz + radiusMeters > WORLD.half) c.fillRect(0, Math.min(S, sy(WORLD.half)), S, S);

  // Bridge line over the lake
  {
    const b = bayBridgeProjection(px, pz);
    if (b.along > -radiusMeters && b.along < b.length + radiusMeters) {
      c.strokeStyle = '#ff9b3d'; c.lineWidth = Math.max(2, 18 * scale);
      c.beginPath(); c.moveTo(sx(BRIDGE.ax), sy(BRIDGE.az)); c.lineTo(sx(BRIDGE.bx), sy(BRIDGE.bz)); c.stroke();
    }
  }

  // View cone + player arrow
  const pulse = 0.5 + 0.5 * Math.sin(time * 5);
  // Markers (clamp missions to edge)
  for (const m of markers) {
    let mx = sx(m.x), my = sy(m.z);
    const dx = mx - half, dy = my - half;
    const d = Math.hypot(dx, dy);
    const lim = half - 20;
    const outside = d > lim;
    if (outside) {
      if (m.kind !== 'mission' && m.kind !== 'side' && m.kind !== 'target') continue;
      mx = half + (dx / d) * lim; my = half + (dy / d) * lim;
    }
    if (mx < -20 || my < -20 || mx > S + 20 || my > S + 20) continue;
    drawMarker(c, mx, my, m, (S / 360) * (outside ? 9 : 11), m.kind === 'mission' ? pulse : 0);
  }
  // Player arrow
  c.save();
  c.translate(half, half);
  c.rotate(Math.PI - heading);
  c.fillStyle = '#fff6e6';
  c.strokeStyle = '#0b0d11';
  c.lineWidth = S * 0.012;
  c.beginPath();
  c.moveTo(0, -S * 0.048); c.lineTo(S * 0.036, S * 0.04); c.lineTo(0, S * 0.02); c.lineTo(-S * 0.036, S * 0.04); c.closePath();
  c.stroke(); c.fill();
  c.restore();
  c.restore();

  // Ring frame
  c.save();
  c.beginPath();
  c.arc(half, half, half - 2, 0, Math.PI * 2);
  c.lineWidth = S * 0.022;
  c.strokeStyle = 'rgba(8,11,17,0.85)';
  c.stroke();
  c.lineWidth = S * 0.009;
  c.strokeStyle = 'rgba(255,190,120,0.75)';
  c.stroke();
  // North indicator
  c.fillStyle = '#ffcf8a';
  c.font = `700 ${Math.round(S * 0.075)}px -apple-system, "Segoe UI", Arial, sans-serif`;
  c.textAlign = 'center'; c.textBaseline = 'middle';
  c.fillText('N', half, S * 0.09);
  // Scale bar
  const barM = radiusMeters > 700 ? 250 : 100;
  const barPx = barM * scale;
  c.strokeStyle = 'rgba(255,244,226,0.85)';
  c.lineWidth = S * 0.012;
  c.beginPath(); c.moveTo(half - barPx / 2, S - S * 0.085); c.lineTo(half + barPx / 2, S - S * 0.085); c.stroke();
  c.fillStyle = 'rgba(255,244,226,0.9)';
  c.font = `600 ${Math.round(S * 0.052)}px -apple-system, "Segoe UI", Arial, sans-serif`;
  c.fillText(`${barM} m`, half, S - S * 0.135);
  c.restore();
  void regionFill;
}

// ---------------------------------------------------------------------------
// Full world map
// ---------------------------------------------------------------------------

let worldMapCache: HTMLCanvasElement | null = null;
let worldMapPx = 0;

function buildWorldMapCache(px: number): HTMLCanvasElement {
  const cv = document.createElement('canvas');
  cv.width = px; cv.height = px;
  const c = cv.getContext('2d')!;
  const sx = (x: number) => ((x + WORLD.half) / WORLD.size) * px;
  const sy = (z: number) => ((z + WORLD.half) / WORLD.size) * px;
  const sc = px / WORLD.size;
  // Base countryside
  c.fillStyle = '#263622'; c.fillRect(0, 0, px, px);
  // Subtle terrain mottling
  for (let i = 0; i < 140; i++) {
    const gx = (Math.sin(i * 12.9898) * 43758.5453) % 1, gz = (Math.sin(i * 78.233) * 12543.123) % 1;
    const x = Math.abs(gx) * px, z = Math.abs(gz) * px;
    c.fillStyle = i % 2 === 0 ? 'rgba(60,84,48,0.35)' : 'rgba(28,42,26,0.35)';
    c.beginPath(); c.ellipse(x, z, px * (0.03 + (i % 5) * 0.012), px * 0.024, i, 0, Math.PI * 2); c.fill();
  }
  // Desert
  c.fillStyle = '#4b3a2a';
  c.fillRect(sx(CITY.maxX), sy(CITY.minZ), px - sx(CITY.maxX), px - sy(CITY.minZ));
  for (let i = 0; i < 60; i++) {
    const x = sx(CITY.maxX) + ((i * 197.3) % 1) * 0;
    void x;
  }
  // Desert texture patches
  let s = 7;
  for (let i = 0; i < 90; i++) {
    s = (s * 1664525 + 1013904223) | 0;
    const rx = sx(CITY.maxX) + ((s >>> 0) / 4294967296) * (px - sx(CITY.maxX));
    s = (s * 1664525 + 1013904223) | 0;
    const rz = sy(CITY.minZ) + ((s >>> 0) / 4294967296) * (px - sy(CITY.minZ));
    c.fillStyle = i % 2 === 0 ? 'rgba(98,64,44,0.35)' : 'rgba(170,132,84,0.22)';
    c.beginPath(); c.ellipse(rx, rz, px * (0.02 + (i % 4) * 0.01), px * 0.016, i, 0, Math.PI * 2); c.fill();
  }
  // City base
  c.fillStyle = '#20262f';
  c.fillRect(sx(CITY.minX), sy(CITY.minZ), (CITY.maxX - CITY.minX) * sc, (CITY.maxZ - CITY.minZ) * sc);
  // City blocks (darker block insets)
  for (let i = 0; i < CITY.lines; i++) {
    for (let j = 0; j < CITY.lines; j++) {
      const cx = (cityXLine(i) + cityXLine(i + 1)) / 2, cz = (cityZLine(j) + cityZLine(j + 1)) / 2;
      if (inHarborWater(cx, cz)) continue;
      c.fillStyle = (i + j) % 2 === 0 ? '#2c3440' : '#28303a';
      // 2x2 pseudo buildings inside every block
      for (let a = 0; a < 2; a++) for (let b = 0; b < 2; b++) {
        const bx = cityXLine(i) + 26 + a * 62, bz = cityZLine(j) + 26 + b * 62;
        c.fillRect(sx(bx), sy(bz), 42 * sc, 42 * sc);
      }
    }
  }
  // City roads
  for (let j = 0; j <= CITY.lines; j++) {
    const z = cityZLine(j);
    const major = j % CITY.avenueEvery === 0 || j === 0 || j === CITY.lines;
    c.strokeStyle = major ? '#9a8a66' : '#69737f';
    c.lineWidth = Math.max(1.5, cityRoadHalf(j, 'z') * 2 * sc * (major ? 1.05 : 0.95));
    c.beginPath();
    for (let i = 0; i < CITY.lines; i++) {
      if (!cityNodeExists(i, j) || !cityNodeExists(i + 1, j)) continue;
      c.moveTo(sx(cityXLine(i)), sy(z)); c.lineTo(sx(cityXLine(i + 1)), sy(z));
    }
    c.stroke();
  }
  for (let i = 0; i <= CITY.lines; i++) {
    const x = cityXLine(i);
    const major = i % CITY.avenueEvery === 0 || i === CITY.lines;
    c.strokeStyle = major ? '#9a8a66' : '#69737f';
    c.lineWidth = Math.max(1.5, cityRoadHalf(i, 'x') * 2 * sc * (major ? 1.05 : 0.95));
    c.beginPath();
    let started = false;
    for (let j = 0; j <= CITY.lines; j++) {
      if (!cityNodeExists(i, j)) { started = false; continue; }
      if (!started) { c.moveTo(sx(x), sy(cityZLine(j))); started = true; } else c.lineTo(sx(x), sy(cityZLine(j)));
    }
    c.stroke();
  }
  // Wild roads
  c.lineJoin = 'round'; c.lineCap = 'round';
  for (const p of getWildPolys()) {
    c.strokeStyle = p.bridge ? '#ff9b3d' : p.kind === 'highway' ? '#d3b676' : p.kind === 'town' ? '#8b96a4' : '#b59d74';
    c.lineWidth = Math.max(1.3, p.width * sc * (p.bridge ? 1.7 : 1.35));
    c.beginPath();
    for (let i = 0; i < p.pts.length; i += 2) {
      if (i === 0) c.moveTo(sx(p.pts[i]), sy(p.pts[i + 1])); else c.lineTo(sx(p.pts[i]), sy(p.pts[i + 1]));
    }
    c.stroke();
  }
  // Water
  c.fillStyle = '#163e56';
  c.fillRect(sx(HARBOR.minX), sy(HARBOR.minZ), (HARBOR.maxX - HARBOR.minX) * sc, (HARBOR.maxZ - HARBOR.minZ) * sc);
  c.beginPath(); c.arc(sx(LAKE.x), sy(LAKE.z), LAKE.r * 0.93 * sc, 0, Math.PI * 2); c.fill();
  c.strokeStyle = 'rgba(140,200,225,0.35)'; c.lineWidth = 1.5; c.stroke();
  // Region labels & district names
  c.textAlign = 'center'; c.textBaseline = 'middle';
  const label = (text: string, x: number, z: number, size: number, color: string, spacing = 0, weight = 800) => {
    c.save();
    c.font = `${weight} ${size}px -apple-system, "Segoe UI", Arial, sans-serif`;
    c.fillStyle = 'rgba(4,8,12,0.65)';
    c.fillText(text, sx(x) + 1.5, sy(z) + 1.5);
    c.fillStyle = color;
    if (spacing > 0) {
      try { (c as CanvasRenderingContext2D & { letterSpacing: string }).letterSpacing = `${spacing}px`; } catch { /* ignore */ }
    }
    c.fillText(text, sx(x), sy(z));
    c.restore();
  };
  label('PORT CALIGO — DOWNTOWN', -2100, 1750, Math.max(11, px * 0.016), 'rgba(255,236,208,0.82)');
  label('LITTLE MARISOL', -600, 2250, Math.max(9, px * 0.011), 'rgba(255,214,170,0.7)');
  label('HARBOR DISTRICT', -2650, 3900, Math.max(9, px * 0.011), 'rgba(170,215,235,0.75)');
  label('NORTHGATE', -1750, 300, Math.max(9, px * 0.011), 'rgba(230,230,230,0.6)');
  label('CALIGO HEIGHTS', -100, 2500, Math.max(9, px * 0.011), 'rgba(230,230,230,0.6)');
  label('FOUNDRY ROW', -3550, 2200, Math.max(9, px * 0.010), 'rgba(255,200,160,0.6)');
  label('PINEHAVEN', 900, -1400, Math.max(10, px * 0.012), 'rgba(220,240,215,0.85)');
  label('LAKE SABLE', -900, -1900, Math.max(11, px * 0.015), 'rgba(178,222,240,0.8)');
  label('OLD MILL ROAD', -1350, -3280, Math.max(8, px * 0.009), 'rgba(220,215,200,0.6)', 0, 700);
  label('RUSTWATER', 1900, 1560, Math.max(10, px * 0.012), 'rgba(255,225,180,0.88)');
  label('RUSTWATER AIRSTRIP', 3340, 860, Math.max(8, px * 0.009), 'rgba(255,235,205,0.7)', 0, 700);
  label('OLD REFINERY', 3300, 2540, Math.max(8, px * 0.009), 'rgba(255,225,180,0.7)', 0, 700);
  label('RUSTWATER DESERT', 2500, 3500, Math.max(12, px * 0.017), 'rgba(255,220,180,0.55)');
  label('PINEHAVEN COUNTRYSIDE', -1700, -2450, Math.max(13, px * 0.018), 'rgba(215,240,210,0.42)');
  // Bridges label
  label('SABLE BRIDGE', -900, -1900 - 300, Math.max(8, px * 0.008), 'rgba(255,180,110,0.85)', 0, 700);
  // Border
  c.strokeStyle = 'rgba(255,190,120,0.45)'; c.lineWidth = Math.max(2, px * 0.004);
  c.strokeRect(1, 1, px - 2, px - 2);
  // Simple POI dots baked in (static)
  const staticPoi: Array<[number, number, string]> = [
    [-600, 1740, '#ffb347'], [-600, 1564, '#ffd166'], [-2664, 3352, '#ffd166'], [-395, 1702, '#4bd6c8'], [-1448, 1096, '#7bd3ff'], [-2222, 1800, '#ffb347'],
    [900, -1400, '#8be09b'], [1884, 1310, '#ff8a3c'], [3380, 800, '#d9d2c2'], [3300, 2540, '#d9d2c2'],
  ];
  for (const [wx, wz, col] of staticPoi) {
    c.fillStyle = col; c.strokeStyle = 'rgba(0,0,0,0.7)'; c.lineWidth = 1.5;
    c.beginPath(); c.arc(sx(wx), sy(wz), Math.max(3.5, px * 0.006), 0, Math.PI * 2); c.fill(); c.stroke();
  }
  return cv;
}

/** Draw the full 8 x 8 km world map into a square canvas. */
export function drawWorldMap(canvas: HTMLCanvasElement, px: number, pz: number, heading: number, markers: MapMarker[], time: number): void {
  const c = canvas.getContext('2d');
  if (!c) return;
  const S = canvas.width;
  if (!worldMapCache || worldMapPx !== S) { worldMapPx = S; worldMapCache = buildWorldMapCache(S); }
  c.drawImage(worldMapCache, 0, 0);
  const sx = (x: number) => ((x + WORLD.half) / WORLD.size) * S;
  const sy = (z: number) => ((z + WORLD.half) / WORLD.size) * S;
  // Dynamic markers
  const pulse = 0.5 + 0.5 * Math.sin(time * 5);
  for (const m of markers) {
    const x = sx(m.x), y = sy(m.z);
    if (m.kind === 'mission' || m.kind === 'side' || m.kind === 'target') {
      // Ping ring
      c.strokeStyle = MARKER_COLORS[m.kind];
      c.globalAlpha = 1 - pulse * 0.7;
      c.lineWidth = 2;
      c.beginPath(); c.arc(x, y, 10 + pulse * 12, 0, Math.PI * 2); c.stroke();
      c.globalAlpha = 1;
      drawMarker(c, x, y, m, 9, pulse);
    } else {
      drawMarker(c, x, y, m, 6.5);
    }
    if (m.label && (m.kind === 'mission' || m.kind === 'side' || m.kind === 'target')) {
      c.font = `700 ${Math.round(S * 0.026)}px -apple-system, "Segoe UI", Arial, sans-serif`;
      c.textAlign = 'center'; c.textBaseline = 'bottom';
      const tw = c.measureText(m.label).width;
      c.fillStyle = 'rgba(8,11,17,0.82)';
      c.fillRect(x - tw / 2 - 6, y - 34, tw + 12, 20);
      c.fillStyle = '#fff1dc';
      c.fillText(m.label, x, y - 18);
    }
  }
  // Player marker
  const mx = sx(px), my = sy(pz);
  c.save();
  c.translate(mx, my);
  c.fillStyle = 'rgba(255,255,255,0.22)';
  c.beginPath(); c.arc(0, 0, 16 + pulse * 5, 0, Math.PI * 2); c.fill();
  c.rotate(Math.PI - heading);
  c.fillStyle = '#fff6e6'; c.strokeStyle = '#0b0d11'; c.lineWidth = 2.5;
  c.beginPath(); c.moveTo(0, -13); c.lineTo(9, 10); c.lineTo(0, 5); c.lineTo(-9, 10); c.closePath(); c.stroke(); c.fill();
  c.restore();
  // Legend / compass
  c.font = `700 ${Math.round(S * 0.026)}px -apple-system, "Segoe UI", Arial, sans-serif`;
  c.textAlign = 'left'; c.textBaseline = 'middle';
  c.fillStyle = 'rgba(8,11,17,0.72)';
  c.fillRect(S * 0.025, S * 0.03, S * 0.3, S * 0.058);
  c.fillStyle = '#ffcf8a';
  c.fillText('PORT CALIGO · 8 × 8 KM', S * 0.04, S * 0.06);
  c.fillStyle = 'rgba(8,11,17,0.72)';
  c.fillRect(S * 0.815, S * 0.03, S * 0.16, S * 0.058);
  c.fillStyle = '#fff1dc';
  c.textAlign = 'center';
  c.fillText('N ↑', S * 0.895, S * 0.06);
}

/** Quick helper to convert a canvas pixel offset to world distances for touch panning if needed later. */
export function mapScale(S: number): number { return WORLD.size / S; }

void BRIDGE;
