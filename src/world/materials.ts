// Shared PBR material library. Chunks, vehicles, props and interiors all reference
// materials from here so draw calls stay low and textures are created once.
import * as THREE from 'three';
import { FACADE_INFO, TEX } from './textures';
import { lerp, clamp } from '../core/rng';

type MatMap = Record<string, THREE.Material>;

export class GameMaterials {
  readonly mats: MatMap = {};
  readonly facadeMats = new Map<string, THREE.MeshStandardMaterial>();
  private paints = new Map<string, THREE.MeshPhysicalMaterial>();
  private nightMats: Array<{ mat: THREE.MeshStandardMaterial; base: number; night: number }> = [];
  asphalt!: THREE.MeshStandardMaterial;
  sidewalk!: THREE.MeshStandardMaterial;
  lowPbr!: THREE.MeshStandardMaterial;
  lowGlow!: THREE.MeshBasicMaterial;
  tireMat!: THREE.MeshStandardMaterial;
  rimMat!: THREE.MeshStandardMaterial;
  carGlass!: THREE.MeshStandardMaterial;
  chrome!: THREE.MeshStandardMaterial;
  darkTrim!: THREE.MeshStandardMaterial;
  headlightMat!: THREE.MeshStandardMaterial;
  tailMat!: THREE.MeshStandardMaterial;
  policeRed!: THREE.MeshBasicMaterial;
  policeBlue!: THREE.MeshBasicMaterial;
  amberLight!: THREE.MeshBasicMaterial;
  taxiSign!: THREE.MeshStandardMaterial;
  collectible!: THREE.MeshStandardMaterial;
  beacon!: THREE.MeshBasicMaterial;

  constructor(anisotropy: number) {
    TEX.init(anisotropy);
    this.build();
  }

  private add(key: string, mat: THREE.Material): THREE.Material {
    this.mats[key] = mat;
    return mat;
  }

  private std(key: string, params: THREE.MeshStandardMaterialParameters): THREE.MeshStandardMaterial {
    const m = new THREE.MeshStandardMaterial(params);
    this.mats[key] = m;
    return m;
  }

  private basic(key: string, params: THREE.MeshBasicMaterialParameters): THREE.MeshBasicMaterial {
    const m = new THREE.MeshBasicMaterial(params);
    this.mats[key] = m;
    return m;
  }

  private build(): void {
    // --- Terrain & roads ---
    const nv = (s: number) => new THREE.Vector2(s, s);
    this.add('ground', new THREE.MeshStandardMaterial({
      map: TEX.groundDetail, normalMap: TEX.groundNormal, normalScale: nv(1.0),
      roughness: 0.96, metalness: 0.0, vertexColors: true, envMapIntensity: 0.35,
    }));
    this.asphalt = this.std('asphalt', {
      map: TEX.asphalt, normalMap: TEX.asphaltNormal, normalScale: nv(1.0),
      roughnessMap: TEX.asphaltRough ?? undefined,
      roughness: 0.86, metalness: 0.05, envMapIntensity: 0.9,
    });
    this.add('dirt_road', new THREE.MeshStandardMaterial({
      map: TEX.groundDetail, normalMap: TEX.groundNormal, normalScale: nv(0.7), color: 0x8d7458, roughness: 0.97,
    }));
    this.sidewalk = this.std('sidewalk', {
      map: TEX.sidewalk, normalMap: TEX.sidewalkNormal, normalScale: nv(1.1),
      roughness: 0.9, metalness: 0.02, envMapIntensity: 0.6,
    });
    this.add('curb', new THREE.MeshStandardMaterial({ color: 0x8f8d85, roughness: 0.92 }));
    this.add('lot_asphalt', new THREE.MeshStandardMaterial({
      map: TEX.asphalt, normalMap: TEX.asphaltNormal, normalScale: nv(0.9), color: 0xd0d0d0,
      roughnessMap: TEX.asphaltRough ?? undefined, roughness: 0.9, metalness: 0.02,
    }));
    this.add('parking_concrete', new THREE.MeshStandardMaterial({
      map: TEX.sidewalk, normalMap: TEX.sidewalkNormal, normalScale: nv(0.8), color: 0xd8d4c8, roughness: 0.9,
    }));
    this.std('marking_white', { color: 0xe9e6dc, roughness: 0.72, metalness: 0.0 });
    this.std('marking_yellow', { color: 0xdfb23e, roughness: 0.72, metalness: 0.0 });
    this.std('concrete', { map: TEX.concrete, normalMap: TEX.concreteNormal ?? undefined, normalScale: nv(0.75), color: 0xe9e6df, roughness: 0.86, metalness: 0.02 });
    this.std('concrete_dark', { map: TEX.concrete, normalMap: TEX.concreteNormal ?? undefined, normalScale: nv(0.75), color: 0x969490, roughness: 0.88 });
    this.std('plaza', { map: TEX.sidewalk, normalMap: TEX.sidewalkNormal, normalScale: nv(0.8), color: 0xd9d1c2, roughness: 0.84 });
    this.std('lawn', { map: TEX.groundDetail, normalMap: TEX.groundNormal, normalScale: nv(0.8), color: 0x4f7a40, roughness: 0.95 });
    this.std('park_path', { map: TEX.groundDetail, normalMap: TEX.groundNormal, normalScale: nv(0.6), color: 0xb7a88b, roughness: 0.95 });
    this.std('sand_lot', { map: TEX.groundDetail, normalMap: TEX.groundNormal, normalScale: nv(0.7), color: 0xc8a36d, roughness: 0.97 });
    this.std('field', { map: TEX.field, roughness: 0.95, metalness: 0.0 });
    this.std('field_wheat', { map: TEX.field, color: 0xe2bd66, roughness: 0.95, metalness: 0.0 });
    this.std('field_green', { map: TEX.field, color: 0xa2c27c, roughness: 0.95, metalness: 0.0 });
    this.std('field_soil', { map: TEX.field, color: 0xb58f70, roughness: 0.97, metalness: 0.0 });
    this.add('grass_tuft', new THREE.MeshBasicMaterial({ map: TEX.grassTuft, transparent: true, alphaTest: 0.35, side: THREE.DoubleSide, color: 0x89a467 }));

    // --- Roofs & structural surfaces ---
    this.std('roof', { map: TEX.concrete, normalMap: TEX.concreteNormal ?? undefined, normalScale: nv(0.8), color: 0x8e8c86, roughness: 0.95, metalness: 0.04 });
    this.std('roof_tile', { map: TEX.roofTile, normalMap: TEX.roofTileNormal ?? undefined, normalScale: nv(1.2), roughness: 0.82, metalness: 0.02 });
    this.std('roof_metal', { map: TEX.roofMetal, normalMap: TEX.roofMetalNormal ?? undefined, normalScale: nv(1.1), roughness: 0.5, metalness: 0.5, envMapIntensity: 0.9 });
    this.std('roof_green', { color: 0x4d6b52, roughness: 0.9 });

    // --- Facades ---
    for (const [style, info] of Object.entries(FACADE_INFO)) {
      const tex = TEX.facades.get(info.texture)!;
      const ns = info.texture.startsWith('brick') || info.texture === 'brownstone' || info.texture === 'deco_stone' ? 0.95
        : info.texture.startsWith('glass') ? 0.5 : info.texture === 'metal' ? 0.85 : info.texture === 'house_siding' ? 0.7 : 0.6;
      const mat = new THREE.MeshStandardMaterial({
        map: tex.map,
        normalMap: tex.normal,
        normalScale: new THREE.Vector2(ns, ns),
        emissiveMap: tex.emissive,
        emissive: new THREE.Color(0xffffff),
        emissiveIntensity: 0,
        roughness: info.rough,
        metalness: info.metal,
        envMapIntensity: info.metal > 0.3 ? 1.35 : 0.6,
      });
      if (info.tint) {
        const c = new THREE.Color(info.tint);
        mat.color.copy(c);
      }
      this.mats[`facade_${style}`] = mat;
      this.facadeMats.set(style, mat);
      const nightBoost = info.metal > 0.3 ? 1.15 : 1.35;
      this.nightMats.push({ mat, base: 0, night: nightBoost });
    }

    // --- City dressing ---
    this.std('dark_metal', { color: 0x2b3035, metalness: 0.65, roughness: 0.45, envMapIntensity: 0.9 });
    this.std('black_metal', { color: 0x15181b, metalness: 0.55, roughness: 0.5 });
    this.std('rust_metal', { map: TEX.groundDetail, color: 0x8d5137, roughness: 0.86, metalness: 0.25 });
    this.std('galvanized', { color: 0x8d969a, metalness: 0.7, roughness: 0.42, envMapIntensity: 0.9 });
    this.std('wood', { map: TEX.wood, normalMap: TEX.woodNormal ?? undefined, normalScale: nv(0.9), color: 0xffffff, roughness: 0.86 });
    this.std('wood_light', { map: TEX.wood, normalMap: TEX.woodNormal ?? undefined, normalScale: nv(0.9), color: 0xd9c7ad, roughness: 0.84 });
    this.std('wood_dark', { map: TEX.wood, normalMap: TEX.woodNormal ?? undefined, normalScale: nv(0.9), color: 0x77604d, roughness: 0.88 });
    this.std('barn_red', { color: 0x8f3329, roughness: 0.82 });
    this.std('brick_plain', { color: 0x7d4539, roughness: 0.86 });
    this.std('white_trim', { color: 0xe8e4d8, roughness: 0.72 });
    this.std('awning_teal', { color: 0x1d7d7b, roughness: 0.8 });
    this.std('awning_red', { color: 0xa3332a, roughness: 0.8 });
    this.std('awning_orange', { color: 0xd17026, roughness: 0.8 });
    this.std('awning_green', { color: 0x3e6b43, roughness: 0.8 });
    this.std('awning_cream', { color: 0xd9c9a5, roughness: 0.82 });
    this.std('stucco_coral', { color: 0xd98a72, roughness: 0.86 });
    this.std('adobe', { color: 0xc79a6b, roughness: 0.9 });
    this.std('deco_stone', { color: 0xbfb29a, roughness: 0.72, metalness: 0.05 });
    this.std('container_blue', { color: 0x285a7c, roughness: 0.68, metalness: 0.25 });
    this.std('container_red', { color: 0x8e342d, roughness: 0.7, metalness: 0.25 });
    this.std('container_orange', { color: 0xb76427, roughness: 0.7, metalness: 0.25 });
    this.std('container_teal', { color: 0x2a6b67, roughness: 0.7, metalness: 0.25 });
    this.std('container_green', { color: 0x48633b, roughness: 0.72, metalness: 0.22 });
    this.std('pool_water', { color: 0x2f879e, roughness: 0.08, metalness: 0.4, envMapIntensity: 1.4 });
    this.std('tarp', { color: 0x3f5c50, roughness: 0.9 });

    // --- Vegetation & rocks ---
    this.std('trunk', { map: TEX.groundDetail, color: 0x584333, roughness: 0.95 });
    this.std('palm_trunk', { map: TEX.groundDetail, color: 0x8a765b, roughness: 0.92 });
    this.std('leaf_pine_a', { color: 0x1e3a2c, roughness: 0.92 });
    this.std('leaf_pine_b', { color: 0x2d4c36, roughness: 0.92 });
    this.std('leaf_broad_a', { color: 0x426334, roughness: 0.92 });
    this.std('leaf_broad_b', { color: 0x5c7b39, roughness: 0.92 });
    this.std('leaf_palm', { color: 0x3f6e3d, roughness: 0.9, side: THREE.DoubleSide });
    this.std('cactus', { color: 0x557553, roughness: 0.88 });
    this.std('shrub', { color: 0x6b703f, roughness: 0.94 });
    this.std('dry_shrub', { color: 0x8a7c54, roughness: 0.95 });
    this.std('rock', { map: TEX.groundDetail, color: 0x9b9082, roughness: 0.93, flatShading: true });
    this.std('rock_red', { map: TEX.groundDetail, color: 0xa56443, roughness: 0.94, flatShading: true });
    this.std('rock_dark', { map: TEX.groundDetail, color: 0x635c55, roughness: 0.94, flatShading: true });

    // --- Practical emissive lights ---
    this.std('lamp_pole', { color: 0x24282b, roughness: 0.5, metalness: 0.6 });
    const lampOn = this.std('lamp_on', { color: 0xfff0d0, emissive: 0xffd18a, emissiveIntensity: 0.05, roughness: 0.4 });
    this.nightMats.push({ mat: lampOn, base: 0.05, night: 9.0 });
    this.basic('lamp_off', { color: 0x23262a });
    this.basic('traffic_lamp_housing', { color: 0x191b1d });
    this.std('traffic_signal_glow', { color: 0x111111, emissive: 0xff2b1a, emissiveIntensity: 2.0, roughness: 0.4 });
    this.std('red_beacon', { color: 0x330000, emissive: 0xff2010, emissiveIntensity: 2.0, roughness: 0.4 });
    this.basic('neon_teal', { color: 0x2ce4d4, toneMapped: false });
    this.basic('neon_orange', { color: 0xff9b3d, toneMapped: false });
    this.basic('neon_pink', { color: 0xff4f9a, toneMapped: false });
    this.basic('neon_red', { color: 0xff3b2f, toneMapped: false });
    this.basic('neon_blue', { color: 0x4c8dff, toneMapped: false });
    this.basic('neon_white', { color: 0xfff3dc, toneMapped: false });
    this.basic('window_dark', { color: 0x10181d });
    this.std('glass_dark', { color: 0x142229, roughness: 0.08, metalness: 0.72, envMapIntensity: 1.4 });

    // --- Characters / small props ---
    this.std('skin_light', { color: 0xd7a583, roughness: 0.7 });
    this.std('skin_tan', { color: 0xa87554, roughness: 0.7 });
    this.std('skin_brown', { color: 0x6f4a36, roughness: 0.7 });
    this.std('fabric_dark', { color: 0x1e242a, roughness: 0.92 });
    this.std('fabric_blue', { color: 0x2d4863, roughness: 0.92 });
    this.std('fabric_khaki', { color: 0x9b8b6b, roughness: 0.92 });
    this.std('fabric_red', { color: 0x9a312e, roughness: 0.92 });
    this.std('fabric_white', { color: 0xe6e2d8, roughness: 0.9 });
    this.std('fabric_yellow', { color: 0xd9b021, roughness: 0.88 });
    this.std('fabric_orange', { color: 0xdf6b1e, roughness: 0.86 });
    this.std('fabric_teal', { color: 0x1c5a60, roughness: 0.9 });
    this.std('fabric_grey', { color: 0x5d646b, roughness: 0.92 });
    this.std('fabric_black', { color: 0x121417, roughness: 0.9 });
    this.std('fabric_camo', { color: 0x3d4938, roughness: 0.94 });
    this.std('shoe', { color: 0x17191c, roughness: 0.85 });
    this.std('police_uniform', { color: 0x1b2c44, roughness: 0.86 });
    this.std('police_vest', { color: 0xc9b434, roughness: 0.7 });
    this.std('gold_badge', { color: 0xdfb64a, roughness: 0.3, metalness: 0.9 });
    this.std('weapon_dark', { color: 0x1b1d20, roughness: 0.38, metalness: 0.8 });
    this.collectible = this.std('collectible', { color: 0xff8a2a, emissive: 0xff6a12, emissiveIntensity: 2.0, roughness: 0.35, metalness: 0.3 });

    // --- Vehicles ---
    this.lowPbr = this.std('low_pbr', { vertexColors: true, roughness: 0.42, metalness: 0.35, envMapIntensity: 1.25 });
    this.lowGlow = this.basic('low_glow', { vertexColors: true, toneMapped: false });
    this.tireMat = this.std('tire', { color: 0x0e0f11, roughness: 0.95, metalness: 0.0 });
    this.rimMat = this.std('rim', { color: 0xc6ccd2, roughness: 0.2, metalness: 0.94, envMapIntensity: 1.35 });
    this.carGlass = this.std('car_glass', {
      color: 0x0a161e, roughness: 0.05, metalness: 0.88, transparent: true, opacity: 0.76, envMapIntensity: 1.9,
    });
    this.chrome = this.std('chrome', { color: 0xd6dbe0, roughness: 0.14, metalness: 0.96, envMapIntensity: 1.4 });
    this.darkTrim = this.std('dark_trim', { color: 0x15171a, roughness: 0.62, metalness: 0.25 });
    this.std('police_white', { color: 0xe7ebee, roughness: 0.28, metalness: 0.45, envMapIntensity: 1.15 });
    this.std('ambulance_stripe', { color: 0xc52c24, roughness: 0.3, metalness: 0.4 });
    this.std('fire_gold', { color: 0xe0b13a, roughness: 0.3, metalness: 0.65 });
    this.std('hull_bottom', { color: 0x1c343c, roughness: 0.35, metalness: 0.35 });
    this.headlightMat = this.std('headlight', { color: 0xfff2d2, emissive: 0xffe2a8, emissiveIntensity: 1.4, roughness: 0.2, metalness: 0.1 });
    this.tailMat = this.std('taillight', { color: 0x4a0606, emissive: 0xff2a18, emissiveIntensity: 1.0, roughness: 0.25 });
    this.nightMats.push({ mat: this.headlightMat, base: 1.0, night: 3.2 });
    this.nightMats.push({ mat: this.tailMat, base: 0.7, night: 2.0 });
    this.policeRed = this.basic('police_red', { color: 0xff2418, toneMapped: false });
    this.policeBlue = this.basic('police_blue', { color: 0x2a6bff, toneMapped: false });
    this.amberLight = this.basic('amber_light', { color: 0xffa326, toneMapped: false });
    this.taxiSign = this.std('taxi_sign', { color: 0xffe08a, emissive: 0xffc63c, emissiveIntensity: 1.6, roughness: 0.4 });
    this.nightMats.push({ mat: this.taxiSign, base: 1.0, night: 2.6 });
    this.beacon = this.basic('beacon', { color: 0xff9a3a, transparent: true, opacity: 0.55, depthWrite: false, toneMapped: false, side: THREE.DoubleSide });
  }

  get(key: string): THREE.Material {
    const m = this.mats[key];
    if (!m) throw new Error(`Unknown material: ${key}`);
    return m;
  }

  has(key: string): boolean { return !!this.mats[key]; }

  vehiclePaint(hex: string): THREE.MeshPhysicalMaterial {
    let m = this.paints.get(hex);
    if (!m) {
      m = new THREE.MeshPhysicalMaterial({
        color: new THREE.Color(hex), roughness: 0.34, metalness: 0.5, envMapIntensity: 1.35,
        clearcoat: 1.0, clearcoatRoughness: 0.055,
      });
      this.paints.set(hex, m);
    }
    return m;
  }

  updateNight(night: number): void {
    const n = clamp(night, 0, 1);
    for (const entry of this.nightMats) {
      entry.mat.emissiveIntensity = lerp(entry.base, entry.night, n);
    }
    // Dim daytime window reflections slightly at night is handled by sky env map.
  }

  setWetness(w: number): void {
    const wet = clamp(w, 0, 1);
    this.asphalt.roughness = lerp(0.86, 0.3, wet);
    this.asphalt.envMapIntensity = lerp(0.75, 1.7, wet);
    this.asphalt.color.setRGB(lerp(1, 0.78, wet), lerp(1, 0.8, wet), lerp(1, 0.84, wet));
    this.sidewalk.roughness = lerp(0.9, 0.42, wet);
    this.sidewalk.envMapIntensity = lerp(0.6, 1.35, wet);
    this.sidewalk.color.setRGB(lerp(1, 0.82, wet), lerp(1, 0.84, wet), lerp(1, 0.88, wet));
    this.mats.lot_asphalt && ((this.mats.lot_asphalt as THREE.MeshStandardMaterial).roughness = lerp(0.9, 0.36, wet));
  }
}

let cached: GameMaterials | null = null;

export function getMaterials(anisotropy = 8): GameMaterials {
  if (!cached) cached = new GameMaterials(anisotropy);
  return cached;
}

export function resetMaterials(): void {
  cached = null;
}
