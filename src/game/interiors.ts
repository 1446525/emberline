// Enterable interior hub: safehouse, Ironworks Armory, both diners, Calloway Auto and the 3rd Precinct,
// plus an on-demand generated interior slot for ground-floor shops and services.
// Interiors live in a separate "floor" at y = INTERIOR_Y, far above the streamed world.
import * as THREE from 'three';
import { hash2, mulberry32, pick } from '../core/rng';
import type { AABB, CollisionWorld } from '../world/collision';
import { disposeGroup } from '../world/geometry';
import type { GameMaterials } from '../world/materials';
import { signMat } from '../world/signs';
import type { ShopSite, ShopType } from '../world/shops';
import { interiorHandleForBuilding, type BuildingRecord } from '../world/buildings';
import { NAMED_LOOKS, randomCivilianLook, type Look } from './characters';
import type { Ped, PedManager } from './pedestrians';
import { buildGeneratedInterior, type GeneratedInteriorPlan } from './generatedInterior';
import { InteriorLife, type LifeBark, type LifeInteractInfo, type LifeUseResult } from './interiorLife';
import {
  buildingStories, computeVerticalCore, coreTriggersForFloor, floorLabelFor, floorPurposeFor,
  floorPurposeLabel, groundFloorPlan, groundNpcSpots,
  type CoreTriggers, type FloorNpcSpotInfo, type FloorPlan, type FloorPurpose, type InteriorShell, type UpperFloorLayout, type VerticalCore,
} from '../world/floorMetadata';
import { buildUpperFloorInterior, type UpperFloorBuild } from './upperFloors';
import { CONTAINER_RESTOCK_SECONDS, rollLoot, bumpLine, entryLine, npcLines, type NpcRole } from './interiorContent';

export const INTERIOR_Y = 700;
/** X position of the reusable generated shop interior on the interior floor. */
export const SHOP_ORIGIN_X = 160;
/** X position of the reusable procedural building interior slot. */
export const GENERATED_INTERIOR_ORIGIN_X = 220;
export type InteriorId = 'safehouse' | 'armory' | 'dinerHarbor' | 'dinerRustwater' | 'garage' | 'precinct';
export const INTERIOR_IDS: InteriorId[] = ['safehouse', 'armory', 'dinerHarbor', 'dinerRustwater', 'garage', 'precinct'];

interface NpcDef { key: string; name: string; lookName: keyof typeof NAMED_LOOKS; x: number; z: number; heading: number; sit?: boolean }

interface InteriorDef {
  id: InteriorId;
  title: string;
  originX: number;
  exit: { x: number; z: number };
  npcs: NpcDef[];
  exitsTo: { x: number; z: number; heading: number };
}

export const INTERIORS: Record<InteriorId, InteriorDef> = {
  safehouse: {
    id: 'safehouse', title: "Rhea's Apartment", originX: -70, exit: { x: 0, z: 5.6 },
    npcs: [], exitsTo: { x: 0, z: 0, heading: 0 },
  },
  armory: {
    id: 'armory', title: 'Ironworks Armory', originX: -34, exit: { x: 0, z: 5.6 },
    npcs: [{ key: 'clerk', name: 'Dov', lookName: 'clerk', x: -2.4, z: -2.4, heading: 0 }],
    exitsTo: { x: 0, z: 0, heading: 0 },
  },
  dinerHarbor: {
    id: 'dinerHarbor', title: 'Harborlight Diner', originX: 6, exit: { x: 0, z: 5.6 },
    npcs: [{ key: 'jonah', name: 'Jonah', lookName: 'jonah', x: -4.4, z: -2.6, heading: 0 }],
    exitsTo: { x: 0, z: 0, heading: 0 },
  },
  dinerRustwater: {
    id: 'dinerRustwater', title: 'Rustwater Diner', originX: 44, exit: { x: 0, z: 5.6 },
    npcs: [{ key: 'sol', name: 'Mama Sol', lookName: 'sol', x: -4.2, z: -2.4, heading: 0 }],
    exitsTo: { x: 0, z: 0, heading: 0 },
  },
  garage: {
    id: 'garage', title: 'Calloway Auto', originX: 82, exit: { x: 0, z: 5.6 },
    npcs: [{ key: 'bex', name: 'Bex', lookName: 'bex', x: 3.2, z: -1.6, heading: -0.6 }],
    exitsTo: { x: 0, z: 0, heading: 0 },
  },
  precinct: {
    id: 'precinct', title: 'Caligo PD — 3rd Precinct', originX: 120, exit: { x: 0, z: 5.6 },
    npcs: [
      { key: 'hale', name: 'Det. Hale', lookName: 'hale', x: -4.6, z: 0.6, heading: 0.9 },
      { key: 'sergeant', name: 'Sgt. Okafor', lookName: 'sergeant', x: 3.6, z: -1.4, heading: -0.5 },
    ],
    exitsTo: { x: 0, z: 0, heading: 0 },
  },
};

export interface EnterResult {
  x: number; y: number; z: number; heading: number;
  exitX: number; exitZ: number;
  npcs: Map<string, Ped>;
  bark?: LifeBark;
}

interface SpecialObject {
  id: string;
  kind: 'tv' | 'radio' | 'light' | 'container';
  label: string;
  x: number; z: number;
  radius: number;
  on: boolean;
  searched: boolean;
  restockT: number;
  restockMax: number;
  seed: number;
  rollCount: number;
  setOpen?: (open: boolean) => void;
  lightRef?: THREE.PointLight;
  lightBase?: number;
  screenMesh?: THREE.Mesh;
  fixtureMesh?: THREE.Mesh;
  ledMesh?: THREE.Mesh;
}

const SHOP_ROOM_THEMES: Record<ShopType, { floor: string; wall: string; ceiling: string; light: number }> = {
  diner: { floor: 'awning_cream', wall: 'stucco_coral', ceiling: 'awning_cream', light: 0xffdfb4 },
  bar: { floor: 'wood_dark', wall: 'brick_plain', ceiling: 'concrete_dark', light: 0xffc080 },
  store: { floor: 'concrete', wall: 'white_trim', ceiling: 'concrete_dark', light: 0xf2f4ff },
  pharmacy: { floor: 'white_trim', wall: 'white_trim', ceiling: 'awning_cream', light: 0xe6fff4 },
  barber: { floor: 'white_trim', wall: 'awning_cream', ceiling: 'concrete_dark', light: 0xf0f4ff },
  clothing: { floor: 'wood_light', wall: 'awning_cream', ceiling: 'concrete_dark', light: 0xffe6c8 },
  gunshop: { floor: 'concrete_dark', wall: 'brick_plain', ceiling: 'concrete_dark', light: 0xffe0b0 },
  garage: { floor: 'concrete', wall: 'galvanized', ceiling: 'concrete_dark', light: 0xdce8ff },
};

const SHOP_GOODS_COLORS = [
  'fabric_red', 'fabric_blue', 'fabric_teal', 'fabric_yellow', 'fabric_orange', 'fabric_white',
  'fabric_khaki', 'fabric_grey', 'container_red', 'container_blue', 'container_orange', 'container_teal', 'container_green',
];

function keeperLook(type: ShopType, seed: number): Look {
  const r = (k: number): number => hash2(seed & 0xffff, ((seed >>> 16) & 0xffff) + k, 0x4b1d);
  const base: Look = {
    skin: pick(['skin_tan', 'skin_light', 'skin_brown'], r(1)),
    shirt: 'fabric_khaki', jacket: 'fabric_khaki', accent: 'fabric_dark',
    pants: 'fabric_dark', shoes: 'shoe',
    hair: pick(['fabric_black', 'wood_dark', 'fabric_dark', 'fabric_grey', 'fabric_red'], r(2)),
    female: r(3) < 0.5,
  };
  switch (type) {
    case 'diner': return { ...base, shirt: 'fabric_white', jacket: 'fabric_white', accent: 'awning_red' };
    case 'bar': return { ...base, shirt: 'fabric_dark', jacket: 'fabric_black', accent: 'fabric_red' };
    case 'store': return { ...base, shirt: 'fabric_khaki', jacket: 'fabric_khaki', accent: 'awning_green' };
    case 'pharmacy': return { ...base, shirt: 'fabric_white', jacket: 'fabric_white', accent: 'awning_teal' };
    case 'barber': return { ...base, shirt: 'fabric_black', jacket: 'fabric_dark', accent: 'fabric_white' };
    case 'clothing': return { ...base, shirt: 'fabric_teal', jacket: 'fabric_dark', accent: 'fabric_orange' };
    case 'gunshop': return { ...base, shirt: 'fabric_dark', jacket: 'fabric_black', accent: 'fabric_khaki' };
    default: return { ...base, shirt: 'fabric_grey', jacket: 'fabric_grey', accent: 'fabric_orange' };
  }
}

export class InteriorManager {
  /** 3D root; not added to the world scene because interiors are drawn separately. */
  readonly group = new THREE.Group();
  current: InteriorId | null = null;
  currentShop: ShopSite | null = null;
  private rooms = new Map<InteriorId, { group: THREE.Group; lights: THREE.PointLight[]; colliders: AABB[]; npcs: NpcDef[]; objects: SpecialObject[] }>();
  private shopRoom: { group: THREE.Group; colliders: AABB[] } | null = null;
  private shopExitMat = new THREE.MeshBasicMaterial({ color: 0xffa040, transparent: true, opacity: 0.85 });
  private shopVestibuleMat = new THREE.MeshBasicMaterial({ color: 0x120d0a, side: THREE.DoubleSide });
  private activeColliders: AABB[] = [];
  private activeNpcs = new Map<string, Ped>();
  private dummyPointLight: THREE.PointLight;
  // Single reusable slot for procedural building interiors; the previous room is disposed on replace.
  private generatedGroup: THREE.Group | null = null;
  private generatedLights: THREE.PointLight[] = [];
  private generatedBuilding: BuildingRecord | null = null;
  private generatedPlan: GeneratedInteriorPlan | null = null;
  private generatedColliders: AABB[] = [];
  private generatedLife: InteriorLife | null = null;
  private generatedFloor = 0;
  private generatedShell: InteriorShell | null = null;
  private generatedCore: VerticalCore | null = null;
  private generatedFloorPlan: FloorPlan | null = null;
  private generatedUpper: UpperFloorBuild | null = null;
  private generatedSpots: FloorNpcSpotInfo[] = [];
  private upperNpcs = new Map<string, { ped: Ped; name: string; role: NpcRole; lines: string[]; lineIndex: number; bumpCooldown: number }>();
  private upperBarks: LifeBark[] = [];

  constructor(
    readonly scene: THREE.Scene, readonly mats: GameMaterials, readonly collision: CollisionWorld, readonly peds: PedManager,
  ) {
    this.group.name = 'interiors';
    this.scene.add(this.group);
    for (const id of INTERIOR_IDS) this.buildRoom(id);
    this.group.visible = false;
    this.dummyPointLight = new THREE.PointLight(0xffe2b8, 0, 1);
    this.scene.add(this.dummyPointLight);
  }

  // --- Geometry helpers ------------------------------------------------------
  private mesh(g: THREE.Group, matKey: string, w: number, h: number, d: number, x: number, y: number, z: number, ry = 0): THREE.Mesh {
    const m = new THREE.Mesh(new THREE.BoxGeometry(w, h, d), this.mats.get(matKey));
    m.position.set(x, y, z);
    if (ry) m.rotation.y = ry;
    g.add(m);
    return m;
  }

  private cyl(g: THREE.Group, matKey: string, rTop: number, rBot: number, h: number, x: number, y: number, z: number, seg = 12): THREE.Mesh {
    const m = new THREE.Mesh(new THREE.CylinderGeometry(rTop, rBot, h, seg), this.mats.get(matKey));
    m.position.set(x, y, z);
    g.add(m);
    return m;
  }

  private buildRoom(id: InteriorId): void {
    const def = INTERIORS[id];
    const g = new THREE.Group();
    g.name = `interior_${id}`;
    g.position.set(def.originX, INTERIOR_Y, 0);
    const colliders: AABB[] = [];
    const addBox = (cx: number, cz: number, w: number, d: number, kind = 'interior') => {
      colliders.push({ minX: def.originX + cx - w / 2, maxX: def.originX + cx + w / 2, minZ: cz - d / 2, maxZ: cz + d / 2, minY: INTERIOR_Y - 0.5, maxY: INTERIOR_Y + 3.4, kind });
    };
    // Room shell: 19.2 x 13 m (x -9.6..9.6, z -6.6..6.6), door gap in the south wall
    const HW = 9.6, HD = 6.6, H = 3.6;
    const floorMat = id === 'garage' || id === 'armory' ? 'concrete' : id === 'precinct' ? 'deco_stone' : id === 'safehouse' ? 'wood' : 'awning_cream';
    const wallMat = id === 'safehouse' ? 'awning_cream' : id === 'armory' ? 'brick_plain' : id === 'dinerHarbor' ? 'stucco_coral' : id === 'dinerRustwater' ? 'adobe' : id === 'garage' ? 'galvanized' : 'white_trim';
    // Floor & ceiling
    this.mesh(g, floorMat, HW * 2 + 0.6, 0.3, HD * 2 + 0.6, 0, -0.15, 0);
    this.mesh(g, id === 'precinct' || id === 'armory' || id === 'garage' ? 'concrete_dark' : 'awning_cream', HW * 2 + 0.6, 0.25, HD * 2 + 0.6, 0, H + 0.12, 0);
    // Walls
    this.mesh(g, wallMat, HW * 2 + 0.6, H, 0.3, 0, H / 2, -HD - 0.15);
    this.mesh(g, wallMat, 0.3, H, HD * 2 + 0.6, -HW - 0.15, H / 2, 0);
    this.mesh(g, wallMat, 0.3, H, HD * 2 + 0.6, HW + 0.15, H / 2, 0);
    this.mesh(g, wallMat, HW - 1.3, H, 0.3, -(HW + 1.3) / 2, H / 2, HD + 0.15);
    this.mesh(g, wallMat, HW - 1.3, H, 0.3, (HW + 1.3) / 2, H / 2, HD + 0.15);
    // Wall above the doorway (closes the gap between the lintel and the ceiling)
    this.mesh(g, wallMat, 2.9, H - 2.62, 0.3, 0, 2.62 + (H - 2.62) / 2, HD + 0.15);
    // Door frame + warm exit mat
    this.mesh(g, 'wood_dark', 0.16, 2.6, 0.36, -1.3, 1.3, HD + 0.15);
    this.mesh(g, 'wood_dark', 0.16, 2.6, 0.36, 1.3, 1.3, HD + 0.15);
    this.mesh(g, 'wood_dark', 2.8, 0.18, 0.36, 0, 2.62, HD + 0.15);
    const exitMat = new THREE.MeshBasicMaterial({ color: 0xffa040, transparent: true, opacity: 0.85 });
    const exitPad = new THREE.Mesh(new THREE.PlaneGeometry(2.4, 1.0), exitMat);
    exitPad.rotation.x = -Math.PI / 2; exitPad.position.set(0, 0.02, HD + 0.55); g.add(exitPad);
    // Dark vestibule behind the doorway so the skybox below y=700 is never visible through the frame.
    const vestibule = new THREE.Mesh(new THREE.PlaneGeometry(3.2, 3.0), new THREE.MeshBasicMaterial({ color: 0x120d0a, side: THREE.DoubleSide }));
    vestibule.position.set(0, 1.45, HD + 0.62); g.add(vestibule);
    // Soft fill light so furniture and the player stay readable regardless of the exterior sky.
    const fill = new THREE.AmbientLight(0xffe4c8, 0.85);
    fill.position.set(def.originX, INTERIOR_Y + 1.5, 0); g.add(fill);
    this.mesh(g, 'wood_dark', 2.4, 0.05, 0.5, 0, 0.01, HD - 0.2);
    // Baseboards (accent stripe)
    this.mesh(g, 'wood_dark', HW * 2, 0.14, 0.08, 0, 0.07, -HD + 0.06);
    // Colliders: walls
    addBox(0, -HD - 0.2, HW * 2 + 0.8, 0.5);
    addBox(-HW - 0.2, 0, 0.5, HD * 2 + 0.8);
    addBox(HW + 0.2, 0, 0.5, HD * 2 + 0.8);
    addBox(-(HW + 1.3) / 2, HD + 0.2, HW - 1.3, 0.5);
    addBox((HW + 1.3) / 2, HD + 0.2, HW - 1.3, 0.5);
    // Front invisible rail keeps the player from leaving except through the door gap
    addBox(0, HD + 0.75, 2.6, 0.2, 'interior_door');

    // Lights
    const lights: THREE.PointLight[] = [];
    const objects: SpecialObject[] = [];
    let lightIdx = 0;
    for (const lx of [-4.6, 4.6]) {
      const l = new THREE.PointLight(0xffdfb4, 100, 22, 1.6);
      l.position.set(lx, H - 0.22, 0.5);
      g.add(l);
      lights.push(l);
      // Ceiling fixtures (individually switchable)
      const fixture = this.mesh(g, 'lamp_on', 1.6, 0.08, 0.5, lx, H - 0.04, 0.5);
      objects.push({
        id: `light${lightIdx++}`, kind: 'light', label: 'Ceiling light', x: def.originX + lx, z: 0.5, radius: 2.6,
        on: true, searched: false, restockT: 0, restockMax: 0, seed: 1000 + lightIdx * 17, rollCount: 0,
        lightRef: l, lightBase: l.intensity, fixtureMesh: fixture,
      });
    }

    // Shared: window panels with warm city view on the north wall
    for (const wx of [-6.0, 6.0]) {
      this.mesh(g, 'glass_dark', 2.6, 1.6, 0.08, wx, 1.9, -HD + 0.08);
      this.mesh(g, 'wood_dark', 2.8, 0.1, 0.14, wx, 1.06, -HD + 0.1);
      this.mesh(g, 'wood_dark', 2.8, 0.1, 0.14, wx, 2.74, -HD + 0.1);
      this.mesh(g, 'wood_dark', 0.08, 1.7, 0.14, wx, 1.9, -HD + 0.1);
    }

    // --- Per-interior furnishing ------------------------------------------------
    if (id === 'safehouse') this.furnishSafehouse(g, addBox, def.originX, objects);
    else if (id === 'armory') this.furnishArmory(g, addBox);
    else if (id === 'dinerHarbor') this.furnishDiner(g, addBox, def, true);
    else if (id === 'dinerRustwater') this.furnishDiner(g, addBox, def, false);
    else if (id === 'garage') this.furnishGarage(g, addBox, def.originX, objects);
    else if (id === 'precinct') this.furnishPrecinct(g, addBox, def);

    g.visible = false;
    this.group.add(g);
    this.rooms.set(id, { group: g, lights, colliders, npcs: def.npcs, objects });
  }

  private furnishSafehouse(g: THREE.Group, addBox: (cx: number, cz: number, w: number, d: number) => void, ox: number, objects: SpecialObject[]): void {
    // Bed (left rear)
    this.mesh(g, 'wood_dark', 2.3, 0.35, 1.7, -6.6, 0.25, -4.4); addBox(-6.6, -4.4, 2.4, 1.8);
    this.mesh(g, 'fabric_white', 2.15, 0.24, 1.55, -6.6, 0.5, -4.4);
    this.mesh(g, 'fabric_blue', 1.5, 0.1, 1.56, -6.2, 0.63, -4.4);
    this.mesh(g, 'white_trim', 0.95, 0.16, 0.62, -7.25, 0.68, -4.4);
    this.mesh(g, 'wood_dark', 2.4, 1.1, 0.12, -6.6, 0.6, -5.45);
    // Rug
    this.mesh(g, 'fabric_red', 3.6, 0.03, 2.4, -1.2, 0.02, 0.2);
    // Kitchen counter (right rear) + fridge
    this.mesh(g, 'wood_light', 3.9, 0.95, 0.95, 6.4, 0.48, -5.4); addBox(6.4, -5.4, 4.0, 1.0);
    this.mesh(g, 'white_trim', 4.0, 0.1, 1.05, 6.4, 1.0, -5.4);
    this.mesh(g, 'galvanized', 0.95, 2.0, 0.9, 8.6, 1.0, -4.2); addBox(8.6, -4.2, 1.0, 1.0);
    this.mesh(g, 'dark_metal', 0.9, 0.04, 0.5, 5.8, 1.06, -5.35); // cooktop
    this.mesh(g, 'white_trim', 0.9, 0.2, 0.55, 7.5, 1.14, -5.35); // sink
    // Sofa + coffee table + TV
    this.mesh(g, 'fabric_grey', 2.7, 0.55, 1.0, 6.6, 0.32, 1.6); addBox(6.6, 1.6, 2.8, 1.1);
    this.mesh(g, 'fabric_grey', 2.7, 0.6, 0.3, 6.6, 0.85, 1.15);
    this.mesh(g, 'fabric_grey', 0.28, 0.55, 1.0, 5.32, 0.55, 1.6);
    this.mesh(g, 'fabric_grey', 0.28, 0.55, 1.0, 7.88, 0.55, 1.6);
    this.mesh(g, 'wood_dark', 1.5, 0.08, 0.8, 6.6, 0.42, 3.3);
    this.mesh(g, 'wood_dark', 0.1, 0.38, 0.1, 6.0, 0.2, 3.3);
    this.mesh(g, 'wood_dark', 0.1, 0.38, 0.1, 7.2, 0.2, 3.3);
    this.mesh(g, 'black_metal', 2.1, 1.25, 0.12, 6.7, 1.45, -2.6);
    const tvScreen = this.mesh(g, 'window_dark', 1.9, 1.05, 0.04, 6.7, 1.45, -2.52);
    const tvLight = new THREE.PointLight(0x9fd4ff, 0, 6.5, 1.4);
    tvLight.position.set(6.7, 1.6, -1.7);
    g.add(tvLight);
    objects.push({
      id: 'tv', kind: 'tv', label: 'TV', x: ox + 6.7, z: -1.9, radius: 2.6,
      on: false, searched: false, restockT: 0, restockMax: 0, seed: 7101, rollCount: 0,
      screenMesh: tvScreen, lightRef: tvLight,
    });
    // Safehouse fridge door overlay (opens when searched)
    const fridgeHinge = new THREE.Group();
    fridgeHinge.position.set(8.14, 1.0, -3.73);
    g.add(fridgeHinge);
    const fridgeDoor = new THREE.Mesh(new THREE.BoxGeometry(0.86, 1.82, 0.045), this.mats.get('galvanized'));
    fridgeDoor.position.set(0.43, 0, 0.02);
    fridgeHinge.add(fridgeDoor);
    const fridgeHandle = new THREE.Mesh(new THREE.BoxGeometry(0.05, 0.3, 0.05), this.mats.get('chrome'));
    fridgeHandle.position.set(0.76, 0, 0.06);
    fridgeHinge.add(fridgeHandle);
    const fridgeRecess = new THREE.Mesh(new THREE.BoxGeometry(0.8, 1.7, 0.02), this.mats.get('window_dark'));
    fridgeRecess.position.set(8.6, 1.0, -3.725);
    g.add(fridgeRecess);
    objects.push({
      id: 'fridge', kind: 'container', label: 'Fridge', x: ox + 8.6, z: -3.6, radius: 2.3,
      on: false, searched: false, restockT: 0, restockMax: CONTAINER_RESTOCK_SECONDS, seed: 7301, rollCount: 0,
      setOpen: (open: boolean) => { fridgeHinge.rotation.y = open ? -1.15 : 0; },
    });
    // Bookshelf + desk
    this.mesh(g, 'wood_dark', 0.5, 2.3, 2.6, -9.2, 1.15, -1.4); addBox(-9.1, -1.4, 0.8, 2.8);
    for (let s = 0; s < 4; s++) {
      this.mesh(g, 'wood_light', 0.42, 0.06, 2.4, -9.14, 0.45 + s * 0.52, -1.4);
      for (let b = 0; b < 7; b++) {
        const col = ['fabric_red', 'fabric_teal', 'fabric_orange', 'fabric_blue', 'fabric_khaki', 'fabric_grey'][(s * 3 + b) % 6];
        this.mesh(g, col, 0.3, 0.36, 0.16, -9.05, 0.68 + s * 0.52, -2.45 + b * 0.3 + ((s + b) % 2) * 0.04);
      }
    }
    // Floor lamp
    this.cyl(g, 'dark_metal', 0.03, 0.03, 1.7, 4.9, 0.85, 2.9);
    this.cyl(g, 'awning_cream', 0.3, 0.22, 0.34, 4.9, 1.78, 2.9);
    // Poster: Caligo skyline
    this.mesh(g, 'fabric_dark', 1.6, 1.1, 0.06, -3.6, 1.9, 6.36);
    this.mesh(g, 'neon_orange', 1.2, 0.5, 0.04, -3.6, 1.9, 6.31);
    // Save point glow (bedside)
    this.mesh(g, 'collectible', 0.28, 0.28, 0.28, -5.1, 0.78, -5.2);
  }

  private furnishArmory(g: THREE.Group, addBox: (cx: number, cz: number, w: number, d: number) => void): void {
    // Counter
    this.mesh(g, 'wood_dark', 6.8, 1.05, 0.95, -1.0, 0.52, -1.0); addBox(-1.0, -1.0, 6.9, 1.0);
    this.mesh(g, 'white_trim', 7.0, 0.09, 1.1, -1.0, 1.09, -1.0);
    this.mesh(g, 'dark_metal', 5.6, 0.06, 0.7, -1.0, 1.16, -1.05);
    // Display rifles / guns on the counter (stylised boxes)
    for (let i = 0; i < 4; i++) {
      this.mesh(g, 'weapon_dark', 0.7, 0.06, 0.08, -3.4 + i * 1.3, 1.24, -1.05);
      this.mesh(g, 'wood', 0.26, 0.09, 0.1, -3.65 + i * 1.3, 1.23, -1.05);
      this.mesh(g, 'weapon_dark', 0.08, 0.24, 0.1, -3.15 + i * 1.3, 1.12, -1.05);
    }
    // Back wall gun racks
    for (let row = 0; row < 2; row++) {
      for (let i = 0; i < 8; i++) {
        this.mesh(g, 'wood_dark', 0.14, 1.25, 0.12, -5.0 + i * 1.35, 1.25 + row * 1.35, -6.32);
        this.mesh(g, 'weapon_dark', 0.08, 1.1, 0.14, -5.0 + i * 1.35, 1.25 + row * 1.35, -6.2);
      }
      this.mesh(g, 'wood_dark', 10.6, 0.1, 0.3, -0.3, 0.62 + row * 1.35, -6.25);
    }
    // Crate stacks
    for (let i = 0; i < 3; i++) for (let j = 0; j < 2; j++) {
      this.mesh(g, 'wood', 1.0, 0.7, 0.8, 7.2 - i * 0.15, 0.35 + j * 0.72, -5.2 + i * 0.06);
    }
    addBox(7.2, -5.2, 1.8, 1.4);
    this.mesh(g, 'container_teal', 1.1, 0.7, 0.9, 7.2, 1.8, -5.2);
    // Ammo shelves right wall
    for (let s = 0; s < 3; s++) {
      this.mesh(g, 'galvanized', 0.5, 0.08, 4.0, 9.2, 0.7 + s * 0.7, 1.6);
      addBox(9.1, 1.6, 0.7, 4.1);
      for (let b = 0; b < 5; b++) this.mesh(g, b % 2 ? 'awning_green' : 'wood', 0.4, 0.34, 0.4, 9.15, 0.92 + s * 0.7, -0.2 + b * 0.75);
    }
    // Target posters
    for (const px of [-6.2, 6.4]) {
      this.mesh(g, 'fabric_white', 1.3, 1.7, 0.06, px, 2.2, 6.3);
      this.cyl(g, 'fabric_red', 0.34, 0.34, 0.04, px, 2.25, 6.26, 16).rotation.x = Math.PI / 2;
      this.cyl(g, 'fabric_dark', 0.18, 0.18, 0.05, px, 2.25, 6.24, 16).rotation.x = Math.PI / 2;
    }
    // Ironworks neon sign
    this.mesh(g, 'neon_orange', 3.4, 0.32, 0.06, -0.6, 3.0, -6.3);
    this.mesh(g, 'black_metal', 3.7, 0.55, 0.08, -0.6, 3.0, -6.34);
  }

  private furnishDiner(g: THREE.Group, addBox: (cx: number, cz: number, w: number, d: number) => void, def: InteriorDef, harbor: boolean): void {
    // Checkered floor tiles
    const tileA = harbor ? 'white_trim' : 'awning_cream';
    const tileB = harbor ? 'fabric_red' : 'awning_orange';
    for (let ix = 0; ix < 11; ix++) {
      for (let iz = 0; iz < 8; iz++) {
        if ((ix + iz) % 2 === 0) continue;
        this.mesh(g, tileB, 1.72, 0.02, 1.62, -8.6 + ix * 1.72, 0.012, -5.7 + iz * 1.62);
      }
    }
    this.mesh(g, 'wood_dark', 0.0, 0, 0.0, 0, 0, 0); // keep tileA referenced in code semantics
    void tileA;
    // Service counter along the back-left
    this.mesh(g, harbor ? 'awning_teal' : 'awning_orange', 7.2, 1.05, 1.0, -4.0, 0.52, -2.4); addBox(-4.0, -2.4, 7.3, 1.1);
    this.mesh(g, 'white_trim', 7.4, 0.09, 1.15, -4.0, 1.1, -2.4);
    this.mesh(g, 'chrome', 7.0, 0.04, 0.35, -4.0, 1.16, -2.15);
    // Coffee machine + register + cake stand
    this.mesh(g, 'galvanized', 0.65, 0.65, 0.5, -6.9, 1.45, -2.6);
    this.mesh(g, 'dark_metal', 0.45, 0.55, 0.45, -1.4, 1.42, -2.65);
    this.mesh(g, 'glass_dark', 0.5, 0.3, 0.5, -2.6, 1.34, -2.6);
    this.cyl(g, 'white_trim', 0.28, 0.28, 0.08, -5.4, 1.24, -2.3);
    // Back shelving with mugs
    this.mesh(g, 'galvanized', 5.6, 0.08, 0.42, -4.2, 2.2, -6.3);
    this.mesh(g, 'galvanized', 5.6, 0.08, 0.42, -4.2, 1.6, -6.3);
    for (let i = 0; i < 14; i++) this.cyl(g, i % 3 === 0 ? 'fabric_orange' : 'white_trim', 0.09, 0.08, 0.2, -6.7 + i * 0.38, 2.35, -6.25);
    // Kitchen hatch
    this.mesh(g, 'dark_metal', 3.4, 1.4, 0.1, -4.3, 1.9, -6.35);
    this.mesh(g, 'black_metal', 3.0, 1.05, 0.08, -4.3, 1.85, -6.28);
    // Bar stools
    for (let i = 0; i < 5; i++) {
      const sx = -6.6 + i * 1.3;
      this.cyl(g, 'chrome', 0.05, 0.05, 0.72, sx, 0.36, -1.35);
      this.cyl(g, 'dark_metal', 0.22, 0.24, 0.05, sx, 0.02, -1.35);
      this.cyl(g, harbor ? 'fabric_red' : 'fabric_dark', 0.24, 0.22, 0.11, sx, 0.76, -1.35);
    }
    // Booths along the right wall
    for (let b = 0; b < 3; b++) {
      const bz = -4.4 + b * 3.0;
      this.mesh(g, harbor ? 'fabric_red' : 'fabric_orange', 1.3, 0.55, 0.75, 7.9, 0.3, bz - 0.95); addBox(7.9, bz - 0.95, 1.4, 0.9);
      this.mesh(g, harbor ? 'fabric_red' : 'fabric_orange', 1.3, 0.55, 0.75, 7.9, 0.3, bz + 0.95); addBox(7.9, bz + 0.95, 1.4, 0.9);
      this.mesh(g, harbor ? 'fabric_red' : 'fabric_orange', 1.3, 0.8, 0.2, 7.9, 0.85, bz - 1.25);
      this.mesh(g, harbor ? 'fabric_red' : 'fabric_orange', 1.3, 0.8, 0.2, 7.9, 0.85, bz + 1.25);
      this.mesh(g, 'white_trim', 1.2, 0.07, 1.1, 7.9, 0.76, bz);
      this.mesh(g, 'chrome', 0.08, 0.65, 0.08, 7.9, 0.43, bz);
      // Condiments
      this.cyl(g, 'fabric_red', 0.05, 0.05, 0.16, 7.7, 0.87, bz - 0.2);
      this.cyl(g, 'fabric_yellow', 0.05, 0.05, 0.16, 8.1, 0.87, bz + 0.15);
    }
    // A central free-standing table with chairs
    for (const [tx, tz] of [[1.8, 1.2], [3.6, 4.4]]) {
      this.cyl(g, 'chrome', 0.06, 0.08, 0.74, tx, 0.37, tz);
      this.cyl(g, 'white_trim', 0.62, 0.62, 0.06, tx, 0.76, tz, 18);
      addBox(tx, tz, 0.9, 0.9);
      for (const [cx2, cz2] of [[-0.95, 0], [0.95, 0], [0, -0.95], [0, 0.95]]) {
        this.cyl(g, 'chrome', 0.035, 0.035, 0.44, tx + cx2, 0.22, tz + cz2);
        this.cyl(g, harbor ? 'fabric_red' : 'fabric_orange', 0.22, 0.22, 0.07, tx + cx2, 0.46, tz + cz2);
      }
    }
    // Jukebox
    this.mesh(g, 'wood_dark', 0.9, 1.5, 0.6, -8.6, 0.75, 3.6); addBox(-8.6, 3.6, 1.0, 0.7);
    this.mesh(g, 'neon_orange', 0.06, 0.9, 0.4, -8.13, 0.9, 3.6);
    this.mesh(g, 'neon_teal', 0.06, 0.3, 0.44, -8.13, 1.4, 3.6);
    this.cyl(g, 'neon_pink', 0.45, 0.45, 0.9, -8.6, 1.75, 3.6, 16).rotation.x = 0;
    // Pies display by the door
    this.mesh(g, 'glass_dark', 1.3, 0.55, 0.7, -3.4, 1.2, 5.4);
    this.mesh(g, 'chrome', 1.4, 0.06, 0.8, -3.4, 0.9, 5.4);
    this.mesh(g, 'wood_dark', 0.9, 0.9, 0.5, -3.4, 0.45, 5.4);
    addBox(-3.4, 5.4, 1.5, 0.9);
    // Wall sign
    const signMat = harbor ? 'neon_orange' : 'neon_orange';
    this.mesh(g, signMat, 4.2, 0.42, 0.06, 0.4, 2.85, 6.36);
    this.mesh(g, 'black_metal', 4.6, 0.72, 0.08, 0.4, 2.85, 6.4);
    void def;
  }

  private furnishGarage(g: THREE.Group, addBox: (cx: number, cz: number, w: number, d: number) => void, ox: number, objects: SpecialObject[]): void {
    // Bay markings
    this.mesh(g, 'marking_yellow', 0.12, 0.02, 5.2, -4.4, 0.015, 2.6);
    this.mesh(g, 'marking_yellow', 0.12, 0.02, 5.2, 1.4, 0.015, 2.6);
    // Two-post lift
    for (const lx of [-3.3, 0.3]) {
      this.mesh(g, 'galvanized', 0.25, 2.4, 0.5, lx, 1.2, 2.6); addBox(lx, 2.6, 0.4, 0.6);
      this.mesh(g, 'fabric_dark', 0.5, 0.06, 0.42, lx, 0.5, 2.6);
    }
    this.mesh(g, 'fabric_dark', 4.2, 0.14, 0.25, -1.5, 0.62, 2.6);
    // Tool chest wall (back)
    for (let i = 0; i < 4; i++) {
      this.mesh(g, 'fabric_red', 1.1, 1.05, 0.55, 3.4 + i * 1.2, 0.53, -6.1);
      this.mesh(g, 'chrome', 1.0, 0.04, 0.04, 3.4 + i * 1.2, 0.4 + (i % 3) * 0.25, -5.8);
      this.mesh(g, 'chrome', 1.0, 0.04, 0.04, 3.4 + i * 1.2, 0.75, -5.8);
    }
    addBox(5.2, -6.0, 4.8, 0.7);
    // Pegboard with tools
    this.mesh(g, 'wood_light', 6.0, 2.0, 0.08, 5.3, 2.3, -6.38);
    for (let i = 0; i < 10; i++) {
      this.mesh(g, i % 3 === 0 ? 'fabric_orange' : 'dark_metal', 0.08, 0.5 + (i % 4) * 0.12, 0.06, 2.7 + i * 0.55, 2.5 + (i % 2) * 0.3, -6.32);
    }
    // Tire stack
    for (let i = 0; i < 4; i++) {
      for (let j = 0; j < 2; j++) {
        const t = new THREE.Mesh(new THREE.TorusGeometry(0.36, 0.15, 8, 14), this.mats.tireMat);
        t.position.set(8.2 - i * 0.82, 0.2 + j * 0.32, -5.0); t.rotation.x = Math.PI / 2; g.add(t);
      }
    }
    addBox(7.2, -5.0, 2.6, 1.0);
    // Workbench + parts shelves (left wall)
    this.mesh(g, 'wood_dark', 0.9, 0.95, 5.0, -8.9, 0.48, -2.6); addBox(-8.9, -2.6, 1.0, 5.1);
    this.mesh(g, 'galvanized', 1.0, 0.08, 5.1, -8.9, 1.0, -2.6);
    this.mesh(g, 'collectible', 0.28, 0.2, 0.42, -8.7, 1.14, -3.6);
    for (let s = 0; s < 3; s++) {
      this.mesh(g, 'galvanized', 0.5, 0.06, 4.4, -9.2, 1.2 + s * 0.6, 2.4);
      for (let b = 0; b < 4; b++) this.mesh(g, b % 2 ? 'container_blue' : 'container_orange', 0.36, 0.34, 0.55, -9.1, 1.4 + s * 0.6, 0.8 + b * 1.05);
    }
    addBox(-9.0, 2.4, 0.8, 4.6);
    // Oil drum + air compressor
    this.cyl(g, 'container_red', 0.34, 0.34, 0.95, 4.6, 0.48, -4.6);
    this.cyl(g, 'dark_metal', 0.32, 0.32, 0.05, 4.6, 0.96, -4.6);
    this.mesh(g, 'container_blue', 0.8, 0.9, 0.5, 6.0, 0.45, -4.6); addBox(5.4, -4.6, 2.2, 0.9);
    // Bex's bench with radio
    this.mesh(g, 'wood_light', 1.8, 0.9, 0.8, 3.4, 0.45, -2.6); addBox(3.4, -2.6, 1.9, 0.9);
    this.mesh(g, 'dark_metal', 0.5, 0.3, 0.25, 3.95, 1.05, -2.6);
    const radioLed = this.mesh(g, 'lamp_off', 0.07, 0.05, 0.03, 3.83, 1.14, -2.46);
    objects.push({
      id: 'radio', kind: 'radio', label: 'Radio', x: ox + 3.95, z: -2.1, radius: 2.4,
      on: false, searched: false, restockT: 0, restockMax: 0, seed: 7601, rollCount: 0, ledMesh: radioLed,
    });
    // Calloway Auto sign
    this.mesh(g, 'black_metal', 5.4, 0.9, 0.08, -5.4, 2.9, -6.38);
    this.mesh(g, 'neon_teal', 4.6, 0.36, 0.05, -5.4, 2.9, -6.33);
  }

  private furnishPrecinct(g: THREE.Group, addBox: (cx: number, cz: number, w: number, d: number) => void, def: InteriorDef): void {
    // Front desk
    this.mesh(g, 'wood_dark', 5.6, 1.1, 1.2, 0.2, 0.55, 0.6); addBox(0.2, 0.6, 5.8, 1.3);
    this.mesh(g, 'deco_stone', 5.9, 0.1, 1.4, 0.2, 1.15, 0.6);
    this.mesh(g, 'black_metal', 0.7, 0.35, 0.5, -1.2, 1.38, 0.6);
    this.mesh(g, 'galvanized', 0.5, 0.3, 0.4, 0.8, 1.36, 0.55);
    // Back wall: precinct sign, flag, bulletin board
    this.mesh(g, 'police_uniform', 5.6, 1.2, 0.1, -5.0, 2.7, -6.36);
    this.mesh(g, 'white_trim', 4.8, 0.34, 0.05, -5.0, 2.9, -6.3);
    this.mesh(g, 'gold_badge', 0.7, 0.5, 0.06, -5.0, 2.45, -6.3);
    this.mesh(g, 'wood_light', 2.6, 1.5, 0.08, 1.2, 2.0, -6.36);
    for (let i = 0; i < 6; i++) this.mesh(g, 'fabric_white', 0.32, 0.4, 0.03, 0.3 + (i % 3) * 0.85, 2.35 - Math.floor(i / 3) * 0.55, -6.3);
    this.mesh(g, 'fabric_blue', 1.3, 0.85, 0.06, 5.8, 2.7, -6.34);
    this.mesh(g, 'fabric_red', 0.55, 0.85, 0.05, 5.42, 2.7, -6.3);
    this.mesh(g, 'white_trim', 0.55, 0.85, 0.05, 6.17, 2.7, -6.3);
    // Holding cell bars (back right corner)
    for (let i = 0; i < 14; i++) this.cyl(g, 'galvanized', 0.035, 0.035, 2.7, 6.8 + i * 0.19, 1.35, -3.4);
    this.mesh(g, 'galvanized', 2.8, 0.08, 0.08, 8.0, 2.7, -3.4);
    this.mesh(g, 'galvanized', 2.8, 0.08, 0.08, 8.0, 0.1, -3.4);
    // Benches (left wall)
    for (const bz of [-1.2, 0.6, 2.4]) {
      this.mesh(g, 'wood_light', 0.8, 0.1, 1.5, -8.9, 0.5, bz);
      this.mesh(g, 'dark_metal', 0.1, 0.45, 0.12, -8.9, 0.25, bz - 0.55);
      this.mesh(g, 'dark_metal', 0.1, 0.45, 0.12, -8.9, 0.25, bz + 0.55);
    }
    addBox(-8.9, 0.6, 1.0, 5.2);
    // Filing cabinets
    for (let i = 0; i < 3; i++) {
      this.mesh(g, 'galvanized', 0.85, 1.5, 0.7, 6.4 + i * 0.95, 0.75, 4.9); addBox(7.35, 4.9, 3.0, 0.8);
      this.mesh(g, 'dark_metal', 0.6, 0.05, 0.04, 6.4 + i * 0.95, 0.6, 4.53);
      this.mesh(g, 'dark_metal', 0.6, 0.05, 0.04, 6.4 + i * 0.95, 1.0, 4.53);
    }
    // Desk near Hale with lamp
    this.mesh(g, 'wood_dark', 1.9, 0.9, 0.9, -4.9, 0.45, 2.2); addBox(-4.9, 2.2, 2.0, 1.0);
    this.mesh(g, 'fabric_white', 0.4, 0.06, 0.5, -4.6, 0.94, 2.2);
    this.mesh(g, 'dark_metal', 0.22, 0.05, 0.22, -5.5, 0.94, 2.0);
    this.mesh(g, 'neon_orange', 0.14, 0.16, 0.14, -5.5, 1.03, 2.0);
    void def;
  }

  // --- Generated shop interiors ---------------------------------------------

  private buildShopRoom(shop: ShopSite): { group: THREE.Group; colliders: AABB[] } {
    const originX = SHOP_ORIGIN_X;
    const g = new THREE.Group();
    g.name = `shop_${shop.type}`;
    g.position.set(originX, INTERIOR_Y, 0);
    const colliders: AABB[] = [];
    const addBox = (cx: number, cz: number, w: number, d: number, kind = 'interior'): void => {
      colliders.push({
        minX: originX + cx - w / 2, maxX: originX + cx + w / 2,
        minZ: cz - d / 2, maxZ: cz + d / 2,
        minY: INTERIOR_Y - 0.5, maxY: INTERIOR_Y + 3.4, kind,
      });
    };
    const HW = 9.6, HD = 6.6, H = 3.6;
    const theme = SHOP_ROOM_THEMES[shop.type];
    const rnd = mulberry32((shop.seed ^ 0x51f0a3) >>> 0);

    // Floor, ceiling and walls
    this.mesh(g, theme.floor, HW * 2 + 0.6, 0.3, HD * 2 + 0.6, 0, -0.15, 0);
    this.mesh(g, theme.ceiling, HW * 2 + 0.6, 0.25, HD * 2 + 0.6, 0, H + 0.12, 0);
    this.mesh(g, theme.wall, HW * 2 + 0.6, H, 0.3, 0, H / 2, -HD - 0.15);
    this.mesh(g, theme.wall, 0.3, H, HD * 2 + 0.6, -HW - 0.15, H / 2, 0);
    this.mesh(g, theme.wall, 0.3, H, HD * 2 + 0.6, HW + 0.15, H / 2, 0);
    this.mesh(g, theme.wall, HW - 1.3, H, 0.3, -(HW + 1.3) / 2, H / 2, HD + 0.15);
    this.mesh(g, theme.wall, HW - 1.3, H, 0.3, (HW + 1.3) / 2, H / 2, HD + 0.15);
    this.mesh(g, theme.wall, 2.9, H - 2.62, 0.3, 0, 2.62 + (H - 2.62) / 2, HD + 0.15);
    // Door frame + warm exit mat
    this.mesh(g, 'wood_dark', 0.16, 2.6, 0.36, -1.3, 1.3, HD + 0.15);
    this.mesh(g, 'wood_dark', 0.16, 2.6, 0.36, 1.3, 1.3, HD + 0.15);
    this.mesh(g, 'wood_dark', 2.8, 0.18, 0.36, 0, 2.62, HD + 0.15);
    const exitPad = new THREE.Mesh(new THREE.PlaneGeometry(2.4, 1.0), this.shopExitMat);
    exitPad.rotation.x = -Math.PI / 2; exitPad.position.set(0, 0.02, HD + 0.55); g.add(exitPad);
    const vestibule = new THREE.Mesh(new THREE.PlaneGeometry(3.2, 3.0), this.shopVestibuleMat);
    vestibule.position.set(0, 1.45, HD + 0.62); g.add(vestibule);
    const fill = new THREE.AmbientLight(0xffe4c8, 1.3);
    fill.position.set(originX, INTERIOR_Y + 1.5, 0); g.add(fill);
    this.mesh(g, 'wood_dark', 2.4, 0.05, 0.5, 0, 0.01, HD - 0.2);
    // Baseboards
    const trimMat = shop.type === 'pharmacy' || shop.type === 'barber' || shop.type === 'store' ? 'awning_teal' : 'wood_dark';
    this.mesh(g, trimMat, HW * 2, 0.14, 0.08, 0, 0.07, -HD + 0.06);
    this.mesh(g, trimMat, 0.08, 0.14, HD * 2, -HW + 0.06, 0.07, 0);
    this.mesh(g, trimMat, 0.08, 0.14, HD * 2, HW - 0.06, 0.07, 0);
    // Wall colliders + door rail
    addBox(0, -HD - 0.2, HW * 2 + 0.8, 0.5);
    addBox(-HW - 0.2, 0, 0.5, HD * 2 + 0.8);
    addBox(HW + 0.2, 0, 0.5, HD * 2 + 0.8);
    addBox(-(HW + 1.3) / 2, HD + 0.2, HW - 1.3, 0.5);
    addBox((HW + 1.3) / 2, HD + 0.2, HW - 1.3, 0.5);
    addBox(0, HD + 0.75, 2.6, 0.2, 'interior_door');

    // Ceiling lights
    const lights: THREE.PointLight[] = [];
    for (const lx of [-4.6, 4.6]) {
      const l = new THREE.PointLight(theme.light, 120, 22, 1.6);
      l.position.set(originX + lx, INTERIOR_Y + 3.1, 0.5);
      g.add(l);
      lights.push(l);
      this.mesh(g, 'lamp_on', 1.6, 0.08, 0.5, lx, H - 0.04, 0.5);
    }
    void lights;

    // Shopfront windows on the south wall, either side of the door
    for (const wx of [-5.4, 5.4]) {
      this.mesh(g, 'glass_dark', 4.6, 2.1, 0.08, wx, 1.95, HD - 0.08);
      this.mesh(g, 'wood_dark', 4.8, 0.1, 0.14, wx, 3.06, HD - 0.12);
      this.mesh(g, 'wood_dark', 4.8, 0.12, 0.16, wx, 0.84, HD - 0.12);
      this.mesh(g, 'wood_dark', 0.08, 2.2, 0.14, wx - 2.32, 1.95, HD - 0.12);
      this.mesh(g, 'wood_dark', 0.08, 2.2, 0.14, wx + 2.32, 1.95, HD - 0.12);
    }

    // Interior fascia sign above the counter
    this.mesh(g, 'black_metal', 5.4, 1.24, 0.08, 0, 3.05, -HD + 0.04);
    const sign = new THREE.Mesh(new THREE.PlaneGeometry(5.0, 1.05), signMat(shop.signText, { fg: '#fff1dc', accent: shop.accent, sub: shop.sub }));
    sign.position.set(0, 3.05, -HD + 0.1);
    g.add(sign);

    // Counter with the shopkeeper behind it
    const counterMat = shop.type === 'diner' ? pick(['awning_teal', 'awning_red'], rnd())
      : shop.type === 'pharmacy' || shop.type === 'barber' ? 'white_trim'
      : shop.type === 'clothing' ? 'wood_light'
      : shop.type === 'store' ? 'galvanized'
      : 'wood_dark';
    const counterTop = shop.type === 'gunshop' || shop.type === 'garage' ? 'dark_metal' : 'white_trim';
    this.mesh(g, counterMat, 6.6, 1.05, 0.95, 0, 0.52, -1.65); addBox(0, -1.65, 6.7, 1.05);
    this.mesh(g, counterTop, 6.8, 0.09, 1.1, 0, 1.09, -1.65);
    this.mesh(g, 'dark_metal', 0.5, 0.38, 0.42, 1.9, 1.32, -1.7);
    this.mesh(g, 'neon_teal', 0.34, 0.08, 0.04, 1.9, 1.38, -1.48);
    this.cyl(g, 'chrome', 0.07, 0.07, 0.05, -1.9, 1.16, -1.45);

    this.furnishShop(g, addBox, shop, rnd);
    return { group: g, colliders };
  }

  private furnishShop(g: THREE.Group, addBox: (cx: number, cz: number, w: number, d: number) => void,
    shop: ShopSite, rnd: () => number): void {
    const HW = 9.6, HD = 6.6;
    const goods = (): string => pick(SHOP_GOODS_COLORS, rnd());

    if (shop.type === 'diner') {
      // Checkered floor and warm booths
      const tileB = pick(['fabric_red', 'awning_orange'], rnd());
      for (let ix = 0; ix < 11; ix++) {
        for (let iz = 0; iz < 8; iz++) {
          if ((ix + iz) % 2 === 0) continue;
          this.mesh(g, tileB, 1.72, 0.02, 1.62, -8.6 + ix * 1.72, 0.012, -5.7 + iz * 1.62);
        }
      }
      for (const bz of [-3.4, 0.5]) {
        const seatMat = pick(['fabric_red', 'awning_teal'], rnd());
        this.mesh(g, seatMat, 1.3, 0.55, 0.75, 7.9, 0.3, bz - 0.95); addBox(7.9, bz - 0.95, 1.4, 0.9);
        this.mesh(g, seatMat, 1.3, 0.55, 0.75, 7.9, 0.3, bz + 0.95); addBox(7.9, bz + 0.95, 1.4, 0.9);
        this.mesh(g, seatMat, 1.3, 0.8, 0.2, 7.9, 0.85, bz - 1.25);
        this.mesh(g, seatMat, 1.3, 0.8, 0.2, 7.9, 0.85, bz + 1.25);
        this.mesh(g, 'white_trim', 1.2, 0.07, 1.1, 7.9, 0.76, bz);
        this.mesh(g, 'chrome', 0.08, 0.65, 0.08, 7.9, 0.43, bz);
        this.cyl(g, 'fabric_red', 0.05, 0.05, 0.16, 7.7, 0.87, bz - 0.2);
        this.cyl(g, 'fabric_yellow', 0.05, 0.05, 0.16, 8.1, 0.87, bz + 0.15);
      }
      for (const [tx, tz] of [[-5.6, 0.6], [-5.4, 3.2]]) {
        this.cyl(g, 'chrome', 0.06, 0.08, 0.74, tx, 0.37, tz);
        this.cyl(g, 'white_trim', 0.62, 0.62, 0.06, tx, 0.76, tz, 18);
        addBox(tx, tz, 1.0, 1.0);
        for (const [cx2, cz2] of [[-0.95, 0], [0.95, 0], [0, -0.95], [0, 0.95]]) {
          this.cyl(g, 'chrome', 0.035, 0.035, 0.44, tx + cx2, 0.22, tz + cz2);
          this.cyl(g, 'fabric_red', 0.22, 0.22, 0.07, tx + cx2, 0.46, tz + cz2);
        }
      }
      // Back shelves with mugs and a kitchen hatch
      for (const sx of [-5.6, 5.6]) {
        this.mesh(g, 'galvanized', 3.2, 0.08, 0.42, sx, 2.2, -HD + 0.34);
        this.mesh(g, 'galvanized', 3.2, 0.08, 0.42, sx, 1.6, -HD + 0.34);
        for (let i = 0; i < 8; i++) this.cyl(g, i % 3 === 0 ? 'fabric_orange' : 'white_trim', 0.09, 0.08, 0.2, sx - 1.4 + i * 0.4, 2.35, -HD + 0.4);
      }
      this.mesh(g, 'dark_metal', 3.0, 1.3, 0.1, -5.6, 1.1, -HD + 0.14);
      this.mesh(g, 'black_metal', 2.6, 0.95, 0.08, -5.6, 1.05, -HD + 0.2);
      // Jukebox and pie case
      this.mesh(g, 'wood_dark', 0.9, 1.5, 0.6, -8.6, 0.75, 3.8); addBox(-8.6, 3.8, 1.0, 0.7);
      this.mesh(g, 'neon_orange', 0.06, 0.9, 0.4, -8.13, 0.9, 3.8);
      this.mesh(g, 'neon_teal', 0.06, 0.3, 0.44, -8.13, 1.4, 3.8);
      this.mesh(g, 'glass_dark', 1.2, 0.5, 0.65, 3.8, 1.2, 4.8);
      this.mesh(g, 'chrome', 1.3, 0.06, 0.75, 3.8, 0.92, 4.8);
      this.mesh(g, 'wood_dark', 0.85, 0.85, 0.5, 3.8, 0.43, 4.8); addBox(3.8, 4.8, 1.4, 0.85);
      // Menu board and pendant lamps over the counter
      this.mesh(g, 'wood_dark', 2.4, 0.9, 0.08, 0, 2.0, -HD + 0.25);
      this.mesh(g, 'fabric_white', 2.1, 0.66, 0.04, 0, 2.0, -HD + 0.3);
      for (const lx of [-2.2, 2.2]) {
        this.cyl(g, 'dark_metal', 0.02, 0.02, 0.9, lx, 3.15, -2.4);
        this.cyl(g, 'awning_red', 0.3, 0.18, 0.3, lx, 2.7, -2.4, 10);
      }
    } else if (shop.type === 'bar') {
      // Back bar shelves with bottles
      for (const sy of [1.35, 1.85, 2.35]) {
        this.mesh(g, 'wood_dark', 9.2, 0.09, 0.4, 0, sy, -HD + 0.35);
        for (let i = 0; i < 18; i++) {
          const bm = pick(['container_green', 'container_orange', 'fabric_white', 'fabric_teal', 'container_blue', 'fabric_red'], rnd());
          this.cyl(g, bm, 0.06, 0.08, 0.34, -4.25 + i * 0.5, sy + 0.2, -HD + 0.42, 8);
        }
      }
      // Bar stools and brass rail
      for (let i = 0; i < 6; i++) {
        const sx = -2.75 + i * 1.1;
        this.cyl(g, 'chrome', 0.05, 0.05, 0.72, sx, 0.36, -0.78);
        this.cyl(g, 'dark_metal', 0.22, 0.24, 0.05, sx, 0.02, -0.78);
        this.cyl(g, 'fabric_red', 0.24, 0.22, 0.11, sx, 0.76, -0.78);
      }
      this.mesh(g, 'chrome', 6.2, 0.05, 0.05, 0, 0.22, -1.16);
      // High tables with stools
      for (const [tx, tz] of [[-6.0, 0.4], [-6.1, 3.0]]) {
        this.cyl(g, 'wood_dark', 0.55, 0.55, 0.06, tx, 1.05, tz, 16);
        this.cyl(g, 'chrome', 0.05, 0.07, 1.02, tx, 0.51, tz);
        addBox(tx, tz, 1.0, 1.0);
        for (const [ox, oz] of [[-0.9, 0], [0.9, 0]]) {
          this.cyl(g, 'chrome', 0.035, 0.035, 0.7, tx + ox, 0.35, tz + oz);
          this.cyl(g, 'fabric_dark', 0.2, 0.2, 0.07, tx + ox, 0.72, tz + oz);
        }
      }
      // Kegs and neon
      for (const [kx, kz] of [[7.8, -4.7], [6.9, -5.3]]) {
        this.cyl(g, 'container_red', 0.34, 0.34, 0.95, kx, 0.48, kz, 14);
        this.cyl(g, 'dark_metal', 0.32, 0.32, 0.05, kx, 0.96, kz, 14);
      }
      addBox(7.4, -5.0, 2.0, 1.4);
      this.mesh(g, 'neon_pink', 0.08, 0.28, 2.8, -HW + 0.08, 2.75, 0.4);
      this.mesh(g, 'neon_teal', 0.08, 0.16, 2.0, HW - 0.08, 2.7, -3.6);
      // Dartboard
      this.mesh(g, 'wood_dark', 0.08, 1.1, 1.1, HW - 0.1, 2.0, 2.2);
      this.cyl(g, 'fabric_white', 0.42, 0.42, 0.05, HW - 0.18, 2.0, 2.2, 16).rotation.x = Math.PI / 2;
      this.cyl(g, 'fabric_red', 0.2, 0.2, 0.06, HW - 0.22, 2.0, 2.2, 16).rotation.x = Math.PI / 2;
      this.mesh(g, 'fabric_black', 0.9, 0.85, 0.8, -8.5, 0.45, -4.6); addBox(-8.5, -4.6, 1.1, 1.0);
    } else if (shop.type === 'store') {
      // Two grocery aisles
      for (const ax of [-4.9, 4.1]) {
        for (const sy of [0.55, 1.15, 1.75]) {
          this.mesh(g, 'galvanized', 0.95, 0.06, 5.2, ax, sy, -1.2);
          for (let i = 0; i < 9; i++) {
            const col = goods();
            this.mesh(g, col, 0.4, 0.34, 0.4, ax + (i % 2 === 0 ? -0.2 : 0.2), sy + 0.22, -3.5 + i * 0.56);
          }
        }
        this.mesh(g, 'dark_metal', 0.9, 2.05, 5.2, ax, 1.02, -1.2);
        addBox(ax, -1.2, 1.1, 5.4);
      }
      // Back-wall cooler
      this.mesh(g, 'galvanized', 3.5, 2.5, 0.8, 6.5, 1.25, -HD + 0.55); addBox(6.5, -HD + 0.55, 3.6, 0.95);
      for (let k = 0; k < 3; k++) {
        this.mesh(g, 'glass_dark', 0.95, 1.85, 0.08, 5.6 + k * 1.05, 1.5, -HD + 1.0);
        this.mesh(g, 'chrome', 0.07, 0.5, 0.08, 6.0 + k * 1.05, 1.45, -HD + 1.06);
        for (let s = 0; s < 3; s++) {
          this.mesh(g, goods(), 0.7, 0.26, 0.26, 5.6 + k * 1.05, 0.72 + s * 0.55, -HD + 0.92);
        }
      }
      // Produce crates by the front windows
      for (const cx2 of [-7.0, -5.6]) {
        this.mesh(g, 'wood', 1.1, 0.65, 1.0, cx2, 0.33, 4.9);
        this.mesh(g, cx2 < -6 ? 'fabric_orange' : 'awning_green', 0.95, 0.2, 0.85, cx2, 0.76, 4.9);
      }
      addBox(-6.3, 4.9, 2.5, 1.1);
      // Snack shelf behind the counter and posters
      this.mesh(g, 'galvanized', 3.0, 0.07, 0.4, -6.9, 1.9, -HD + 0.32);
      this.mesh(g, 'galvanized', 3.0, 0.07, 0.4, -6.9, 1.3, -HD + 0.32);
      for (let i = 0; i < 7; i++) this.mesh(g, goods(), 0.34, 0.32, 0.32, -8.2 + i * 0.43, 1.5 + (i % 2) * 0.58, -HD + 0.38);
      this.mesh(g, 'neon_orange', 2.2, 0.2, 0.06, 6.4, 2.75, -HD + 0.2);
      this.mesh(g, 'fabric_white', 1.1, 1.4, 0.05, -HW + 0.14, 2.1, 2.4);
      this.mesh(g, 'fabric_red', 0.7, 0.4, 0.04, -HW + 0.18, 2.35, 2.4);
      // Small crate stack near the front right
      this.mesh(g, 'wood', 0.9, 0.7, 0.8, 7.6, 0.35, 4.6); addBox(7.6, 4.6, 1.1, 1.0);
      this.mesh(g, 'wood_light', 0.75, 0.55, 0.65, 7.6, 0.98, 4.6);
    } else if (shop.type === 'pharmacy') {
      // White shelving along the side walls
      for (const sx of [-9.0, 9.0]) {
        for (const sy of [0.5, 1.15, 1.8]) {
          this.mesh(g, 'white_trim', 0.6, 0.07, 6.2, sx, sy, -1.4);
          for (let i = 0; i < 10; i++) {
            if (i % 3 === 0) continue;
            const col = pick(['fabric_white', 'awning_teal', 'fabric_blue', 'fabric_red', 'fabric_yellow'], rnd());
            this.mesh(g, col, 0.34, 0.3, 0.34, sx + (sx < 0 ? 0.05 : -0.05), sy + 0.2, -4.0 + i * 0.56);
          }
        }
        this.mesh(g, 'white_trim', 0.5, 2.15, 6.2, sx + (sx < 0 ? 0.14 : -0.14), 1.1, -1.4);
        addBox(sx, -1.4, 1.1, 6.4);
      }
      // Green cross on the west wall and medical posters
      this.mesh(g, 'neon_teal', 0.08, 0.95, 0.3, -HW + 0.1, 2.75, -4.4);
      this.mesh(g, 'neon_teal', 0.08, 0.3, 0.95, -HW + 0.1, 2.75, -4.4);
      this.mesh(g, 'fabric_white', 0.06, 1.4, 1.0, -HW + 0.14, 1.9, 3.3);
      this.mesh(g, 'awning_teal', 0.05, 0.35, 0.7, -HW + 0.18, 2.3, 3.3);
      // Medkit display on the counter and back shelves
      for (let i = 0; i < 4; i++) {
        this.mesh(g, 'white_trim', 0.42, 0.3, 0.2, -2.4 + i * 0.6, 1.26, -1.55);
        this.mesh(g, 'fabric_red', 0.1, 0.1, 0.22, -2.4 + i * 0.6, 1.26, -1.52);
      }
      for (const sx of [-5.6, 5.6]) {
        for (const sy of [1.35, 1.95]) {
          this.mesh(g, 'white_trim', 3.6, 0.07, 0.42, sx, sy, -HD + 0.34);
          for (let i = 0; i < 8; i++) {
            const col = pick(['fabric_white', 'awning_teal', 'fabric_blue', 'fabric_red'], rnd());
            this.mesh(g, col, 0.28, 0.3, 0.28, sx - 1.5 + i * 0.43, sy + 0.2, -HD + 0.4);
          }
        }
      }
      // Privacy screen in the back-right corner
      this.mesh(g, 'chrome', 0.08, 2.0, 0.08, 7.4, 1.0, -5.4);
      this.mesh(g, 'chrome', 0.08, 2.0, 0.08, 7.4, 1.0, -3.4);
      this.mesh(g, 'fabric_teal', 0.06, 1.8, 1.9, 7.4, 1.1, -4.4);
      addBox(7.4, -4.4, 0.6, 2.2);
      // Scale and counter stool
      this.cyl(g, 'chrome', 0.05, 0.05, 0.8, -4.4, 0.4, -4.6);
      this.mesh(g, 'white_trim', 0.5, 0.1, 0.5, -4.4, 0.84, -4.6);
    } else if (shop.type === 'barber') {
      // Checker floor
      for (let ix = 0; ix < 11; ix++) {
        for (let iz = 0; iz < 8; iz++) {
          if ((ix + iz) % 2 === 0) continue;
          this.mesh(g, 'concrete_dark', 1.72, 0.02, 1.62, -8.6 + ix * 1.72, 0.012, -5.7 + iz * 1.62);
        }
      }
      // Two barber chairs with mirrors and styling shelves
      for (const [cxp, cz] of [[-7.4, -3.0], [-7.4, 0.8]]) {
        this.cyl(g, 'chrome', 0.28, 0.32, 0.12, cxp, 0.06, cz, 14);
        this.cyl(g, 'chrome', 0.07, 0.07, 0.45, cxp, 0.34, cz);
        this.mesh(g, 'fabric_red', 0.72, 0.2, 0.72, cxp, 0.66, cz);
        this.mesh(g, 'fabric_red', 0.14, 0.85, 0.72, cxp - 0.36, 1.05, cz);
        this.mesh(g, 'fabric_red', 0.3, 0.16, 0.5, cxp - 0.3, 1.52, cz);
        this.mesh(g, 'chrome', 0.55, 0.05, 0.55, cxp, 0.76, cz);
        addBox(cxp, cz, 1.0, 1.0);
        // Mirror on the west wall
        this.mesh(g, 'chrome', 0.06, 1.65, 1.2, -HW + 0.1, 2.1, cz);
        this.mesh(g, 'glass_dark', 0.04, 1.45, 1.0, -HW + 0.15, 2.1, cz);
      }
      // Styling shelf along the west wall
      this.mesh(g, 'white_trim', 0.5, 0.08, 4.6, -HW + 0.35, 1.15, -1.1);
      for (let i = 0; i < 9; i++) {
        this.cyl(g, pick(['fabric_teal', 'fabric_red', 'fabric_white', 'fabric_blue', 'fabric_yellow'], rnd()), 0.05, 0.06, 0.2, -HW + 0.38, 1.3, -3.2 + i * 0.5, 8);
      }
      addBox(-9.35, -1.1, 0.6, 4.8);
      // Wash basin on the right
      this.cyl(g, 'white_trim', 0.5, 0.42, 0.75, 8.2, 0.38, -2.0, 14);
      this.cyl(g, 'chrome', 0.2, 0.26, 0.14, 8.2, 0.8, -2.0, 14);
      this.cyl(g, 'chrome', 0.03, 0.03, 0.32, 8.2, 1.0, -2.2);
      addBox(8.2, -2.0, 1.1, 1.1);
      // Shelving with products on the right wall
      this.mesh(g, 'white_trim', 0.5, 2.0, 3.2, 9.3, 1.0, 1.4); addBox(9.2, 1.4, 0.7, 3.4);
      for (let i = 0; i < 3; i++) {
        this.mesh(g, 'dark_metal', 0.42, 0.06, 2.9, 9.1, 0.55 + i * 0.55, 1.4);
        for (let k = 0; k < 5; k++) this.cyl(g, goods(), 0.06, 0.07, 0.24, 8.95, 0.72 + i * 0.55, 0.3 + k * 0.55, 8);
      }
      // Barber pole by the door
      const stripes = ['white_trim', 'fabric_red', 'fabric_blue', 'white_trim', 'fabric_red', 'fabric_blue'];
      for (let k = 0; k < stripes.length; k++) this.cyl(g, stripes[k], 0.1, 0.1, 0.26, -4.6, 0.4 + k * 0.26, 5.6, 12);
      this.cyl(g, 'chrome', 0.12, 0.12, 0.08, -4.6, 0.15, 5.6, 12);
      this.cyl(g, 'chrome', 0.12, 0.12, 0.08, -4.6, 2.0, 5.6, 12);
      addBox(-4.6, 5.6, 0.5, 0.5);
    } else if (shop.type === 'clothing') {
      // Clothing racks along the west and east walls
      const racks: Array<[number, number, number]> = [[-8.4, -3.0, 0], [-8.4, 0.8, 0], [8.4, -1.2, 0]];
      for (const [rx, rz] of racks) {
        this.cyl(g, 'chrome', 0.04, 0.04, 1.85, rx, 0.925, rz - 1.4);
        this.cyl(g, 'chrome', 0.04, 0.04, 1.85, rx, 0.925, rz + 1.4);
        this.mesh(g, 'chrome', 0.06, 0.06, 2.9, rx, 1.82, rz);
        for (let i = 0; i < 8; i++) {
          const col = goods();
          this.mesh(g, col, 0.55, 0.85, 0.16, rx + (rx < 0 ? 0.12 : -0.12), 1.32, rz - 1.2 + i * 0.34);
        }
        addBox(rx, rz, 1.1, 3.1);
      }
      // Mannequins in the front windows
      for (const [mx2, col] of [[-5.4, 'fabric_teal'], [5.4, 'fabric_red']] as Array<[number, string]>) {
        this.mesh(g, 'white_trim', 0.5, 0.16, 0.5, mx2, 0.08, 4.6);
        this.mesh(g, 'fabric_dark', 0.38, 0.16, 0.24, mx2, 0.6, 4.6);
        this.mesh(g, col, 0.42, 0.78, 0.26, mx2, 0.95, 4.6);
        this.cyl(g, 'white_trim', 0.03, 0.03, 0.5, mx2, 0.41, 4.6);
        const head = new THREE.Mesh(new THREE.SphereGeometry(0.16, 12, 10), this.mats.get('white_trim'));
        head.position.set(mx2, 1.5, 4.6); g.add(head);
        addBox(mx2, 4.6, 0.65, 0.65);
      }
      // Fitting booth in the back-left corner
      this.mesh(g, 'wood_dark', 0.12, 2.4, 2.4, -7.4, 1.2, -5.2);
      this.mesh(g, 'wood_dark', 1.9, 2.4, 0.12, -6.5, 1.2, -6.0);
      this.mesh(g, 'fabric_red', 1.7, 2.0, 0.06, -6.5, 1.1, -5.9);
      addBox(-6.6, -5.4, 2.1, 1.9);
      // Mirror on the east wall and folded stacks on the counter
      this.mesh(g, 'chrome', 0.06, 1.7, 1.3, HW - 0.12, 2.05, 3.4);
      this.mesh(g, 'glass_dark', 0.04, 1.5, 1.1, HW - 0.16, 2.05, 3.4);
      for (let i = 0; i < 5; i++) {
        this.mesh(g, goods(), 0.42, 0.14, 0.32, -2.4 + i * 0.55, 1.2, -1.6);
      }
      // Low display table near the front right
      this.mesh(g, 'wood_light', 1.4, 0.8, 0.8, 7.0, 0.4, 4.7); addBox(7.0, 4.7, 1.6, 1.0);
      for (let k = 0; k < 3; k++) this.mesh(g, goods(), 0.35, 0.1, 0.3, 6.5 + k * 0.45, 0.87, 4.7);
    } else if (shop.type === 'gunshop') {
      // Gun racks behind the counter
      for (let row = 0; row < 2; row++) {
        for (let i = 0; i < 7; i++) {
          this.mesh(g, 'wood_dark', 0.14, 1.05, 0.12, -5.1 + i * 1.55, 0.95 + row * 0.95, -HD + 0.22);
          this.mesh(g, 'weapon_dark', 0.08, 0.95, 0.14, -5.1 + i * 1.55, 0.95 + row * 0.95, -HD + 0.32);
        }
        this.mesh(g, 'wood_dark', 10.4, 0.1, 0.3, -0.3, 0.38 + row * 0.95, -HD + 0.28);
      }
      // Display cases along both side walls
      for (const sx of [-8.9, 8.9]) {
        this.mesh(g, 'wood_dark', 0.85, 0.95, 4.8, sx, 0.48, -1.0);
        this.mesh(g, 'glass_dark', 0.7, 0.35, 4.5, sx, 1.1, -1.0);
        this.mesh(g, 'chrome', 0.9, 0.05, 4.9, sx, 0.99, -1.0);
        addBox(sx, -1.0, 1.05, 5.0);
        for (let k = 0; k < 4; k++) {
          this.mesh(g, 'weapon_dark', 0.14, 0.1, 0.7, sx, 1.32, -2.6 + k * 1.05);
          this.mesh(g, 'wood', 0.13, 0.12, 0.24, sx, 1.32, -2.85 + k * 1.05);
        }
      }
      // Ammo crate stack near the front right
      this.mesh(g, 'wood', 1.0, 0.7, 0.8, 7.4, 0.35, 4.6); addBox(7.4, 4.6, 1.2, 1.0);
      this.mesh(g, 'container_teal', 0.95, 0.62, 0.75, 7.4, 1.01, 4.6);
      this.mesh(g, 'wood', 0.85, 0.55, 0.7, -7.4, 0.28, 4.8); addBox(-7.4, 4.8, 1.0, 0.9);
      // Target posters on the side walls
      for (const sx of [-1, 1]) {
        const px = sx * (HW - 0.14);
        this.mesh(g, 'fabric_white', 0.06, 1.65, 1.25, px, 2.2, -4.6);
        this.cyl(g, 'fabric_red', 0.34, 0.34, 0.04, px - sx * 0.04, 2.25, -4.6, 16).rotation.z = Math.PI / 2;
        this.cyl(g, 'fabric_dark', 0.18, 0.18, 0.05, px - sx * 0.06, 2.25, -4.6, 16).rotation.z = Math.PI / 2;
      }
      // Steel security door on the back wall
      this.mesh(g, 'galvanized', 1.2, 2.3, 0.12, 7.8, 1.15, -HD + 0.12);
      this.mesh(g, 'dark_metal', 0.1, 0.4, 0.1, 7.35, 1.2, -HD + 0.22);
    } else {
      // Garage: service bay, lift, tool walls and tires
      this.mesh(g, 'marking_yellow', 0.12, 0.02, 4.6, 4.2, 0.015, 1.0);
      this.mesh(g, 'marking_yellow', 0.12, 0.02, 4.6, 7.0, 0.015, 1.0);
      for (const lx of [4.5, 6.7]) {
        this.mesh(g, 'galvanized', 0.25, 2.4, 0.5, lx, 1.2, 1.0);
        this.mesh(g, 'fabric_dark', 0.5, 0.06, 0.42, lx, 0.5, 1.0);
        addBox(lx, 1.0, 0.4, 0.6);
      }
      this.mesh(g, 'fabric_dark', 3.0, 0.14, 0.25, 5.6, 0.62, 1.0);
      // Tool chests on the back wall
      for (let i = 0; i < 4; i++) {
        this.mesh(g, 'fabric_red', 1.05, 1.05, 0.55, 4.9 + i * 1.15, 0.53, -HD + 0.5);
        this.mesh(g, 'chrome', 0.95, 0.04, 0.04, 4.9 + i * 1.15, 0.42, -HD + 0.8);
        this.mesh(g, 'chrome', 0.95, 0.04, 0.04, 4.9 + i * 1.15, 0.78, -HD + 0.8);
      }
      addBox(6.6, -HD + 0.5, 4.6, 0.7);
      // Pegboard on the east wall
      this.mesh(g, 'wood_light', 0.08, 1.9, 4.4, HW - 0.14, 2.2, -2.6);
      for (let i = 0; i < 8; i++) {
        this.mesh(g, i % 3 === 0 ? 'fabric_orange' : 'dark_metal', 0.08, 0.4 + (i % 4) * 0.12, 0.1, HW - 0.2, 2.4 + (i % 2) * 0.3, -4.4 + i * 0.52);
      }
      // Workbench along the west wall
      this.mesh(g, 'wood_dark', 0.9, 0.95, 4.2, -8.9, 0.48, -1.4); addBox(-8.9, -1.4, 1.0, 4.3);
      this.mesh(g, 'galvanized', 1.0, 0.08, 4.3, -8.9, 1.0, -1.4);
      this.mesh(g, 'container_blue', 0.6, 0.35, 0.5, -8.7, 1.22, -2.6);
      this.mesh(g, 'container_orange', 0.55, 0.32, 0.45, -8.7, 1.2, -1.7);
      // Tire stack and compressor near the front
      for (let i = 0; i < 3; i++) {
        for (let j = 0; j < 2; j++) {
          const t = new THREE.Mesh(new THREE.TorusGeometry(0.36, 0.15, 8, 14), this.mats.tireMat);
          t.position.set(-7.8 + i * 0.78, 0.2 + j * 0.32, 4.8); t.rotation.x = Math.PI / 2; g.add(t);
        }
      }
      addBox(-7.1, 4.8, 2.4, 1.0);
      this.mesh(g, 'container_blue', 0.8, 0.9, 0.5, 7.8, 0.45, -3.8); addBox(7.8, -3.8, 1.0, 0.7);
      this.cyl(g, 'container_red', 0.34, 0.34, 0.95, -4.6, 0.48, -5.6, 14);
      this.cyl(g, 'dark_metal', 0.32, 0.32, 0.05, -4.6, 0.96, -5.6, 14);
      // Spare parts shelf near the bay
      this.mesh(g, 'galvanized', 1.8, 0.08, 0.4, 8.5, 1.6, 4.2);
      this.mesh(g, 'galvanized', 1.8, 0.08, 0.4, 8.5, 1.1, 4.2);
      for (let i = 0; i < 4; i++) this.mesh(g, i % 2 ? 'container_blue' : 'container_orange', 0.36, 0.3, 0.32, 7.8 + i * 0.45, 1.28 + (i % 2) * 0.5, 4.2);
    }
  }

  // --- Runtime ----------------------------------------------------------------

  isInside(): boolean { return this.current !== null || this.currentShop !== null || this.generatedBuilding !== null; }
  isGeneratedCurrent(): boolean { return this.generatedBuilding !== null && this.generatedGroup !== null; }
  currentBuilding(): BuildingRecord | null { return this.generatedBuilding; }
  currentPlan(): GeneratedInteriorPlan | null { return this.generatedPlan; }
  hasGeneratedSlot(): boolean { return this.generatedGroup !== null; }
  currentTitle(): string {
    if (this.generatedBuilding) return this.generatedBuilding.name;
    if (this.currentShop) return this.currentShop.name;
    return this.current ? INTERIORS[this.current].title : '';
  }
  currentOriginX(): number {
    if (this.generatedBuilding) return GENERATED_INTERIOR_ORIGIN_X;
    if (this.currentShop) return SHOP_ORIGIN_X;
    return this.current ? INTERIORS[this.current].originX : 0;
  }
  currentExitZ(): number {
    if (this.generatedPlan) return this.generatedPlan.exitZ;
    if (this.currentShop) return 5.6;
    return this.current ? INTERIORS[this.current].exit.z : 5.6;
  }

  /** Current floor index inside a generated building (0 = ground floor). */
  get currentFloor(): number { return this.generatedBuilding ? this.generatedFloor : 0; }
  currentFloorIndex(): number { return this.generatedBuilding ? this.generatedFloor : 0; }
  currentFloorLabel(): string | null { return this.generatedBuilding ? floorLabelFor(this.generatedBuilding, this.generatedFloor) : null; }
  currentFloorPurpose(): FloorPurpose | null { return this.generatedBuilding ? floorPurposeFor(this.generatedBuilding, this.generatedFloor) : null; }
  currentFloorPurposeName(): string { return floorPurposeLabel(this.currentFloorPurpose() ?? 'lobby'); }
  currentFloorPlan(): FloorPlan | null { return this.generatedFloorPlan; }
  currentFloorLayout(): UpperFloorLayout | null { return this.generatedUpper ? this.generatedUpper.layout : null; }
  currentCore(): VerticalCore | null { return this.generatedCore; }
  currentShell(): InteriorShell | null { return this.generatedShell; }
  currentFloorCount(): number { return this.generatedBuilding ? buildingStories(this.generatedBuilding) : 0; }
  currentFloorSpots(): FloorNpcSpotInfo[] { return this.generatedSpots.slice(); }
  currentTriggers(): CoreTriggers | null {
    if (!this.generatedBuilding || !this.generatedCore || !this.generatedShell) return null;
    return coreTriggersForFloor(this.generatedBuilding, this.generatedCore, this.generatedFloor, this.generatedShell);
  }

  floorOptions(): Array<{ floor: number; label: string; purpose: string }> {
    const b = this.generatedBuilding;
    if (!b) return [];
    const out: Array<{ floor: number; label: string; purpose: string }> = [];
    for (let i = 0; i < buildingStories(b); i++) {
      out.push({ floor: i, label: floorLabelFor(b, i), purpose: floorPurposeLabel(floorPurposeFor(b, i)) });
    }
    return out;
  }

  /** Drop the current floor geometry, colliders and NPCs but keep the building/core context. */
  private clearGeneratedFloorKeepBuilding(): void {
    if (this.generatedLife) {
      this.generatedLife.clearNpcs();
      this.generatedLife.setDisposed();
      this.generatedLife = null;
    }
    if (this.generatedGroup) {
      this.group.remove(this.generatedGroup);
      disposeGroup(this.generatedGroup);
      this.generatedGroup = null;
    }
    for (const l of this.generatedLights) l.visible = false;
    this.generatedLights = [];
    for (const ped of this.activeNpcs.values()) {
      if (this.peds.peds.includes(ped)) this.peds.remove(ped);
    }
    this.activeNpcs.clear();
    if (this.activeColliders.length) {
      this.collision.removeMany(this.activeColliders);
      this.activeColliders = [];
    }
    this.generatedPlan = null;
    this.generatedFloorPlan = null;
    this.generatedColliders = [];
    this.generatedUpper = null;
    this.generatedSpots = [];
    this.upperNpcs.clear();
    this.upperBarks.length = 0;
  }

  private disposeGenerated(): void {
    this.clearGeneratedFloorKeepBuilding();
    this.generatedBuilding = null;
    this.generatedFloor = 0;
    this.generatedShell = null;
    this.generatedCore = null;
  }

  private buildGroundFloorInterior(building: BuildingRecord): GeneratedInteriorPlan {
    const built = buildGeneratedInterior(building, this.mats, GENERATED_INTERIOR_ORIGIN_X);
    this.generatedGroup = built.group;
    this.generatedLights = built.lights;
    this.generatedBuilding = building;
    this.generatedPlan = built.plan;
    this.generatedColliders = built.colliders;
    this.generatedUpper = null;
    this.group.add(built.group);
    this.group.visible = true;
    for (const r of this.rooms.values()) {
      r.group.visible = false;
      for (const l of r.lights) l.visible = false;
    }
    built.group.visible = true;
    for (const l of built.lights) l.visible = true;
    this.current = null;
    this.currentShop = null;
    this.activeColliders = built.colliders;
    this.activeNpcs.clear();
    const life = new InteriorLife(built, building, this.mats, this.peds);
    this.generatedLife = life;
    const spawned = life.spawnNpcs();
    for (const [k, ped] of spawned) this.activeNpcs.set(k, ped);
    this.collision.addMany(built.colliders);
    const shell = this.generatedShell;
    const core = this.generatedCore;
    if (shell && core) {
      this.generatedFloorPlan = groundFloorPlan(building, built.plan, core, shell, GENERATED_INTERIOR_ORIGIN_X);
      this.generatedSpots = groundNpcSpots(building, built.plan, GENERATED_INTERIOR_ORIGIN_X);
    }
    return built.plan;
  }

  /** Rebuild the active storey of the current generated building. */
  changeFloor(targetFloor: number, via: 'stairs' | 'elevator' | 'roofdoor' = 'stairs'): { x: number; y: number; z: number; heading: number; floor: number } | null {
    const b = this.generatedBuilding;
    const shell = this.generatedShell;
    const core = this.generatedCore;
    if (!b || !shell || !core) return null;
    const stories = buildingStories(b);
    let target = Math.floor(targetFloor);
    if (via === 'roofdoor') target = Math.max(0, Math.min(stories, target));
    else target = Math.max(0, Math.min(Math.max(0, stories - 1), target));
    if (target === this.generatedFloor) {
      const trig = coreTriggersForFloor(b, core, target, shell);
      if (target === 0 && this.generatedPlan) {
        return { x: this.generatedPlan.spawnX, y: INTERIOR_Y, z: this.generatedPlan.spawnZ, heading: Math.PI, floor: 0 };
      }
      return { x: GENERATED_INTERIOR_ORIGIN_X + trig.landing.x, y: INTERIOR_Y, z: trig.landing.z, heading: trig.landing.heading, floor: target };
    }
    this.clearGeneratedFloorKeepBuilding();
    this.generatedBuilding = b;
    this.generatedFloor = target;
    if (target === 0) {
      this.buildGroundFloorInterior(b);
    } else {
      const built = buildUpperFloorInterior(b, target, shell, core, this.mats, GENERATED_INTERIOR_ORIGIN_X, INTERIOR_Y);
      this.generatedGroup = built.group;
      this.generatedLights = built.lights;
      this.generatedUpper = built;
      this.generatedColliders = built.colliders;
      this.generatedPlan = null;
      this.generatedFloorPlan = built.plan;
      this.generatedSpots = built.layout.npcSpots.map((s) => ({
        key: s.key, name: s.name, lookSeed: s.lookSeed,
        x: GENERATED_INTERIOR_ORIGIN_X + s.x, z: s.z, heading: s.heading, sit: s.sit,
      }));
      this.group.add(built.group);
      this.group.visible = true;
      for (const r of this.rooms.values()) {
        r.group.visible = false;
        for (const l of r.lights) l.visible = false;
      }
      built.group.visible = true;
      for (const l of built.lights) l.visible = true;
      this.current = null;
      this.currentShop = null;
      this.activeColliders = built.colliders;
      this.activeNpcs.clear();
      this.collision.addMany(built.colliders);
      for (const spot of built.layout.npcSpots.slice(0, 3)) {
        const role: NpcRole = built.layout.purpose === 'office' ? 'office' : built.layout.purpose === 'storage' ? 'worker' : 'resident';
        const npcIndex = this.upperNpcs.size;
        const lines = npcLines(role, b.seed, npcIndex + target * 13);
        const ped = this.peds.spawnNpc(
          GENERATED_INTERIOR_ORIGIN_X + spot.x, spot.z, spot.heading,
          randomCivilianLook(mulberry32(spot.lookSeed)),
          {
            name: spot.name, fixedY: INTERIOR_Y, indoor: true, sitMode: spot.sit, facing: spot.heading,
            dialogue: lines, noHit: false, maxHealth: 55, state: 'npc',
          },
        );
        if (built.layout.purpose === 'storage' && !spot.sit) ped.rig.setMode('work');
        this.activeNpcs.set(spot.key, ped);
        this.upperNpcs.set(spot.key, { ped, name: spot.name, role, lines, lineIndex: 0, bumpCooldown: 0 });
      }
      if (built.layout.purpose === 'apartment' && this.upperNpcs.size > 0) {
        const first = this.upperNpcs.values().next().value;
        if (first) this.upperBarks.push({ name: first.name, text: entryLine('home', b.seed ^ (target * 7919)) });
      }
    }
    const trig = coreTriggersForFloor(b, core, target, shell);
    if (target >= stories) {
      return { x: GENERATED_INTERIOR_ORIGIN_X, y: INTERIOR_Y, z: -shell.depth / 2 + 1.8, heading: 0, floor: target };
    }
    if (via === 'roofdoor') {
      return { x: GENERATED_INTERIOR_ORIGIN_X, y: INTERIOR_Y, z: -shell.depth / 2 + 1.8, heading: 0, floor: target };
    }
    if (target === 0 && this.generatedPlan) {
      const t0 = coreTriggersForFloor(b, core, 0, shell);
      return {
        x: GENERATED_INTERIOR_ORIGIN_X + t0.landing.x, y: INTERIOR_Y,
        z: t0.landing.z, heading: t0.landing.heading, floor: 0,
      };
    }
    return {
      x: GENERATED_INTERIOR_ORIGIN_X + trig.landing.x, y: INTERIOR_Y,
      z: trig.landing.z, heading: trig.landing.heading, floor: target,
    };
  }

  /** Interaction candidates (stairs, elevator, roof door and ground-floor exit). */
  interactionAt(x: number, z: number): { key: string; prompt: string; label: string; dist: number } | null {
    const b = this.generatedBuilding;
    const core = this.generatedCore;
    const shell = this.generatedShell;
    if (!b || !core || !shell) return null;
    const floor = this.generatedFloor;
    const stories = buildingStories(b);
    const trig = coreTriggersForFloor(b, core, floor, shell);
    const ox = GENERATED_INTERIOR_ORIGIN_X;
    const cands: Array<{ key: string; prompt: string; label: string; dist: number }> = [];
    const add = (p: { x: number; z: number } | undefined, radius: number, key: string, prompt: string, label: string): void => {
      if (!p) return;
      const d = Math.hypot(x - (ox + p.x), z - p.z);
      if (d <= radius) cands.push({ key, prompt, label, dist: d });
    };
    add(trig.stairsUp, 1.25, 'stairs:up', `Climb stairs to Floor ${floor + 2}`, 'UP');
    add(trig.stairsDown, 1.25, 'stairs:down', `Descend stairs to Floor ${floor}`, 'DOWN');
    add(trig.elevator, 1.8, 'elevator', 'Elevator — choose a floor', 'RIDE');
    if (trig.roofDoor) {
      add(trig.roofDoor, 1.4, 'roofdoor', 'Open rooftop access door', 'ROOF');
    } else if (trig.returnDoor) {
      add(trig.returnDoor, 1.4, 'roofdoor', 'Back inside', 'ENTER');
    }
    // The street exit only exists on the ground floor.
    if (floor === 0 && this.generatedPlan) {
      const plan = this.generatedPlan;
      const nearDoor = Math.abs(x - plan.doorX) < 2.6 && z > plan.exitZ - 2.8;
      if (nearDoor) {
        const d = Math.hypot(x - plan.doorX, z - (plan.exitZ - 0.2));
        cands.push({ key: 'exit', prompt: 'Leave', label: 'EXIT', dist: d });
      }
    }
    if (cands.length === 0) return null;
    cands.sort((a, c) => a.dist - c.dist);
    return cands[0];
  }

  shouldAutoExit(x: number, z: number): boolean {
    if (this.current) return z > INTERIORS[this.current].exit.z - 0.35;
    if (this.currentShop) return z > 5.6 - 0.35;
    if (this.generatedBuilding) {
      if (this.generatedFloor !== 0 || !this.generatedPlan) return false;
      return Math.abs(x - this.generatedPlan.doorX) < 0.95 && z > this.generatedPlan.exitZ - 0.28;
    }
    return false;
  }

  enter(id: InteriorId): EnterResult {
    if (this.current || this.currentShop || this.generatedBuilding) this.leave();
    const room = this.rooms.get(id)!;
    const def = INTERIORS[id];
    this.current = id;
    this.currentShop = null;
    this.group.visible = true;
    for (const [rid, r] of this.rooms) {
      const on = rid === id;
      r.group.visible = on;
      for (const l of r.lights) l.visible = on;
    }
    for (const o of room.objects) this.applySpecialObject(o);
    this.activeColliders = room.colliders;
    this.collision.addMany(room.colliders);
    // Spawn scripted NPCs
    this.activeNpcs.clear();
    for (const n of room.npcs) {
      const ped = this.peds.spawnNpc(def.originX + n.x, n.z, n.heading, NAMED_LOOKS[n.lookName], {
        name: n.name, fixedY: INTERIOR_Y, indoor: true, sitMode: !!n.sit, facing: n.heading, dialogue: [],
      });
      this.activeNpcs.set(n.key, ped);
    }
    const exitLocal = def.exit;
    return {
      x: def.originX, y: INTERIOR_Y, z: 2.4, heading: Math.PI,
      exitX: def.originX + exitLocal.x, exitZ: exitLocal.z,
      npcs: new Map(this.activeNpcs),
    };
  }

  /** Build a registered building's interior on demand into the single reusable generated slot. */
  enterGenerated(building: BuildingRecord): EnterResult & { plan: GeneratedInteriorPlan } {
    if (this.current || this.currentShop || this.generatedBuilding) this.leave();
    // The ground-floor builder produces the real shell; keep the same shell and core for every storey.
    const probe = buildGeneratedInterior(building, this.mats, GENERATED_INTERIOR_ORIGIN_X);
    this.generatedBuilding = building;
    this.generatedFloor = 0;
    this.generatedShell = { width: probe.plan.width, depth: probe.plan.depth, height: probe.plan.ceilingHeight, doorLocalX: probe.plan.doorLocalX };
    this.generatedCore = computeVerticalCore(building, this.generatedShell);
    this.generatedGroup = probe.group;
    this.generatedLights = probe.lights;
    this.generatedPlan = probe.plan;
    this.generatedColliders = probe.colliders;
    this.generatedUpper = null;
    this.group.add(probe.group);
    this.group.visible = true;
    for (const r of this.rooms.values()) {
      r.group.visible = false;
      for (const l of r.lights) l.visible = false;
    }
    probe.group.visible = true;
    for (const l of probe.lights) l.visible = true;
    this.current = null;
    this.currentShop = null;
    this.activeColliders = probe.colliders;
    this.activeNpcs.clear();
    const life = new InteriorLife(probe, building, this.mats, this.peds);
    this.generatedLife = life;
    const spawned = life.spawnNpcs();
    for (const [k, ped] of spawned) this.activeNpcs.set(k, ped);
    this.collision.addMany(probe.colliders);
    const shell = this.generatedShell;
    const core = this.generatedCore;
    if (shell && core) {
      this.generatedFloorPlan = groundFloorPlan(building, probe.plan, core, shell, GENERATED_INTERIOR_ORIGIN_X);
      this.generatedSpots = groundNpcSpots(building, probe.plan, GENERATED_INTERIOR_ORIGIN_X);
    }
    return {
      x: probe.plan.spawnX, y: INTERIOR_Y, z: probe.plan.spawnZ, heading: Math.PI,
      exitX: building.exitX, exitZ: building.exitZ,
      npcs: new Map(this.activeNpcs), plan: probe.plan,
      bark: life.entryBark() ?? undefined,
    };
  }

  /** Step generated interior state (container restocking, NPC bump reactions). */
  update(dt: number, px: number, pz: number): void {
    if (this.generatedLife) this.generatedLife.update(dt, px, pz);
    if (this.generatedUpper && this.generatedBuilding) {
      const seed = this.generatedBuilding.seed;
      for (const [key, npc] of this.upperNpcs) {
        if (npc.bumpCooldown > 0) npc.bumpCooldown = Math.max(0, npc.bumpCooldown - dt);
        if (npc.ped.dead) continue;
        const d = Math.hypot(npc.ped.x - px, npc.ped.z - pz);
        if (npc.ped.hurtFlash > 0.5 && npc.bumpCooldown <= 0) {
          npc.bumpCooldown = 2;
          this.upperBarks.push({ name: npc.name, text: bumpLine(npc.role, seed, 3) });
        } else if (d < 0.92 && npc.bumpCooldown <= 0) {
          npc.bumpCooldown = 6;
          npc.ped.facing = null;
          this.upperBarks.push({ name: npc.name, text: bumpLine(npc.role, seed, key.length) });
        }
      }
    }
    if (this.current) {
      for (const o of this.specialObjects()) {
        if (o.kind !== 'container' || !o.searched) continue;
        o.restockT -= dt;
        if (o.restockT <= 0) {
          o.searched = false;
          o.restockT = 0;
          o.setOpen?.(false);
        }
      }
    }
  }

  takeBark(): LifeBark | null {
    if (this.generatedLife) {
      const b = this.generatedLife.takeBark();
      if (b) return b;
    }
    return this.upperBarks.shift() ?? null;
  }

  private specialObjects(): SpecialObject[] {
    if (!this.current) return [];
    return this.rooms.get(this.current)?.objects ?? [];
  }

  private applySpecialObject(o: SpecialObject): void {
    if (o.kind === 'light') {
      if (o.lightRef) {
        o.lightRef.visible = o.on;
        o.lightRef.intensity = o.on ? (o.lightBase ?? 110) : 0;
      }
      if (o.fixtureMesh) o.fixtureMesh.material = this.mats.get(o.on ? 'lamp_on' : 'lamp_off');
    } else if (o.kind === 'tv') {
      if (o.screenMesh) o.screenMesh.material = this.mats.get(o.on ? 'neon_white' : 'window_dark');
      if (o.lightRef) {
        o.lightRef.visible = o.on;
        o.lightRef.intensity = o.on ? 7 : 0;
      }
    } else if (o.kind === 'radio') {
      if (o.ledMesh) o.ledMesh.material = this.mats.get(o.on ? 'neon_orange' : 'lamp_off');
    }
  }

  private specialPrompt(o: SpecialObject): { prompt: string; label: string; token: string } {
    if (o.kind === 'tv') return { prompt: `Turn TV ${o.on ? 'off' : 'on'}`, label: 'USE', token: o.on ? '1' : '0' };
    if (o.kind === 'radio') return { prompt: `Turn radio ${o.on ? 'off' : 'on'}`, label: 'USE', token: o.on ? '1' : '0' };
    if (o.kind === 'light') return { prompt: `Turn ceiling light ${o.on ? 'off' : 'on'}`, label: 'USE', token: o.on ? '1' : '0' };
    if (o.searched) return { prompt: `${o.label} (searched — restocking)`, label: 'USE', token: '1' };
    return { prompt: `Search ${o.label.toLowerCase()}`, label: 'USE', token: '0' };
  }

  findInteractable(px: number, pz: number): LifeInteractInfo | null {
    if (this.generatedLife) return this.generatedLife.findInteractable(px, pz);
    let best: SpecialObject | null = null;
    let bestD = Infinity;
    for (const o of this.specialObjects()) {
      const d = Math.hypot(o.x - px, o.z - pz);
      if (d <= o.radius && d < bestD) { bestD = d; best = o; }
    }
    if (!best) return null;
    const info = this.specialPrompt(best);
    return { key: `life:${best.id}:${info.token}`, id: best.id, prompt: info.prompt, label: info.label, dist: bestD };
  }

  useInteractable(id: string): LifeUseResult | null {
    if (this.generatedLife) return this.generatedLife.useInteractable(id);
    const o = this.specialObjects().find((x) => x.id === id);
    if (!o) return null;
    const kind = o.kind;
    if (kind === 'tv' || kind === 'radio' || kind === 'light') {
      o.on = !o.on;
      this.applySpecialObject(o);
      return { type: 'toggle', kind, on: o.on, label: o.label };
    }
    if (o.searched) return { type: 'empty', container: 'fridge', restock: Math.max(0, o.restockT) };
    o.searched = true;
    o.restockT = o.restockMax;
    o.rollCount++;
    o.setOpen?.(true);
    return { type: 'loot', container: 'fridge', loot: rollLoot('fridge', o.seed, o.rollCount) };
  }

  talkableNpcNear(px: number, pz: number, radius: number): { key: string; name: string; dist: number } | null {
    if (this.generatedLife) return this.generatedLife.talkableNpcNear(px, pz, radius);
    let best: { key: string; name: string; dist: number } | null = null;
    for (const [key, npc] of this.upperNpcs) {
      if (npc.ped.dead) continue;
      const d = Math.hypot(npc.ped.x - px, npc.ped.z - pz);
      if (d <= radius && (!best || d < best.dist)) best = { key, name: npc.name, dist: d };
    }
    return best;
  }

  npcLine(key: string): { name: string; text: string } | null {
    if (this.generatedLife) return this.generatedLife.npcLine(key);
    const npc = this.upperNpcs.get(key);
    if (!npc || npc.lines.length === 0) return null;
    const text = npc.lines[npc.lineIndex % npc.lines.length];
    npc.lineIndex++;
    return { name: npc.name, text };
  }

  generatedNpcEntries(): Array<{ key: string; name: string; role: string; x: number; z: number; dead: boolean }> {
    if (this.generatedLife) return this.generatedLife.npcEntries;
    const out: Array<{ key: string; name: string; role: string; x: number; z: number; dead: boolean }> = [];
    for (const [key, npc] of this.upperNpcs) {
      out.push({ key, name: npc.name, role: npc.role, x: npc.ped.x, z: npc.ped.z, dead: npc.ped.dead });
    }
    return out;
  }

  generatedBedMarker(): { x: number; z: number; safehouse: boolean } | null {
    return this.generatedLife ? this.generatedLife.bedMarker() : null;
  }

  generatedLifeDebug(): Record<string, unknown> | null {
    return this.generatedLife ? this.generatedLife.debugState() : null;
  }

  enterShop(shop: ShopSite): EnterResult {
    if (this.current || this.currentShop || this.generatedBuilding) this.leave();
    this.current = null;
    this.currentShop = shop;
    this.group.visible = true;
    const room = this.buildShopRoom(shop);
    this.shopRoom = room;
    this.group.add(room.group);
    this.activeColliders = room.colliders;
    this.collision.addMany(room.colliders);
    this.activeNpcs.clear();
    const keeper = this.peds.spawnNpc(SHOP_ORIGIN_X, -2.65, 0, keeperLook(shop.type, shop.seed), {
      name: shop.keeperName, fixedY: INTERIOR_Y, indoor: true, facing: null, dialogue: [],
    });
    this.activeNpcs.set('keeper', keeper);
    return {
      x: SHOP_ORIGIN_X, y: INTERIOR_Y, z: 2.4, heading: Math.PI,
      exitX: SHOP_ORIGIN_X, exitZ: 5.6,
      npcs: new Map(this.activeNpcs),
    };
  }

  leave(): void {
    if (!this.current && !this.currentShop && !this.generatedBuilding && !this.shopRoom) return;
    this.collision.removeMany(this.activeColliders);
    this.activeColliders = [];
    for (const ped of this.activeNpcs.values()) {
      if (this.peds.peds.includes(ped)) this.peds.remove(ped);
    }
    this.activeNpcs.clear();
    for (const r of this.rooms.values()) {
      r.group.visible = false;
      for (const l of r.lights) l.visible = false;
    }
    this.disposeGenerated();
    if (this.shopRoom) {
      this.group.remove(this.shopRoom.group);
      disposeGroup(this.shopRoom.group);
      this.shopRoom = null;
    }
    this.group.visible = false;
    this.current = null;
    this.currentShop = null;
  }

  npc(key: string): Ped | null {
    return this.activeNpcs.get(key) ?? null;
  }

  originX(id: InteriorId): number { return INTERIORS[id].originX; }
}
