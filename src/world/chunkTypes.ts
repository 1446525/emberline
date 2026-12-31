// Shared types for chunk geometry builders.
import type { AABB } from './collision';
import { GeoBucket } from './geometry';
import type { GameMaterials } from './materials';
import type { ShopSite } from './shops';

export interface LampSpawn { x: number; y: number; z: number; color: number }
export interface SignPost { id: string; x: number; z: number; y: number }
export type Lod = 'low' | 'high';

export class ChunkBuildContext {
  cx: number;
  cz: number;
  mats: GameMaterials;
  low: GeoBucket;
  high: GeoBucket | null;
  colliders: AABB[] = [];
  lamps: LampSpawn[] = [];
  shops: ShopSite[] = [];
  collectColliders = true;
  collectLamps = true;
  collectShops = true;
  signsUsed = 0;
  billboardsUsed = 0;

  constructor(cx: number, cz: number, mats: GameMaterials, buildHigh: boolean) {
    this.cx = cx;
    this.cz = cz;
    this.mats = mats;
    this.low = new GeoBucket();
    this.high = buildHigh ? new GeoBucket() : null;
  }

  bucket(lod: Lod): GeoBucket {
    return lod === 'high' && this.high ? this.high : this.low;
  }

  addCollider(minX: number, minZ: number, maxX: number, maxZ: number, minY: number, maxY: number, kind = 'building'): void {
    if (!this.collectColliders) return;
    this.colliders.push({ minX, maxX, minZ, maxZ, minY, maxY, kind });
  }

  addLamp(x: number, y: number, z: number, color = 0xffd6a0): void {
    if (!this.collectLamps) return;
    this.lamps.push({ x, y, z, color });
  }
}
