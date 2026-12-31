// Procedural vehicle models: detailed multi-material high LOD and merged vertex-colour low LOD.
import * as THREE from 'three';
import { VEHICLE_SPECS, type VehicleSpec } from '../config';
import { mergeGeoms, boxBase, setVertexColor, nonIndexed, rboxC, loftFrustumGeo, roundedBoxGeo, latheGeo, torusGeo } from '../world/geometry';
import type { GameMaterials } from '../world/materials';

class VM {
  private list: Array<{ mat: THREE.Material; geoms: THREE.BufferGeometry[] }> = [];
  constructor(private mats: GameMaterials) {}
  add(mat: THREE.Material, geom: THREE.BufferGeometry): void {
    let e = this.list.find((x) => x.mat === mat);
    if (!e) { e = { mat, geoms: [] }; this.list.push(e); }
    e.geoms.push(nonIndexed(geom));
  }
  addKey(key: string, geom: THREE.BufferGeometry): void { this.add(this.mats.get(key), geom); }
  flush(group: THREE.Group, castShadow: boolean): void {
    for (const e of this.list) {
      const merged = mergeGeoms(e.geoms);
      if (!merged) continue;
      const mesh = new THREE.Mesh(merged, e.mat);
      mesh.castShadow = castShadow;
      mesh.receiveShadow = false;
      group.add(mesh);
    }
    this.list = [];
  }
}

export interface WheelRef {
  steer: THREE.Group;
  spin: THREE.Group;
  front: boolean;
  radius: number;
}

export interface VehicleVisual {
  group: THREE.Group;
  low: THREE.Group | null;
  wheels: WheelRef[];
  sirenRed: THREE.Mesh[];
  sirenBlue: THREE.Mesh[];
  sirenAmber: THREE.Mesh[];
  setLod(high: boolean): void;
  dispose(): void;
}

function colorMat(mats: GameMaterials, hex: string): THREE.Material {
  return mats.vehiclePaint(hex);
}

function addWheels(group: THREE.Group, spec: VehicleSpec, mats: GameMaterials, width = 0.24): WheelRef[] {
  const wheels: WheelRef[] = [];
  const isMoto = spec.kind === 'moto';
  const w = isMoto ? 0.14 : spec.kind === 'truck' || spec.kind === 'fire' ? 0.32 : width;
  const r = spec.wheelRadius;
  // High-poly wheel: torus tire, lathed rim dish, domed hub and five rounded spokes.
  const tube = Math.min(w * 0.5, r * 0.36);
  const major = Math.max(r - tube, 0.02);
  const tireGeo = torusGeo(major, tube, 48, 16);
  const rimR = Math.max(major - tube * 0.10, 0.03);
  const halfW = Math.max(w * 0.30, 0.01);
  const rimGeo = latheGeo([
    [0, -halfW], [rimR * 0.35, -halfW * 0.94], [rimR * 0.86, -halfW * 0.72], [rimR, -halfW * 0.35],
    [rimR, halfW * 0.35], [rimR * 0.86, halfW * 0.72], [rimR * 0.35, halfW * 0.94], [0, halfW],
  ], 48, 'x');
  const hubGeo = new THREE.SphereGeometry(r * 0.19, 24, 12);
  hubGeo.scale(0.55, 1, 1);
  const spokeParts: THREE.BufferGeometry[] = [];
  const spokeBase = roundedBoxGeo(0.05, Math.max(r * 0.08, 0.022), rimR * 0.9, 0.012, 2, 1);
  spokeBase.translate(0, 0, rimR * 0.5);
  for (let k = 0; k < 5; k++) {
    const s = spokeBase.clone();
    s.rotateX((k / 5) * Math.PI * 2);
    spokeParts.push(nonIndexed(s));
  }
  spokeBase.dispose();
  const spokesGeo = mergeGeoms(spokeParts);
  const positions: Array<[number, number, boolean]> = isMoto
    ? [[0, spec.wheelbase / 2, true], [0, -spec.wheelbase / 2, false]]
    : [
      [spec.track / 2 - 0.03, spec.wheelbase / 2, true], [-(spec.track / 2 - 0.03), spec.wheelbase / 2, true],
      [spec.track / 2 - 0.03, -spec.wheelbase / 2, false], [-(spec.track / 2 - 0.03), -spec.wheelbase / 2, false],
    ];
  for (const [x, z, front] of positions) {
    const steer = new THREE.Group();
    steer.position.set(x, r, z);
    const spin = new THREE.Group();
    const tire = new THREE.Mesh(tireGeo, mats.tireMat);
    tire.castShadow = true;
    const rim = new THREE.Mesh(rimGeo, mats.rimMat);
    const hub = new THREE.Mesh(hubGeo, mats.rimMat);
    spin.add(tire, rim, hub);
    if (spokesGeo) {
      const spokes = new THREE.Mesh(spokesGeo, mats.rimMat);
      spokes.castShadow = false;
      spin.add(spokes);
    }
    steer.add(spin);
    group.add(steer);
    wheels.push({ steer, spin, front, radius: r });
  }
  return wheels;
}

function addLights(vm: VM, spec: VehicleSpec, W: number, L: number, yBase: number, bodyH: number): void {
  const hy = yBase + bodyH * 0.62;
  for (const sx of [-1, 1]) {
    vm.addKey('headlight', rboxC(W * 0.2, 0.15, 0.09, sx * W * 0.32, hy, L / 2 - 0.03));
    vm.addKey('taillight', rboxC(W * 0.2, 0.14, 0.09, sx * W * 0.32, hy + 0.02, -L / 2 + 0.03));
  }
}

function addSedanLike(vm: VM, spec: VehicleSpec, color: string, mats: GameMaterials, variant: 'plain' | 'police' | 'taxi' | 'muscle' | 'sports' | 'suv'): void {
  const paint = colorMat(mats, color);
  const W = spec.width, L = spec.length, H = spec.height, r = spec.wheelRadius;
  const baseY = r * 0.86;
  const bodyH = spec.kind === 'sports' ? H * 0.4 : H * 0.43;
  const beltY = baseY + bodyH;
  const cabinH = H * 0.97 - beltY;
  const zc = variant === 'sports' ? -L * 0.03 : -L * 0.05;
  const cabinLen = variant === 'suv' ? L * 0.58 : variant === 'sports' ? L * 0.4 : variant === 'muscle' ? L * 0.38 : L * 0.46;

  // Lower body
  vm.add(paint, loftFrustumGeo(W, L * 0.95, W * 0.97, L * 0.9, bodyH, 0, 0).translate(0, baseY, 0));
  vm.addKey('dark_trim', rboxC(W * 0.97, 0.13, L * 0.8, 0, baseY + 0.05, 0));
  // Hood + trunk ridges
  vm.add(paint, rboxC(W * 0.84, 0.07, L * 0.2, 0, beltY - 0.02, L * 0.34));
  vm.add(paint, rboxC(W * 0.84, 0.06, L * 0.14, 0, beltY - 0.02, -L * 0.385));
  // Bumpers
  vm.addKey('dark_trim', rboxC(W * 0.93, bodyH * 0.34, 0.24, 0, baseY + bodyH * 0.32, L / 2 - 0.03));
  vm.addKey('dark_trim', rboxC(W * 0.93, bodyH * 0.34, 0.24, 0, baseY + bodyH * 0.32, -L / 2 + 0.03));
  vm.addKey('dark_trim', rboxC(W * 0.42, bodyH * 0.24, 0.08, 0, baseY + bodyH * 0.52, L / 2 + 0.005));
  // Greenhouse
  vm.addKey('car_glass', loftFrustumGeo(W * 0.86, cabinLen, W * 0.72, cabinLen * 0.64, cabinH, 0, -cabinLen * 0.09).translate(0, beltY, zc));
  vm.add(paint, rboxC(W * 0.735, 0.075, cabinLen * 0.67, 0, beltY + cabinH + 0.03, zc - cabinLen * 0.09));
  // Pillars
  for (const sx of [-1, 1]) {
    vm.add(paint, rboxC(0.07, cabinH * 0.95, 0.09, sx * W * 0.405, beltY + cabinH * 0.48, zc + cabinLen * 0.38));
    vm.add(paint, rboxC(0.07, cabinH * 0.95, 0.12, sx * W * 0.405, beltY + cabinH * 0.48, zc - cabinLen * 0.4));
    // Mirrors and handles
    vm.add(paint, rboxC(0.17, 0.1, 0.09, sx * (W / 2 + 0.07), beltY + 0.1, zc + cabinLen * 0.36));
    vm.addKey('chrome', rboxC(0.03, 0.035, 0.16, sx * (W / 2 + 0.015), beltY - 0.06, zc + 0.1));
    vm.addKey('chrome', rboxC(0.03, 0.035, 0.16, sx * (W / 2 + 0.015), beltY - 0.06, zc - cabinLen * 0.5));
  }
  // Wheel arch shadows
  for (const sx of [-1, 1]) for (const sz of [-1, 1]) {
    vm.addKey('dark_trim', rboxC(0.1, r * 1.3, r * 2.5, sx * (W / 2 - 0.02), r * 1.02, sz * spec.wheelbase / 2));
  }
  vm.addKey('white_trim', rboxC(0.5, 0.15, 0.04, 0, baseY + bodyH * 0.42, -L / 2 - 0.1));
  addLights(vm, spec, W, L, baseY, bodyH);

  if (variant === 'sports') {
    // Rear spoiler and side intakes
    vm.add(paint, rboxC(W * 0.88, 0.05, 0.32, 0, beltY + 0.2, -L * 0.455));
    for (const sx of [-1, 1]) {
      vm.addKey('dark_trim', rboxC(0.06, 0.2, 0.12, sx * W * 0.34, beltY + 0.1, -L * 0.45));
      vm.addKey('dark_trim', rboxC(0.03, 0.16, L * 0.22, sx * (W / 2 + 0.005), baseY + bodyH * 0.55, -L * 0.04));
    }
    vm.addKey('dark_trim', rboxC(W * 0.5, 0.06, 0.22, 0, beltY + 0.02, L * 0.36));
  } else if (variant === 'muscle') {
    // Hood scoop
    vm.addKey('dark_trim', rboxC(W * 0.3, 0.11, 0.5, 0, beltY + 0.06, L * 0.29));
    vm.add(paint, rboxC(W * 0.7, 0.035, 0.22, 0, beltY + 0.13, -L * 0.45));
    for (const sx of [-1, 1]) vm.addKey('chrome', rboxC(0.05, 0.14, 0.2, sx * W * 0.22, beltY + 0.06, -L * 0.45));
  } else if (variant === 'taxi') {
    vm.addKey('taxi_sign', rboxC(0.72, 0.24, 0.26, 0, beltY + cabinH + 0.19, zc));
    vm.addKey('dark_trim', rboxC(W * 0.96, 0.16, L * 0.7, 0, baseY + bodyH * 0.45, 0));
  } else if (variant === 'police') {
    // White doors, roof, trunk lid; push bar; light bar
    for (const sx of [-1, 1]) {
      vm.addKey('police_white', rboxC(0.04, bodyH * 0.6, L * 0.3, sx * (W / 2 - 0.005), baseY + bodyH * 0.48, zc + 0.1));
    }
    vm.addKey('police_white', rboxC(W * 0.74, 0.055, cabinLen * 0.68, 0, beltY + cabinH + 0.085, zc - cabinLen * 0.09));
    vm.addKey('police_white', rboxC(W * 0.84, 0.05, L * 0.13, 0, beltY + 0.01, -L * 0.385));
    vm.addKey('dark_metal', rboxC(W * 0.72, 0.12, 0.12, 0, baseY + bodyH * 0.35, L / 2 + 0.14));
    vm.addKey('dark_metal', rboxC(W * 0.72, 0.12, 0.12, 0, baseY + bodyH * 0.68, L / 2 + 0.14));
    for (const sx of [-1, 1]) vm.addKey('dark_metal', rboxC(0.1, bodyH * 0.5, 0.12, sx * W * 0.28, baseY + bodyH * 0.5, L / 2 + 0.14));
    vm.addKey('dark_metal', rboxC(1.32, 0.08, 0.34, 0, beltY + cabinH + 0.17, zc - 0.05));
    // Short radio antenna
    vm.addKey('dark_metal', rboxC(0.03, 0.55, 0.03, 0, beltY + cabinH + 0.4, zc - cabinLen * 0.35));
  }
}

function addPickup(vm: VM, spec: VehicleSpec, color: string, mats: GameMaterials): void {
  const paint = colorMat(mats, color);
  const W = spec.width, L = spec.length, H = spec.height, r = spec.wheelRadius;
  const baseY = r * 0.86;
  const bodyH = H * 0.42;
  const beltY = baseY + bodyH;
  const cabinH = H * 0.97 - beltY;
  const cabinLen = L * 0.29;
  const zc = L * 0.1;
  vm.add(paint, loftFrustumGeo(W, L * 0.96, W * 0.97, L * 0.92, bodyH, 0, 0).translate(0, baseY, 0));
  vm.addKey('dark_trim', rboxC(W * 0.97, 0.14, L * 0.8, 0, baseY + 0.05, 0));
  vm.add(paint, rboxC(W * 0.86, 0.07, L * 0.22, 0, beltY - 0.02, L * 0.35));
  vm.addKey('car_glass', loftFrustumGeo(W * 0.86, cabinLen, W * 0.74, cabinLen * 0.72, cabinH, 0, -cabinLen * 0.08).translate(0, beltY, zc));
  vm.add(paint, rboxC(W * 0.755, 0.08, cabinLen * 0.74, 0, beltY + cabinH + 0.03, zc - cabinLen * 0.08));
  for (const sx of [-1, 1]) {
    vm.add(paint, rboxC(0.08, cabinH * 0.95, 0.1, sx * W * 0.4, beltY + cabinH * 0.48, zc - cabinLen * 0.42));
    vm.add(paint, rboxC(0.17, 0.1, 0.09, sx * (W / 2 + 0.07), beltY + 0.1, zc + cabinLen * 0.4));
    // Bed walls
    vm.add(paint, rboxC(0.1, bodyH * 0.5, L * 0.42, sx * (W / 2 - 0.05), beltY + bodyH * 0.12, -L * 0.26));
    vm.addKey('dark_trim', rboxC(0.12, r * 1.3, r * 2.6, sx * (W / 2 - 0.02), r * 1.02, -spec.wheelbase / 2));
    vm.addKey('dark_trim', rboxC(0.12, r * 1.3, r * 2.6, sx * (W / 2 - 0.02), r * 1.02, spec.wheelbase / 2));
  }
  vm.addKey('dark_trim', rboxC(W * 0.82, 0.06, L * 0.42, 0, beltY + 0.01, -L * 0.26));
  vm.add(paint, rboxC(W * 0.9, bodyH * 0.5, 0.1, 0, beltY + bodyH * 0.12, -L * 0.475));
  vm.addKey('dark_trim', rboxC(W * 0.94, bodyH * 0.34, 0.24, 0, baseY + bodyH * 0.3, L / 2 - 0.03));
  vm.addKey('dark_trim', rboxC(W * 0.94, bodyH * 0.3, 0.2, 0, baseY + bodyH * 0.3, -L / 2 + 0.05));
  vm.add(paint, rboxC(W * 0.88, 0.09, 0.1, 0, beltY + bodyH * 0.34, -L * 0.48));
  addLights(vm, spec, W, L, baseY, bodyH);
}

function addVanLike(vm: VM, spec: VehicleSpec, color: string, mats: GameMaterials, variant: 'van' | 'ambulance'): void {
  const paint = colorMat(mats, color);
  const W = spec.width, L = spec.length, H = spec.height, r = spec.wheelRadius;
  const baseY = r * 0.82;
  const bodyH = H * 0.36;
  const beltY = baseY + bodyH;
  const upperH = H * 0.96 - beltY;
  // Lower body full length
  vm.add(paint, loftFrustumGeo(W, L * 0.96, W * 0.98, L * 0.94, bodyH, 0, 0).translate(0, baseY, 0));
  vm.addKey('dark_trim', rboxC(W * 0.98, 0.14, L * 0.86, 0, baseY + 0.06, 0));
  // Cargo box upper (rear 76% of length)
  const cargoLen = L * 0.76;
  const cargoZ = -L * 0.1;
  vm.add(paint, rboxC(W * 0.97, upperH, cargoLen, 0, beltY + upperH / 2, cargoZ));
  vm.add(paint, rboxC(W * 0.99, 0.08, cargoLen + 0.1, 0, beltY + upperH + 0.02, cargoZ));
  // Sloped windshield / hood front
  const noseLen = L * 0.24;
  const cab = loftFrustumGeo(W * 0.94, noseLen, W * 0.9, noseLen * 0.62, upperH * 0.86, 0, -noseLen * 0.16).translate(0, beltY, L * 0.37);
  vm.addKey('car_glass', cab);
  vm.add(paint, rboxC(W * 0.91, 0.07, noseLen * 0.52, 0, beltY + upperH * 0.86 + 0.02, L * 0.33));
  vm.add(paint, rboxC(W * 0.93, 0.09, L * 0.16, 0, beltY + 0.01, L * 0.4));
  for (const sx of [-1, 1]) {
    vm.add(paint, rboxC(0.07, upperH * 0.9, 0.1, sx * W * 0.46, beltY + upperH * 0.45, L * 0.245));
    vm.addKey('dark_trim', rboxC(0.14, 0.22, 0.12, sx * (W / 2 + 0.08), beltY + upperH * 0.48, L * 0.29));
    // Door seams / side windows
    vm.addKey('dark_trim', rboxC(0.03, upperH * 0.8, 0.05, sx * (W / 2 + 0.005), beltY + upperH * 0.48, cargoZ + cargoLen * 0.12));
    vm.addKey('dark_trim', rboxC(0.12, r * 1.3, r * 2.6, sx * (W / 2 - 0.02), r * 1.02, spec.wheelbase / 2));
    vm.addKey('dark_trim', rboxC(0.12, r * 1.3, r * 2.6, sx * (W / 2 - 0.02), r * 1.02, -spec.wheelbase / 2));
  }
  // Rear doors
  vm.addKey('dark_trim', rboxC(W * 0.86, upperH * 0.84, 0.06, 0, beltY + upperH * 0.48, -L / 2 + 0.015));
  vm.addKey('chrome', rboxC(W * 0.9, 0.05, 0.08, 0, beltY + 0.05, -L / 2 - 0.01));
  vm.addKey('dark_trim', rboxC(W * 0.94, bodyH * 0.36, 0.24, 0, baseY + bodyH * 0.32, L / 2 - 0.02));
  vm.addKey('dark_trim', rboxC(W * 0.94, bodyH * 0.36, 0.22, 0, baseY + bodyH * 0.32, -L / 2 + 0.04));
  vm.addKey('dark_trim', rboxC(W * 0.4, bodyH * 0.24, 0.08, 0, baseY + bodyH * 0.52, L / 2 + 0.01));
  addLights(vm, spec, W, L, baseY, bodyH);
  if (variant === 'ambulance') {
    for (const sx of [-1, 1]) {
      vm.addKey('ambulance_stripe', rboxC(0.035, upperH * 0.26, cargoLen * 0.92, sx * (W / 2 - 0.0), beltY + upperH * 0.3, cargoZ));
    }
    vm.addKey('ambulance_stripe', rboxC(W * 0.86, 0.34, 0.04, 0, beltY + upperH * 0.7, -L / 2 - 0.02));
    vm.addKey('ambulance_stripe', rboxC(0.2, 0.7, 0.05, 0, beltY + upperH * 0.7, -L / 2 - 0.04));
    vm.addKey('dark_metal', rboxC(1.3, 0.08, 0.36, 0, beltY + upperH + 0.13, L * 0.05));
  }
}

function addTruckFire(vm: VM, spec: VehicleSpec, color: string, mats: GameMaterials, variant: 'truck' | 'fire'): void {
  const paint = colorMat(mats, color);
  const W = spec.width, L = spec.length, H = spec.height, r = spec.wheelRadius;
  const baseY = r * 0.8;
  const cabLen = variant === 'fire' ? L * 0.26 : L * 0.25;
  const cabZ = L / 2 - cabLen / 2;
  const cabH = variant === 'fire' ? H * 0.86 : H * 0.84;
  // Chassis rail
  vm.addKey('dark_metal', rboxC(W * 0.86, 0.35, L * 0.94, 0, baseY + 0.25, 0));
  // Cab
  vm.add(paint, loftFrustumGeo(W, cabLen * 1.05, W * 0.94, cabLen * 0.9, cabH * 0.74, 0, 0).translate(0, baseY + 0.3, cabZ));
  vm.addKey('car_glass', loftFrustumGeo(W * 0.9, cabLen * 0.5, W * 0.8, cabLen * 0.36, cabH * 0.26, 0, -cabLen * 0.06).translate(0, baseY + 0.3 + cabH * 0.74, cabZ + cabLen * 0.02));
  vm.add(paint, rboxC(W * 0.82, 0.08, cabLen * 0.4, 0, baseY + 0.34 + cabH, cabZ - cabLen * 0.04));
  for (const sx of [-1, 1]) {
    vm.addKey('car_glass', rboxC(0.04, cabH * 0.24, cabLen * 0.34, sx * W * 0.465, baseY + 0.3 + cabH * 0.78, cabZ - cabLen * 0.14));
    vm.addKey('dark_trim', rboxC(0.14, 0.24, 0.12, sx * (W / 2 + 0.08), baseY + 0.3 + cabH * 0.72, cabZ + cabLen * 0.3));
    vm.addKey('dark_trim', rboxC(0.14, r * 1.25, r * 2.6, sx * (W / 2 - 0.02), r * 1.0, spec.wheelbase / 2));
    vm.addKey('dark_trim', rboxC(0.14, r * 1.25, r * 2.6, sx * (W / 2 - 0.02), r * 1.0, -spec.wheelbase / 2));
  }
  vm.addKey('dark_metal', rboxC(W * 0.9, 0.42, 0.16, 0, baseY + 0.42, L / 2 + 0.08));
  vm.addKey('dark_trim', rboxC(W * 0.62, 0.42, 0.06, 0, baseY + 0.74, L / 2 + 0.02));
  for (const sx of [-1, 1]) vm.addKey('headlight', rboxC(0.36, 0.2, 0.08, sx * W * 0.34, baseY + 0.82, L / 2 + 0.03));
  if (variant === 'truck') {
    // Cargo box
    const boxLen = L * 0.68, boxH = cabH * 1.06, boxZ = -L / 2 + boxLen / 2 + 0.05;
    vm.addKey('galvanized', rboxC(W * 0.98, boxH, boxLen, 0, baseY + 0.45 + boxH / 2, boxZ));
    vm.addKey('dark_trim', rboxC(W * 0.99, 0.12, boxLen + 0.06, 0, baseY + 0.45 + 0.06, boxZ));
    vm.addKey('rust_metal', rboxC(W * 1.0, 0.2, boxLen, 0, baseY + 0.65, boxZ));
    vm.addKey('white_trim', rboxC(W * 0.96, 0.05, boxLen, 0, baseY + 0.45 + boxH + 0.02, boxZ));
    vm.addKey('taillight', rboxC(0.3, 0.16, 0.08, W * 0.34, baseY + 0.6, -L / 2 - 0.02));
    vm.addKey('taillight', rboxC(0.3, 0.16, 0.08, -W * 0.34, baseY + 0.6, -L / 2 - 0.02));
  } else {
    // Fire engine body in red with silver compartments, ladder and beacon bar
    const boxLen = L * 0.68, boxH = H * 0.74, boxZ = -L / 2 + boxLen / 2 + 0.05;
    vm.add(paint, rboxC(W * 0.98, boxH, boxLen, 0, baseY + 0.42 + boxH / 2, boxZ));
    vm.addKey('white_trim', rboxC(W * 0.99, 0.28, boxLen, 0, baseY + 0.42 + boxH * 0.62, boxZ));
    for (const sx of [-1, 1]) {
      for (let k = 0; k < 3; k++) {
        vm.addKey('galvanized', rboxC(0.05, boxH * 0.36, boxLen * 0.24, sx * (W / 2 - 0.01), baseY + 0.42 + boxH * 0.26, boxZ - boxLen * 0.3 + k * boxLen * 0.3));
      }
      vm.addKey('chrome', rboxC(0.07, boxH * 0.9, boxLen * 0.94, sx * (W / 2 + 0.02), baseY + 0.42 + boxH * 0.5, boxZ));
    }
    // Roof ladder
    for (const sx of [-1, 1]) vm.addKey('galvanized', rboxC(0.08, 0.1, boxLen * 0.92, sx * 0.36, baseY + 0.5 + boxH, boxZ));
    for (let k = 0; k < 12; k++) {
      vm.addKey('galvanized', rboxC(0.8, 0.06, 0.08, 0, baseY + 0.47 + boxH, boxZ - boxLen * 0.42 + k * boxLen * 0.076));
    }
    vm.addKey('dark_metal', rboxC(1.5, 0.1, 0.4, 0, baseY + 0.3 + cabH + 0.08, cabZ));
    vm.addKey('white_trim', rboxC(W * 0.9, 0.08, 0.12, 0, baseY + 0.36 + cabH * 0.9, cabZ + cabLen * 0.44));
  }
  // Fuel tank
  vm.addKey('galvanized', rboxC(W * 0.5, 0.46, 1.0, 0, baseY + 0.28, variant === 'truck' ? cabZ - cabLen * 0.5 : 0.4));
}

function addMoto(vm: VM, spec: VehicleSpec, color: string, mats: GameMaterials): void {
  const paint = colorMat(mats, color);
  const L = spec.length;
  // Engine + frame
  vm.addKey('dark_metal', rboxC(0.3, 0.28, 0.62, 0, 0.52, 0.0));
  vm.addKey('galvanized', rboxC(0.42, 0.24, 0.34, 0, 0.58, 0.06));
  vm.addKey('dark_trim', rboxC(0.26, 0.14, 0.6, 0, 0.86, -0.28));
  vm.add(paint, rboxC(0.32, 0.26, 0.52, 0, 0.88, 0.16));
  vm.addKey('chrome', rboxC(0.08, 0.08, 1.0, 0.2, 0.42, -0.32));
  // Fork + handlebars
  const forkTop = 1.06, forkBottom = 0.32;
  for (const sx of [-1, 1]) {
    vm.addKey('dark_metal', beamBox(0.05, forkTop - forkBottom, 0.05, sx * 0.09, (forkTop + forkBottom) / 2, L / 2 - 0.1, -0.42));
  }
  vm.addKey('dark_metal', rboxC(0.62, 0.05, 0.06, 0, 1.1, L / 2 - 0.26));
  vm.addKey('dark_trim', rboxC(0.1, 0.1, 0.12, 0, 0.98, L / 2 - 0.2));
  vm.addKey('headlight', new THREE.SphereGeometry(0.13, 48, 32).toNonIndexed().translate(0, 0.95, L / 2 - 0.05));
  vm.addKey('taillight', rboxC(0.14, 0.07, 0.06, 0, 0.8, -L / 2 + 0.0));
  vm.add(paint, rboxC(0.24, 0.05, 0.5, 0, 0.72, -L / 2 + 0.26));
  vm.add(paint, rboxC(0.24, 0.04, 0.42, 0, 0.68, L / 2 - 0.2));
  vm.addKey('chrome', rboxC(0.04, 0.04, 0.5, 0.26, 0.34, -0.25));
}

function addBoat(vm: VM, spec: VehicleSpec, color: string, mats: GameMaterials): void {
  const paint = colorMat(mats, color);
  const W = spec.width, L = spec.length;
  // Hull: wide at deck, narrow at keel. Local origin is the waterline; keel sits below.
  vm.addKey('hull_bottom', loftFrustumGeo(W * 0.55, L * 0.82, W * 0.96, L, 0.95, 0, 0.0).translate(0, -0.42, -0.05));
  vm.add(paint, rboxC(W * 0.99, 0.12, L * 0.99, 0, 0.52, -0.05));
  vm.addKey('white_trim', rboxC(W * 0.9, 0.04, L * 0.86, 0, 0.6, -0.1));
  // Bow deck
  vm.addKey('white_trim', loftFrustumGeo(W * 0.92, L * 0.32, W * 0.34, L * 0.08, 0.05, 0, 0).translate(0, 0.56, L * 0.32));
  // Windshield + center console
  vm.addKey('car_glass', loftFrustumGeo(W * 0.72, 0.22, W * 0.6, 0.06, 0.62, 0, -0.26).translate(0, 0.6, L * 0.1));
  vm.addKey('dark_trim', rboxC(W * 0.62, 0.42, 0.5, 0, 0.82, 0.05));
  vm.addKey('car_glass', rboxC(W * 0.56, 0.06, 0.06, 0, 1.08, 0.34));
  // Seats
  for (const sx of [-0.46, 0.46]) {
    vm.addKey('fabric_white', rboxC(0.5, 0.18, 0.62, sx * W * 0.5, 0.72, -0.65));
    vm.addKey('fabric_white', rboxC(0.5, 0.48, 0.14, sx * W * 0.5, 0.96, -1.02));
  }
  vm.addKey('fabric_white', rboxC(W * 0.72, 0.18, 0.62, 0, 0.72, -L * 0.32));
  vm.addKey('fabric_white', rboxC(W * 0.72, 0.46, 0.14, 0, 0.95, -L * 0.32 - 0.38));
  // Chrome rails
  for (const sx of [-1, 1]) {
    vm.addKey('chrome', rboxC(0.05, 0.05, L * 0.52, sx * W * 0.45, 0.86, -0.45));
    for (const z of [0.3, -0.3, -1.04]) vm.addKey('chrome', rboxC(0.05, 0.32, 0.05, sx * W * 0.45, 0.72, z));
  }
  // Outboard motor
  vm.addKey('dark_metal', rboxC(0.46, 0.72, 0.42, 0, 0.66, -L / 2 - 0.12));
  vm.addKey('dark_trim', rboxC(0.3, 0.9, 0.22, 0, 0.18, -L / 2 - 0.14));
  vm.addKey('chrome', rboxC(0.12, 0.08, 0.45, 0, 0.12, -L / 2 - 0.34));
  // Navigation lights
  vm.addKey('headlight', rboxC(0.12, 0.08, 0.1, 0, 0.66, L / 2 - 0.06));
  vm.addKey('taillight', rboxC(0.1, 0.08, 0.08, W * 0.3, 0.65, -L / 2 + 0.02));
}

// Small helper: a box rotated in the YZ plane around X to make angled motorcycle forks.
function beamBox(w: number, len: number, d: number, x: number, y: number, z: number, tiltX: number): THREE.BufferGeometry {
  const g = nonIndexed(roundedBoxGeo(w, len, d, Math.min(w, d) * 0.35, 2, 2));
  g.rotateX(tiltX);
  g.translate(x, y, z);
  return g;
}

export function buildVehicle(specId: string, colorHex: string, mats: GameMaterials, withLow = true): VehicleVisual {
  const spec = VEHICLE_SPECS[specId] ?? VEHICLE_SPECS.sedan;
  const group = new THREE.Group();
  group.name = `vehicle_${spec.id}`;
  const highGroup = new THREE.Group();
  highGroup.name = 'high';
  group.add(highGroup);
  const vm = new VM(mats);
  const kind = spec.kind;
  if (kind === 'pickup') addPickup(vm, spec, colorHex, mats);
  else if (kind === 'van' || kind === 'ambulance') addVanLike(vm, spec, colorHex, mats, kind === 'ambulance' ? 'ambulance' : 'van');
  else if (kind === 'truck' || kind === 'fire') addTruckFire(vm, spec, colorHex, mats, kind === 'fire' ? 'fire' : 'truck');
  else if (kind === 'moto') addMoto(vm, spec, colorHex, mats);
  else if (kind === 'boat') addBoat(vm, spec, colorHex, mats);
  else if (kind === 'police') addSedanLike(vm, spec, colorHex, mats, 'police');
  else if (kind === 'taxi') addSedanLike(vm, spec, colorHex, mats, 'taxi');
  else if (kind === 'muscle') addSedanLike(vm, spec, colorHex, mats, 'muscle');
  else if (kind === 'sports') addSedanLike(vm, spec, colorHex, mats, 'sports');
  else if (kind === 'suv' || kind === 'policeSuv') addSedanLike(vm, spec, colorHex, mats, 'suv');
  else addSedanLike(vm, spec, colorHex, mats, 'plain');

  let wheels: WheelRef[] = [];
  if (kind !== 'boat') wheels = addWheels(highGroup, spec, mats);

  vm.flush(highGroup, true);

  // Siren meshes (separate so they can flash)
  const sirenRed: THREE.Mesh[] = [];
  const sirenBlue: THREE.Mesh[] = [];
  const sirenAmber: THREE.Mesh[] = [];
  const sirenBaseY = spec.height * 0.97 + (kind === 'ambulance' || kind === 'van' ? 0.2 : kind === 'truck' || kind === 'fire' ? 0.3 : 0.2);
  const sirenZ = kind === 'van' || kind === 'ambulance' ? spec.length * 0.05 : kind === 'truck' || kind === 'fire' ? spec.length * 0.25 : -spec.length * 0.05;
  const mkLight = (mat: THREE.Material, x: number, y: number, z: number, w = 0.55, h = 0.14, d = 0.3) => {
    const m = new THREE.Mesh(nonIndexed(roundedBoxGeo(w, h, d, Math.min(w, h, d) * 0.4, 2, 2)), mat);
    m.position.set(x, y, z);
    m.visible = false;
    m.castShadow = false;
    highGroup.add(m);
    return m;
  };
  if (kind === 'police' || kind === 'policeSuv') {
    const ry = sirenBaseY + 0.02;
    const zc = kind === 'policeSuv' ? -spec.length * 0.08 : sirenZ;
    const bar = new THREE.Mesh(nonIndexed(roundedBoxGeo(1.3, 0.07, 0.34, 0.03, 2, 2)), mats.darkTrim);
    bar.position.set(0, ry, zc); highGroup.add(bar);
    sirenRed.push(mkLight(mats.policeRed, -0.32, ry + 0.11, zc));
    sirenBlue.push(mkLight(mats.policeBlue, 0.32, ry + 0.11, zc));
  } else if (kind === 'ambulance') {
    sirenRed.push(mkLight(mats.policeRed, -0.32, sirenBaseY + 0.12, sirenZ));
    sirenAmber.push(mkLight(mats.amberLight, 0.32, sirenBaseY + 0.12, sirenZ));
  } else if (kind === 'fire') {
    sirenRed.push(mkLight(mats.policeRed, -0.4, sirenBaseY + 0.12, sirenZ));
    sirenBlue.push(mkLight(mats.policeBlue, 0.4, sirenBaseY + 0.12, sirenZ));
  }

  // Low LOD proxy
  let low: THREE.Group | null = null;
  if (withLow) {
    low = buildLowVehicle(specId, colorHex, mats);
    low.visible = false;
    group.add(low);
  }

  return {
    group, low, wheels, sirenRed, sirenBlue, sirenAmber,
    setLod(high: boolean) {
      highGroup.visible = high;
      if (low) low.visible = !high;
    },
    dispose() {
      group.traverse((o) => { const m = o as THREE.Mesh; if (m.isMesh && m.geometry) m.geometry.dispose(); });
    },
  };
}

/** Merged vertex-colored low-detail proxy for distant traffic. */
export function buildLowVehicle(specId: string, colorHex: string, mats: GameMaterials): THREE.Group {
  const spec = VEHICLE_SPECS[specId] ?? VEHICLE_SPECS.sedan;
  const W = spec.width, L = spec.length, H = spec.height, r = spec.wheelRadius;
  const pbr: THREE.BufferGeometry[] = [];
  const glow: THREE.BufferGeometry[] = [];
  const isBoat = spec.kind === 'boat';
  const baseY = isBoat ? -0.1 : r * 0.85;
  const bodyH = isBoat ? 0.75 : H * 0.44;
  const cb = new THREE.Color(colorHex);
  const add = (geoms: THREE.BufferGeometry[], g: THREE.BufferGeometry, c: THREE.Color) => { setVertexColor(g, c); geoms.push(g); };
  const dark = new THREE.Color(0x15181b), glass = new THREE.Color(0x16232b), tire = new THREE.Color(0x0c0d0f), trim = new THREE.Color(0x2a2e33);
  if (spec.kind === 'truck' || spec.kind === 'fire' || spec.kind === 'van' || spec.kind === 'ambulance') {
    add(pbr, boxBase(W, bodyH, L * 0.94, 0, baseY, 0), cb);
    add(pbr, boxBase(W * 0.92, H * 0.52, L * 0.68, 0, baseY + bodyH, -L * 0.1), spec.kind === 'fire' ? cb : new THREE.Color(0xb9bcbf));
    add(pbr, boxBase(W * 0.88, H * 0.26, L * 0.22, 0, baseY + bodyH, L * 0.36), glass);
  } else if (spec.kind === 'moto') {
    add(pbr, boxBase(0.32, 0.5, L * 0.62, 0, 0.5, 0), cb);
    add(pbr, boxBase(0.2, 0.3, L * 0.4, 0, 0.82, -0.15), dark);
  } else if (spec.kind === 'boat') {
    add(pbr, boxBase(W * 0.9, 0.6, L * 0.86, 0, -0.1, 0), cb);
    add(pbr, boxBase(W * 0.66, 0.5, L * 0.22, 0, 0.5, 0.1), glass);
  } else {
    add(pbr, boxBase(W * 0.94, bodyH, L * 0.92, 0, baseY, 0), cb);
    const cabW = W * (spec.kind === 'pickup' ? 0.8 : 0.78), cabL = L * (spec.kind === 'pickup' ? 0.3 : spec.kind === 'suv' || spec.kind === 'policeSuv' ? 0.56 : 0.44);
    const cabZ = spec.kind === 'pickup' ? L * 0.12 : -L * 0.05;
    add(pbr, boxBase(cabW, H * 0.38, cabL, 0, baseY + bodyH, cabZ), glass);
    add(pbr, boxBase(cabW * 0.94, H * 0.07, cabL * 0.9, 0, baseY + bodyH + H * 0.38, cabZ), spec.kind === 'police' || spec.kind === 'policeSuv' ? new THREE.Color(0xe7ebee) : cb);
  }
  // Wheels as dark boxes/cylinders
  if (!isBoat) {
    const wx = spec.kind === 'moto' ? 0 : spec.track / 2 - 0.05;
    const positions: Array<[number, number]> = spec.kind === 'moto' ? [[0, spec.wheelbase / 2], [0, -spec.wheelbase / 2]] : [[wx, spec.wheelbase / 2], [-wx, spec.wheelbase / 2], [wx, -spec.wheelbase / 2], [-wx, -spec.wheelbase / 2]];
    for (const [x, z] of positions) {
      const g = new THREE.CylinderGeometry(r, r, 0.26, 8).toNonIndexed();
      g.rotateZ(Math.PI / 2);
      g.translate(x, r, z);
      add(pbr, g, tire);
    }
  }
  // Trim strip
  add(pbr, boxBase(W * 0.96, 0.12, L * 0.9, 0, baseY + 0.02, 0), trim);
  // Glow: headlights & taillights
  if (!isBoat) {
    const hy = baseY + bodyH * 0.62;
    for (const sx of [-1, 1]) {
      add(glow, new THREE.BoxGeometry(W * 0.2, 0.15, 0.06).toNonIndexed().translate(sx * W * 0.3, hy, L / 2 + 0.01), new THREE.Color(1.0, 0.92, 0.75));
      add(glow, new THREE.BoxGeometry(W * 0.2, 0.14, 0.06).toNonIndexed().translate(sx * W * 0.3, hy, -L / 2 - 0.01), new THREE.Color(1.0, 0.12, 0.08));
    }
    if (spec.isEmergency) {
      add(glow, new THREE.BoxGeometry(1.2, 0.14, 0.3).toNonIndexed().translate(0, H * 0.97 + 0.16, -L * 0.03), new THREE.Color(0.4, 0.55, 1.0));
    }
  } else {
    add(glow, new THREE.BoxGeometry(0.14, 0.1, 0.1).toNonIndexed().translate(0, 0.65, L / 2 - 0.04), new THREE.Color(1.0, 0.92, 0.75));
  }
  const group = new THREE.Group();
  group.name = `low_${spec.id}`;
  const m1 = mergeGeoms(pbr);
  if (m1) { const mesh = new THREE.Mesh(m1, mats.lowPbr); mesh.castShadow = false; group.add(mesh); }
  const m2 = mergeGeoms(glow);
  if (m2) { const mesh = new THREE.Mesh(m2, mats.lowGlow); mesh.castShadow = false; group.add(mesh); }
  return group;
}

void boxBase;
