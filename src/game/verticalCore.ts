// Geometry for the shared vertical-access core (stairwell or elevator lobby) that
// appears in the same place on every storey of a generated building.
import * as THREE from 'three';
import type { AABB } from '../world/collision';
import type { GameMaterials } from '../world/materials';
import { neonMat, signMat } from '../world/signs';
import type { VerticalCore } from '../world/floorMetadata';

export interface VerticalCoreBuild {
  group: THREE.Group;
  colliders: AABB[];
  planWalls: Array<{ minX: number; maxX: number; minZ: number; maxZ: number }>;
  planFixtures: Array<{ minX: number; maxX: number; minZ: number; maxZ: number; kind: string }>;
}

export interface VerticalCoreParams {
  core: VerticalCore;
  mats: GameMaterials;
  wallMat: THREE.Material;
  originX: number;
  baseY: number;
  height: number;
  floor: number;
}

export function buildVerticalCoreGroup(params: VerticalCoreParams): VerticalCoreBuild | null {
  const { core, mats, wallMat, originX, baseY, height } = params;
  if (core.type === 'none') return null;
  const group = new THREE.Group();
  group.name = `vertical_core_${core.type}`;
  const colliders: AABB[] = [];
  const planWalls: Array<{ minX: number; maxX: number; minZ: number; maxZ: number }> = [];
  const planFixtures: Array<{ minX: number; maxX: number; minZ: number; maxZ: number; kind: string }> = [];

  const mat = (key: string | THREE.Material): THREE.Material => (typeof key === 'string' ? mats.get(key) : key);
  const addMesh = (m: string | THREE.Material, w: number, h: number, d: number, x: number, y: number, z: number, ry = 0): THREE.Mesh => {
    const mesh = new THREE.Mesh(new THREE.BoxGeometry(w, h, d), mat(m));
    mesh.position.set(x, y, z);
    if (ry) mesh.rotation.y = ry;
    group.add(mesh);
    return mesh;
  };
  const addColliderLocal = (minX: number, maxX: number, minZ: number, maxZ: number, kind = 'interior'): void => {
    colliders.push({
      minX: originX + minX, maxX: originX + maxX, minZ, maxZ,
      minY: baseY - 0.5, maxY: baseY + height + 0.2, kind,
    });
  };
  const addWall = (cx: number, cz: number, w: number, d: number): void => {
    const H = height;
    addMesh(wallMat, w, H, d, cx, H / 2, cz);
    const r = { minX: cx - w / 2, maxX: cx + w / 2, minZ: cz - d / 2, maxZ: cz + d / 2 };
    planWalls.push(r);
    addColliderLocal(r.minX, r.maxX, r.minZ, r.maxZ);
  };

  const wallT = 0.16;
  const gap = 1.14;
  const coreW = core.maxX - core.minX;
  const coreD = core.maxZ - core.minZ;
  const cx = (core.minX + core.maxX) / 2;
  const zc = core.zCenter;
  // Short walls closing the alcove on the north and south sides.
  addWall(cx, core.minZ, coreW, wallT);
  addWall(cx, core.maxZ, coreW, wallT);
  // Wall facing the room with a doorway gap centred on the landing.
  const segN0 = core.minZ, segN1 = zc - gap / 2;
  if (segN1 - segN0 > 0.06) addWall(core.faceX, (segN0 + segN1) / 2, wallT, segN1 - segN0);
  const segS0 = zc + gap / 2, segS1 = core.maxZ;
  if (segS1 - segS0 > 0.06) addWall(core.faceX, (segS0 + segS1) / 2, wallT, segS1 - segS0);

  const outDir = -core.side;
  const signY = Math.min(height - 0.32, 2.62);

  if (core.type === 'stairs') {
    const flightW = Math.max(0.6, coreW - 0.5);
    const zSouth = core.maxZ - 0.26;
    const zNorth = core.minZ + 0.26;
    const len = Math.max(0.6, zSouth - zNorth);
    const steps = 8;
    const dz = len / steps;
    const stepH = Math.min(0.18, (height - 0.4) / (steps * 2.4));
    for (let i = 0; i < steps; i++) {
      const z = zSouth - (i + 0.5) * dz;
      const y = 0.09 + i * stepH;
      addMesh(i % 2 === 0 ? 'concrete_dark' : 'concrete', flightW, 0.14, dz + 0.02, cx, y, z);
    }
    // Handrail along the room side of the flight.
    const railX = outDir > 0 ? core.maxX - 0.26 : core.minX + 0.26;
    addMesh('dark_metal', 0.06, 0.06, len * 0.9, railX, Math.min(height - 0.25, 1.55), (zNorth + zSouth) / 2);
    addMesh('dark_metal', 0.06, 1.1, 0.06, railX, 0.8, zSouth - 0.15);
    addMesh('dark_metal', 0.06, 1.1, 0.06, railX, 0.8, zNorth + 0.15);
    addColliderLocal(core.minX + 0.2, core.maxX - 0.2, core.minZ + 0.22, core.maxZ - 0.22, 'stairs');
    const sign = new THREE.Mesh(new THREE.PlaneGeometry(1.25, 0.3), signMat('STAIRS', { accent: '#ffb347' }));
    sign.position.set(core.faceX + outDir * (wallT / 2 + 0.02), signY, zc);
    sign.rotation.y = outDir * Math.PI / 2;
    group.add(sign);
  } else {
    // Elevator doors on the outer side-wall inside the alcove plus a lit call panel.
    const doorX = core.side < 0 ? core.minX + 0.08 : core.maxX - 0.08;
    addMesh('dark_metal', 0.1, 2.5, 1.42, doorX - outDir * 0.02, 1.25, zc);
    addMesh('galvanized', 0.08, 2.3, 0.56, doorX + outDir * 0.035, 1.15, zc - 0.3);
    addMesh('galvanized', 0.08, 2.3, 0.56, doorX + outDir * 0.035, 1.15, zc + 0.3);
    addMesh('dark_metal', 0.1, 2.36, 0.04, doorX + outDir * 0.03, 1.15, zc);
    const panelZ = zc + (coreD * 0.5 - 0.32);
    addMesh('black_metal', 0.12, 0.42, 0.26, doorX + outDir * 0.06, 1.32, panelZ);
    addMesh(neonMat('#4bd6c8'), 0.05, 0.12, 0.1, doorX + outDir * 0.13, 1.44, panelZ);
    addMesh('chrome', 0.04, 0.05, 0.12, doorX + outDir * 0.13, 1.27, panelZ);
    // Floor indicator strip above the doors.
    addMesh(neonMat('#ffb347'), 0.05, 0.08, 1.1, doorX + outDir * 0.04, 2.68, zc);
    const sign = new THREE.Mesh(new THREE.PlaneGeometry(1.25, 0.3), signMat('ELEVATOR', { accent: '#4bd6c8' }));
    sign.position.set(core.faceX + outDir * (wallT / 2 + 0.02), signY, zc);
    sign.rotation.y = outDir * Math.PI / 2;
    group.add(sign);
  }

  planFixtures.push({
    minX: core.minX, maxX: core.maxX, minZ: core.minZ, maxZ: core.maxZ,
    kind: core.type === 'stairs' ? 'stairs' : 'elevator',
  });
  return { group, colliders, planWalls, planFixtures };
}
