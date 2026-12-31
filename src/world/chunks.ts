// Chunk streaming manager: builds 500 m world chunks (low + high detail), swaps LOD,
// registers colliders and lamps, and disposes everything when a chunk unloads.
import * as THREE from 'three';
import { WORLD, type QualityPreset } from '../config';
import { ChunkBuildContext, type LampSpawn } from './chunkTypes';
import { disposeGroup } from './geometry';
import type { GameMaterials } from './materials';
import type { AABB, CollisionWorld } from './collision';
import { buildCityChunk } from './city';
import { buildWildChunk } from './wild';
import type { ShopSite } from './shops';

export interface Chunk {
  cx: number;
  cz: number;
  key: string;
  root: THREE.Group;
  lowGroup: THREE.Group;
  highGroup: THREE.Group | null;
  highActive: boolean;
  colliders: AABB[];
  lamps: LampSpawn[];
  shops: ShopSite[];
  buildMs: number;
}

export interface ChunkStats {
  loaded: number;
  high: number;
  pending: number;
  lastBuildMs: number;
  totalBuilds: number;
  averageBuildMs: number;
}

export interface ChunkBuildOptions {
  /** Optional hook to build extra content (interiors, missions) into the chunk context. Not used by the base world. */
  skipLow?: boolean;
  skipHigh?: boolean;
}

export class ChunkManager {
  readonly chunks = new Map<string, Chunk>();
  readonly lamps: LampSpawn[] = [];
  stats: ChunkStats = { loaded: 0, high: 0, pending: 0, lastBuildMs: 0, totalBuilds: 0, averageBuildMs: 0 };
  onChunkBuilt: ((chunk: Chunk) => void) | null = null;
  onChunkUnloaded: ((chunk: Chunk) => void) | null = null;

  private queue: Array<{ cx: number; cz: number; d: number }> = [];
  private lastPx = 1e9;
  private lastPz = 1e9;
  private lastRadius = -1;
  private buildCount = 0;

  constructor(
    private parent: THREE.Group,
    private mats: GameMaterials,
    private collision: CollisionWorld,
  ) {}

  static chunkCoord(v: number): number {
    return Math.floor((v + WORLD.half) / WORLD.chunk);
  }

  static key(cx: number, cz: number): string { return `${cx},${cz}`; }

  has(cx: number, cz: number): boolean { return this.chunks.has(ChunkManager.key(cx, cz)); }

  /** Build one chunk synchronously: low pass (with colliders + lamps), then high pass. */
  buildChunk(cx: number, cz: number, opts: ChunkBuildOptions = {}): Chunk {
    const key = ChunkManager.key(cx, cz);
    const existing = this.chunks.get(key);
    if (existing) return existing;
    const t0 = performance.now();
    let colliders: AABB[] = [];
    let lamps: LampSpawn[] = [];
    let shops: ShopSite[] = [];
    let lowGroup: THREE.Group;
    let highGroup: THREE.Group | null = null;

    if (!opts.skipLow) {
      const lowCtx = new ChunkBuildContext(cx, cz, this.mats, false);
      lowCtx.collectColliders = true;
      lowCtx.collectLamps = true;
      lowCtx.collectShops = true;
      lowCtx.signsUsed = 0;
      buildCityChunk(lowCtx, 'low');
      buildWildChunk(lowCtx, 'low');
      lowGroup = lowCtx.low.buildGroup(`low_${key}`, { castShadow: true, receiveShadow: true });
      lowGroup.matrixAutoUpdate = false;
      colliders = lowCtx.colliders;
      lamps = lowCtx.lamps;
      shops = lowCtx.shops;
    } else {
      lowGroup = new THREE.Group();
      lowGroup.name = `low_${key}`;
    }

    const highCtx = new ChunkBuildContext(cx, cz, this.mats, true);
    highCtx.collectColliders = false;
    highCtx.collectLamps = false;
    highCtx.collectShops = false;
    highCtx.signsUsed = 0;
    buildCityChunk(highCtx, 'high');
    buildWildChunk(highCtx, 'high');
    if (!highCtx.high!.empty) {
      highGroup = highCtx.high!.buildGroup(`high_${key}`, { castShadow: true, receiveShadow: true });
      highGroup.matrixAutoUpdate = false;
      highGroup.visible = false;
    }

    const root = new THREE.Group();
    root.name = `chunk_${key}`;
    root.add(lowGroup);
    if (highGroup) root.add(highGroup);
    root.matrixAutoUpdate = false;
    this.parent.add(root);

    const chunk: Chunk = { cx, cz, key, root, lowGroup, highGroup, highActive: false, colliders, lamps, shops, buildMs: performance.now() - t0 };
    this.chunks.set(key, chunk);
    if (colliders.length) this.collision.addMany(colliders);
    for (const l of lamps) this.lamps.push(l);
    this.buildCount++;
    this.stats.lastBuildMs = chunk.buildMs;
    this.stats.totalBuilds = this.buildCount;
    this.stats.averageBuildMs += (chunk.buildMs - this.stats.averageBuildMs) * 0.15;
    this.onChunkBuilt?.(chunk);
    return chunk;
  }

  private unloadChunk(chunk: Chunk): void {
    this.onChunkUnloaded?.(chunk);
    if (chunk.colliders.length) this.collision.removeMany(chunk.colliders);
    for (const l of chunk.lamps) {
      const i = this.lamps.indexOf(l);
      if (i >= 0) this.lamps.splice(i, 1);
    }
    this.parent.remove(chunk.root);
    disposeGroup(chunk.lowGroup);
    if (chunk.highGroup) disposeGroup(chunk.highGroup);
    this.chunks.delete(chunk.key);
  }

  private rebuildQueue(px: number, pz: number, radius: number): void {
    const pcx = ChunkManager.chunkCoord(px), pcz = ChunkManager.chunkCoord(pz);
    this.queue = [];
    for (let ox = -radius; ox <= radius; ox++) {
      for (let oz = -radius; oz <= radius; oz++) {
        const cx = pcx + ox, cz = pcz + oz;
        if (cx < 0 || cz < 0 || cx >= WORLD.chunks || cz >= WORLD.chunks) continue;
        if (this.chunks.has(ChunkManager.key(cx, cz))) continue;
        this.queue.push({ cx, cz, d: ox * ox + oz * oz + (Math.abs(ox) === radius || Math.abs(oz) === radius ? 0.4 : 0) });
      }
    }
    this.queue.sort((a, b) => a.d - b.d);
  }

  /**
   * Stream chunks around a point. Call every frame with a small time budget.
   * Returns the number of chunks built this call.
   */
  update(px: number, pz: number, quality: QualityPreset, timeBudgetMs = 7, maxBuilds = 2): number {
    const radius = quality.chunkRadius;
    const pcx = ChunkManager.chunkCoord(px), pcz = ChunkManager.chunkCoord(pz);
    // Unload chunks outside the radius (hysteresis of 0 extra rings to keep memory bounded).
    for (const chunk of Array.from(this.chunks.values())) {
      const d = Math.max(Math.abs(chunk.cx - pcx), Math.abs(chunk.cz - pcz));
      if (d > radius) this.unloadChunk(chunk);
    }
    if (px !== this.lastPx || pz !== this.lastPz || radius !== this.lastRadius || this.queue.length === 0) {
      this.rebuildQueue(px, pz, radius);
      this.lastPx = px; this.lastPz = pz; this.lastRadius = radius;
    }
    // Drop queued items that became loaded or out of range.
    if (this.queue.length) {
      this.queue = this.queue.filter((q) => !this.chunks.has(ChunkManager.key(q.cx, q.cz)) && Math.max(Math.abs(q.cx - pcx), Math.abs(q.cz - pcz)) <= radius);
    }
    let built = 0;
    const start = performance.now();
    while (this.queue.length && built < maxBuilds) {
      const q = this.queue.shift()!;
      const key = ChunkManager.key(q.cx, q.cz);
      if (this.chunks.has(key)) continue;
      this.buildChunk(q.cx, q.cz);
      built++;
      if (performance.now() - start > timeBudgetMs) break;
    }
    this.applyLod(px, pz, quality);
    this.stats.loaded = this.chunks.size;
    this.stats.pending = this.queue.length;
    return built;
  }

  /** Toggle low/high groups according to distance from the focus point. */
  applyLod(px: number, pz: number, quality: QualityPreset): void {
    const highRadius = quality.highRadius;
    let highCount = 0;
    for (const chunk of this.chunks.values()) {
      const minX = -WORLD.half + chunk.cx * WORLD.chunk;
      const minZ = -WORLD.half + chunk.cz * WORLD.chunk;
      // Distance from the point to the chunk square (0 when inside).
      const dx = Math.max(minX - px, 0, px - (minX + WORLD.chunk));
      const dz = Math.max(minZ - pz, 0, pz - (minZ + WORLD.chunk));
      const dist = Math.hypot(dx, dz);
      const high = !!chunk.highGroup && highRadius >= 0 && dist <= highRadius * WORLD.chunk + (highRadius === 0 ? 0.1 : 0);
      if (high !== chunk.highActive) {
        chunk.highActive = high;
        chunk.lowGroup.visible = !high;
        if (chunk.highGroup) chunk.highGroup.visible = high;
      }
      if (chunk.highActive) highCount++;
    }
    this.stats.high = highCount;
  }

  /** Synchronously build all chunks within `rings` of a world point (used while the loading screen is up). */
  preloadSync(px: number, pz: number, rings: number, onProgress?: (done: number, total: number) => void): number {
    const pcx = ChunkManager.chunkCoord(px), pcz = ChunkManager.chunkCoord(pz);
    const list: Array<{ cx: number; cz: number; d: number }> = [];
    for (let ox = -rings; ox <= rings; ox++) {
      for (let oz = -rings; oz <= rings; oz++) {
        const cx = pcx + ox, cz = pcz + oz;
        if (cx < 0 || cz < 0 || cx >= WORLD.chunks || cz >= WORLD.chunks) continue;
        if (this.chunks.has(ChunkManager.key(cx, cz))) continue;
        list.push({ cx, cz, d: ox * ox + oz * oz });
      }
    }
    list.sort((a, b) => a.d - b.d);
    let done = 0;
    for (const q of list) {
      this.buildChunk(q.cx, q.cz);
      done++;
      onProgress?.(done, list.length);
    }
    return done;
  }

  disposeAll(): void {
    for (const chunk of Array.from(this.chunks.values())) this.unloadChunk(chunk);
    this.queue = [];
    this.lamps.length = 0;
  }
}

/** Helper: number of chunks currently around a world point for a given preset. */
export function expectedChunkCount(px: number, pz: number, quality: QualityPreset): number {
  const pcx = ChunkManager.chunkCoord(px), pcz = ChunkManager.chunkCoord(pz);
  let n = 0;
  for (let ox = -quality.chunkRadius; ox <= quality.chunkRadius; ox++) {
    for (let oz = -quality.chunkRadius; oz <= quality.chunkRadius; oz++) {
      const cx = pcx + ox, cz = pcz + oz;
      if (cx >= 0 && cz >= 0 && cx < WORLD.chunks && cz < WORLD.chunks) n++;
    }
  }
  return n;
}
