// Procedural articulated human characters: player, pedestrians, police, mission NPCs.
// Each rig is built from a handful of boxes on joint pivots and animated procedurally.
import * as THREE from 'three';
import type { GameMaterials } from '../world/materials';
import { roundedBoxGeo } from '../world/geometry';

export interface Look {
  skin: string; shirt: string; pants: string; shoes: string; hair: string;
  jacket?: string; hat?: string; accent?: string; vest?: string; female?: boolean; bulk?: number;
}

export const NAMED_LOOKS: Record<string, Look> = {
  // Rhea Calloway - protagonist: dark field jacket with an ember-orange lining, faded jeans.
  rhea: { skin: 'skin_tan', shirt: 'fabric_dark', jacket: 'fabric_dark', accent: 'fabric_orange', pants: 'fabric_blue', shoes: 'shoe', hair: 'wood_dark', female: true },
  // Jonah - Harborlight Diner cook and Rhea's old friend.
  jonah: { skin: 'skin_brown', shirt: 'fabric_white', jacket: 'fabric_teal', accent: 'fabric_white', pants: 'fabric_dark', shoes: 'shoe', hair: 'fabric_black', bulk: 1.12 },
  // Mama Sol - owner of the Rustwater Diner.
  sol: { skin: 'skin_tan', shirt: 'fabric_orange', jacket: 'fabric_orange', accent: 'awning_cream', pants: 'fabric_dark', shoes: 'shoe', hair: 'fabric_grey', female: true },
  // Bex - mechanic at Calloway Auto.
  bex: { skin: 'skin_light', shirt: 'fabric_grey', jacket: 'fabric_grey', accent: 'fabric_orange', pants: 'fabric_khaki', shoes: 'shoe', hair: 'fabric_red', female: true },
  // Detective Hale - Caligo PD, sharp and tired.
  hale: { skin: 'skin_tan', shirt: 'police_uniform', jacket: 'fabric_dark', accent: 'police_vest', pants: 'police_uniform', shoes: 'shoe', hair: 'fabric_grey', bulk: 1.06 },
  // Ronan Vane - the man behind Vanta Logistics.
  vane: { skin: 'skin_light', shirt: 'fabric_black', jacket: 'fabric_black', accent: 'fabric_red', pants: 'fabric_black', shoes: 'shoe', hair: 'fabric_grey', bulk: 1.05 },
  cop: { skin: 'skin_tan', shirt: 'police_uniform', jacket: 'police_uniform', accent: 'police_vest', pants: 'police_uniform', shoes: 'shoe', hair: 'fabric_dark', hat: 'police_uniform', bulk: 1.04 },
  thug: { skin: 'skin_tan', shirt: 'fabric_camo', jacket: 'fabric_black', accent: 'fabric_camo', pants: 'fabric_black', shoes: 'shoe', hair: 'fabric_black', bulk: 1.08 },
  clerk: { skin: 'skin_brown', shirt: 'fabric_khaki', jacket: 'fabric_khaki', accent: 'fabric_dark', pants: 'fabric_dark', shoes: 'shoe', hair: 'fabric_black' },
  sergeant: { skin: 'skin_light', shirt: 'police_uniform', jacket: 'police_uniform', accent: 'gold_badge', pants: 'police_uniform', shoes: 'shoe', hair: 'fabric_grey', bulk: 1.06 },
};

const SKINS = ['skin_light', 'skin_tan', 'skin_brown', 'skin_light', 'skin_tan'];
const SHIRTS = ['fabric_red', 'fabric_blue', 'fabric_teal', 'fabric_white', 'fabric_yellow', 'fabric_green_placeholder', 'fabric_orange', 'fabric_grey', 'fabric_khaki', 'fabric_dark'];
const PANTS = ['fabric_dark', 'fabric_blue', 'fabric_khaki', 'fabric_grey', 'fabric_black'];
const HAIRS = ['fabric_black', 'fabric_dark', 'wood_dark', 'fabric_grey', 'fabric_red'];
const JACKETS = ['fabric_dark', 'fabric_blue', 'fabric_grey', 'fabric_teal', 'fabric_red', 'fabric_black', ''];

export function randomCivilianLook(rand: () => number): Look {
  const pick = <T,>(arr: T[]): T => arr[Math.floor(rand() * arr.length) % arr.length];
  let shirt = pick(SHIRTS);
  if (shirt === 'fabric_green_placeholder') shirt = 'fabric_khaki';
  const jacket = pick(JACKETS);
  return {
    skin: pick(SKINS), shirt, jacket: jacket || undefined, accent: pick(['fabric_white', 'fabric_orange', 'fabric_teal', 'fabric_grey']),
    pants: pick(PANTS), shoes: pick(['shoe', 'shoe', 'fabric_white', 'wood']), hair: pick(HAIRS),
    female: rand() < 0.48, bulk: 0.94 + rand() * 0.16, hat: rand() < 0.14 ? pick(['fabric_dark', 'fabric_red', 'fabric_khaki']) : undefined,
  };
}

export type WeaponKind = 'none' | 'pistol' | 'smg' | 'shotgun';
export type AnimMode = 'locomotion' | 'aim' | 'swim' | 'sit' | 'work';

function box(w: number, h: number, d: number, mat: THREE.Material, x = 0, y = 0, z = 0): THREE.Mesh {
  // High-poly rounded body part: the box is tessellated with smooth fillets on every edge.
  const r = Math.min(w, h, d) * 0.34;
  const m = new THREE.Mesh(roundedBoxGeo(w, h, d, r, 2, 2), mat);
  m.position.set(x, y, z);
  m.castShadow = true;
  m.receiveShadow = false;
  return m;
}

export class HumanRig {
  readonly root = new THREE.Group();
  readonly body = new THREE.Group();
  private torso = new THREE.Group();
  private head = new THREE.Group();
  private armL = new THREE.Group();
  private armR = new THREE.Group();
  private foreL = new THREE.Group();
  private foreR = new THREE.Group();
  private legL = new THREE.Group();
  private legR = new THREE.Group();
  private shinL = new THREE.Group();
  private shinR = new THREE.Group();
  private handMount = new THREE.Group();
  private weapons: Partial<Record<WeaponKind, THREE.Group>> = {};
  private activeWeapon: WeaponKind = 'none';
  private phase = 0;
  private mode: AnimMode = 'locomotion';
  private aiming = false;
  private attackT = 0;
  private hurtT = 0;
  private lying = false;
  private speed = 0;
  private female: boolean;
  private readonly mats: GameMaterials;
  private hairMeshes: THREE.Mesh[] = [];
  private hatMeshes: THREE.Mesh[] = [];
  private hairColor: string;
  private hairStyle = 'short';
  private jacketMeshes: THREE.Mesh[] = [];
  private accentMeshes: THREE.Mesh[] = [];
  private pantsMeshes: THREE.Mesh[] = [];
  readonly eyeHeight = 1.62;

  constructor(look: Look, mats: GameMaterials) {
    this.mats = mats;
    this.hairColor = look.hair;
    const skin = mats.get(look.skin);
    const shirt = mats.get(look.shirt);
    const jacket = look.jacket ? mats.get(look.jacket) : null;
    const pants = mats.get(look.pants);
    const shoes = mats.get(look.shoes);
    const hair = mats.get(look.hair);
    const accent = look.accent ? mats.get(look.accent) : null;
    const bulk = look.bulk ?? 1.0;
    this.female = !!look.female;
    this.root.add(this.body);
    const sw = (this.female ? 0.9 : 1.0) * bulk;

    // Torso
    const hipY = 0.93;
    this.body.add(this.torso);
    this.torso.position.set(0, hipY, 0);
    const pelvis = box(0.36 * sw, 0.2, 0.23, pants, 0, 0.02, 0);
    this.body.add(pelvis);
    this.pantsMeshes.push(pelvis);
    const chestMat = jacket ?? shirt;
    const chest = box(0.44 * sw, 0.56, 0.25, chestMat, 0, 0.36, 0);
    this.torso.add(chest);
    this.jacketMeshes.push(chest);
    // Inner shirt V and accent stripe
    const inner = box(0.16 * sw, 0.4, 0.04, shirt, 0, 0.42, 0.125);
    this.torso.add(inner);
    if (accent) {
      const stripe = box(0.1 * sw, 0.22, 0.045, accent, 0.0, 0.44, 0.14);
      this.torso.add(stripe);
      const belt = box(0.4 * sw, 0.06, 0.25, accent, 0, 0.09, 0);
      this.torso.add(belt);
      this.accentMeshes.push(stripe, belt);
    }
    if (look.vest) {
      const vest = box(0.37 * sw, 0.42, 0.05, mats.get(look.vest), 0, 0.38, 0.15);
      this.torso.add(vest);
      const vestB = box(0.37 * sw, 0.42, 0.05, mats.get(look.vest), 0, 0.38, -0.15);
      this.torso.add(vestB);
    }
    // Shoulders
    const shoulders = box(0.52 * sw, 0.14, 0.24, chestMat, 0, 0.64, 0);
    this.torso.add(shoulders);
    this.jacketMeshes.push(shoulders);
    void hair;
    void look.hat;

    // Head
    this.torso.add(this.head);
    this.head.position.set(0, 0.68, 0);
    const neck = box(0.11, 0.1, 0.11, skin, 0, 0.03, 0);
    this.head.add(neck);
    const skull = box(0.235, 0.27, 0.25, skin, 0, 0.21, 0);
    this.head.add(skull);
    this.rebuildHair();
    // Eyes (tiny dark boxes) and brow
    const eyeMat = mats.get('fabric_black');
    this.head.add(box(0.035, 0.03, 0.02, eyeMat, 0.055, 0.235, 0.128));
    this.head.add(box(0.035, 0.03, 0.02, eyeMat, -0.055, 0.235, 0.128));
    this.head.add(box(0.06, 0.055, 0.05, skin, 0, 0.19, 0.135));
    this.setHat(look.hat ?? null);

    // Arms
    const armX = 0.28 * sw;
    const makeArm = (side: 1 | -1, arm: THREE.Group, fore: THREE.Group) => {
      this.torso.add(arm);
      arm.position.set(side * armX, 0.6, 0);
      this.torso.add(arm);
      const upper = box(0.125, 0.34, 0.14, chestMat, 0, -0.17, 0);
      arm.add(upper);
      this.jacketMeshes.push(upper);
      arm.add(fore);
      fore.position.set(0, -0.34, 0);
      const lower = box(0.11, 0.32, 0.12, jacket ? chestMat : shirt, 0, -0.16, 0);
      fore.add(lower);
      this.jacketMeshes.push(lower);
      const hand = box(0.095, 0.11, 0.1, skin, 0, -0.36, 0);
      fore.add(hand);
      // shoulder cap
      const cap = box(0.15, 0.12, 0.16, chestMat, 0, 0.01, 0);
      arm.add(cap);
      this.jacketMeshes.push(cap);
    };
    makeArm(1, this.armL, this.foreL);
    makeArm(-1, this.armR, this.foreR);
    this.foreR.add(this.handMount);
    this.handMount.position.set(0, -0.38, 0.02);

    // Weapons
    const wm = mats.get('weapon_dark');
    {
      const pistol = new THREE.Group();
      pistol.add(box(0.045, 0.07, 0.26, wm, 0, 0.03, 0.14));
      pistol.add(box(0.045, 0.13, 0.06, mats.get('dark_trim'), 0, -0.04, 0.02));
      this.weapons.pistol = pistol;
    }
    {
      const smg = new THREE.Group();
      smg.add(box(0.06, 0.09, 0.46, wm, 0, 0.03, 0.2));
      smg.add(box(0.045, 0.2, 0.06, wm, 0, -0.09, 0.14));
      smg.add(box(0.05, 0.16, 0.07, mats.get('dark_trim'), 0, -0.09, 0.02));
      this.weapons.smg = smg;
    }
    {
      const shotgun = new THREE.Group();
      shotgun.add(box(0.055, 0.08, 0.95, wm, 0, 0.03, 0.38));
      shotgun.add(box(0.065, 0.07, 0.28, mats.get('wood'), 0, -0.01, -0.1));
      shotgun.add(box(0.06, 0.06, 0.3, mats.get('dark_trim'), 0, -0.04, 0.42));
      this.weapons.shotgun = shotgun;
    }
    for (const k of Object.keys(this.weapons) as WeaponKind[]) {
      const g = this.weapons[k]!;
      g.visible = false;
      this.handMount.add(g);
    }

    // Legs
    const legX = 0.105 * sw;
    const makeLeg = (side: 1 | -1, leg: THREE.Group, shin: THREE.Group) => {
      this.body.add(leg);
      leg.position.set(side * legX, 0.92, 0);
      const thigh = box(0.165, 0.46, 0.19, pants, 0, -0.23, 0);
      leg.add(thigh);
      this.pantsMeshes.push(thigh);
      leg.add(shin);
      shin.position.set(0, -0.46, 0);
      const calf = box(0.145, 0.42, 0.16, pants, 0, -0.21, 0);
      shin.add(calf);
      this.pantsMeshes.push(calf);
      shin.add(box(0.155, 0.1, 0.29, shoes, 0, -0.43, 0.055));
    };
    makeLeg(1, this.legL, this.shinL);
    makeLeg(-1, this.legR, this.shinR);

    this.root.traverse((o) => { if ((o as THREE.Mesh).isMesh) { o.castShadow = true; o.receiveShadow = false; o.frustumCulled = true; } });
  }

  setWeapon(kind: WeaponKind): void {
    this.activeWeapon = kind;
    for (const k of Object.keys(this.weapons) as WeaponKind[]) {
      const g = this.weapons[k];
      if (g) g.visible = k === kind;
    }
  }

  get weapon(): WeaponKind { return this.activeWeapon; }

  private clearHeadMeshes(list: THREE.Mesh[]): void {
    for (const m of list) {
      m.removeFromParent();
      m.geometry.dispose();
    }
    list.length = 0;
  }

  private addHeadMesh(w: number, h: number, d: number, mat: THREE.Material, x: number, y: number, z: number): THREE.Mesh {
    const m = box(w, h, d, mat, x, y, z);
    this.head.add(m);
    return m;
  }

  private rebuildHair(): void {
    this.clearHeadMeshes(this.hairMeshes);
    if (this.hairStyle === 'bald') return;
    const mat = this.mats.get(this.hairColor);
    const add = (w: number, h: number, d: number, x: number, y: number, z: number): void => {
      this.hairMeshes.push(this.addHeadMesh(w, h, d, mat, x, y, z));
    };
    if (this.hairStyle === 'buzz') {
      add(0.25, 0.045, 0.265, 0, 0.355, -0.01);
      add(0.24, 0.1, 0.06, 0, 0.27, -0.115);
      return;
    }
    if (this.hairStyle === 'mohawk') {
      add(0.09, 0.17, 0.28, 0, 0.39, -0.01);
      add(0.24, 0.12, 0.055, 0, 0.27, -0.115);
      return;
    }
    add(0.255, 0.1, 0.27, 0, 0.36, -0.01);
    if (this.hairStyle === 'long') {
      add(0.25, 0.4, 0.08, 0, 0.12, -0.115);
      add(0.06, 0.3, 0.2, 0.125, 0.16, 0);
      add(0.06, 0.3, 0.2, -0.125, 0.16, 0);
      return;
    }
    if (this.hairStyle === 'bun') {
      add(0.25, 0.16, 0.075, 0, 0.25, -0.115);
      add(0.15, 0.15, 0.15, 0, 0.4, -0.17);
      return;
    }
    add(0.25, this.female ? 0.3 : 0.16, 0.07, 0, this.female ? 0.17 : 0.25, -0.115);
    if (this.female) {
      add(0.055, 0.22, 0.2, 0.12, 0.22, 0);
      add(0.055, 0.22, 0.2, -0.12, 0.22, 0);
    }
  }

  /** Change the procedural hair style ('short', 'long', 'bun', 'mohawk', 'buzz', 'bald'). */
  setHairstyle(style: string): void {
    this.hairStyle = style;
    this.rebuildHair();
  }

  setHairColor(colorKey: string): void {
    this.hairColor = colorKey;
    this.rebuildHair();
  }

  /** Put on a hat (material key) or remove it with null. */
  setHat(matKey: string | null): void {
    this.clearHeadMeshes(this.hatMeshes);
    if (!matKey) return;
    const mat = this.mats.get(matKey);
    this.hatMeshes.push(this.addHeadMesh(0.27, 0.09, 0.3, mat, 0, 0.4, 0));
    this.hatMeshes.push(this.addHeadMesh(0.22, 0.035, 0.12, mat, 0, 0.365, 0.19));
  }

  /** Recolour the jacket, accent trim and trousers of the rig. */
  setOutfitColors(jacketKey: string, accentKey: string, pantsKey: string): void {
    const jacketMat = this.mats.get(jacketKey);
    for (const m of this.jacketMeshes) m.material = jacketMat;
    if (this.accentMeshes.length) {
      const accentMat = this.mats.get(accentKey);
      for (const m of this.accentMeshes) m.material = accentMat;
    }
    const pantsMat = this.mats.get(pantsKey);
    for (const m of this.pantsMeshes) m.material = pantsMat;
  }

  triggerAttack(): void { this.attackT = 1; }
  triggerHurt(): void { this.hurtT = 1; }

  setMode(mode: AnimMode): void { this.mode = mode; }

  setAiming(a: boolean): void { this.aiming = a; }

  setLying(lying: boolean): void {
    if (this.lying === lying) return;
    this.lying = lying;
    this.body.rotation.x = lying ? -1.5 : 0;
    this.body.position.y = lying ? 0.22 : 0;
    if (lying) {
      this.armL.rotation.set(0, 0, -0.9);
      this.armR.rotation.set(0, 0, 0.9);
      this.legL.rotation.x = 0.1; this.legR.rotation.x = -0.1;
      this.shinL.rotation.x = 0; this.shinR.rotation.x = 0;
    }
  }

  get isLying(): boolean { return this.lying; }

  /** Animate the rig. speed in m/s, dt in seconds. */
  update(dt: number, speed: number, opts: { aiming?: boolean; sprint?: boolean; inAir?: boolean; weapon?: boolean } = {}): void {
    this.speed = speed;
    const aiming = opts.aiming ?? this.aiming;
    const run = speed > 3.4;
    const sprint = opts.sprint || speed > 5.6;
    const cadence = speed > 0.15 ? (run ? 1.85 : 2.5) : 0;
    this.phase += dt * Math.max(speed, 0.0001) * cadence * (sprint ? 1.05 : 1);
    const moving = speed > 0.18 && this.mode === 'locomotion';
    const amp = moving ? clamp01(speed > 5.6 ? 0.95 : run ? 0.78 : speed > 2.2 ? 0.62 : 0.42) : 0;
    const sw = Math.sin(this.phase) * amp;
    const sw2 = Math.cos(this.phase * 2);
    if (this.attackT > 0) this.attackT = Math.max(0, this.attackT - dt * 3.4);
    if (this.hurtT > 0) this.hurtT = Math.max(0, this.hurtT - dt * 2.6);
    if (this.lying) return;

    // Reset base pose
    let lL = 0, lR = 0, sL = 0.06, sR = 0.06, aL = 0, aR = 0, fL = -0.18, fR = -0.18;
    let torsoX = 0, torsoY = 0, headX = 0, bodyY = 0;

    if (this.mode === 'sit') {
      lL = -1.35; lR = -1.35; sL = 1.35; sR = 1.35; aL = -1.0; aR = -1.0; fL = -0.5; fR = -0.5;
    } else if (this.mode === 'work') {
      const t = performance.now() * 0.004;
      aL = -0.95 + Math.sin(t) * 0.28; aR = -0.88 - Math.sin(t) * 0.28;
      fL = -0.62; fR = -0.55;
      torsoX = 0.14 + Math.sin(t * 0.5) * 0.03; headX = 0.16;
    } else if (this.mode === 'swim') {
      const t = performance.now() * 0.003;
      lL = Math.sin(t) * 0.5 - 0.3; lR = -Math.sin(t) * 0.5 - 0.3; sL = 0.4; sR = 0.4;
      aL = -1.7 + Math.sin(t) * 0.7; aR = -1.7 - Math.sin(t) * 0.7; fL = -0.3; fR = -0.3;
      torsoX = 0.35;
      bodyY = Math.sin(t * 1.7) * 0.04;
    } else if (opts.inAir) {
      lL = -0.55; sL = 0.7; lR = 0.25; sR = 0.5; aL = -0.9; aR = -0.5; fL = -0.6; fR = -0.6;
    } else {
      lL = -sw; lR = sw;
      sL = Math.max(0, sw) * 1.05 + 0.06;
      sR = Math.max(0, -sw) * 1.05 + 0.06;
      aL = sw * 0.85;
      aR = -sw * 0.85;
      fL = -0.22 - Math.max(0, -sw) * 0.55;
      fR = -0.22 - Math.max(0, sw) * 0.55;
      torsoX = moving ? (sprint ? 0.2 : run ? 0.13 : 0.05) : 0.015 + Math.sin(performance.now() * 0.0016) * 0.012;
      torsoY = moving ? Math.sin(this.phase) * 0.07 : 0;
      bodyY = moving ? Math.abs(sw2) * 0.035 : 0;
      headX = moving ? -torsoX * 0.6 : 0;
    }

    if (aiming && this.mode === 'locomotion') {
      aR = -1.42; fR = -0.12; aL = -1.15; fL = -0.62; torsoY = 0.2; torsoX = 0.06; headX = -0.05;
    }
    if (this.attackT > 0 && this.mode === 'locomotion' && !this.activeWeapon) {
      const p = Math.sin((1 - this.attackT) * Math.PI);
      aR = -1.7 * p; fR = -0.25 - 0.5 * (1 - p); torsoY = 0.45 * p; torsoX = 0.1 * p;
    }
    if (this.hurtT > 0) {
      torsoX -= this.hurtT * 0.22; headX -= this.hurtT * 0.2;
    }

    this.legL.rotation.x = lL; this.legR.rotation.x = lR;
    this.shinL.rotation.x = sL; this.shinR.rotation.x = sR;
    this.armL.rotation.x = aL; this.armR.rotation.x = aR;
    this.foreL.rotation.x = fL; this.foreR.rotation.x = fR;
    this.armL.rotation.z = 0.07; this.armR.rotation.z = -0.07;
    this.torso.rotation.x = torsoX; this.torso.rotation.y = torsoY;
    this.head.rotation.x = headX;
    this.body.position.y = bodyY;
  }
}

function clamp01(v: number): number { return v < 0 ? 0 : v > 1 ? 1 : v; }

/** Returns the height of a rig's head (for dialogue camera framing, etc.) */
export const CHARACTER_HEIGHT = 1.84;
