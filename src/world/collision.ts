// Spatial-hash collision world for building, prop and interior AABB colliders.
export interface AABB {
  minX: number; maxX: number; minZ: number; maxZ: number;
  minY: number; maxY: number;
  kind?: string;
}

export interface CircleHit {
  x: number; z: number;
  hit: boolean;
  nx: number; nz: number;
  penetration: number;
  kind: string;
}

const CELL = 32;
const OFFSET = 5000;

export class CollisionWorld {
  private cells = new Map<number, AABB[]>();

  private key(cx: number, cz: number): number {
    return cx * 10007 + cz;
  }

  private cellRange(c: AABB): [number, number, number, number] {
    return [
      Math.floor((c.minX + OFFSET) / CELL), Math.floor((c.maxX + OFFSET) / CELL),
      Math.floor((c.minZ + OFFSET) / CELL), Math.floor((c.maxZ + OFFSET) / CELL),
    ];
  }

  add(c: AABB): void {
    const [x0, x1, z0, z1] = this.cellRange(c);
    for (let cx = x0; cx <= x1; cx++) {
      for (let cz = z0; cz <= z1; cz++) {
        const k = this.key(cx, cz);
        let arr = this.cells.get(k);
        if (!arr) { arr = []; this.cells.set(k, arr); }
        arr.push(c);
      }
    }
  }

  addMany(cs: AABB[]): void {
    for (const c of cs) this.add(c);
  }

  remove(c: AABB): void {
    const [x0, x1, z0, z1] = this.cellRange(c);
    for (let cx = x0; cx <= x1; cx++) {
      for (let cz = z0; cz <= z1; cz++) {
        const arr = this.cells.get(this.key(cx, cz));
        if (!arr) continue;
        const i = arr.indexOf(c);
        if (i >= 0) arr.splice(i, 1);
      }
    }
  }

  removeMany(cs: AABB[]): void {
    for (const c of cs) this.remove(c);
  }

  query(minX: number, minZ: number, maxX: number, maxZ: number, out: AABB[] = []): AABB[] {
    out.length = 0;
    const x0 = Math.floor((minX + OFFSET) / CELL), x1 = Math.floor((maxX + OFFSET) / CELL);
    const z0 = Math.floor((minZ + OFFSET) / CELL), z1 = Math.floor((maxZ + OFFSET) / CELL);
    for (let cx = x0; cx <= x1; cx++) {
      for (let cz = z0; cz <= z1; cz++) {
        const arr = this.cells.get(this.key(cx, cz));
        if (!arr) continue;
        for (const c of arr) {
          if (c.maxX < minX || c.minX > maxX || c.maxZ < minZ || c.minZ > maxZ) continue;
          if (!out.includes(c)) out.push(c);
        }
      }
    }
    return out;
  }

  // Resolve a vertical cylinder (circle in XZ, spanning [y, y+height]) against static AABBs.
  resolveCircle(x: number, z: number, r: number, y: number, height: number): CircleHit {
    const cs = this.query(x - r - 1, z - r - 1, x + r + 1, z + r + 1);
    let px = x, pz = z;
    let hit = false;
    let nx = 0, nz = 0, maxPen = 0;
    let kind = '';
    for (const c of cs) {
      if (y >= c.maxY - 0.02 || y + height <= c.minY + 0.02) continue;
      const qx = Math.max(c.minX, Math.min(px, c.maxX));
      const qz = Math.max(c.minZ, Math.min(pz, c.maxZ));
      let dx = px - qx;
      let dz = pz - qz;
      let d = Math.hypot(dx, dz);
      if (d >= r) continue;
      if (d < 1e-5) {
        // Circle centre is inside the AABB: push out through the nearest face.
        const dl = px - c.minX, dr = c.maxX - px, dt = pz - c.minZ, db = c.maxZ - pz;
        const m = Math.min(dl, dr, dt, db);
        if (m === dl) { dx = -1; dz = 0; d = 0; px = c.minX - r; }
        else if (m === dr) { dx = 1; dz = 0; d = 0; px = c.maxX + r; }
        else if (m === dt) { dx = 0; dz = -1; d = 0; pz = c.minZ - r; }
        else { dx = 0; dz = 1; d = 0; pz = c.maxZ + r; }
        const pen = m + r;
        hit = true; kind = c.kind ?? kind;
        if (pen > maxPen) { maxPen = pen; nx = dx; nz = dz; }
      } else {
        const ux = dx / d, uz = dz / d;
        const pen = r - d;
        px += ux * pen; pz += uz * pen;
        hit = true; kind = c.kind ?? kind;
        if (pen > maxPen) { maxPen = pen; nx = ux; nz = uz; }
      }
    }
    // Second pass catches corners pushed into a neighbouring box.
    if (hit) {
      for (const c of cs) {
        if (y >= c.maxY - 0.02 || y + height <= c.minY + 0.02) continue;
        const qx = Math.max(c.minX, Math.min(px, c.maxX));
        const qz = Math.max(c.minZ, Math.min(pz, c.maxZ));
        const dx = px - qx, dz = pz - qz;
        const d = Math.hypot(dx, dz);
        if (d >= r || d < 1e-5) continue;
        const pen = r - d;
        px += (dx / d) * pen; pz += (dz / d) * pen;
      }
    }
    return { x: px, z: pz, hit, nx, nz, penetration: maxPen, kind };
  }

  // 3D segment vs AABB. Returns nearest hit fraction in [0,1], or null.
  raycast(x1: number, y1: number, z1: number, x2: number, y2: number, z2: number, maxDist = 9999): { t: number; box: AABB } | null {
    const minX = Math.min(x1, x2) - 1, maxX = Math.max(x1, x2) + 1;
    const minZ = Math.min(z1, z2) - 1, maxZ = Math.max(z1, z2) + 1;
    const cs = this.query(minX, minZ, maxX, maxZ);
    const dx = x2 - x1, dy = y2 - y1, dz = z2 - z1;
    let bestT = 1.0001;
    let bestBox: AABB | null = null;
    for (const b of cs) {
      let tmin = 0, tmax = 1;
      const axes: Array<[number, number, number, number]> = [
        [x1, dx, b.minX, b.maxX], [y1, dy, b.minY, b.maxY], [z1, dz, b.minZ, b.maxZ],
      ];
      let ok = true;
      for (const [o, d, lo, hi] of axes) {
        if (Math.abs(d) < 1e-8) {
          if (o < lo || o > hi) { ok = false; break; }
        } else {
          let t1 = (lo - o) / d, t2 = (hi - o) / d;
          if (t1 > t2) { const tt = t1; t1 = t2; t2 = tt; }
          if (t1 > tmin) tmin = t1;
          if (t2 < tmax) tmax = t2;
          if (tmin > tmax) { ok = false; break; }
        }
      }
      if (ok && tmin < bestT && tmin >= 0) {
        const dist = tmin * Math.hypot(dx, dy, dz);
        if (dist <= maxDist) { bestT = tmin; bestBox = b; }
      }
    }
    return bestBox ? { t: bestT, box: bestBox } : null;
  }

  // 2D line of sight test between two ground points (ignores boxes below minHeight).
  lineBlocked(x1: number, z1: number, x2: number, z2: number, y = 1.4): boolean {
    return this.raycast(x1, y, z1, x2, y, z2) !== null;
  }
}
