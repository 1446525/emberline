// Geometry builder for upper floors, the storage level and the rooftop of generated buildings.
// Every floor is built on demand into the reusable interior slot and disposed when the player changes floor.
import * as THREE from 'three';
import type { AABB } from '../world/collision';
import type { BuildingRecord } from '../world/buildings';
import type { GameMaterials } from '../world/materials';
import { signMat } from '../world/signs';
import {
  generateUpperFloorLayout,
  upperFloorPlan,
  type FloorPlan,
  type InteriorShell,
  type UpperFloorLayout,
  type UpperFloorFurniture,
  type VerticalCore,
} from '../world/floorMetadata';
import { buildVerticalCoreGroup } from './verticalCore';

export interface UpperFloorBuild {
  group: THREE.Group;
  colliders: AABB[];
  lights: THREE.PointLight[];
  ambient: THREE.AmbientLight;
  layout: UpperFloorLayout;
  coreWalls: Array<{ minX: number; maxX: number; minZ: number; maxZ: number }>;
  plan: FloorPlan;
}

let skylineMaterial: THREE.MeshBasicMaterial | null = null;
function skylineMat(): THREE.MeshBasicMaterial {
  if (skylineMaterial) return skylineMaterial;
  const c = document.createElement('canvas');
  c.width = 256; c.height = 128;
  const ctx = c.getContext('2d')!;
  const g = ctx.createLinearGradient(0, 0, 0, 128);
  g.addColorStop(0, '#1a2942');
  g.addColorStop(0.52, '#d4865c');
  g.addColorStop(1, '#2a2028');
  ctx.fillStyle = g;
  ctx.fillRect(0, 0, 256, 128);
  for (let i = 0; i < 24; i++) {
    const bw = 7 + ((i * 37) % 13);
    const bh = 22 + ((i * 53) % 62);
    ctx.fillStyle = i % 3 === 0 ? '#101722' : '#172130';
    ctx.fillRect(i * 11 - 2, 128 - bh, bw, bh);
    ctx.fillStyle = 'rgba(255,216,138,0.75)';
    for (let k = 0; k < 5; k++) {
      if ((i * 7 + k * 3) % 2 === 0) ctx.fillRect(i * 11 + 1 + (k % 2) * 4, 128 - bh + 6 + Math.floor(k / 2) * 9, 2, 3);
    }
  }
  const tex = new THREE.CanvasTexture(c);
  tex.colorSpace = THREE.SRGBColorSpace;
  tex.anisotropy = 4;
  tex.needsUpdate = true;
  skylineMaterial = new THREE.MeshBasicMaterial({ map: tex, toneMapped: false, side: THREE.DoubleSide });
  skylineMaterial.name = 'interior_skyline';
  return skylineMaterial;
}

export function buildUpperFloorInterior(
  building: BuildingRecord,
  floor: number,
  shell: InteriorShell,
  core: VerticalCore,
  mats: GameMaterials,
  originX: number,
  baseY = 700,
): UpperFloorBuild {
  const layout = generateUpperFloorLayout(building, floor, shell, core);
  const group = new THREE.Group();
  group.name = `upper_floor_${building.key}_${floor}`;
  group.position.set(originX, baseY, 0);
  const colliders: AABB[] = [];
  const lights: THREE.PointLight[] = [];
  const hw = layout.halfW, hd = layout.halfD, H = layout.height;
  const wallMat = mats.get(layout.wallStyle);
  const trimMat = mats.get(layout.trimMat);

  const matOf = (key: string | THREE.Material): THREE.Material => (typeof key === 'string' ? mats.get(key) : key);
  const addMesh = (m: string | THREE.Material, w: number, h: number, d: number, x: number, y: number, z: number, ry = 0): THREE.Mesh => {
    const mesh = new THREE.Mesh(new THREE.BoxGeometry(w, h, d), matOf(m));
    mesh.position.set(x, y, z);
    if (ry) mesh.rotation.y = ry;
    group.add(mesh);
    return mesh;
  };
  const addCollider = (minX: number, maxX: number, minZ: number, maxZ: number, kind = 'interior'): void => {
    colliders.push({
      minX: originX + minX, maxX: originX + maxX, minZ, maxZ,
      minY: baseY - 0.5, maxY: baseY + Math.max(3.4, H + 0.2), kind,
    });
  };
  const addLocalBox = (minX: number, maxX: number, minZ: number, maxZ: number, kind = 'interior'): void => {
    addCollider(minX, maxX, minZ, maxZ, kind);
  };

  const addFurniture = (f: UpperFloorFurniture): void => {
    const fg = new THREE.Group();
    fg.position.set(f.x, 0, f.z);
    fg.rotation.y = f.ry;
    group.add(fg);
    const box = (m: string | THREE.Material, w: number, h: number, d: number, x = 0, y = 0, z = 0): THREE.Mesh => {
      const mesh = new THREE.Mesh(new THREE.BoxGeometry(w, h, d), matOf(m));
      mesh.position.set(x, y, z);
      fg.add(mesh);
      return mesh;
    };
    const w = f.w, d = f.d, h = f.h;
    switch (f.kind) {
      case 'bed': {
        box('wood_dark', w, 0.34, d, 0, 0.17, 0);
        box('fabric_white', w - 0.12, 0.22, d - 0.12, 0, 0.48, 0);
        box('fabric_blue', w * 0.56, 0.08, d - 0.14, -w * 0.16, 0.62, 0);
        box('white_trim', 0.46, 0.13, d * 0.56, w * 0.34, 0.65, 0);
        box('wood_dark', w, 0.85, 0.12, 0, 0.52, -d / 2);
        break;
      }
      case 'sofa': {
        box('fabric_grey', w * 0.92, 0.38, d * 0.92, 0, 0.19, 0);
        box('fabric_grey', w, 0.62, 0.22, 0, 0.55, -d / 2 + 0.11);
        box('fabric_grey', 0.2, 0.5, d, -w / 2 + 0.1, 0.35, 0);
        box('fabric_grey', 0.2, 0.5, d, w / 2 - 0.1, 0.35, 0);
        break;
      }
      case 'table': {
        box('wood_light', w, 0.07, d, 0, 0.76, 0);
        box('dark_metal', 0.1, 0.72, 0.1, -w / 2 + 0.12, 0.36, -d / 2 + 0.12);
        box('dark_metal', 0.1, 0.72, 0.1, w / 2 - 0.12, 0.36, -d / 2 + 0.12);
        box('dark_metal', 0.1, 0.72, 0.1, -w / 2 + 0.12, 0.36, d / 2 - 0.12);
        box('dark_metal', 0.1, 0.72, 0.1, w / 2 - 0.12, 0.36, d / 2 - 0.12);
        break;
      }
      case 'kitchen': {
        box('wood_light', w, 0.9, d, 0, 0.45, 0);
        box('white_trim', w + 0.08, 0.09, d + 0.08, 0, 0.95, 0);
        box('black_metal', Math.min(0.75, w * 0.3), 0.05, d * 0.62, -w * 0.22, 1.0, 0);
        box('chrome', Math.min(0.55, w * 0.24), 0.06, d * 0.55, w * 0.22, 1.0, 0);
        box('dark_metal', 0.05, 0.32, 0.05, w * 0.22, 1.12, d * 0.2);
        break;
      }
      case 'fridge': {
        box('galvanized', w, 1.9, d, 0, 0.95, 0);
        box('chrome', 0.05, 0.5, 0.06, w * 0.28, 1.15, d / 2 + 0.02);
        box('dark_metal', w * 0.8, 0.04, 0.04, 0, 1.32, d / 2 + 0.03);
        break;
      }
      case 'tv': {
        box('wood_dark', w, 0.42, d * 0.8, 0, 0.21, 0);
        box('black_metal', w * 0.92, h * 0.62, 0.08, 0, 0.42 + h * 0.31, -d * 0.1);
        box('window_dark', w * 0.82, h * 0.5, 0.04, 0, 0.42 + h * 0.31, -d * 0.1 + 0.05);
        break;
      }
      case 'shelf': {
        box('wood_dark', w, h, d, 0, h / 2, 0);
        for (let s = 0; s < 4; s++) {
          box('wood_light', w - 0.1, 0.05, d + 0.02, 0, 0.36 + s * (h - 0.55) / 3, 0.01);
          for (let b = 0; b < 4; b++) {
            const col = ['fabric_red', 'fabric_teal', 'fabric_orange', 'fabric_blue', 'fabric_khaki'][(s + b) % 5];
            box(col, 0.14, 0.3, 0.26, -w / 2 + 0.18 + b * (w - 0.36) / 3, 0.56 + s * (h - 0.55) / 3, 0.04);
          }
        }
        break;
      }
      case 'desk': {
        box('wood_dark', w, 0.07, 0.78, 0, 0.75, -0.18);
        box('dark_metal', w * 0.78, 0.7, 0.68, 0, 0.36, -0.18);
        box('black_metal', 0.62, 0.36, 0.08, 0, 1.05, -0.45);
        box('glass_dark', 0.54, 0.28, 0.05, 0, 1.06, -0.39);
        box('black_metal', 0.46, 0.07, 0.46, 0, 0.45, 0.42);
        box('dark_metal', 0.08, 0.45, 0.08, 0, 0.22, 0.42);
        box('dark_metal', 0.46, 0.46, 0.08, 0, 0.7, 0.62);
        break;
      }
      case 'meetingTable': {
        box('wood_dark', w, 0.08, d * 0.6, 0, 0.76, 0);
        box('dark_metal', 0.14, 0.72, 0.14, -w * 0.32, 0.36, 0);
        box('dark_metal', 0.14, 0.72, 0.14, w * 0.32, 0.36, 0);
        for (const sx of [-0.32, 0, 0.32]) {
          for (const sz of [-1, 1]) {
            box('fabric_dark', 0.42, 0.08, 0.42, sx * w, 0.45, sz * d * 0.34);
            box('fabric_dark', 0.42, 0.42, 0.07, sx * w, 0.68, sz * (d * 0.34 + 0.18));
          }
        }
        break;
      }
      case 'cabinet': {
        box('galvanized', w, h, d, 0, h / 2, 0);
        const drawers = Math.max(1, Math.floor(h / 0.55));
        for (let i = 0; i < drawers; i++) {
          box('dark_metal', w * 0.55, 0.05, 0.04, 0, 0.32 + i * (h - 0.35) / drawers, d / 2 + 0.02);
        }
        break;
      }
      case 'rack': {
        box('dark_metal', 0.1, h, 0.1, -w / 2 + 0.08, h / 2, -d / 2 + 0.08);
        box('dark_metal', 0.1, h, 0.1, w / 2 - 0.08, h / 2, -d / 2 + 0.08);
        box('dark_metal', 0.1, h, 0.1, -w / 2 + 0.08, h / 2, d / 2 - 0.08);
        box('dark_metal', 0.1, h, 0.1, w / 2 - 0.08, h / 2, d / 2 - 0.08);
        for (let level = 0; level < 3; level++) {
          const y = 0.25 + level * (h - 0.5) / 3;
          box('galvanized', w, 0.09, d, 0, y, 0);
          for (let b = 0; b < 3; b++) {
            const col = ['container_blue', 'container_red', 'container_orange', 'container_teal', 'wood_light'][(level * 2 + b) % 5];
            box(col, w * 0.24, 0.42, d * 0.7, -w * 0.28 + b * w * 0.28, y + 0.28, 0);
          }
        }
        break;
      }
      case 'crate': {
        box('wood', w, h, d, 0, h / 2, 0);
        box('wood_dark', w * 0.94, 0.06, d * 0.94, 0, h * 0.76, 0);
        box('wood_dark', w * 0.94, 0.06, d * 0.94, 0, h * 0.26, 0);
        break;
      }
      case 'plant': {
        const pot = new THREE.Mesh(new THREE.CylinderGeometry(0.2 * (w / 0.55), 0.16 * (w / 0.55), 0.34, 9), mats.get('adobe'));
        pot.position.set(0, 0.17, 0);
        fg.add(pot);
        box('shrub', 0.46, 0.55, 0.46, 0, 0.62, 0);
        box('leaf_broad_a', 0.3, 0.4, 0.3, 0.12, 0.95, -0.06);
        break;
      }
      case 'watercooler': {
        box('white_trim', w, 0.95, d, 0, 0.48, 0);
        box('container_blue', w * 0.68, 0.42, d * 0.68, 0, 1.16, 0);
        break;
      }
      case 'ac': {
        box('galvanized', w, h, d, 0, h / 2, 0);
        box('dark_metal', w * 0.78, 0.1, d * 0.78, 0, h + 0.04, 0);
        box('black_metal', w * 0.44, 0.05, d * 0.44, 0, h + 0.1, 0);
        for (let k = 0; k < 4; k++) box('dark_metal', w * 0.68, 0.04, 0.04, 0, 0.25 + k * 0.2, d / 2 + 0.02);
        break;
      }
      case 'vent': {
        const pipe = new THREE.Mesh(new THREE.CylinderGeometry(0.28, 0.32, h, 10), mats.get('galvanized'));
        pipe.position.set(0, h / 2, 0);
        fg.add(pipe);
        const cap = new THREE.Mesh(new THREE.CylinderGeometry(0.42, 0.42, 0.12, 10), mats.get('dark_metal'));
        cap.position.set(0, h + 0.04, 0);
        fg.add(cap);
        break;
      }
      default:
        box('wood', w, h, d, 0, h / 2, 0);
    }
  };

  const addWindow = (side: 'back' | 'left' | 'right' | 'front', along: number, ww: number, wh: number, sill: number): void => {
    const cy = sill + wh / 2;
    const frameMat = 'wood_dark';
    const pane = new THREE.Mesh(new THREE.PlaneGeometry(ww, wh), skylineMat());
    if (side === 'back') {
      pane.position.set(along, cy, -hd + 0.17);
      group.add(pane);
      addMesh(frameMat, ww + 0.22, 0.1, 0.14, along, sill - 0.04, -hd + 0.2);
      addMesh(frameMat, ww + 0.22, 0.1, 0.14, along, sill + wh + 0.04, -hd + 0.2);
      addMesh(frameMat, 0.09, wh + 0.18, 0.14, along, cy, -hd + 0.2);
    } else if (side === 'front') {
      pane.position.set(along, cy, hd - 0.17);
      pane.rotation.y = Math.PI;
      group.add(pane);
      addMesh(frameMat, ww + 0.22, 0.1, 0.14, along, sill - 0.04, hd - 0.2);
      addMesh(frameMat, ww + 0.22, 0.1, 0.14, along, sill + wh + 0.04, hd - 0.2);
      addMesh(frameMat, 0.09, wh + 0.18, 0.14, along, cy, hd - 0.2);
    } else if (side === 'left') {
      pane.position.set(-hw + 0.17, cy, along);
      pane.rotation.y = Math.PI / 2;
      group.add(pane);
      addMesh(frameMat, 0.14, 0.1, ww + 0.22, -hw + 0.2, sill - 0.04, along);
      addMesh(frameMat, 0.14, 0.1, ww + 0.22, -hw + 0.2, sill + wh + 0.04, along);
      addMesh(frameMat, 0.14, wh + 0.18, 0.09, -hw + 0.2, cy, along);
    } else {
      pane.position.set(hw - 0.17, cy, along);
      pane.rotation.y = -Math.PI / 2;
      group.add(pane);
      addMesh(frameMat, 0.14, 0.1, ww + 0.22, hw - 0.2, sill - 0.04, along);
      addMesh(frameMat, 0.14, 0.1, ww + 0.22, hw - 0.2, sill + wh + 0.04, along);
      addMesh(frameMat, 0.14, wh + 0.18, 0.09, hw - 0.2, cy, along);
    }
  };

  const addRoofDoorVisual = (z: number, facing: number): void => {
    const doorMat = mats.get('dark_metal');
    const door = new THREE.Mesh(new THREE.BoxGeometry(1.5, 2.2, 0.12), doorMat);
    door.position.set(0, 1.1, z);
    group.add(door);
    addMesh('wood_dark', 0.14, 2.35, 0.16, -0.82, 1.17, z + facing * 0.02);
    addMesh('wood_dark', 0.14, 2.35, 0.16, 0.82, 1.17, z + facing * 0.02);
    addMesh('wood_dark', 1.78, 0.14, 0.16, 0, 2.3, z + facing * 0.02);
    addMesh('chrome', 0.07, 0.3, 0.07, 0.5, 1.2, z + facing * 0.1);
    const sign = new THREE.Mesh(new THREE.PlaneGeometry(1.35, 0.3), signMat('ROOF ACCESS', { accent: '#ffb347' }));
    sign.position.set(0, 2.62, z + facing * 0.11);
    if (facing < 0) sign.rotation.y = Math.PI;
    group.add(sign);
  };

  if (layout.isRoof) {
    // Open rooftop with a parapet, roof plant and a skyline backdrop.
    addMesh('concrete_dark', layout.width + 0.6, 0.3, layout.depth + 0.6, 0, -0.15, 0);
    const parapetH = 1.15;
    const pt = 0.3;
    addMesh('concrete', layout.width + 0.6, parapetH, pt, 0, parapetH / 2, -hd - pt / 2);
    addMesh('concrete', layout.width + 0.6, parapetH, pt, 0, parapetH / 2, hd + pt / 2);
    addMesh('concrete', pt, parapetH, layout.depth + 0.6, -hw - pt / 2, parapetH / 2, 0);
    addMesh('concrete', pt, parapetH, layout.depth + 0.6, hw + pt / 2, parapetH / 2, 0);
    addLocalBox(-hw - 0.5, hw + 0.5, -hd - 0.5, -hd + 0.05, 'interior');
    addLocalBox(-hw - 0.5, hw + 0.5, hd - 0.05, hd + 0.5, 'interior');
    addLocalBox(-hw - 0.5, -hw + 0.05, -hd - 0.5, hd + 0.5, 'interior');
    addLocalBox(hw - 0.05, hw + 0.5, -hd - 0.5, hd + 0.5, 'interior');
    addRoofDoorVisual(-hd + 0.18, 1);
    // Skyline backdrop panels around the roof give a view over Port Caligo.
    const sky = skylineMat();
    const planeH = 7.2;
    const mkSky = (w: number, x: number, z: number, ry: number): void => {
      const p = new THREE.Mesh(new THREE.PlaneGeometry(w, planeH), sky);
      p.position.set(x, 2.1, z);
      p.rotation.y = ry;
      group.add(p);
    };
    mkSky(layout.width + 2, 0, -hd - 0.75, 0);
    mkSky(layout.width + 2, 0, hd + 0.75, Math.PI);
    mkSky(layout.depth + 2, -hw - 0.75, 0, Math.PI / 2);
    mkSky(layout.depth + 2, hw + 0.75, 0, -Math.PI / 2);
  } else {
    // Enclosed upper floor shell.
    addMesh(layout.floorMat, layout.width + 0.6, 0.3, layout.depth + 0.6, 0, -0.15, 0);
    addMesh(layout.ceilMat, layout.width + 0.6, 0.25, layout.depth + 0.6, 0, H + 0.12, 0);
    const wallT = 0.3;
    addMesh(wallMat, layout.width + wallT * 2, H, wallT, 0, H / 2, -hd - wallT / 2);
    addMesh(wallMat, layout.width + wallT * 2, H, wallT, 0, H / 2, hd + wallT / 2);
    addMesh(wallMat, wallT, H, layout.depth + wallT * 2, -hw - wallT / 2, H / 2, 0);
    addMesh(wallMat, wallT, H, layout.depth + wallT * 2, hw + wallT / 2, H / 2, 0);
    addLocalBox(-hw - 0.45, hw + 0.45, -hd - 0.45, -hd + 0.05);
    addLocalBox(-hw - 0.45, hw + 0.45, hd - 0.05, hd + 0.45);
    addLocalBox(-hw - 0.45, -hw + 0.05, -hd - 0.45, hd + 0.45);
    addLocalBox(hw - 0.05, hw + 0.45, -hd - 0.45, hd + 0.45);
    // Baseboards and trim.
    addMesh(trimMat, layout.width, 0.14, 0.08, 0, 0.07, -hd + 0.05);
    addMesh('wood_dark', 0.08, 0.14, layout.depth, -hw + 0.05, 0.07, 0);
    addMesh('wood_dark', 0.08, 0.14, layout.depth, hw - 0.05, 0.07, 0);
    // Interior partitions.
    for (const w of layout.walls) {
      addMesh(wallMat, w.maxX - w.minX, H, w.maxZ - w.minZ, (w.minX + w.maxX) / 2, H / 2, (w.minZ + w.maxZ) / 2);
    }
    if (layout.roofDoor) addRoofDoorVisual(-hd + 0.18, 1);
  }

  // Core geometry (stairs or elevator alcove) shared by every indoor floor.
  let coreWalls: Array<{ minX: number; maxX: number; minZ: number; maxZ: number }> = [];
  const coreBuilt = layout.isRoof || core.type === 'none' ? null : buildVerticalCoreGroup({ core, mats, wallMat, originX, baseY, height: layout.isRoof ? 2.6 : H, floor });
  if (coreBuilt) {
    // The core helper places its group in local room coordinates; nest it inside the floor group.
    group.add(coreBuilt.group);
    for (const c of coreBuilt.colliders) colliders.push(c);
    coreWalls = coreBuilt.planWalls;
  }

  // Interior solids (partitions + furniture) from the layout.
  for (const c of layout.colliders) {
    addLocalBox(c.minX, c.maxX, c.minZ, c.maxZ, c.kind);
  }
  for (const f of layout.furniture) addFurniture(f);
  for (const w of layout.windows) addWindow(w.side, w.along, w.w, w.h, w.sill);

  // Lights.
  for (const l of layout.lights) {
    if (!layout.isRoof) addMesh('lamp_on', 1.35, 0.07, 0.4, l.x, H - 0.04, l.z);
    const light = new THREE.PointLight(l.color, l.intensity, Math.max(16, Math.max(layout.width, layout.depth) * 1.35), 1.5);
    light.position.set(l.x, layout.isRoof ? 2.8 : H - 0.35, l.z);
    group.add(light);
    lights.push(light);
  }
  const ambient = new THREE.AmbientLight(0xffe4c8, layout.isRoof ? 1.25 : 0.95);
  group.add(ambient);

  const plan = upperFloorPlan(building, floor, layout, coreWalls, originX);
  if (coreBuilt) {
    for (const f of coreBuilt.planFixtures) {
      plan.fixtures.push({ minX: originX + f.minX, maxX: originX + f.maxX, minZ: f.minZ, maxZ: f.maxZ, kind: f.kind });
    }
  }
  return { group, colliders, lights, ambient, layout, coreWalls, plan };
}
