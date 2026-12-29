// Enterable interior hub: safehouse, Ironworks Armory, both diners, Calloway Auto and the 3rd Precinct.
// Interiors live in a separate "floor" at y = INTERIOR_Y, far above the streamed world.
import * as THREE from 'three';
import type { AABB, CollisionWorld } from '../world/collision';
import type { GameMaterials } from '../world/materials';
import { NAMED_LOOKS, type Look } from './characters';
import type { Ped, PedManager } from './pedestrians';

export const INTERIOR_Y = 700;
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
}

export class InteriorManager {
  /** 3D root; not added to the world scene because interiors are drawn separately. */
  readonly group = new THREE.Group();
  current: InteriorId | null = null;
  private rooms = new Map<InteriorId, { group: THREE.Group; lights: THREE.PointLight[]; colliders: AABB[]; npcs: NpcDef[] }>();
  private activeColliders: AABB[] = [];
  private activeNpcs = new Map<string, Ped>();
  private dummyPointLight: THREE.PointLight;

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
    const fill = new THREE.AmbientLight(0xffe4c8, 1.35);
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
    for (const lx of [-4.6, 4.6]) {
      const l = new THREE.PointLight(0xffdfb4, 120, 22, 1.6);
      l.position.set(def.originX + lx, INTERIOR_Y + 3.1, 0.5);
      g.add(l);
      lights.push(l);
      // Ceiling fixtures
      this.mesh(g, 'lamp_on', 1.6, 0.08, 0.5, lx, H - 0.04, 0.5);
    }

    // Shared: window panels with warm city view on the north wall
    for (const wx of [-6.0, 6.0]) {
      this.mesh(g, 'glass_dark', 2.6, 1.6, 0.08, wx, 1.9, -HD + 0.08);
      this.mesh(g, 'wood_dark', 2.8, 0.1, 0.14, wx, 1.06, -HD + 0.1);
      this.mesh(g, 'wood_dark', 2.8, 0.1, 0.14, wx, 2.74, -HD + 0.1);
      this.mesh(g, 'wood_dark', 0.08, 1.7, 0.14, wx, 1.9, -HD + 0.1);
    }

    // --- Per-interior furnishing ------------------------------------------------
    if (id === 'safehouse') this.furnishSafehouse(g, addBox);
    else if (id === 'armory') this.furnishArmory(g, addBox);
    else if (id === 'dinerHarbor') this.furnishDiner(g, addBox, def, true);
    else if (id === 'dinerRustwater') this.furnishDiner(g, addBox, def, false);
    else if (id === 'garage') this.furnishGarage(g, addBox);
    else if (id === 'precinct') this.furnishPrecinct(g, addBox, def);

    g.visible = false;
    this.group.add(g);
    this.rooms.set(id, { group: g, lights, colliders, npcs: def.npcs });
  }

  private furnishSafehouse(g: THREE.Group, addBox: (cx: number, cz: number, w: number, d: number) => void): void {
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
    this.mesh(g, 'window_dark', 1.9, 1.05, 0.04, 6.7, 1.45, -2.52);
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

  private furnishGarage(g: THREE.Group, addBox: (cx: number, cz: number, w: number, d: number) => void): void {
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
    this.mesh(g, 'dark_metal', 0.5, 0.3, 0.25, 2.9, 1.05, -2.6);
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

  // --- Runtime ----------------------------------------------------------------

  isInside(): boolean { return this.current !== null; }
  currentTitle(): string { return this.current ? INTERIORS[this.current].title : ''; }

  enter(id: InteriorId): EnterResult {
    if (this.current) this.leave();
    const room = this.rooms.get(id)!;
    const def = INTERIORS[id];
    this.current = id;
    this.group.visible = true;
    for (const [rid, r] of this.rooms) {
      const on = rid === id;
      r.group.visible = on;
      for (const l of r.lights) l.visible = on;
    }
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

  leave(): void {
    if (!this.current) return;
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
    this.group.visible = false;
    this.current = null;
  }

  npc(key: string): Ped | null {
    return this.activeNpcs.get(key) ?? null;
  }

  originX(id: InteriorId): number { return INTERIORS[id].originX; }
}
