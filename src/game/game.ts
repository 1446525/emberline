// EMBERLINE - game orchestrator: world streaming, third-person player, vehicles, combat,
// traffic, pedestrians, police, interiors, campaign, HUD, audio, saving and debug hooks.
import * as THREE from 'three';
import { EffectComposer } from 'three/examples/jsm/postprocessing/EffectComposer.js';
import { RenderPass } from 'three/examples/jsm/postprocessing/RenderPass.js';
import { UnrealBloomPass } from 'three/examples/jsm/postprocessing/UnrealBloomPass.js';
import { OutputPass } from 'three/examples/jsm/postprocessing/OutputPass.js';
import { ShaderPass } from 'three/examples/jsm/postprocessing/ShaderPass.js';
import { GTAOPass } from 'three/examples/jsm/postprocessing/GTAOPass.js';
import { FilmGradeShader } from '../world/postfx';
import {
  AIRSTRIP, CITY, DEFAULT_SETTINGS, FARMS, GAME_VERSION, LAKE, PINEHAVEN, QUALITY_PRESETS, REFINERY, RUSTWATER, SPAWN, START_TIME_HOURS,
  VEHICLE_SPECS, WEAPONS, WEAPON_BY_ID, WORLD,
  type QualityId, type QualityPreset, type Settings, type WeaponSpec,
} from '../config';
import { angleDelta, clamp, hash2, lerp } from '../core/rng';
import { getMaterials, type GameMaterials } from '../world/materials';
import { CollisionWorld } from '../world/collision';
import { ChunkManager } from '../world/chunks';
import { Environment, type WeatherId } from '../world/environment';
import { districtAtPoint } from '../world/city';
import { groundHeightAt, regionAt, surfaceTypeAt, terrainHeight, WATER_LEVEL } from '../world/terrain';
import { blockBounds, cityNodeExists, cityZLine, COLLECTIBLES, inHarborWater, POI, SPECIAL_SITES, type SpecialSite } from '../world/layout';
import { allBuildings, buildingByKey, buildingCount, buildingSummary, interiorHandleForBuilding, nearbyBuildings, nearestBuildingDoor, type BuildingRecord } from '../world/buildings';
import { ParticleSystem } from '../world/particles';
import { Input, type ActionName, type InputSnapshot } from './input';
import { GameUI, formatTime, type DialogOption, type PanelName } from './ui';
import { HumanRig, NAMED_LOOKS, type WeaponKind } from './characters';
import { AudioSystem } from './audio';
import { VehicleManager } from './vehicles';
import { IDLE_CONTROLS, VehicleEntity, vehControls } from './vehiclePhysics';
import { PedManager, turnToward, type Ped } from './pedestrians';
import { TrafficManager } from './traffic';
import { PoliceSystem } from './police';
import { InteriorManager, INTERIORS, INTERIOR_Y, type InteriorId } from './interiors';
import { STREET_COOLDOWN, STREET_KIND_LABELS, StreetManager, streetPropPrompt, taxiDestinations, type StreetProp, type TaxiDestination } from './street';
import { MISSION_BY_ID, MISSION_DEFS, MissionSystem, type MissionCtx, type MissionDef } from './missions';
import { drawMinimap, drawWorldMap, type MapMarker } from './mapview';
import { ROADS } from '../world/roads';
import { OUTFIT_COLORS, SHOP_GREETINGS, shopItems, type ShopItemDef, type ShopSite } from '../world/shops';
import { containerLabel } from './interiorContent';

type GameState = 'title' | 'loading' | 'playing';

const SAVE_KEY = 'emberline.save.v1';
const SETTINGS_KEY = 'emberline.settings.v1';
const NPC_START_IDS = new Set(['homecoming', 'ledger', 'undertow', 'rustwater', 'emberline', 'courier', 'bounty']);
const IDLE_HANDBRAKE = vehControls(0, 0, 0, true);
const DOOR_SITES = SPECIAL_SITES.filter((s) => s.interiorId && s.kind !== 'tower');
const TAXI_FARE = 25;

interface PlayerState {
  x: number; y: number; z: number;
  vx: number; vy: number; vz: number;
  heading: number;
  onGround: boolean;
  swimming: boolean;
  sprinting: boolean;
  aiming: boolean;
  alive: boolean;
  health: number; maxHealth: number;
  armor: number;
  stamina: number;
  inVehicle: VehicleEntity | null;
  insideInterior: InteriorId | string | null;
  interiorReturn: { x: number; z: number; heading: number } | null;
  weaponIndex: number;
  owned: Set<string>;
  mag: Record<string, number>;
  reserve: Record<string, number>;
  medkits: number;
  cash: number;
  bank: number;
  hairstyle: string;
  hat: string;
  outfit: string;
  fireT: number;
  reloadT: number;
  stepT: number;
  hurtFlashT: number;
  hurtCooldown: number;
}

interface SaveData {
  v: number;
  cash: number; bank?: number; health: number; armor: number;
  owned: string[]; mag: Record<string, number>; reserve: Record<string, number>; medkits: number;
  hairstyle?: string; hat?: string; outfit?: string;
  caches: string[];
  completed: string[]; flags: Record<string, boolean>; bestRace: number;
  bestStadium?: number; bestMarket?: number;
  x: number; z: number; heading: number;
  timeHours: number; weather: string;
  playtime: number;
}

interface RandomEvent {
  active: boolean;
  kind: '' | 'mugging' | 'stranded';
  x: number; z: number;
  t: number;
  thug: Ped | null;
  victim: Ped | null;
  car: VehicleEntity | null;
  rewarded: boolean;
}

export class Game {
  readonly root: HTMLElement;
  readonly uiRoot: HTMLElement;
  readonly renderer: THREE.WebGLRenderer;
  readonly scene = new THREE.Scene();
  readonly camera: THREE.PerspectiveCamera;
  private composer: EffectComposer;
  private bloomPass: UnrealBloomPass;
  private gradePass: ShaderPass;
  private gtaoPass: GTAOPass | null = null;
  readonly mats: GameMaterials;
  readonly collision = new CollisionWorld();
  readonly worldRoot = new THREE.Group();
  readonly chunks: ChunkManager;
  readonly env: Environment;
  settings: Settings = { ...DEFAULT_SETTINGS };
  state: GameState = 'title';
  errors: string[] = [];
  isMobile = /iPhone|iPad|iPod|Android/i.test(navigator.userAgent);

  readonly input = new Input();
  readonly audio = new AudioSystem();
  ui!: GameUI;
  readonly vehicles: VehicleManager;
  readonly peds: PedManager;
  readonly traffic: TrafficManager;
  readonly police: PoliceSystem;
  readonly interiors: InteriorManager;
  readonly street: StreetManager;
  readonly missions = new MissionSystem();
  rhea!: HumanRig;
  private fx!: ParticleSystem;
  private sparks!: ParticleSystem;
  private seatedProp: StreetProp | null = null;
  private taxiRide: {
    taxi: VehicleEntity;
    points: Array<{ x: number; z: number }>;
    idx: number;
    speed: number;
    dest: TaxiDestination;
    heading: number;
  } | null = null;

  readonly player: PlayerState = {
    x: SPAWN.x, y: 0, z: SPAWN.z, vx: 0, vy: 0, vz: 0, heading: SPAWN.heading, onGround: true, swimming: false,
    sprinting: false, aiming: false, alive: true, health: 100, maxHealth: 100, armor: 0, stamina: 1,
    inVehicle: null, insideInterior: null, interiorReturn: null, weaponIndex: 1, owned: new Set(['fists', 'pistol']),
    mag: { pistol: 12 }, reserve: { pistol: 36 }, medkits: 1, cash: 0, bank: 0, hairstyle: 'short', hat: '', outfit: 'original', fireT: 0, reloadT: 0, stepT: 0, hurtFlashT: 0, hurtCooldown: 0,
  };

  // Camera
  private camYaw = SPAWN.heading;
  private camPitch = 0.24;
  private camDist = 4.7;
  private camLook = new THREE.Vector3();
  private lookIdle = 10;
  private shakeT = 0; private shakeAmp = 0;
  private lastNear = 0.28;
  private titleFov = 50;

  // Runtime
  private raf = 0;
  private lastT = 0;
  private playtime = 0;
  private ready = false;
  private loadProgress = 0;
  private titleEl: HTMLElement | null = null;
  private titleLoadText = '';
  private titleBuilt = false;
  private pendingRespawn: 'wasted' | 'busted' | null = null;
  private inp!: InputSnapshot;
  private panel: PanelName = null;
  private dialogActions: Record<string, () => void> = {};
  private elevatorDialogOpen = false;
  private pendingStartLoad = false;
  private lastPromptKey: string | null = null;
  private fpsAccum = 0; private fpsFrames = 0; private fps = 0;
  private titleTime = 0;
  private lastThrottle = 0;
  private mapRefreshT = 0;
  private verboseDebug: boolean = new URLSearchParams(location.search).get('debug') === '1';
  private tmpV = new THREE.Vector3();
  private tmpV2 = new THREE.Vector3();

  // Caches
  private cacheMeshes: THREE.Mesh[] = [];
  private caches = new Set<string>();
  private cacheGroup = new THREE.Group();

  // Random events
  private event: RandomEvent = { active: false, kind: '', x: 0, z: 0, t: 0, thug: null, victim: null, car: null, rewarded: false };
  private eventTimer = 55;
  // Remaining stock per generated shop (sold-out state persists for the session).
  private shopStock = new Map<string, Map<string, number>>();

  constructor(root: HTMLElement, uiRoot: HTMLElement) {
    this.root = root;
    this.uiRoot = uiRoot;
    const preset = QUALITY_PRESETS[this.settings.quality];
    this.loadSettings();
    const p0 = QUALITY_PRESETS[this.settings.quality];
    this.renderer = new THREE.WebGLRenderer({ antialias: p0.antialias, powerPreference: 'high-performance', alpha: false });
    this.renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, p0.pixelRatio));
    this.renderer.outputColorSpace = THREE.SRGBColorSpace;
    this.renderer.toneMapping = THREE.ACESFilmicToneMapping;
    this.renderer.toneMappingExposure = 1.0;
    this.renderer.shadowMap.enabled = p0.shadows > 0;
    this.renderer.shadowMap.type = THREE.PCFSoftShadowMap;
    root.appendChild(this.renderer.domElement);
    this.renderer.domElement.id = 'game-canvas';
    this.renderer.domElement.setAttribute('tabindex', '0');
    this.camera = new THREE.PerspectiveCamera(this.settings.fov, 16 / 9, 0.28, 6500);
    // Post-processing chain: multisampled HDR target -> bloom on bright emissives/sun glints -> ACES output.
    const rtW = Math.max(2, Math.floor((this.root.clientWidth || window.innerWidth || 1280) * this.renderer.getPixelRatio()));
    const rtH = Math.max(2, Math.floor((this.root.clientHeight || window.innerHeight || 720) * this.renderer.getPixelRatio()));
    const hdrTarget = new THREE.WebGLRenderTarget(rtW, rtH, { type: THREE.HalfFloatType, samples: p0.antialias ? 4 : 0 });
    this.composer = new EffectComposer(this.renderer, hdrTarget);
    this.composer.addPass(new RenderPass(this.scene, this.camera));
    // Ground-truth ambient occlusion on the Ultra preset (the preset's `ao` flag).
    try {
      const gtao = new GTAOPass(this.scene, this.camera, rtW, rtH) as any;
      gtao.output = (GTAOPass as any).OUTPUT ? (GTAOPass as any).OUTPUT.Default : 0;
      if (typeof gtao.updateGtaoMaterial === 'function') {
        gtao.updateGtaoMaterial({ radius: 0.55, distanceExponent: 1.2, thickness: 1.0, scale: 1.0, samples: 12, distanceFallOff: 1.0, screenSpaceRadius: false });
      }
      if (typeof gtao.updatePdMaterial === 'function') {
        gtao.updatePdMaterial({ lumaPhi: 10, depthPhi: 2, normalPhi: 3, radius: 4, radiusExponent: 1, rings: 2, samples: 12, sqrtSamples: 6 });
      }
      gtao.enabled = p0.ao;
      this.gtaoPass = gtao;
      this.composer.addPass(gtao);
    } catch {
      this.gtaoPass = null;
    }
    this.bloomPass = new UnrealBloomPass(new THREE.Vector2(rtW, rtH), 0.4, 0.7, 0.86);
    this.composer.addPass(this.bloomPass);
    this.composer.addPass(new OutputPass());
    this.gradePass = new ShaderPass(FilmGradeShader as any);
    this.composer.addPass(this.gradePass);
    this.mats = getMaterials(Math.min(8, this.renderer.capabilities.getMaxAnisotropy(), p0.anisotropy));
    this.worldRoot.name = 'world';
    this.scene.add(this.worldRoot);
    this.chunks = new ChunkManager(this.worldRoot, this.mats, this.collision);
    this.env = new Environment(this.scene, this.renderer, p0, this.mats);
    void preset;

    // --- Gameplay systems -------------------------------------------------
    this.fx = new ParticleSystem(this.scene, p0.particles, false);
    this.sparks = new ParticleSystem(this.scene, Math.max(90, Math.floor(p0.particles * 0.6)), true);
    this.vehicles = new VehicleManager(this.mats);
    this.scene.add(this.vehicles.root);
    this.vehicles.setCollision(this.collision);
    this.peds = new PedManager(this.mats, this.collision, {
      floorAt: (x, z, y) => groundHeightAt(x, z, y),
      pickSidewalkTarget: (x, z, out) => this.pickSidewalkTarget(x, z, out),
      onEnemyShoot: (ped, dist) => this.onEnemyShoot(ped, dist, ped.kind === 'thug' ? 'thug' : 'cop'),
      onPedHurt: (ped, byPlayer) => this.onPedHurt(ped, byPlayer),
      onPedDied: (ped, byPlayer) => this.onPedDied(ped, byPlayer),
    });
    this.scene.add(this.peds.root);
    this.traffic = new TrafficManager(this.vehicles);
    this.traffic.onVehicleHorn = (x, z) => { if (Math.hypot(x - this.player.x, z - this.player.z) < 40) this.audio.horn(); };
    this.police = new PoliceSystem(this.vehicles, this.peds, this.collision, this.scene, this.mats);
    this.police.hooks = {
      onOfficerShoot: (ped, dist, source) => this.onEnemyShoot(ped, dist, source),
      onBusted: () => this.onBusted(),
      onRadio: (text) => { if (this.ready) this.ui.feed('RADIO · ' + text, 'warn'); },
    };
    this.interiors = new InteriorManager(this.scene, this.mats, this.collision, this.peds);
    this.street = new StreetManager(this.scene, this.mats, this.collision);
    this.street.onToppleImpact = (prop, strength) => {
      this.audio.impact(5 * strength);
      this.dustBurst(prop.def.x, prop.def.z, prop.def.kind === 'mailbox' ? 'paper' : 'dust', strength);
    };
    this.chunks.onChunkBuilt = (chunk) => this.street.loadChunk(chunk.cx, chunk.cz);
    this.chunks.onChunkUnloaded = (chunk) => this.street.unloadChunk(chunk.cx, chunk.cz);
    this.setupVehicleHooks();
    this.scene.add(this.cacheGroup);

    // Player rig + collectibles + POI vehicles
    this.rhea = new HumanRig(NAMED_LOOKS.rhea, this.mats);
    this.rhea.setWeapon('pistol');
    this.scene.add(this.rhea.root);
    this.buildCaches();
    this.spawnPoiVehicles();
    this.player.y = groundHeightAt(this.player.x, this.player.z, 999);

    // --- UI & input ---------------------------------------------------------
    this.ui = new GameUI(uiRoot, this.input);
    this.ui.ensureTouch();
    this.input.attach(this.renderer.domElement, uiRoot);
    this.ui.bindLookCanvas(this.renderer.domElement);
    this.input.onFirstGesture = () => { void this.audio.init().then(() => this.audio.setVolumes(this.settings.musicVolume, this.settings.sfxVolume)); };
    this.ui.cb = {
      onPanelChange: (panel) => { this.panel = panel; this.input.enabled = !this.ui.blocking; },
      onSetting: (key, value) => this.onSettingChanged(key, value),
      onSave: () => { const ok = this.saveGame(); this.ui.toast(ok ? 'Game saved' : 'Save failed (storage unavailable)', ok ? 'success' : 'fail'); },
      onQuit: () => { this.saveSettings(); try { window.location.reload(); } catch { /* ignore */ } },
      onWastedContinue: () => this.respawn(),
      onDialogOption: (id) => this.onDialogOption(id),
      onTouchUse: () => { /* handled through input */ },
    };
    this.ui.setSettings(this.settings);
    this.ui.setHudVisible(false);
    this.audio.setVolumes(this.settings.musicVolume, this.settings.sfxVolume);
    this.env.onLightning = () => this.audio.thunder();
    this.env.onWeatherChange = (id) => { if (this.ready) { const label = this.env.getWeatherLabel(); if (this.playtime > 2) this.ui.feed(`Weather: ${label}`, 'info'); void id; } };
    this.applySettingsRuntime();

    window.addEventListener('error', (e) => this.pushError(e.message));
    window.addEventListener('unhandledrejection', (e) => this.pushError(String(e.reason)));
    window.addEventListener('resize', () => this.resize());
    // Keyboard control for the elevator floor panel while the dialog is open.
    window.addEventListener('keydown', (e) => {
      if (!this.elevatorDialogOpen || !this.ui?.dialogOpen) return;
      const dialog = this.ui.dialog;
      if (!dialog) return;
      if (dialog.speaker !== 'Elevator') { this.elevatorDialogOpen = false; return; }
      if (e.code === 'Escape' || e.code === 'KeyP') {
        e.preventDefault();
        this.closeDialogWith('close');
        return;
      }
      if (e.code === 'ArrowDown' || e.code === 'ArrowUp') {
        const btns = Array.from(document.querySelectorAll<HTMLButtonElement>('.dialog-opt:not([disabled])'));
        if (btns.length === 0) return;
        e.preventDefault();
        const cur = btns.indexOf(document.activeElement as HTMLButtonElement);
        const dir = e.code === 'ArrowDown' ? 1 : -1;
        const next = btns[(cur + dir + btns.length) % btns.length];
        next?.focus();
        return;
      }
      if (e.code === 'Enter') {
        const focused = document.activeElement as HTMLElement | null;
        const target = focused && focused.classList.contains('dialog-opt')
          ? focused as HTMLButtonElement
          : document.querySelector<HTMLButtonElement>('.dialog-opt:not([disabled])');
        if (target && !target.disabled) {
          e.preventDefault();
          target.click();
        }
        return;
      }
      let n = -1;
      if (e.code.startsWith('Digit')) n = parseInt(e.code.slice(5), 10);
      else if (e.code.startsWith('Numpad')) n = parseInt(e.code.slice(6), 10);
      if (n >= 1 && n <= dialog.options.length) {
        const opt = dialog.options[n - 1];
        if (opt && !opt.disabled) {
          e.preventDefault();
          this.onDialogOption(opt.id);
        }
      }
    });
    this.resize();
    this.buildTitleDom();
    this.lastT = performance.now();
    this.loop = this.loop.bind(this);
    this.raf = requestAnimationFrame(this.loop);
  }

  // ===========================================================================
  // Setup helpers
  // ===========================================================================

  private setupVehicleHooks(): void {
    this.vehicles.hooks = {
      onImpact: (v, strength, x, z, kind) => {
        if (strength < 4.5) return;
        const d = Math.hypot(v.x - this.player.x, v.z - this.player.z);
        if (strength > 5.5 && d < 90) {
          this.audio.impact(strength * clamp(1 - d / 95, 0.15, 1));
          if (d < 45) {
            this.sparks.emit({ x, y: v.y + 0.6, z, count: 7, speed: 5, life: 0.4, size0: 0.22, size1: 0.04, color0: '#ffd27a', color1: '#ff7a2a', gravity: -9 });
            this.fx.emit({ x, y: v.y + 0.7, z, count: 3, speed: 1.2, life: 0.7, size0: 0.5, size1: 1.4, color0: '#8b8f96', color1: '#3b3f46', alpha0: 0.35, alpha1: 0, gravity: 0.6 });
          }
          if (v === this.player.inVehicle || d < 16) this.addShake(Math.min(0.35, strength * 0.018));
        }
        if (kind === 'water' && d < 60) this.audio.splash();
      },
      onWreckTick: (v, dt) => this.onWreckTick(v, dt),
      onVehicleCollision: (a, b, strength, x, z) => {
        const d = Math.hypot(x - this.player.x, z - this.player.z);
        if (d < 70) {
          this.audio.impact(strength * clamp(1 - d / 75, 0.12, 1));
          this.sparks.emit({ x, y: Math.max(a.y, b.y) + 0.7, z, count: 9, speed: 6, life: 0.45, size0: 0.24, size1: 0.05, color0: '#ffe0a0', color1: '#ff7a2a', gravity: -9 });
          if (a === this.player.inVehicle || b === this.player.inVehicle || d < 20) this.addShake(Math.min(0.4, strength * 0.02));
        }
        // Player ramming a police vehicle is a crime
        const pv = this.player.inVehicle;
        if (pv && (a === pv || b === pv)) {
          const other = a === pv ? b : a;
          if (other.owner === 'police') this.copAssault(other.x, other.z, 2);
        }
      },
    };
  }

  private onWreckTick(v: VehicleEntity, dt: number): void {
    const d = Math.hypot(v.x - this.player.x, v.z - this.player.z);
    if (d > 120) return;
    if (v.burnTimer < 6 && Math.random() < dt * 14) {
      const dark = v.burnTimer > 1.2;
      this.fx.emit({
        x: v.x + (Math.random() - 0.5) * 1.2, y: v.y + v.spec.height * 0.75, z: v.z + (Math.random() - 0.5) * 1.2,
        count: 1, speed: 0.8, life: dark ? 2.2 : 1.4, size0: 0.7, size1: 2.4, vy: 1.6 + Math.random(),
        color0: dark ? '#3a3d44' : '#ff9a3c', color1: dark ? '#1b1d22' : '#ff4a1a', alpha0: 0.55, alpha1: 0, gravity: 0.3, drag: 0.4, vx: v.vx * 0.25, vz: v.vz * 0.25,
      });
    }
    if (v.burnTimer < 3 && Math.random() < dt * 8) {
      this.sparks.emit({ x: v.x, y: v.y + v.spec.height * 0.6, z: v.z, count: 1, speed: 2.2, life: 0.5, size0: 0.7, size1: 0.2, vy: 2.4, color0: '#ffd27a', color1: '#ff5a1a', alpha0: 0.8 });
    }
    if (v.burnTimer > 5.5 && !v.exploded) {
      v.exploded = true;
      this.explodeVehicle(v);
    }
  }

  private explodeVehicle(v: VehicleEntity): void {
    const d = Math.hypot(v.x - this.player.x, v.z - this.player.z);
    this.sparks.emit({ x: v.x, y: v.y + 1.0, z: v.z, count: 26, speed: 15, life: 0.9, size0: 2.2, size1: 0.2, color0: '#fff1c0', color1: '#ff521a', gravity: -4, alpha0: 1 });
    this.fx.emit({ x: v.x, y: v.y + 1.4, z: v.z, count: 16, speed: 6, life: 2.6, size0: 2.2, size1: 6.0, vy: 3.2, color0: '#2a2c31', color1: '#0c0d10', alpha0: 0.7, alpha1: 0, gravity: 1.2, drag: 0.7 });
    if (d < 220) this.audio.explosion();
    this.addShake(clamp(1 - d / 70, 0, 0.7));
    // Damage nearby entities
    for (const q of this.peds.peds) {
      if (q.dead) continue;
      const dd = Math.hypot(q.x - v.x, q.z - v.z);
      if (dd < 8.5) this.peds.damage(q, 150 * (1 - dd / 9), v.x, v.z, false);
    }
    for (const o of this.vehicles.vehicles) {
      if (o === v || o.dead) continue;
      const dd = Math.hypot(o.x - v.x, o.z - v.z);
      if (dd < 7) o.applyDamage(48 * (1 - dd / 8));
    }
    if (this.player.alive) {
      if (this.player.inVehicle === v) {
        this.damagePlayer(500, 'other', v.x, v.z);
      } else if (d < 8.5) {
        this.damagePlayer(70 * (1 - d / 9), 'other', v.x, v.z);
      }
    }
  }

  private spawnPoiVehicles(): void {
    const vm = this.vehicles;
    const add = (spec: string, x: number, z: number, heading: number, color: string, label: string) =>
      vm.spawn(spec, x, z, heading, { color, owner: 'parked', label, noDespawn: true });
    // Street lines for the fixed POI parking
    const safeStreetZ = cityZLine(22) - 4.5;
    const quayZ = cityZLine(45) + 6;
    const precinctStreetZ = cityZLine(21) - 4.5;
    // Rhea's own car outside the apartment
    add('muscle', POI.safehouseDoor.exitX + 22, safeStreetZ, Math.PI / 2, '#c4461c', 'Caligo Ember GT');
    // Harborlight Diner taxi on Docklands Boulevard
    add('taxi', POI.dinerDoor.exitX + 38, quayZ, Math.PI / 2, '#e7b51d', 'Caligo Cab');
    // Calloway Auto customer car
    add('sports', POI.garageService.x + 14, safeStreetZ, Math.PI / 2, '#b8bcc2', 'Vesper V12');
    add('sedan', POI.dinerDoor.exitX - 62, quayZ, -Math.PI / 2, '#203a52', 'Caligo L4');
    // Precinct cruisers
    add('police', POI.precinctDoor.x - 14, precinctStreetZ, Math.PI / 2, '#171b20', 'Caligo PD');
    add('police', POI.precinctDoor.x + 14, precinctStreetZ, Math.PI / 2, '#171b20', 'Caligo PD');
    // Emergency vehicles near St. Orra hospital (Larkfield)
    add('ambulance', POI.hospital.x + 90, POI.hospital.z + 4, Math.PI / 2, '#e9e9e4', 'St. Orra Ambulance');
    add('fire', POI.hospital.x + 58, POI.hospital.z + 4, Math.PI / 2, '#b7221d', 'Caligo Fire Engine');
    // Rustwater & Pinehaven
    add('pickup', RUSTWATER.xs[0] + 100, RUSTWATER.mainZ + 4, Math.PI / 2, '#5a2a22', 'Foundry 250');
    add('sedan', RUSTWATER.xs[2], RUSTWATER.mainZ - 4, -Math.PI / 2, '#e6e2d8', 'Caligo L4');
    add('pickup', PINEHAVEN.xs[0] + 250, PINEHAVEN.mainZ + 2.5, Math.PI / 2, '#2d3c4e', 'Foundry 250');
    add('suv', PINEHAVEN.xs[1] + 40, PINEHAVEN.mainZ - 102.5, -Math.PI / 2, '#304c3e', 'Northgate Trail');
    // Airstrip & refinery
    add('pickup', POI.airstripPickup.x - 7, POI.airstripPickup.z, Math.PI / 2, '#d9d5c8', 'Foundry 250');
    add('van', REFINERY.minX + 8, 2504, Math.PI / 2, '#2a6d73', 'Vanta Courier Van');
    // Boats: harbor (Caligo Bay) and Lake Sable
    add('boat', -6433, 6452, 0, '#e8e4d8', 'Sable Skiff');
    add('boat', -6833, 6484, 0, '#1e5c6a', 'Sable Skiff');
    add('boat', -672, LAKE.z + 312, Math.PI, '#b52d25', 'Sable Skiff');
  }

  private buildCaches(): void {
    for (let i = 0; i < COLLECTIBLES.length; i++) {
      const c = COLLECTIBLES[i];
      const baseY = c.y !== undefined ? c.y + 1.05 : groundHeightAt(c.x, c.z, 999) + 1.05;
      const geo = new THREE.OctahedronGeometry(0.36, 0);
      const m = new THREE.Mesh(geo, this.mats.collectible);
      m.position.set(c.x, baseY, c.z);
      m.userData.baseY = baseY;
      m.userData.index = i;
      this.cacheGroup.add(m);
      this.cacheMeshes.push(m);
    }
  }

  // ===========================================================================
  // Settings / persistence
  // ===========================================================================

  private loadSettings(): void {
    try {
      const raw = localStorage.getItem(SETTINGS_KEY);
      if (raw) {
        const data = JSON.parse(raw) as Partial<Settings>;
        this.settings = { ...DEFAULT_SETTINGS, ...data };
        if (!(this.settings.quality in QUALITY_PRESETS)) this.settings.quality = DEFAULT_SETTINGS.quality;
      }
    } catch { /* ignore */ }
  }

  private saveSettings(): void {
    try { localStorage.setItem(SETTINGS_KEY, JSON.stringify(this.settings)); } catch { /* ignore */ }
  }

  private onSettingChanged<K extends keyof Settings>(key: K, value: Settings[K]): void {
    (this.settings as Settings)[key] = value;
    this.applySettingsRuntime();
    this.saveSettings();
  }

  private applySettingsRuntime(): void {
    this.ui?.setSettings(this.settings);
    this.camera.fov = this.settings.fov;
    this.camera.updateProjectionMatrix();
    this.audio.setVolumes(this.settings.musicVolume, this.settings.sfxVolume);
    if (this.ui) this.ui.updateFps(this.fps);
  }

  applyQuality(): void {
    const preset = QUALITY_PRESETS[this.settings.quality];
    this.renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, preset.pixelRatio));
    this.renderer.shadowMap.enabled = preset.shadows > 0;
    (this.env as unknown as { quality: QualityPreset }).quality = preset;
    this.env.sunLight.castShadow = preset.shadows > 0;
    if (preset.shadows > 0) {
      this.env.sunLight.shadow.mapSize.set(preset.shadows, preset.shadows);
    }
    const fog = this.scene.fog as THREE.FogExp2;
    if (fog) fog.density = preset.fogDensity;
    this.chunks.applyLod(this.player.x, this.player.z, preset);
    this.resize();
    this.ui.setSettings(this.settings);
  }

  setQuality(q: string): void {
    if (!(q in QUALITY_PRESETS)) return;
    this.settings.quality = q as QualityId;
    this.applyQuality();
    this.saveSettings();
  }

  private hasSave(): boolean {
    try { return !!localStorage.getItem(SAVE_KEY); } catch { return false; }
  }

  saveGame(): boolean {
    if (!this.ready) return false;
    const p = this.player;
    let x = p.x, z = p.z;
    if (p.insideInterior) {
      const curB = this.interiors.currentBuilding();
      if (curB) { x = curB.exitX; z = curB.exitZ; }
      else { x = POI.safehouseDoor.exitX; z = POI.safehouseDoor.exitZ + 1.4; }
    }
    const data: SaveData = {
      v: 1, cash: p.cash, bank: p.bank, health: Math.max(20, Math.round(p.health)), armor: Math.round(p.armor),
      owned: Array.from(p.owned), mag: { ...p.mag }, reserve: { ...p.reserve }, medkits: p.medkits,
      hairstyle: p.hairstyle, hat: p.hat, outfit: p.outfit,
      caches: Array.from(this.caches), completed: Array.from(this.missions.completed), flags: { ...this.missions.flags },
      bestRace: this.missions.bestRace, bestStadium: this.missions.bestStadium, bestMarket: this.missions.bestMarket,
      x, z, heading: p.heading, timeHours: this.env.timeHours, weather: this.env.getWeatherId(), playtime: this.playtime,
    };
    try {
      localStorage.setItem(SAVE_KEY, JSON.stringify(data));
      return true;
    } catch { return false; }
  }

  private readSave(): SaveData | null {
    try {
      const raw = localStorage.getItem(SAVE_KEY);
      if (!raw) return null;
      const d = JSON.parse(raw) as SaveData;
      if (!d || d.v !== 1) return null;
      return d;
    } catch { return null; }
  }

  private applySave(d: SaveData): void {
    const p = this.player;
    p.cash = d.cash ?? 0;
    p.bank = d.bank ?? 0;
    p.health = d.health ?? 100;
    p.armor = d.armor ?? 0;
    p.owned = new Set(d.owned?.length ? d.owned : ['fists', 'pistol']);
    p.mag = { pistol: 12, ...(d.mag ?? {}) };
    p.reserve = { pistol: 36, ...(d.reserve ?? {}) };
    p.medkits = d.medkits ?? 0;
    p.hairstyle = d.hairstyle ?? 'short';
    p.hat = d.hat ?? '';
    p.outfit = d.outfit ?? 'original';
    this.applyPlayerAppearance();
    this.caches = new Set(d.caches ?? []);
    this.missions.completed = new Set((d.completed ?? []).filter((id) => MISSION_BY_ID[id]));
    this.missions.flags = { ...(d.flags ?? {}) };
    this.missions.bestRace = d.bestRace ?? 0;
    this.missions.bestStadium = d.bestStadium ?? 0;
    this.missions.bestMarket = d.bestMarket ?? 0;
    p.x = d.x ?? SPAWN.x; p.z = d.z ?? SPAWN.z; p.heading = d.heading ?? SPAWN.heading;
    p.y = groundHeightAt(p.x, p.z, 999);
    if (p.y < WATER_LEVEL) p.y = WATER_LEVEL;
    p.vx = p.vz = p.vy = 0; p.alive = true; p.stamina = 1; p.insideInterior = null; p.inVehicle = null;
    p.weaponIndex = 1; this.normalizeWeapon();
    this.playtime = d.playtime ?? 0;
    if (typeof d.timeHours === 'number') this.env.setTime(d.timeHours);
    const weathers: WeatherId[] = ['clear', 'overcast', 'rain', 'fog', 'sandstorm'];
    if (d.weather && weathers.includes(d.weather as WeatherId)) this.env.setWeather(d.weather as WeatherId, true);
    this.refreshCacheMeshes();
  }

  private refreshCacheMeshes(): void {
    for (let i = 0; i < COLLECTIBLES.length; i++) {
      this.cacheMeshes[i].visible = !this.caches.has(COLLECTIBLES[i].id);
    }
  }

  // ===========================================================================
  // Title screen
  // ===========================================================================

  private buildTitleDom(): void {
    const el = document.createElement('div');
    el.className = 'title-screen';
    el.innerHTML = `
      <div class="title-bg"></div>
      <div class="title-content">
        <div class="title-kicker">PORT CALIGO · OPEN WORLD CRIME SAGA</div>
        <h1 class="title-logo">EMBER<span>LINE</span></h1>
        <p class="title-tag">Three regions. One long night. Own the road.</p>
        <div id="title-actions" class="title-actions"></div>
        <div class="title-progress"><div class="title-progress-bar"></div></div>
        <div class="title-progress-label">Warming up the city…</div>
        <div class="title-foot">v${GAME_VERSION} · Three.js / WebGL2 · Original IP</div>
      </div>`;
    this.uiRoot.appendChild(el);
    this.titleEl = el;
    this.titleBuilt = true;
    this.refreshTitleActions();
  }

  private refreshTitleActions(): void {
    const actions = this.titleEl?.querySelector<HTMLElement>('#title-actions');
    if (!actions) return;
    actions.innerHTML = '';
    const make = (id: string, label: string, cls: string, onClick: () => void) => {
      const b = document.createElement('button');
      b.className = `btn ${cls}`; b.id = id; b.type = 'button'; b.textContent = label;
      b.addEventListener('click', (e) => { e.stopPropagation(); onClick(); });
      actions.appendChild(b);
      return b;
    };
    const save = this.readSave();
    if (save) {
      make('title-continue', 'Continue', '', () => { this.pendingStartLoad = true; void this.startFromUI(); });
      make('title-start', 'New Game', 'ghost', () => { this.pendingStartLoad = false; try { localStorage.removeItem(SAVE_KEY); } catch { /* ignore */ } void this.startFromUI(); });
    } else {
      make('title-start', 'Start Game', '', () => { this.pendingStartLoad = false; void this.startFromUI(); });
    }
    const qualityBtn = document.createElement('button');
    qualityBtn.className = 'btn ghost'; qualityBtn.id = 'title-quality'; qualityBtn.type = 'button';
    qualityBtn.textContent = `Graphics: ${QUALITY_PRESETS[this.settings.quality].label}`;
    qualityBtn.addEventListener('click', (e) => {
      e.stopPropagation();
      const order: QualityId[] = ['low', 'medium', 'high', 'ultra'];
      const next = order[(order.indexOf(this.settings.quality) + 1) % order.length];
      this.setQuality(next);
      qualityBtn.textContent = `Graphics: ${QUALITY_PRESETS[next].label}`;
    });
    actions.appendChild(qualityBtn);
    const hint = document.createElement('div');
    hint.className = 'title-hint';
    hint.textContent = this.isMobile ? 'Landscape · Touch controls appear in game' : 'WASD move · Mouse drag or double-click to look · E interact · F vehicle';
    actions.appendChild(hint);
  }

  setTitleLoading(text: string, frac: number | null): void {
    this.titleLoadText = text;
    if (frac !== null) this.loadProgress = frac;
    if (!this.titleEl) return;
    const bar = this.titleEl.querySelector<HTMLElement>('.title-progress-bar');
    const lab = this.titleEl.querySelector<HTMLElement>('.title-progress-label');
    if (bar) bar.style.width = `${Math.round(clamp(this.loadProgress, 0, 1) * 100)}%`;
    if (lab) lab.textContent = text;
  }

  // ===========================================================================
  // Debug / title API
  // ===========================================================================

  pushError(msg: string): void {
    if (this.errors.length < 40 && !this.errors.includes(msg)) {
      this.errors.push(msg);
      console.error('[EMBERLINE]', msg);
    }
  }

  isReady(): boolean { return this.ready; }

  async startFromUI(): Promise<void> {
    if (this.state !== 'title') return;
    this.state = 'loading';
    if (!this.titleEl) this.buildTitleDom();
    const actions = this.titleEl!.querySelector<HTMLElement>('#title-actions');
    if (actions) actions.innerHTML = '';
    try { await this.audio.init(); } catch { /* ignore */ }
    this.audio.setVolumes(this.settings.musicVolume, this.settings.sfxVolume);
    this.setTitleLoading('Surveying Port Caligo…', 0.05);
    await new Promise<void>((resolve) => {
      const preset = QUALITY_PRESETS[this.settings.quality];
      const pcx = ChunkManager.chunkCoord(SPAWN.x), pcz = ChunkManager.chunkCoord(SPAWN.z);
      const list: Array<{ cx: number; cz: number; d: number }> = [];
      const rings = Math.max(1, Math.min(2, preset.chunkRadius));
      for (let ox = -rings; ox <= rings; ox++) for (let oz = -rings; oz <= rings; oz++) {
        const cx = pcx + ox, cz = pcz + oz;
        if (cx < 0 || cz < 0 || cx >= WORLD.chunks || cz >= WORLD.chunks) continue;
        if (this.chunks.has(cx, cz)) continue;
        list.push({ cx, cz, d: ox * ox + oz * oz });
      }
      list.sort((a, b) => a.d - b.d);
      const total = Math.max(1, list.length);
      const labels = ['Paving Harbor Avenue…', 'Stacking Downtown towers…', 'Planting the pines…', 'Pouring the desert…', 'Lighting the skyline…'];
      const step = () => {
        const t0 = performance.now();
        while (list.length && (list.length > total - 2 || performance.now() - t0 < 26)) {
          const q = list.shift()!;
          if (!this.chunks.has(q.cx, q.cz)) {
            try { this.chunks.buildChunk(q.cx, q.cz); } catch (err) { this.pushError(`chunk ${q.cx},${q.cz}: ${String(err)}`); }
          }
        }
        this.setTitleLoading(labels[Math.min(labels.length - 1, Math.floor((1 - list.length / total) * labels.length))], 0.08 + 0.9 * (1 - list.length / total));
        if (list.length > 0) window.setTimeout(step, 0);
        else { this.beginPlay(); resolve(); }
      };
      window.setTimeout(step, 20);
    });
  }

  private beginPlay(): void {
    if (this.ready) return;
    if (this.pendingStartLoad) {
      const d = this.readSave();
      if (d) this.applySave(d);
    } else {
      // Fresh run
      const p = this.player;
      p.x = SPAWN.x; p.z = SPAWN.z; p.y = groundHeightAt(p.x, p.z, 999); p.heading = SPAWN.heading;
    }
    this.state = 'playing';
    this.ready = true;
    this.playtime = this.playtime || 0;
    if (this.titleEl) {
      this.titleEl.classList.add('leaving');
      window.setTimeout(() => this.titleEl?.remove(), 850);
      // keep a non-interactive reference until removed so CSS fade works
      const el = this.titleEl;
      el.style.pointerEvents = 'none';
      this.titleEl = null;
    }
    this.ui.setHudVisible(true);
    this.ui.setMode('foot');
    this.ui.updateMoney(this.player.cash);
    this.camYaw = this.player.heading;
    this.camPitch = 0.24;
    this.camDist = 4.7;
    this.refreshCacheMeshes();
    this.traffic.reset();
    this.traffic.ensureParked(this.player.x, this.player.z);
    this.spawnAmbientPeds(8, true);
    this.input.enabled = true;
    this.lastT = performance.now();
    this.env.autoWeather = true;
    // Intro subtitle
    window.setTimeout(() => {
      if (this.ready) this.ui.subtitle('Rhea', "Back in Port Caligo. The apartment is still mine. Everything else is Vanta's.", 5.2);
    }, 900);
  }

  debugTeleport(x: number, z: number, heading?: number): void {
    if (!this.ready) { return; }
    const p = this.player;
    if (this.taxiRide) this.cancelTaxiRide();
    this.clearSeated();
    if (p.insideInterior) this.exitInteriorToWorld(false, true);
    if (p.inVehicle) this.exitVehicle(true);
    p.x = clamp(x, -WORLD.half + 20, WORLD.half - 20);
    p.z = clamp(z, -WORLD.half + 20, WORLD.half - 20);
    let gy = groundHeightAt(p.x, p.z, 999);
    if (gy < WATER_LEVEL - 0.2) gy = WATER_LEVEL - 0.6;
    p.y = gy; p.vx = p.vz = p.vy = 0; p.onGround = true;
    if (heading !== undefined) { p.heading = heading; this.camYaw = heading; }
    this.chunks.preloadSync(p.x, p.z, 1);
    this.chunks.update(p.x, p.z, QUALITY_PRESETS[this.settings.quality], 0, 0);
    this.traffic.ensureParked(p.x, p.z);
    this.spawnAmbientPeds(4, true);
  }

  debugSetHeat(n: number): void {
    if (n <= 0) { this.police.clearWanted(); return; }
    this.police.reportCrime(Math.min(5, Math.max(1, Math.round(n))), this.player.x, this.player.z);
    this.police.searchTimer = 99;
  }

  debugStartMission(id: string): boolean {
    return this.startMission(id);
  }

  debugAbortMission(): void {
    if (this.missions.active) this.missions.abort(this.missionCtx(), 'aborted');
  }

  debugInteract(): boolean {
    if (!this.ready) return false;
    this.input.enabled = true;
    return this.handleInteract();
  }

  debugEnterVehicle(): boolean {
    const p = this.player;
    if (p.inVehicle) { this.exitVehicle(false); return true; }
    const v = this.vehicles.nearest(p.x, p.z, 8, (q) => !q.dead);
    if (!v) return false;
    this.enterVehicle(v);
    return true;
  }

  spawnVehicleAt(specId: string, x: number, z: number, heading: number): VehicleEntity | null {
    if (!(specId in VEHICLE_SPECS)) return null;
    return this.vehicles.spawn(specId, x, z, heading, { owner: 'parked', y: VEHICLE_SPECS[specId].isBoat ? WATER_LEVEL : undefined });
  }

  addCash(n: number): void {
    this.player.cash = Math.max(0, this.player.cash + n);
    this.ui?.updateMoney(this.player.cash);
  }

  setTime(h: number): void { this.env.setTime(h); }

  setWeather(w: string): void {
    const allowed: WeatherId[] = ['clear', 'overcast', 'rain', 'fog', 'sandstorm'];
    if (allowed.includes(w as WeatherId)) this.env.setWeather(w as WeatherId, true);
  }

  resize(): void {
    const w = this.root.clientWidth || window.innerWidth;
    const h = this.root.clientHeight || window.innerHeight;
    this.renderer.setSize(w, h, false);
    if (this.composer) {
      this.composer.setPixelRatio(this.renderer.getPixelRatio());
      this.composer.setSize(w, h);
    }
    this.camera.aspect = Math.max(0.1, w / Math.max(1, h));
    this.camera.updateProjectionMatrix();
    if (this.fx) {
      this.fx.setPixelScale(h * (this.renderer.getPixelRatio()) * 0.9);
      this.sparks.setPixelScale(h * (this.renderer.getPixelRatio()) * 0.9);
    }
  }

  // ===========================================================================
  // Main loop
  // ===========================================================================

  private loop(now: number): void {
    this.raf = requestAnimationFrame(this.loop);
    const rawDt = (now - this.lastT) / 1000;
    const dt = clamp(rawDt, 0.001, 0.05);
    this.lastT = now;
    this.fpsAccum += rawDt; this.fpsFrames++;
    if (this.fpsAccum >= 0.5) { this.fps = this.fpsFrames / this.fpsAccum; this.fpsAccum = 0; this.fpsFrames = 0; }
    try {
      this.update(dt, now / 1000);
    } catch (err) {
      this.pushError('update: ' + String(err));
      if (this.verboseDebug) console.error(err);
    }
    if (this.renderEnabled) {
      try {
        this.drawScene();
      } catch (err) {
        this.pushError('render: ' + String(err));
      }
    }
    this.input.endFrame();
  }

  private drawScene(): void {
    const preset = QUALITY_PRESETS[this.settings.quality];
    if (this.gtaoPass) (this.gtaoPass as any).enabled = !!(preset as unknown as { ao?: boolean }).ao;
    this.gradePass.uniforms.uTime.value = performance.now() / 1000;
    if (preset.bloom) this.composer.render();
    else this.renderer.render(this.scene, this.camera);
  }

  private renderEnabled = true;

  /** QA helper: draw exactly one frame (used when continuous rendering is disabled). */
  debugRenderOnce(): void {
    try {
      this.drawScene();
    } catch (err) {
      this.pushError('render: ' + String(err));
    }
  }

  /** QA helper: skip GPU rendering so logic can be stepped quickly on software renderers. */
  setRenderEnabled(on: boolean): void {
    this.renderEnabled = on;
    if (on) { this.lastT = performance.now(); this.input.endFrame(); }
  }

  /** QA helper: simulate held/released virtual inputs through the touch input path. */
  debugPress(action: ActionName): void { this.input.touchPress(action); }
  debugRelease(action: ActionName): void { this.input.touchRelease(action); }
  debugStick(x: number, y: number): void { this.input.setStick(x, y); }
  debugLook(dx: number, dy: number): void { this.input.addLook(dx, dy); }

  /** QA helper: run game logic forward without rendering (fixed step, capped at 60 s per call). */
  debugAdvance(seconds: number, step = 1 / 30): number {
    if (!this.ready) return 0;
    const n = Math.max(1, Math.min(3600, Math.round(seconds / step)));
    const t0 = performance.now();
    for (let i = 0; i < n; i++) {
      this.update(step, performance.now() / 1000);
      this.input.endFrame();
    }
    this.lastT = performance.now();
    return Math.round(performance.now() - t0);
  }

  private update(dt: number, time: number): void {
    if (this.state === 'title' || this.state === 'loading') { this.updateTitle(dt, time); return; }
    if (!this.ready) return;
    this.inp = this.input.snapshot();
    // Global keys that work while overlays are open
    if (this.ui.blocking) {
      if (this.ui.dialogOpen) {
        // allow closing dialog with pause key
        if (this.inp.pausePressed) this.closeDialogWith('close');
      } else if (this.ui.panel) {
        if (this.inp.pausePressed) {
          if (this.ui.panel === 'pause') this.ui.openPanel(null);
          else this.ui.openPanel('pause');
        }
        if (this.inp.mapPressed && this.ui.panel === 'map') this.ui.openPanel(null);
      }
      this.cameraUpdateIdle(dt);
      this.ui.tick(dt);
      this.updateHud();
      this.renderAudio(dt, false);
      return;
    }
    this.playtime += dt;
    const p = this.player;
    const preset = QUALITY_PRESETS[this.settings.quality];

    // Pause / map hotkeys
    if (this.inp.pausePressed) { this.ui.openPanel('pause'); return; }
    if (this.inp.mapPressed) { this.ui.openPanel('map'); return; }

    // Look input
    if (this.inp.lookX !== 0 || this.inp.lookY !== 0) {
      const sens = this.settings.sensitivity;
      this.camYaw -= this.inp.lookX * 0.0029 * sens;
      this.camPitch += this.inp.lookY * 0.0023 * sens * (this.settings.invertY ? -1 : 1) * (p.inVehicle ? -1 : 1);
      this.lookIdle = 0;
    } else {
      this.lookIdle += dt;
    }
    const pitchMin = p.inVehicle ? 0.06 : -0.22;
    const pitchMax = p.insideInterior ? 0.75 : 1.02;
    this.camPitch = clamp(this.camPitch, pitchMin, pitchMax);

    // Scripted taxi ride moves the player before the camera snaps to the new pose.
    const ridingAtStart = !!this.taxiRide;
    if (ridingAtStart) this.updateTaxiRide(dt);

    // Camera first (aim ray uses the fresh camera pose)
    this.updateCamera(dt);

    // Timers
    p.fireT = Math.max(0, p.fireT - dt);
    p.hurtFlashT = Math.max(0, p.hurtFlashT - dt);
    if (p.hurtCooldown > 0) p.hurtCooldown = Math.max(0, p.hurtCooldown - dt);
    if (p.reloadT > 0) {
      p.reloadT -= dt;
      if (p.reloadT <= 0) this.finishReload();
    }

    const inVehicleAtStart = !!p.inVehicle;
    if (!ridingAtStart) {
      if (p.inVehicle) this.updateDriving(dt, this.inp);
      else this.updateOnFoot(dt, this.inp);
    }

    // Weapon handling (on foot only)
    if (!ridingAtStart && p.alive && !p.inVehicle && !this.seatedProp) this.updateWeapons(dt, this.inp);

    // Enter the nearest vehicle with F / the touch ENTER button (not on the same frame we stepped out).
    if (!ridingAtStart && p.alive && !inVehicleAtStart && !p.inVehicle && !this.seatedProp && this.inp.enterPressed) {
      const v = this.nearestEnterable();
      if (v) this.enterVehicle(v);
    }
    // Interact with people, doors, missions and street furniture.
    if (!ridingAtStart && p.alive && !p.inVehicle && this.inp.interactPressed) {
      this.handleInteract();
    }
    // Ambient pedestrian population drifts in over time while exploring the city.
    this.ambientPedT -= dt;
    if (this.ambientPedT <= 0) {
      this.ambientPedT = 2.2;
      if (!p.insideInterior) this.spawnAmbientPeds(3);
    }

    // Missions
    this.missions.update(dt, this.missionCtx());

    // Interiors: auto exit through the ground-floor door
    if (p.insideInterior && this.interiors.shouldAutoExit(p.x, p.z)) {
      this.exitInteriorToWorld(false, false);
    }

    // AI & traffic
    this.peds.update(dt, time, p.x, p.z, p.alive, p.insideInterior !== null);
    if (p.insideInterior) {
      this.interiors.update(dt, p.x, p.z);
      const bark = this.interiors.takeBark();
      if (bark) this.ui.subtitle(bark.name, bark.text, 3.4);
    }
    this.traffic.update(dt, p.x, p.z, time, preset, p.inVehicle);
    const pose = {
      x: p.x, y: p.y, z: p.z, heading: p.heading, vx: p.vx, vz: p.vz, inVehicle: p.inVehicle,
      insideInterior: p.insideInterior !== null, alive: p.alive, speed: p.inVehicle ? Math.abs(p.inVehicle.speed) : Math.hypot(p.vx, p.vz),
    };
    this.police.update(dt, time, pose, preset, this.traffic);
    this.driveParkedVehicles(dt);
    this.vehicles.update(dt, p.x, p.z, preset, p.inVehicle);

    // World systems
    this.updateCollectibles(dt, time);
    this.updateRandomEvents(dt);
    this.street.update(dt);
    this.fx.update(dt); this.sparks.update(dt);

    // World streaming (paused while inside an interior)
    if (!p.insideInterior) {
      this.chunks.update(p.x, p.z, preset, this.taxiRide ? 12 : 5, this.taxiRide ? 3 : 1);
    }

    // Environment & lighting
    const region = p.insideInterior ? 'city' : regionAt(p.x, p.z);
    const focus = { x: p.x, y: p.y + 1.4, z: p.z };
    const headlightsOn = !!p.inVehicle && !p.inVehicle.dead;
    if (p.inVehicle) this.env.setHeadlightTransform(p.inVehicle.x, p.inVehicle.y, p.inVehicle.z, p.inVehicle.heading);
    const res = this.env.update(dt, this.camera, focus, region, this.chunks.lamps, headlightsOn, p.insideInterior !== null);
    this.renderer.toneMappingExposure = res.exposure * (1 - p.hurtFlashT * 0.25);

    // HUD & overlays
    this.ui.tick(dt);
    this.updateHud();
    this.renderAudio(dt, true);
    void res;
  }

  private updateTitle(dt: number, time: number): void {
    this.titleTime += dt;
    const preset = QUALITY_PRESETS[this.settings.quality];
    // Stream the playable spawn area behind the title menu.
    if (this.state === 'title') {
      this.chunks.update(SPAWN.x, SPAWN.z, preset, 4, 1);
    }
    const sway = Math.sin(time * 0.06) * 10;
    const cam = this.camera;
    cam.fov = this.titleFov;
    cam.near = 0.28;
    cam.updateProjectionMatrix();
    // Elevated cinematic over Little Marisol toward Downtown at golden hour
    const fx = -0.42, fz = -0.9;
    const px = SPAWN.x + 26 + sway, pz = SPAWN.z + 34;
    cam.position.set(px, 15 + Math.sin(time * 0.11) * 0.8, pz);
    this.camLook.set(px + fx * 200, 26, pz + fz * 200);
    cam.lookAt(this.camLook);
    this.rhea.root.position.set(this.player.x, this.player.y, this.player.z);
    this.rhea.root.rotation.y = this.player.heading + Math.sin(time * 0.4) * 0.15;
    this.rhea.update(dt, 0, {});
    this.fx.update(dt); this.sparks.update(dt);
    const res = this.env.update(dt, cam, { x: px + fx * 60, y: 8, z: pz + fz * 60 }, 'city', this.chunks.lamps, false, false);
    this.renderer.toneMappingExposure = res.exposure * 0.94;
    if (this.state === 'title') {
      const built = this.chunks.stats.loaded;
      const label = built >= 9 ? 'Port Caligo is ready. Press Start.' : `Warming up the city… ${built} / 25 districts`;
      if (built < 25) this.setTitleLoading(label, Math.min(0.99, built / 25));
      else this.setTitleLoading('Port Caligo is ready. Press Start.', 1);
    }
  }

  private cameraUpdateIdle(dt: number): void {
    // Keep the camera where it is while paused, only decay shake.
    if (this.shakeT > 0) this.shakeT = Math.max(0, this.shakeT - dt);
    this.camera.fov += (this.settings.fov - this.camera.fov) * Math.min(1, dt * 6);
    this.camera.updateProjectionMatrix();
  }

  // ===========================================================================
  // Camera
  // ===========================================================================

  addShake(amount: number): void {
    if (amount <= 0) return;
    this.shakeAmp = Math.max(this.shakeAmp * 0.6, amount);
    this.shakeT = Math.max(this.shakeT, 0.32);
  }

  private updateCamera(dt: number): void {
    const p = this.player;
    const cam = this.camera;
    const inside = p.insideInterior !== null;
    const v = p.inVehicle;
    let pivotX = p.x, pivotY = p.y + 1.55, pivotZ = p.z;
    let dist = 4.7;
    let targetFov = this.settings.fov;
    if (v) {
      pivotX = v.x; pivotZ = v.z;
      pivotY = v.y + v.spec.height * 0.7 + (v.isBoat ? 1.3 : 0.95);
      dist = (v.isBoat ? 9.0 : 6.3) + v.spec.length * 0.42;
      targetFov = this.settings.fov + 4 + clamp(Math.abs(v.speed) / v.spec.maxSpeed, 0, 1) * 6;
      if (Math.abs(v.speed) > 4 && this.lookIdle > 1.3) {
        this.camYaw += angleDelta(this.camYaw, v.heading) * Math.min(1, dt * 1.8);
      }
    } else if (inside) {
      dist = 3.3;
    } else if (p.aiming) {
      dist = 2.5; targetFov = this.settings.fov - 12;
    } else if (p.sprinting) {
      dist = 5.2;
    }
    this.camDist += (dist - this.camDist) * Math.min(1, dt * 5.5);
    const cp = Math.cos(this.camPitch), sp = Math.sin(this.camPitch);
    const fx = Math.sin(this.camYaw), fz = Math.cos(this.camYaw);
    let dx = pivotX - fx * this.camDist * cp;
    let dy = pivotY + this.camDist * sp;
    let dz = pivotZ - fz * this.camDist * cp;
    // Camera collision against the static world (and interior walls)
    const hit = this.collision.raycast(pivotX, pivotY, pivotZ, dx, dy, dz);
    if (hit) {
      const t = Math.max(0.1, hit.t * 0.9);
      dx = pivotX + (dx - pivotX) * t; dy = pivotY + (dy - pivotY) * t; dz = pivotZ + (dz - pivotZ) * t;
    }
    if (inside) {
      dy = clamp(dy, INTERIOR_Y + 0.45, INTERIOR_Y + 3.25);
    } else {
      const gy = groundHeightAt(dx, dz, p.y + 6) + 0.42;
      if (dy < gy) dy = gy;
    }
    if (this.shakeT > 0) {
      const a = this.shakeAmp * clamp(this.shakeT * 3.5, 0, 1) * 0.5;
      dx += (Math.random() - 0.5) * a; dy += (Math.random() - 0.5) * a; dz += (Math.random() - 0.5) * a;
    }
    // Never let wall collision push the camera inside the character's head.
    const cdx = dx - pivotX, cdy = dy - pivotY, cdz = dz - pivotZ;
    const cd = Math.hypot(cdx, cdy, cdz);
    const minCam = inside ? 1.15 : 1.35;
    if (cd < minCam && cd > 0.001) {
      const k = minCam / cd;
      dx = pivotX + cdx * k; dy = pivotY + cdy * k; dz = pivotZ + cdz * k;
    }
    cam.position.set(dx, dy, dz);
    this.camLook.set(pivotX + fx * (v ? 1.2 : 0.35), pivotY + (v ? 0.35 : 0.05), pivotZ + fz * (v ? 1.2 : 0.35));
    cam.lookAt(this.camLook);
    cam.fov += (targetFov - cam.fov) * Math.min(1, dt * 7);
    const near = inside ? 0.1 : 0.28;
    if (Math.abs(cam.fov - this.lastTitleFov) > 0.001 || near !== this.lastNear) {
      cam.updateProjectionMatrix();
      this.lastTitleFov = cam.fov;
      this.lastNear = near;
    }
    cam.near = near;
  }
  private lastTitleFov = 62;

  // ===========================================================================
  // Player on foot
  // ===========================================================================

  private floorAt(x: number, z: number, y: number): number {
    if (this.player.insideInterior) return INTERIOR_Y;
    return groundHeightAt(x, z, y);
  }

  private updateOnFoot(dt: number, inp: InputSnapshot): void {
    const p = this.player;
    if (!p.alive) { this.rhea.setMode('locomotion'); return; }
    if (this.seatedProp) {
      const moved = Math.hypot(inp.moveX, inp.moveY) > 0.35;
      if (moved || inp.jumpPressed) {
        this.standUpFromBench();
      } else {
        p.vx = 0; p.vz = 0; p.vy = 0; p.onGround = true; p.sprinting = false; p.aiming = false; p.swimming = false;
        p.y = this.floorAt(p.x, p.z, p.y);
        this.rhea.root.visible = true;
        this.rhea.root.position.set(p.x, p.y - 0.22, p.z);
        this.rhea.root.rotation.set(0, p.heading, 0);
        this.rhea.setMode('sit');
        this.rhea.setAiming(false);
        this.rhea.update(dt, 0, {});
        return;
      }
    }
    const fx = Math.sin(this.camYaw), fz = Math.cos(this.camYaw);
    const rx = -Math.cos(this.camYaw), rz = Math.sin(this.camYaw);
    let wishX = fx * inp.moveY + rx * inp.moveX;
    let wishZ = fz * inp.moveY + rz * inp.moveX;
    const wl = Math.hypot(wishX, wishZ);
    if (wl > 1) { wishX /= wl; wishZ /= wl; }
    const moving = wl > 0.12;
    p.aiming = inp.aim && !p.swimming;
    const inside = p.insideInterior !== null;

    const groundY = inside ? INTERIOR_Y : groundHeightAt(p.x, p.z, p.y);
    const depth = inside ? 0 : WATER_LEVEL - groundY;
    // Swimming
    if (!p.swimming && depth > 1.25 && p.y < WATER_LEVEL + 0.1) {
      p.swimming = true; p.onGround = true; p.vy = 0; p.vx *= 0.3; p.vz *= 0.3;
      if (Math.hypot(p.vx, p.vz) > 2 || true) this.audio.splash();
      this.fx.emit({ x: p.x, y: WATER_LEVEL + 0.1, z: p.z, count: 10, speed: 2.4, life: 0.7, size0: 0.5, size1: 1.4, vy: 2.6, color0: '#dff3f7', color1: '#8fc2d4', alpha0: 0.6, gravity: -5 });
    } else if (p.swimming && (depth < 1.0 || inside)) {
      p.swimming = false; p.onGround = true;
    }
    if (p.swimming) {
      const sp = 2.35;
      const swimSpeed = sp * (inp.sprint ? 1.25 : 1);
      p.vx += (wishX * swimSpeed - p.vx) * Math.min(1, dt * 4);
      p.vz += (wishZ * swimSpeed - p.vz) * Math.min(1, dt * 4);
      p.x += p.vx * dt; p.z += p.vz * dt;
      p.x = clamp(p.x, -WORLD.half + 6, WORLD.half - 6); p.z = clamp(p.z, -WORLD.half + 6, WORLD.half - 6);
      p.y += (WATER_LEVEL - 0.68 - p.y) * Math.min(1, dt * 4);
      p.stamina = Math.max(0, p.stamina - dt * 0.025);
      if (moving) p.heading = turnToward(p.heading, Math.atan2(wishX, wishZ), dt * 6);
      p.onGround = true;
    } else {
      // Walking / sprinting
      const sprintInput = inp.sprint || (this.settings.autoSprint && Math.hypot(inp.moveX, inp.moveY) > 0.93);
      const canSprint = sprintInput && moving && p.stamina > 0.03 && inp.moveY > -0.2 && !p.aiming;
      const speed = p.aiming ? 2.2 : canSprint ? 6.35 : 3.3;
      if (canSprint) { p.stamina = Math.max(0, p.stamina - dt * 0.105); p.sprinting = true; }
      else { p.sprinting = false; p.stamina = Math.min(1, p.stamina + dt * (moving ? 0.085 : 0.17)); }
      const tvx = wishX * speed, tvz = wishZ * speed;
      const accel = p.onGround ? 11 : 2.5;
      p.vx += (tvx - p.vx) * Math.min(1, dt * accel);
      p.vz += (tvz - p.vz) * Math.min(1, dt * accel);

      if (inp.jumpPressed && p.onGround) { p.vy = 6.4; p.onGround = false; this.audio.footstep('asphalt'); }

      let nx = p.x + p.vx * dt, nz = p.z + p.vz * dt;
      // Static collision (buildings, props, interior walls)
      const res = this.collision.resolveCircle(nx, nz, 0.38, p.y + 0.32, 1.62);
      nx = res.x; nz = res.z;
      // Vehicles block and can run over the player
      if (!inside) this.resolvePlayerVsVehicles(nx, nz, dt);
      const gy = inside ? INTERIOR_Y : groundHeightAt(nx, nz, p.y);
      if (p.onGround && gy > p.y + 0.68) {
        // Too tall to step up (quay wall, cliff)
      } else {
        nx = clamp(nx, -WORLD.half + 8, WORLD.half - 8);
        nz = clamp(nz, -WORLD.half + 8, WORLD.half - 8);
        p.x = nx; p.z = nz;
      }
      const newGy = inside ? INTERIOR_Y : groundHeightAt(p.x, p.z, p.y);
      if (p.onGround) {
        if (newGy < p.y - 0.5) { p.onGround = false; p.vy = 0; }
        else { p.y += (newGy - p.y) * Math.min(1, dt * 18); if (Math.abs(newGy - p.y) < 0.02) p.y = newGy; }
      }
      if (!p.onGround) {
        p.vy -= 21 * dt;
        p.y += p.vy * dt;
        if (p.y <= newGy) {
          const landing = -p.vy;
          p.y = newGy; p.vy = 0; p.onGround = true;
          this.audio.footstep('asphalt');
          if (landing > 12.5) this.damagePlayer((landing - 11) * 4.5, 'fall');
        }
      }
      // Facing
      if (p.aiming) p.heading = turnToward(p.heading, this.camYaw, dt * 14);
      else if (moving) p.heading = turnToward(p.heading, Math.atan2(wishX, wishZ), dt * 11);
      // Footsteps
      if (p.onGround && moving) {
        p.stepT -= dt * speed;
        if (p.stepT <= 0) {
          p.stepT = 2.15;
          this.audio.footstep(inside ? 'wood' : surfaceTypeAt(p.x, p.z));
        }
      }
    }

    // Player rig sync
    this.rhea.root.visible = true;
    this.rhea.root.position.set(p.x, p.y, p.z);
    this.rhea.root.rotation.set(0, p.heading, 0);
    this.rhea.setMode(p.swimming ? 'swim' : 'locomotion');
    this.rhea.setAiming(p.aiming);
    const speedNow = p.swimming ? 1.3 : Math.hypot(p.vx, p.vz);
    this.rhea.update(dt, speedNow, { aiming: p.aiming, sprint: p.sprinting, inAir: !p.onGround && !p.swimming });
    if (p.health > 0 && p.health < 100 && this.hurtDangerT > 0) this.hurtDangerT -= dt;
  }
  private hurtDangerT = 0;
  private ambientPedT = 1.5;

  private resolvePlayerVsVehicles(nx: number, nz: number, dt: number): void {
    const p = this.player;
    for (const v of this.vehicles.vehicles) {
      if (Math.abs(v.x - nx) > 6 || Math.abs(v.z - nz) > 6 || Math.abs(v.y - p.y) > 2.4) continue;
      const fx = Math.sin(v.heading), fz = Math.cos(v.heading);
      const rx = -Math.cos(v.heading), rz = Math.sin(v.heading);
      const dx = p.x - v.x, dz = p.z - v.z;
      const lx = dx * rx + dz * rz;
      const lz = dx * fx + dz * fz;
      const hw = v.width * 0.5 + 0.36, hl = v.length * 0.5 + 0.36;
      if (Math.abs(lx) >= hw || Math.abs(lz) >= hl) continue;
      const penX = hw - Math.abs(lx), penZ = hl - Math.abs(lz);
      let pushX = 0, pushZ = 0;
      if (penX < penZ) { const s = Math.sign(lx) || 1; p.x += rx * s * penX; p.z += rz * s * penX; pushX = rx * s; pushZ = rz * s; }
      else { const s = Math.sign(lz) || 1; p.x += fx * s * penZ; p.z += fz * s * penZ; pushX = fx * s; pushZ = fz * s; }
      const relSpeed = Math.abs(v.speed);
      if (relSpeed > 6 && p.hurtCooldown <= 0) {
        p.hurtCooldown = 0.6;
        const dmg = clamp(relSpeed * 1.9, 8, 55);
        this.damagePlayer(dmg, 'car', v.x, v.z);
        p.vx += pushX * relSpeed * 0.6 + v.vx * 0.25; p.vz += pushZ * relSpeed * 0.6 + v.vz * 0.25;
        v.applyDamage(dmg * 0.25);
        if (v.owner === 'police') this.copAssault(v.x, v.z, 1);
        this.audio.impact(8);
      }
    }
  }

  // ===========================================================================
  // Vehicles: enter / exit / driving
  // ===========================================================================

  private enterVehicle(v: VehicleEntity): void {
    const p = this.player;
    if (v.dead) { this.ui.toast('That vehicle is wrecked', 'warn', 1.6); return; }
    const wasOwner = v.owner;
    if (wasOwner === 'traffic') {
      this.traffic.routes.delete(v.id);
      // Carjacking in view of police?
      let copsNear = false;
      for (const o of this.peds.peds) if (o.kind === 'cop' && !o.dead && Math.hypot(o.x - p.x, o.z - p.z) < 32) copsNear = true;
      for (const u of this.police.units) if (Math.hypot(u.veh.x - p.x, u.veh.z - p.z) < 36) copsNear = true;
      if (copsNear) this.commitCrime(1, p.x, p.z, 999, true);
    }
    if (v.spec.isEmergency && v.owner !== 'player' && v.owner !== 'police') {
      // Stealing a parked police/emergency vehicle
      if (v.spec.kind === 'police' || v.spec.kind === 'policeSuv') this.police.onPoliceCarStolen(p.x, p.z);
      else this.commitCrime(1, p.x, p.z, 28);
    }
    v.owner = 'player';
    v.noDespawn = true;
    this.missions.flags.hasDriven = true;
    p.inVehicle = v;
    p.vx = 0; p.vz = 0; p.vy = 0; p.aiming = false; p.swimming = false; p.onGround = true;
    this.rhea.root.visible = false;
    this.camYaw = v.heading;
    this.lookIdle = 5;
    if (this.camPitch < 0.12) this.camPitch = 0.2;
    this.ui.setMode(v.isBoat ? 'boat' : 'driving');
    this.ui.updateMission(null); // refreshed in updateHud
    this.audio.footstep('asphalt');
    if (v.label && v.label !== 'Caligo PD' && v.label !== 'Caligo PD Patrol') this.ui.feed(`Entered ${v.spec.name}`, 'info');
    if (v.locked) v.locked = false;
  }

  private exitVehicle(force: boolean): boolean {
    const p = this.player;
    const v = p.inVehicle;
    if (!v) return false;
    if (v.isBoat && !force) {
      const door = v.driverDoorPoint();
      const landY = groundHeightAt(door.x, door.z, WATER_LEVEL);
      if (landY < WATER_LEVEL - 0.45) { this.ui.toast('Dock next to a pier or the shore to get off', 'warn', 2); return false; }
    }
    const door = v.driverDoorPoint();
    let ex = door.x, ez = door.z;
    if (!force) {
      const res = this.collision.resolveCircle(ex, ez, 0.38, v.y + 0.3, 1.6);
      ex = res.x; ez = res.z;
    }
    let gy = groundHeightAt(ex, ez, v.y + 1);
    if (gy < WATER_LEVEL - 0.3) gy = WATER_LEVEL - 0.6;
    p.x = ex; p.z = ez; p.y = Math.max(gy, v.y - 2.2);
    if (v.isBoat) p.y = groundHeightAt(ex, ez, WATER_LEVEL);
    p.heading = v.heading; p.inVehicle = null;
    p.vx = v.vx * 0.2; p.vz = v.vz * 0.2; p.vy = 0; p.onGround = true; p.swimming = false;
    if (!force && Math.abs(v.speed) > 9) this.damagePlayer(4, 'fall');
    v.owner = 'parked';
    v.throttle = 0; v.brake = 1; v.steer = 0; v.handbrake = true;
    if (this.police.wantedStars > 0) this.police.bustT = -0.4;
    this.rhea.root.visible = true;
    this.rhea.root.position.set(p.x, p.y, p.z);
    this.ui.setMode('foot');
    return true;
  }

  private updateDriving(dt: number, inp: InputSnapshot): void {
    const p = this.player;
    const v = p.inVehicle!;
    if (!p.alive) return;
    // Enter/exit
    if (inp.enterPressed) {
      if (this.exitVehicle(false)) return;
    }
    const pedals = this.ui.drivePedals;
    let throttle = Math.max(0, inp.moveY, pedals.throttle ? 1 : 0);
    let brake = Math.max(0, -inp.moveY, pedals.brake ? 1 : 0);
    let steer = inp.moveX;
    let handbrake = inp.handbrake;
    if (v.dead) { throttle = 0; brake = 0; steer = 0; handbrake = true; }
    this.lastThrottle = throttle;
    // Horn
    if (inp.hornPressed) {
      this.audio.horn();
      this.peds.alarm(v.x + Math.sin(v.heading) * 6, v.z + Math.cos(v.heading) * 6, 9, 1.2);
    }
    this.vehicles.drive(v, dt, vehControls(throttle, brake, steer, handbrake));
    // Sync player pose
    p.x = v.x; p.y = v.y; p.z = v.z; p.heading = v.heading;
    p.vx = v.vx; p.vz = v.vz; p.stamina = Math.min(1, p.stamina + dt * 0.2);
    // Run over pedestrians
    if (Math.abs(v.speed) > 3.5) this.checkVehiclePedHits(v, dt);
    // Siren for emergency vehicles: horn toggles siren when stationary? Keep an automatic siren on stolen police cars with heat
    if (v.spec.isEmergency && v.spec.kind !== 'ambulance' && v.spec.kind !== 'fire') {
      v.sirenOn = this.police.wantedStars > 0 && v.spec.kind.startsWith('police');
    }
    if (v.dead && v.burnTimer > 0.2) {
      // Burning wreck: prompt the player to bail out (+ toast once)
      if (Math.random() < dt * 1.5) this.ui.feed('Get out! The car is on fire!', 'fail');
    }
  }

  private checkVehiclePedHits(v: VehicleEntity, _dt: number): void {
    const fx = Math.sin(v.heading), fz = Math.cos(v.heading);
    const rx = -Math.cos(v.heading), rz = Math.sin(v.heading);
    const speed = Math.abs(v.speed);
    for (const ped of this.peds.peds) {
      if (ped.dead || ped.indoor) continue;
      const dx = ped.x - v.x, dz = ped.z - v.z;
      if (Math.abs(dx) > v.length || Math.abs(dz) > v.length) continue;
      const lx = dx * rx + dz * rz, lz = dx * fx + dz * fz;
      if (Math.abs(lx) < v.width * 0.5 + 0.35 && Math.abs(lz) < v.length * 0.5 + 0.35) {
        if (ped.hitCooldown > 0) continue;
        ped.hitCooldown = 0.8;
        const dmg = speed * (ped.kind === 'civilian' ? 1.5 : 1.1) + 6;
        const died = this.peds.damage(ped, dmg, v.x, v.z, v === this.player.inVehicle);
        // Knock the ped aside
        ped.x += lx !== 0 ? Math.sign(lx) * 0.9 : 0; ped.z += (lz >= 0 ? 1 : -1) * 0.9;
        this.audio.impact(Math.min(10, speed * 0.4));
        this.addShake(0.12);
        if (ped.kind === 'cop' && !died) this.copAssault(v.x, v.z, 2);
        if (v === this.player.inVehicle && ped.kind === 'civilian' && speed > 6) this.commitCrime(died ? 3 : 2, ped.x, ped.z, 28);
      }
    }
  }

  private driveParkedVehicles(dt: number): void {
    const p = this.player;
    const focus = p.inVehicle;
    for (const v of this.vehicles.vehicles) {
      if (v === focus || v.owner === 'traffic' || v.owner === 'police' || v.owner === 'player') continue;
      const d = Math.hypot(v.x - p.x, v.z - p.z);
      if (d > 165 && !v.dead) continue;
      // Mission / parked vehicles simply sit with the handbrake on.
      if (p.insideInterior && !v.dead) continue;
      this.vehicles.drive(v, dt, v.dead ? IDLE_CONTROLS : IDLE_HANDBRAKE);
    }
  }

  // ===========================================================================
  // Weapons & combat
  // ===========================================================================

  private currentWeapon(): WeaponSpec {
    const id = WEAPONS[this.player.weaponIndex % WEAPONS.length].id;
    return WEAPON_BY_ID[id] ?? WEAPONS[0];
  }

  private normalizeWeapon(): void {
    const p = this.player;
    for (let i = 0; i < WEAPONS.length; i++) {
      const idx = (p.weaponIndex + i) % WEAPONS.length;
      if (p.owned.has(WEAPONS[idx].id)) { p.weaponIndex = idx; break; }
    }
    const w = this.currentWeapon();
    const rigKind: WeaponKind = w.id === 'pistol' ? 'pistol' : w.id === 'smg' ? 'smg' : w.id === 'shotgun' ? 'shotgun' : 'none';
    this.rhea.setWeapon(rigKind);
  }

  private switchWeapon(): void {
    const p = this.player;
    for (let i = 1; i <= WEAPONS.length; i++) {
      const idx = (p.weaponIndex + i) % WEAPONS.length;
      if (p.owned.has(WEAPONS[idx].id)) {
        p.weaponIndex = idx; p.reloadT = 0; break;
      }
    }
    this.normalizeWeapon();
    this.audio.uiClick();
  }

  private startReload(): void {
    const p = this.player;
    const w = this.currentWeapon();
    if (w.kind !== 'gun' || p.reloadT > 0) return;
    const mag = p.mag[w.id] ?? 0, res = p.reserve[w.id] ?? 0;
    if (mag >= (w.mag ?? 0) || res <= 0) return;
    p.reloadT = 1.35;
  }

  private finishReload(): void {
    const p = this.player;
    const w = this.currentWeapon();
    if (w.kind !== 'gun') return;
    const need = (w.mag ?? 0) - (p.mag[w.id] ?? 0);
    const take = Math.min(need, p.reserve[w.id] ?? 0);
    p.mag[w.id] = (p.mag[w.id] ?? 0) + take;
    p.reserve[w.id] = (p.reserve[w.id] ?? 0) - take;
    this.audio.uiClick();
  }

  private updateWeapons(dt: number, inp: InputSnapshot): void {
    const p = this.player;
    const w = this.currentWeapon();
    if (inp.switchPressed) this.switchWeapon();
    if (inp.reloadPressed) this.startReload();
    if (inp.useItem) this.useMedkit();
    const trigger = w.kind === 'melee' ? inp.attackPressed : (w.auto ? inp.attack : inp.attackPressed);
    if (trigger && p.fireT <= 0 && p.reloadT <= 0) {
      if (w.kind === 'melee') this.meleeAttack(w);
      else this.fireGun(w);
    }
  }

  private meleeAttack(w: WeaponSpec): void {
    const p = this.player;
    p.fireT = w.rate;
    this.rhea.triggerAttack();
    this.audio.punch();
    const fx = Math.sin(p.heading), fz = Math.cos(p.heading);
    let target: Ped | null = null; let bd = 2.5;
    for (const q of this.peds.peds) {
      if (q.dead || q.noHit) continue;
      const dx = q.x - p.x, dz = q.z - p.z;
      const d = Math.hypot(dx, dz);
      if (d > bd || Math.abs(q.y - p.y) > 2) continue;
      const dot = (dx * fx + dz * fz) / (d || 1);
      if (dot < 0.35) continue;
      bd = d; target = q;
    }
    if (target) {
      this.peds.damage(target, w.damage, p.x, p.z, true);
      this.ui.crosshairHit();
      this.addShake(0.06);
      this.sparks.emit({ x: target.x, y: target.y + 1.25, z: target.z, count: 4, speed: 2, life: 0.3, size0: 0.25, size1: 0.05, color0: '#ffd6a0', color1: '#ff7a3a', gravity: -6 });
      this.peds.alarm(target.x, target.z, 16, 5);
    } else {
      // Punching walls/cars still makes noise
      const res = this.collision.raycast(p.x, p.y + 1.3, p.z, p.x + fx * 1.5, p.y + 1.3, p.z + fz * 1.5);
      if (res) this.audio.impact(3);
    }
  }

  private fireGun(w: WeaponSpec): void {
    const p = this.player;
    const mag = p.mag[w.id] ?? 0;
    if (mag <= 0) {
      this.audio.dryFire();
      p.fireT = 0.25;
      if ((p.reserve[w.id] ?? 0) > 0) this.startReload();
      return;
    }
    p.mag[w.id] = mag - 1;
    p.fireT = w.rate;
    this.rhea.triggerAttack();
    p.heading = this.camYaw;
    switch (w.id) {
      case 'pistol': this.audio.shoot('pistol'); break;
      case 'smg': this.audio.shoot('smg'); break;
      default: this.audio.shoot('shotgun'); break;
    }
    this.addShake(w.id === 'shotgun' ? 0.3 : w.id === 'smg' ? 0.09 : 0.17);
    const origin = this.camera.position;
    const dir = this.camera.getWorldDirection(this.tmpV).clone();
    // Muzzle flash near the player's right hand
    const fx = Math.sin(this.camYaw), fz = Math.cos(this.camYaw);
    const rx = -Math.cos(this.camYaw), rz = Math.sin(this.camYaw);
    const mx = p.x + fx * 0.65 + rx * 0.25, my = p.y + 1.38, mz = p.z + fz * 0.65 + rz * 0.25;
    this.sparks.emit({ x: mx, y: my, z: mz, count: 3, speed: 1.2, life: 0.07, size0: 0.55, size1: 0.2, color0: '#fff1c0', color1: '#ff9a3a', alpha0: 1 });
    const pellets = w.pellets ?? 1;
    for (let i = 0; i < pellets; i++) {
      const d = dir.clone();
      const spread = w.spread ?? 0.02;
      d.x += (Math.random() - 0.5) * 2 * spread;
      d.y += (Math.random() - 0.5) * 2 * spread;
      d.z += (Math.random() - 0.5) * 2 * spread;
      d.normalize();
      this.castBullet(origin, d, w);
    }
    // Police / witnesses react to gunfire
    this.commitCrime(1, p.x, p.z, 34);
    this.peds.alarm(p.x, p.z, 36, 8);
    // Anyone hit by stray shots? handled per-bullet crimes in hooks.
    if (this.police.wantedStars > 0 && this.police.officers.size > 0) this.police.notifySpotted(p.x, p.z);
  }

  private castBullet(origin: THREE.Vector3, dir: THREE.Vector3, w: WeaponSpec): void {
    const p = this.player;
    const maxD = (w.range ?? 50) + 14;
    const end = this.tmpV2.copy(origin).addScaledVector(dir, maxD);
    const wall = this.collision.raycast(origin.x, origin.y, origin.z, end.x, end.y, end.z);
    let bestT = wall ? wall.t * maxD : maxD;
    let bestPed: Ped | null = null;
    let bestVeh: VehicleEntity | null = null;
    // Peds
    for (const q of this.peds.peds) {
      if (q.dead || q.noHit) continue;
      if (q.indoor && !p.insideInterior) continue;
      for (const h of [1.15, 1.62]) {
        const qx = q.x - origin.x, qy = q.y + h - origin.y, qz = q.z - origin.z;
        const t = qx * dir.x + qy * dir.y + qz * dir.z;
        if (t < 0.4 || t > bestT || t > (w.range ?? 50) + 8) continue;
        const distSq = qx * qx + qy * qy + qz * qz - t * t;
        const rad = h > 1.4 ? 0.3 : 0.46;
        if (distSq < rad * rad) { bestT = t; bestPed = q; bestVeh = null; break; }
      }
    }
    // Vehicles
    for (const v of this.vehicles.vehicles) {
      if (Math.abs(v.x - p.x) > 75 || Math.abs(v.z - p.z) > 75) continue;
      const qx = v.x - origin.x, qy = v.y + v.spec.height * 0.5 - origin.y, qz = v.z - origin.z;
      const t = qx * dir.x + qy * dir.y + qz * dir.z;
      if (t < 1 || t > bestT) continue;
      const distSq = qx * qx + qy * qy + qz * qz - t * t;
      const rad = v.width * 0.62 + 0.25;
      if (distSq < rad * rad) {
        // Do not hit the car the player stands directly behind? fine.
        bestT = t; bestVeh = v; bestPed = null;
      }
    }
    const hx = origin.x + dir.x * bestT, hy = origin.y + dir.y * bestT, hz = origin.z + dir.z * bestT;
    if (bestPed) {
      const headshot = hy > bestPed.y + 1.5 && hy < bestPed.y + 1.85;
      const dmg = w.damage * (headshot ? 1.8 : 1);
      this.peds.damage(bestPed, dmg, p.x, p.z, true);
      this.ui.crosshairHit();
      this.audio.hitMarker();
      this.sparks.emit({ x: hx, y: hy, z: hz, count: 5, speed: 2.2, life: 0.3, size0: 0.24, size1: 0.04, color0: '#ffd6a0', color1: '#d8502a', gravity: -7 });
    } else if (bestVeh) {
      bestVeh.applyDamage(w.damage * (w.pellets ? 0.6 : 0.9));
      this.sparks.emit({ x: hx, y: hy, z: hz, count: 7, speed: 5, life: 0.35, size0: 0.22, size1: 0.04, color0: '#fff0b0', color1: '#ff8a2a', gravity: -8 });
      if (bestVeh.owner === 'police') this.copAssault(bestVeh.x, bestVeh.z, 2);
      if (bestVeh.owner === 'traffic' || bestVeh.owner === 'parked') {
        // Drivers bail out when shot at
        const driver = this.peds.nearest(bestVeh.x, bestVeh.z, 0.1, () => true);
        void driver;
      }
    } else if (wall) {
      this.sparks.emit({ x: hx, y: hy, z: hz, count: 4, speed: 2.4, life: 0.3, size0: 0.18, size1: 0.04, color0: '#d8d2c4', color1: '#8a8378', gravity: -5 });
      this.fx.emit({ x: hx, y: hy, z: hz, count: 2, speed: 0.7, life: 0.45, size0: 0.25, size1: 0.8, color0: '#b9b2a5', color1: '#6f6a61', alpha0: 0.5, alpha1: 0, gravity: 0.3 });
    }
  }

  private useMedkit(): void {
    const p = this.player;
    if (p.medkits <= 0) { this.ui.feed('No medkits', 'warn'); return; }
    if (p.health >= p.maxHealth - 1) { this.ui.feed('Health is already full', 'info'); return; }
    p.medkits -= 1;
    p.health = Math.min(p.maxHealth, p.health + 55);
    this.audio.heal();
    this.ui.feed('Used a medkit', 'success');
  }

  damagePlayer(amount: number, source: 'cop' | 'thug' | 'car' | 'fall' | 'water' | 'other', fromX?: number, fromZ?: number): void {
    const p = this.player;
    if (!p.alive || amount <= 0 || this.godMode) return;
    let dmg = amount;
    if (p.armor > 0) {
      const absorbed = Math.min(p.armor, dmg * 0.6);
      p.armor -= absorbed; dmg -= absorbed;
    }
    p.health -= dmg;
    p.hurtFlashT = 0.5;
    this.ui.vibrate(35);
    if (amount > 6) this.addShake(clamp(amount * 0.012, 0.04, 0.3));
    if (fromX !== undefined && fromZ !== undefined && !p.inVehicle) {
      const dx = p.x - fromX, dz = p.z - fromZ;
      const l = Math.hypot(dx, dz) || 1;
      p.vx += (dx / l) * Math.min(6, amount * 0.4); p.vz += (dz / l) * Math.min(6, amount * 0.4);
    }
    if (amount > 8) {
      this.sparks.emit({ x: p.x, y: p.y + 1.2, z: p.z, count: 3, speed: 1.4, life: 0.3, size0: 0.2, size1: 0.05, color0: '#ffd0b0', color1: '#c03020', alpha0: 0.8, gravity: -6 });
    }
    if (source === 'water') { /* handled elsewhere */ }
    if (p.health <= 0) { p.health = 0; this.onWasted(); }
  }
  godMode = false;

  private onEnemyShoot(ped: Ped | null, dist: number, source: 'cop' | 'thug' | 'heli'): void {
    const p = this.player;
    if (!p.alive) return;
    if (p.insideInterior && !(ped && ped.indoor)) return;
    if (Math.abs((ped?.x ?? p.x) - p.x) > 120) return;
    this.audio.neutralShot();
    if (ped) this.peds.alarm(ped.x, ped.z, 24, 4);
    let chance = source === 'heli' ? 0.3 : clamp(0.62 - dist * 0.013, 0.16, 0.62);
    if (p.inVehicle) chance *= clamp(1 - Math.abs(p.inVehicle.speed) / 40, 0.28, 1) * 0.7;
    else if (p.sprinting) chance *= 0.72;
    if (ped && ped.kind === 'thug' && ped.name === 'Ronan Vane') chance = Math.min(0.7, chance * 1.15);
    if (Math.random() < chance) {
      const dmg = source === 'heli' ? 6 : 7 + Math.random() * 5;
      this.damagePlayer(dmg, source === 'thug' ? 'thug' : 'cop', ped?.x, ped?.z);
    } else if (Math.random() < 0.5) {
      // Near miss spark
      this.sparks.emit({ x: p.x + (Math.random() - 0.5) * 1.6, y: p.y + 1.2 + Math.random() * 0.6, z: p.z + (Math.random() - 0.5) * 1.6, count: 2, speed: 2.4, life: 0.2, size0: 0.16, size1: 0.03, color0: '#ffe0a0', color1: '#ff8a2a' });
    }
  }

  private copAssault(x: number, z: number, stars: number): void {
    if (this.police.wantedStars > 0) this.police.escalate(x, z);
    else this.commitCrime(stars, x, z, 999, true);
  }

  private commitCrime(stars: number, x: number, z: number, radius = 30, force = false): void {
    const p = this.player;
    if (!p.alive || this.police.wantedStars >= 5) return;
    let witnessed = force;
    if (!witnessed) {
      for (const q of this.peds.peds) {
        if (q.dead || q.indoor) continue;
        if (Math.hypot(q.x - x, q.z - z) < radius) { witnessed = true; break; }
      }
    }
    if (!witnessed) {
      for (const u of this.police.units) {
        if (Math.hypot(u.veh.x - x, u.veh.z - z) < radius + 22) { witnessed = true; break; }
      }
    }
    if (!witnessed && stars >= 2 && Math.random() < 0.45) witnessed = true; // someone called it in
    if (witnessed) this.police.reportCrime(stars, x, z);
  }

  private onPedHurt(ped: Ped, byPlayer: boolean): void {
    if (!byPlayer) return;
    this.peds.alarm(ped.x, ped.z, 22, 6);
    if (ped.kind === 'civilian') this.commitCrime(2, ped.x, ped.z, 26);
    else if (ped.kind === 'cop') this.copAssault(ped.x, ped.z, 3);
    else if (ped.kind === 'thug') this.commitCrime(2, ped.x, ped.z, 26);
  }

  private onPedDied(ped: Ped, byPlayer: boolean): void {
    this.peds.alarm(ped.x, ped.z, 26, 6);
    if (!byPlayer) return;
    if (ped.kind === 'civilian') this.commitCrime(3, ped.x, ped.z, 30);
    else if (ped.kind === 'cop') this.copAssault(ped.x, ped.z, 4);
    else if (ped.kind === 'thug') {
      if (ped.loot > 0) {
        this.addCash(ped.loot);
        this.audio.cash();
        this.ui.toast(`+$${ped.loot}`, 'success', 1.4);
      }
    }
  }

  // ===========================================================================
  // Wasted / Busted / Respawn
  // ===========================================================================

  private onWasted(): void {
    const p = this.player;
    if (!p.alive) return;
    p.alive = false;
    p.health = 0;
    this.clearSeated();
    if (this.taxiRide) this.cancelTaxiRide();
    if (p.inVehicle) this.exitVehicle(true);
    if (p.insideInterior) this.exitInteriorToWorld(true, true);
    if (this.missions.active) this.missions.abort(this.missionCtx(), 'You were wasted. The mission is over.');
    this.police.clearWanted(true);
    this.pendingRespawn = 'wasted';
    this.audio.fail();
    this.ui.clearTransient();
    this.ui.showWasted('wasted', 'St. Orra Memorial Hospital will patch you up. Fee: $200.');
    this.camPitch = 0.35;
  }

  private onBusted(): void {
    const p = this.player;
    if (!p.alive || this.pendingRespawn) return;
    p.alive = false;
    this.clearSeated();
    if (this.taxiRide) this.cancelTaxiRide();
    if (p.inVehicle) this.exitVehicle(true);
    if (this.missions.active) this.missions.abort(this.missionCtx(), 'You were busted. The mission is over.');
    this.police.clearWanted(true);
    this.pendingRespawn = 'busted';
    this.audio.fail();
    this.ui.clearTransient();
    this.ui.showWasted('busted', 'Caligo PD booked you at the 3rd Precinct. Bail and fines: 10% of your cash.');
  }

  private respawn(): void {
    const p = this.player;
    if (!this.pendingRespawn) { this.ui.hideWasted(); return; }
    const kind = this.pendingRespawn;
    this.pendingRespawn = null;
    if (this.missions.active) this.missions.abort(this.missionCtx(), 'Mission cancelled.');
    if (p.insideInterior) this.exitInteriorToWorld(true, true);
    if (kind === 'wasted') {
      this.addCash(-Math.min(p.cash, 200));
      p.health = 70; p.armor = 0;
      this.teleportPlayer(POI.hospital.x, POI.hospital.z, Math.PI / 2);
      this.env.advanceTime(2.0);
      this.ui.toast('St. Orra Memorial Hospital · -$200', 'warn');
    } else {
      const fee = Math.floor(p.cash * 0.1);
      this.addCash(-fee);
      p.health = 100; p.armor = 0;
      this.teleportPlayer(POI.precinctDoor.exitX, POI.precinctDoor.exitZ + 1.4, siteDoorHeading('precinct'));
      this.env.advanceTime(1.0);
      this.ui.toast(`Released from the 3rd Precinct · -$${fee}`, 'warn');
    }
    p.stamina = 1; p.alive = true; p.health = Math.max(20, p.health);
    p.fireT = 0; p.reloadT = 0; p.swimming = false; p.onGround = true; p.vx = p.vz = p.vy = 0;
    this.ui.hideWasted();
  }

  private teleportPlayer(x: number, z: number, heading: number): void {
    const p = this.player;
    if (this.taxiRide) this.cancelTaxiRide();
    this.clearSeated();
    p.x = x; p.z = z; p.y = Math.max(groundHeightAt(x, z, 999), WATER_LEVEL - 0.1); p.heading = heading;
    this.camYaw = heading; this.camPitch = 0.24; this.lookIdle = 10;
    this.chunks.preloadSync(x, z, 1);
    this.chunks.update(x, z, QUALITY_PRESETS[this.settings.quality], 0, 0);
    this.traffic.ensureParked(x, z);
  }

  // ===========================================================================
  // Interiors & interactions
  // ===========================================================================

  private isSpecialInteriorId(id: string | null): id is InteriorId {
    return !!id && Object.prototype.hasOwnProperty.call(INTERIORS, id);
  }

  debugBuildings(): Record<string, unknown>[] {
    return allBuildings().map(buildingSummary);
  }

  private enterBuildingInterior(b: BuildingRecord): void {
    const p = this.player;
    if (p.inVehicle) return;
    p.interiorReturn = { x: b.exitX, z: b.exitZ, heading: Math.atan2(b.doorNX, b.doorNZ) };
    const res = this.interiors.enterGenerated(b);
    const fixed = this.collision.resolveCircle(res.x, res.z, 0.42, INTERIOR_Y + 0.35, 1.6);
    p.x = fixed.x; p.y = INTERIOR_Y; p.z = fixed.z; p.vx = 0; p.vz = 0; p.vy = 0; p.onGround = true;
    p.heading = Math.PI; p.insideInterior = interiorHandleForBuilding(b); p.aiming = false;
    this.camYaw = Math.PI; this.camPitch = 0.2; this.camDist = 3.3; this.lookIdle = 10;
    this.audio.uiClick();
    this.ui.updateFloor(this.interiors.currentFloorLabel());
    this.ui.toast(this.interiors.currentTitle(), 'info', 1.8);
    if (res.bark) this.ui.subtitle(res.bark.name, res.bark.text, 3.6);
  }

  // --- Stairs, elevator and upper floors -------------------------------------

  private moveInteriorFloor(target: number, via: 'stairs' | 'elevator' | 'roofdoor'): boolean {
    const res = this.interiors.changeFloor(target, via);
    if (!res) return false;
    const p = this.player;
    const fixed = this.collision.resolveCircle(res.x, res.z, 0.38, INTERIOR_Y + 0.32, 1.62);
    p.x = fixed.x; p.z = fixed.z;
    const fp = this.interiors.currentFloorPlan();
    if (fp) {
      p.x = clamp(p.x, fp.minX + 0.6, fp.maxX - 0.6);
      p.z = clamp(p.z, fp.minZ + 0.6, fp.maxZ - 0.6);
    }
    p.y = INTERIOR_Y; p.vx = 0; p.vz = 0; p.vy = 0; p.onGround = true;
    p.heading = res.heading; p.aiming = false;
    this.camYaw = res.heading; this.camPitch = 0.2; this.camDist = 3.3; this.lookIdle = 10;
    this.lastPromptKey = null;
    this.audio.uiClick();
    const label = this.interiors.currentFloorLabel() ?? '';
    this.ui.updateFloor(this.interiors.currentFloorLabel());
    this.ui.toast(`${label} · ${this.interiors.currentFloorPurposeName()}`, 'info', 1.6);
    const floorBark = this.interiors.takeBark();
    if (floorBark) this.ui.subtitle(floorBark.name, floorBark.text, 3.6);
    return true;
  }

  private useInteriorStairs(dir: 'up' | 'down'): boolean {
    const floor = this.interiors.currentFloorIndex();
    return this.moveInteriorFloor(dir === 'up' ? floor + 1 : floor - 1, 'stairs');
  }

  private useInteriorRoofDoor(): boolean {
    const floor = this.interiors.currentFloorIndex();
    const stories = this.interiors.currentFloorCount();
    const target = floor >= stories ? Math.max(0, stories - 1) : stories;
    return this.moveInteriorFloor(target, 'roofdoor');
  }

  private openElevatorPanel(): void {
    const options = this.interiors.floorOptions();
    if (options.length === 0) return;
    const here = this.interiors.currentFloorIndex();
    const opts: DialogOption[] = options.map((o) => ({
      id: `floor:${o.floor}`,
      label: `${o.floor + 1}. ${o.label}${o.floor === here ? ' (you are here)' : ''} · ${o.purpose}`,
      note: o.floor < 9 ? `Press ${o.floor + 1}` : undefined,
      disabled: o.floor === here,
      primary: o.floor === 0,
    }));
    opts.push({ id: 'close', label: 'Stay on this floor' });
    this.elevatorDialogOpen = true;
    const actions: Record<string, () => void> = {};
    for (const o of options) {
      actions[`floor:${o.floor}`] = () => {
        this.elevatorDialogOpen = false;
        if (this.ui.dialogOpen) this.ui.closeDialog();
        if (o.floor === this.interiors.currentFloorIndex()) return;
        if (!this.moveInteriorFloor(o.floor, 'elevator')) this.ui.toast('Elevator unavailable', 'warn', 1.4);
      };
    }
    this.dialogActions = actions;
    this.ui.showDialog({
      speaker: 'Elevator',
      title: this.interiors.currentTitle(),
      text: `Select a floor. ${options.length} floors served.`,
      options: opts,
      accent: '#4bd6c8',
    });
  }

  // --- Ground-floor shops and services ---------------------------------------

  private enterShop(shop: ShopSite): void {
    const p = this.player;
    if (p.inVehicle) return;
    p.interiorReturn = { x: shop.exitX, z: shop.exitZ, heading: Math.atan2(shop.doorNX, shop.doorNZ) };
    const res = this.interiors.enterShop(shop);
    const fixed = this.collision.resolveCircle(res.x, res.z, 0.42, INTERIOR_Y + 0.35, 1.6);
    p.x = fixed.x; p.y = INTERIOR_Y; p.z = fixed.z; p.vx = 0; p.vy = 0; p.vz = 0; p.onGround = true;
    p.heading = Math.PI; p.insideInterior = `shop:${shop.id}`; p.aiming = false;
    this.camYaw = Math.PI; this.camPitch = 0.2; this.camDist = 3.3; this.lookIdle = 10;
    this.audio.uiClick();
    this.ui.toast(shop.name, 'info', 1.8);
  }

  private nearbyShops(x: number, z: number, radius: number, limit = 5): ShopSite[] {
    const r2 = radius * radius;
    const found: Array<{ s: ShopSite; d: number }> = [];
    for (const chunk of this.chunks.chunks.values()) {
      for (const s of chunk.shops) {
        const dx = s.doorX - x, dz = s.doorZ - z;
        const d2 = dx * dx + dz * dz;
        if (d2 <= r2) found.push({ s, d: d2 });
      }
    }
    found.sort((a, b) => a.d - b.d);
    return found.slice(0, limit).map((o) => o.s);
  }

  private shopAtDoor(x: number, z: number, radius: number): ShopSite | null {
    const r2 = radius * radius;
    let best: ShopSite | null = null;
    let bd = r2;
    for (const chunk of this.chunks.chunks.values()) {
      for (const s of chunk.shops) {
        const dx = s.doorX - x, dz = s.doorZ - z;
        const d2 = dx * dx + dz * dz;
        if (d2 <= bd) { bd = d2; best = s; }
      }
    }
    return best;
  }

  private findShopById(id: string): ShopSite | null {
    for (const chunk of this.chunks.chunks.values()) {
      for (const s of chunk.shops) if (s.id === id) return s;
    }
    return null;
  }

  private shopForBuilding(b: BuildingRecord): ShopSite | null {
    for (const chunk of this.chunks.chunks.values()) {
      for (const s of chunk.shops) {
        if (Math.abs(s.buildingX - b.x) < 0.25 && Math.abs(s.buildingZ - b.z) < 0.25
          && Math.abs(s.buildingW - b.w) < 0.25 && Math.abs(s.buildingD - b.d) < 0.25) return s;
      }
    }
    return null;
  }

  private getShopStock(shop: ShopSite): Map<string, number> {
    let st = this.shopStock.get(shop.id);
    if (!st) {
      st = new Map();
      for (const item of shopItems(shop.type)) {
        if (item.stock >= 0) st.set(item.id, item.stock);
      }
      this.shopStock.set(shop.id, st);
    }
    return st;
  }

  private applyPlayerAppearance(): void {
    const p = this.player;
    this.rhea.setHairstyle(p.hairstyle || 'short');
    this.rhea.setHat(p.hat || null);
    const outfit = OUTFIT_COLORS[p.outfit] ?? OUTFIT_COLORS.original;
    this.rhea.setOutfitColors(outfit.jacket, outfit.accent, outfit.pants);
  }

  private ammoFull(): boolean {
    const p = this.player;
    if ((p.reserve.pistol ?? 0) < (WEAPON_BY_ID.pistol.ammoMax ?? 144)) return false;
    if (p.owned.has('smg') && (p.reserve.smg ?? 0) < (WEAPON_BY_ID.smg.ammoMax ?? 270)) return false;
    if (p.owned.has('shotgun') && (p.reserve.shotgun ?? 0) < (WEAPON_BY_ID.shotgun.ammoMax ?? 54)) return false;
    return true;
  }

  private nearestRepairableVehicle(x: number, z: number, radius: number): VehicleEntity | null {
    return this.vehicles.nearest(x, z, radius, (v) => !v.isBoat && (v.dead || v.health < v.maxHealth - 0.5));
  }

  private talkToShop(shop: ShopSite): void {
    const keeper = this.interiors.npc('keeper');
    const stock = this.getShopStock(shop);
    const opts: DialogOption[] = [];
    const actions: Record<string, () => void> = {};
    for (const item of shopItems(shop.type)) {
      const state = this.shopItemState(shop, item, stock);
      opts.push({ id: `shop:${item.id}`, label: item.label, note: state.note, disabled: state.disabled });
      actions[`shop:${item.id}`] = () => this.buyShopItem(shop, item);
    }
    opts.push({ id: 'close', label: 'Leave' });
    this.dialogActions = actions;
    this.ui.showDialog({
      speaker: keeper?.name ?? shop.keeperName,
      title: shop.name,
      text: SHOP_GREETINGS[shop.type],
      options: opts,
      accent: shop.accent,
    });
  }

  private shopItemState(shop: ShopSite, item: ShopItemDef, stock: Map<string, number>): { note: string; disabled: boolean } {
    const p = this.player;
    if (item.stock >= 0 && (stock.get(item.id) ?? 0) <= 0) return { note: 'Sold out', disabled: true };
    const eff = item.effect;
    switch (eff.kind) {
      case 'health':
        if (p.health >= p.maxHealth - 0.5) return { note: 'Health is full', disabled: true };
        break;
      case 'drink':
        if (p.health >= p.maxHealth - 0.5 && p.stamina >= 0.995) return { note: 'Health & stamina full', disabled: true };
        break;
      case 'medkit':
        if (p.medkits >= 9) return { note: 'Medkits full', disabled: true };
        break;
      case 'armor':
        if (p.armor >= 100) return { note: 'Armor full', disabled: true };
        break;
      case 'weapon':
        if (p.owned.has(eff.weaponId)) return { note: 'Owned', disabled: true };
        break;
      case 'ammo':
        if (this.ammoFull()) return { note: 'Ammo full', disabled: true };
        break;
      case 'hairstyle':
        if (p.hairstyle === eff.style) return { note: 'Current style', disabled: true };
        break;
      case 'hat':
        if (p.hat === eff.hat) return { note: eff.hat ? 'Wearing' : 'No hat on', disabled: true };
        break;
      case 'outfit':
        if (p.outfit === eff.outfit) return { note: 'Wearing', disabled: true };
        break;
      case 'repair':
        if (!this.nearestRepairableVehicle(shop.exitX, shop.exitZ, 45)) return { note: 'No damaged vehicle nearby', disabled: true };
        break;
    }
    if (p.cash < item.price) return { note: `Need $${item.price}`, disabled: true };
    return { note: item.price > 0 ? `$${item.price} · ${item.note}` : item.note, disabled: false };
  }

  private buyShopItem(shop: ShopSite, item: ShopItemDef): void {
    const p = this.player;
    const stock = this.getShopStock(shop);
    const remaining = item.stock >= 0 ? (stock.get(item.id) ?? 0) : Infinity;
    if (remaining <= 0) { this.ui.toast(`${item.label} is sold out`, 'warn'); this.ui.closeDialog(); return; }
    if (p.cash < item.price) { this.ui.toast(`Need $${item.price}`, 'warn'); this.ui.closeDialog(); return; }
    const eff = item.effect;
    switch (eff.kind) {
      case 'health': {
        if (p.health >= p.maxHealth - 0.5) { this.ui.toast('Health is already full', 'info'); this.ui.closeDialog(); return; }
        const before = p.health;
        this.addCash(-item.price);
        p.health = Math.min(p.maxHealth, p.health + eff.amount);
        this.audio.heal();
        this.ui.toast(`${item.label} · +${Math.round(p.health - before)} health`, 'success');
        break;
      }
      case 'drink': {
        if (p.health >= p.maxHealth - 0.5 && p.stamina >= 0.995) { this.ui.toast('Already refreshed', 'info'); this.ui.closeDialog(); return; }
        this.addCash(-item.price);
        p.health = Math.min(p.maxHealth, p.health + eff.health);
        p.stamina = 1;
        this.audio.heal();
        this.ui.toast(`${item.label} · refreshed`, 'success');
        break;
      }
      case 'medkit': {
        if (p.medkits >= 9) { this.ui.toast('Medkits full', 'info'); this.ui.closeDialog(); return; }
        this.addCash(-item.price);
        p.medkits = Math.min(9, p.medkits + 1);
        this.audio.pickup();
        this.ui.toast(`Medkit bought (${p.medkits})`, 'success');
        break;
      }
      case 'armor': {
        if (p.armor >= 100) { this.ui.toast('Armor is already full', 'info'); this.ui.closeDialog(); return; }
        this.addCash(-item.price);
        p.armor = Math.min(100, p.armor + eff.amount);
        this.audio.pickup();
        this.ui.toast(`Body armor equipped (${Math.round(p.armor)})`, 'success');
        break;
      }
      case 'weapon': {
        const w = WEAPON_BY_ID[eff.weaponId];
        if (!w || p.owned.has(eff.weaponId)) { this.ui.closeDialog(); return; }
        this.addCash(-item.price);
        p.owned.add(eff.weaponId);
        p.mag[eff.weaponId] = w.mag ?? 10;
        p.reserve[eff.weaponId] = Math.round((w.ammoMax ?? 60) / 2);
        p.weaponIndex = WEAPONS.findIndex((x) => x.id === eff.weaponId);
        this.normalizeWeapon();
        this.audio.cash();
        this.ui.toast(`Bought ${w.name}`, 'success');
        break;
      }
      case 'ammo': {
        if (this.ammoFull()) { this.ui.toast('Ammo is already full', 'info'); this.ui.closeDialog(); return; }
        this.addCash(-item.price);
        p.reserve.pistol = Math.min(WEAPON_BY_ID.pistol.ammoMax ?? 144, (p.reserve.pistol ?? 0) + 48);
        if (p.owned.has('smg')) p.reserve.smg = Math.min(WEAPON_BY_ID.smg.ammoMax ?? 270, (p.reserve.smg ?? 0) + 90);
        if (p.owned.has('shotgun')) p.reserve.shotgun = Math.min(WEAPON_BY_ID.shotgun.ammoMax ?? 54, (p.reserve.shotgun ?? 0) + 18);
        this.audio.cash();
        this.ui.toast('Ammo restocked', 'success');
        break;
      }
      case 'hairstyle': {
        this.addCash(-item.price);
        p.hairstyle = eff.style;
        this.rhea.setHairstyle(eff.style);
        this.audio.uiClick();
        this.ui.toast(`${item.label} styled`, 'success');
        break;
      }
      case 'hat': {
        this.addCash(-item.price);
        p.hat = eff.hat;
        this.rhea.setHat(eff.hat || null);
        this.audio.uiClick();
        this.ui.toast(eff.hat ? `${item.label} on` : 'Hat removed', 'success');
        break;
      }
      case 'outfit': {
        this.addCash(-item.price);
        p.outfit = eff.outfit;
        this.rhea.setOutfitColors(eff.jacket, eff.accent, eff.pants);
        this.audio.uiClick();
        this.ui.toast(`Outfit: ${item.label}`, 'success');
        break;
      }
      case 'repair': {
        const target = this.nearestRepairableVehicle(shop.exitX, shop.exitZ, 45);
        if (!target) { this.ui.toast('No damaged vehicle nearby', 'warn'); this.ui.closeDialog(); return; }
        this.addCash(-item.price);
        target.repair();
        this.audio.cash();
        this.ui.toast(`Repaired ${target.spec.name}`, 'success');
        break;
      }
    }
    if (item.stock >= 0 && Number.isFinite(remaining)) stock.set(item.id, Math.max(0, remaining - 1));
    this.ui.closeDialog();
  }

  private enterInterior(site: SpecialSite): void {
    const p = this.player;
    const id = site.interiorId as InteriorId;
    if (!id || !INTERIORS[id]) return;
    if (p.inVehicle) return;
    p.interiorReturn = { x: site.exitX ?? site.doorX, z: (site.exitZ ?? site.doorZ) + 0.8, heading: Math.atan2(site.doorNX, site.doorNZ) };
    const res = this.interiors.enter(id);
    const fixed = this.collision.resolveCircle(res.x, res.z, 0.42, INTERIOR_Y + 0.35, 1.6);
    p.x = fixed.x; p.y = INTERIOR_Y; p.z = fixed.z; p.vx = 0; p.vz = 0; p.vy = 0; p.onGround = true;
    p.heading = Math.PI; p.insideInterior = id; p.aiming = false;
    this.camYaw = Math.PI; this.camPitch = 0.2; this.camDist = 3.3; this.lookIdle = 10;
    this.audio.uiClick();
    this.ui.toast(this.interiors.currentTitle(), 'info', 1.8);
  }

  private exitInteriorToWorld(force: boolean, silent: boolean): void {
    const p = this.player;
    if (!p.insideInterior) return;
    const ret = p.interiorReturn;
    this.interiors.leave();
    p.insideInterior = null;
    if (ret) {
      p.x = ret.x; p.z = ret.z; p.y = groundHeightAt(ret.x, ret.z, 999); p.heading = ret.heading;
      this.camYaw = ret.heading; this.camPitch = 0.24; this.camDist = 4.7; this.lookIdle = 10;
    }
    p.vx = p.vz = p.vy = 0; p.onGround = true;
    this.chunks.preloadSync(p.x, p.z, 1);
    this.ui.updateFloor(this.interiors.currentFloorLabel());
    if (!silent) this.audio.uiClick();
    void force;
  }

  /** Returns the current interaction as { key, prompt, label } or null. */
  private findInteraction(): { key: string; prompt: string; label: string } | null {
    const p = this.player;
    if (!p.alive || p.inVehicle) return null;
    if (this.seatedProp) {
      return { key: 'street:bench:stand', prompt: 'Stand up from the bench', label: 'STAND' };
    }
    if (p.insideInterior) {
      const curId = p.insideInterior;
      if (this.interiors.currentShop) {
        const keeper = this.interiors.npc('keeper');
        if (keeper && Math.hypot(keeper.x - p.x, keeper.z - p.z) < 2.9) {
          return { key: 'npc:keeper', prompt: `Talk to ${keeper.name}`, label: 'TALK' };
        }
        if (p.z > this.interiors.currentExitZ() - 2.2) return { key: 'exit', prompt: 'Leave', label: 'EXIT' };
        return null;
      }
      const floorPlan = this.interiors.currentFloorPlan();
      if (floorPlan) {
        const plan = this.interiors.currentPlan();
        let best: { key: string; prompt: string; label: string; d: number } | null = null;
        const consider = (c: { key: string; prompt: string; label: string; d: number }): void => {
          if (!best || c.d < best.d) best = c;
        };
        const npc = this.interiors.talkableNpcNear(p.x, p.z, 2.7);
        if (npc) consider({ key: `npc:${npc.key}`, prompt: `Talk to ${npc.name}`, label: 'TALK', d: Math.max(0.01, npc.dist - 0.25) });
        if (plan) {
          const obj = this.interiors.findInteractable(p.x, p.z);
          if (obj) consider({ key: obj.key, prompt: obj.prompt, label: obj.label, d: obj.dist + 0.04 });
        }
        const access = this.interiors.interactionAt(p.x, p.z);
        if (access) consider({ key: access.key, prompt: access.prompt, label: access.label, d: access.dist });
        if (best) return { key: best.key, prompt: best.prompt, label: best.label };
        return null;
      }
      if (!this.isSpecialInteriorId(curId)) {
        if (p.z > this.interiors.currentExitZ() - 2.2) return { key: 'exit', prompt: 'Leave', label: 'EXIT' };
        return null;
      }
      const id: InteriorId = curId;
      const origin = INTERIORS[id].originX;
      // NPCs first (with a small priority bonus so talking feels responsive)
      const npcs: Record<string, string> = { safehouse: '', armory: 'clerk', dinerHarbor: 'jonah', dinerRustwater: 'sol', garage: 'bex', precinct: 'hale' };
      const keys = id === 'precinct' ? ['hale', 'sergeant'] : npcs[id] ? [npcs[id]] : [];
      const specialCands: Array<{ key: string; prompt: string; label: string; d: number }> = [];
      for (const k of keys) {
        const ped = this.interiors.npc(k);
        if (ped && Math.hypot(ped.x - p.x, ped.z - p.z) < 2.9) {
          specialCands.push({ key: `npc:${k}`, prompt: `Talk to ${ped.name}`, label: 'TALK', d: Math.max(0.05, Math.hypot(ped.x - p.x, ped.z - p.z) - 0.15) });
        }
      }
      if (id === 'safehouse' && Math.hypot(p.x - (origin - 6.4), p.z - -3.0) < 2.9) {
        return { key: 'bed', prompt: 'Sleep until morning & save', label: 'SAVE' };
      }
      const npcCand = specialCands.find((c) => c.key.startsWith('npc:'));
      const sobj = this.interiors.findInteractable(p.x, p.z);
      if (sobj && !(npcCand && sobj.key.includes(':light') && sobj.dist > 1.1)) {
        specialCands.push({ key: sobj.key, prompt: sobj.prompt, label: sobj.label, d: sobj.dist });
      }
      if (p.z > INTERIORS[id].exit.z - 2.2) {
        specialCands.push({ key: 'exit', prompt: 'Leave', label: 'EXIT', d: Math.max(0.05, INTERIORS[id].exit.z - p.z) });
      }
      specialCands.sort((a, b) => a.d - b.d);
      if (specialCands.length > 0) return specialCands[0];
      return null;
    }
    // Outside
    if (this.event.active && this.event.kind === 'stranded' && Math.hypot(p.x - this.event.x, p.z - this.event.z) < 4.5) {
      return { key: 'event:stranded', prompt: 'Help the stranded driver', label: 'HELP' };
    }
    // Direct-start missions (not tied to interior NPCs)
    const def = this.missions.startNear(p.x, p.z, 2.2);
    if (def && !NPC_START_IDS.has(def.id)) {
      return { key: `mission:${def.id}`, prompt: def.id === 'embercircuit' ? 'Start Ember Circuit (time trial)' : def.prompt, label: 'START' };
    }
    for (const s of DOOR_SITES) {
      if (Math.hypot(p.x - s.doorX, p.z - s.doorZ) < 3.6) {
        return { key: `door:${s.id}`, prompt: `Enter ${s.name}`, label: 'ENTER' };
      }
    }
    const prop = this.street.nearestProp(p.x, p.z, p.y);
    let propHit: { key: string; prompt: string; label: string } | null = null;
    let propDist = Infinity;
    if (prop) {
      const pr = streetPropPrompt(prop);
      const stateKey = `${prop.def.id}|${prop.state}|${prop.toppled ? 1 : 0}|${prop.occupied ? 1 : 0}|${prop.state === 'cooldown' ? Math.ceil(prop.timer) : 0}`;
      propHit = { key: `street:${stateKey}`, prompt: pr.prompt, label: pr.label };
      propDist = Math.hypot(prop.def.x - p.x, prop.def.z - p.z);
    }
    const shopDoor = this.shopAtDoor(p.x, p.z, 3.4);
    if (shopDoor) {
      const doorDist = Math.hypot(shopDoor.doorX - p.x, shopDoor.doorZ - p.z);
      if (propHit && propDist < doorDist) return propHit;
      return { key: `shop:${shopDoor.id}`, prompt: `Enter ${shopDoor.name}`, label: 'ENTER' };
    }
    const bld = nearestBuildingDoor(p.x, p.z, 3.0);
    if (bld && !(bld.specialId && bld.interiorId)) {
      const doorDist = Math.hypot(bld.doorX - p.x, bld.doorZ - p.z);
      if (propHit && propDist < doorDist) return propHit;
      return { key: `gdoor:${bld.key}`, prompt: `Enter ${bld.name}`, label: 'ENTER' };
    }
    if (propHit) return propHit;
    const veh = this.nearestEnterable();
    if (veh) {
      return { key: 'vehicle', prompt: `Enter ${veh.spec.name}`, label: 'ENTER' };
    }
    return null;
  }

  /** Closest vehicle the player can get into (cars, trucks, bikes, boats). */
  private nearestEnterable(): VehicleEntity | null {
    const p = this.player;
    if (p.insideInterior) return null;
    return this.vehicles.nearest(p.x, p.z, 5.2, (v) => !v.dead && Math.abs(v.y - p.y) < 4.5);
  }

  private handleInteract(): boolean {
    if (!this.ready || this.ui.blocking) return false;
    const it = this.findInteraction();
    if (!it) return false;
    const p = this.player;
    if (it.key === 'street:bench:stand') {
      this.standUpFromBench();
      return true;
    }
    if (it.key.startsWith('street:')) {
      const id = it.key.slice(7).split('|')[0];
      const prop = this.street.getProp(id);
      if (!prop) return false;
      if (prop.def.kind === 'bench' && prop.occupied) {
        this.standUpFromBench();
        return true;
      }
      if (prop.state === 'cooldown') {
        this.ui.toast(`${STREET_KIND_LABELS[prop.def.kind]} · ${Math.max(1, Math.ceil(prop.timer))}s`, 'info', 1.6);
        return true;
      }
      this.openStreetDialog(prop);
      return true;
    }
    if (it.key === 'vehicle') {
      const v = this.nearestEnterable();
      if (v) { this.enterVehicle(v); return true; }
      return false;
    }
    if (it.key === 'exit') { this.exitInteriorToWorld(false, false); return true; }
    if (it.key === 'stairs:up') { this.useInteriorStairs('up'); return true; }
    if (it.key === 'stairs:down') { this.useInteriorStairs('down'); return true; }
    if (it.key === 'elevator') { this.openElevatorPanel(); return true; }
    if (it.key === 'roofdoor') { this.useInteriorRoofDoor(); return true; }
    if (it.key === 'bed') { this.showBedDialog(); return true; }
    if (it.key.startsWith('life:')) {
      const objId = it.key.split(':')[1];
      return this.useLifeObject(objId);
    }
    if (it.key.startsWith('npc:')) { this.talkTo(it.key.slice(4)); return true; }
    if (it.key.startsWith('shop:')) {
      const shop = this.findShopById(it.key.slice(5));
      if (shop) { this.enterShop(shop); return true; }
    }
    if (it.key.startsWith('gdoor:')) {
      const b = buildingByKey(it.key.slice(6));
      if (b) {
        const shop = this.shopForBuilding(b);
        if (shop) { this.enterShop(shop); return true; }
        this.enterBuildingInterior(b);
        return true;
      }
      return false;
    }
    if (it.key.startsWith('door:')) {
      const site = DOOR_SITES.find((s) => s.id === it.key.slice(5));
      if (site) { this.enterInterior(site); return true; }
    }
    if (it.key.startsWith('mission:')) {
      const id = it.key.slice(8);
      if (id === 'embercircuit' && p.insideInterior) return false;
      if (id === 'hotcargo' && p.insideInterior) return false;
      this.startMission(id);
      return true;
    }
    if (it.key === 'event:stranded') {
      this.event.rewarded = true;
      this.addCash(60);
      this.audio.cash();
      this.ui.toast('Stranded driver back on the road · +$60', 'success');
      this.event.car?.repair();
      if (this.event.victim) { this.event.victim.state = 'walk'; this.event.victim.hasTarget = false; this.event.victim.facing = null; }
      this.endEvent(true);
      return true;
    }
    return false;
  }

  // ===========================================================================
  // Street furniture & activities
  // ===========================================================================

  private clearSeated(): void {
    const prop = this.seatedProp;
    if (!prop) return;
    this.seatedProp = null;
    this.street.setOccupied(prop, false);
    this.rhea.setMode('locomotion');
  }

  private dustBurst(x: number, z: number, kind: 'dust' | 'paper' | 'trash', strength = 1): void {
    if (kind === 'paper') {
      this.fx.emit({
        x, y: 1.0, z, count: Math.round(8 * strength) + 2, speed: 2.0, life: 0.9,
        size0: 0.28, size1: 0.08, vy: 1.6, color0: '#f2ead8', color1: '#bdb5a4',
        alpha0: 0.8, alpha1: 0, gravity: 2.0, drag: 1.2, spread: 0.6,
      });
    } else {
      this.fx.emit({
        x, y: 0.9, z, count: Math.round(10 * strength) + 3, speed: 2.2, life: 0.9,
        size0: 0.5, size1: 1.4, vy: 1.2, color0: kind === 'trash' ? '#7a8470' : '#b0a898', color1: '#5b574e',
        alpha0: 0.5, alpha1: 0, gravity: 0.6, drag: 1.0, spread: 0.8,
      });
    }
  }

  private openStreetDialog(prop: StreetProp): void {
    const p = this.player;
    const kind = prop.def.kind;
    if (kind === 'vending') {
      const options: DialogOption[] = [
        { id: 'street:vend:snack', label: 'Snack', note: p.cash < 6 ? 'Need $6' : '$6 · +18 health', disabled: p.cash < 6, primary: p.cash >= 6 },
        { id: 'street:vend:drink', label: 'Cold drink', note: p.cash < 5 ? 'Need $5' : '$5 · Restores stamina', disabled: p.cash < 5 },
        { id: 'close', label: 'Leave' },
      ];
      this.dialogActions = {
        'street:vend:snack': () => {
          if (prop.state === 'ready' && p.cash >= 6) {
            this.addCash(-6);
            p.health = Math.min(p.maxHealth, p.health + 18);
            this.audio.vend();
            this.ui.toast('Snack · +18 health', 'success', 1.8);
            this.street.startCooldown(prop, STREET_COOLDOWN.vending);
          }
          this.ui.closeDialog();
        },
        'street:vend:drink': () => {
          if (prop.state === 'ready' && p.cash >= 5) {
            this.addCash(-5);
            p.stamina = 1;
            p.health = Math.min(p.maxHealth, p.health + 6);
            this.audio.vend();
            this.ui.toast('Cold drink · stamina restored', 'success', 1.8);
            this.street.startCooldown(prop, STREET_COOLDOWN.vending);
          }
          this.ui.closeDialog();
        },
      };
      this.ui.showDialog({ speaker: 'Vending Machine', text: 'Caligo Refresh Co. · Cold drinks, salty snacks, exact change.', options });
      return;
    }
    if (kind === 'foodcart') {
      const options: DialogOption[] = [
        { id: 'street:food:hotdog', label: 'Hot dog', note: p.cash < 8 ? 'Need $8' : '$8 · +30 health', disabled: p.cash < 8, primary: p.cash >= 8 },
        { id: 'street:food:taco', label: 'Street tacos', note: p.cash < 10 ? 'Need $10' : '$10 · +45 health', disabled: p.cash < 10 },
        { id: 'street:food:soda', label: 'Soda', note: p.cash < 5 ? 'Need $5' : '$5 · Restores stamina', disabled: p.cash < 5 },
        { id: 'close', label: 'Leave' },
      ];
      this.dialogActions = {
        'street:food:hotdog': () => {
          if (prop.state === 'ready' && p.cash >= 8) {
            this.addCash(-8);
            p.health = Math.min(p.maxHealth, p.health + 30);
            this.audio.vend();
            this.ui.toast('Hot dog · +30 health', 'success', 1.8);
            this.street.startCooldown(prop, STREET_COOLDOWN.foodcart);
          }
          this.ui.closeDialog();
        },
        'street:food:taco': () => {
          if (prop.state === 'ready' && p.cash >= 10) {
            this.addCash(-10);
            p.health = Math.min(p.maxHealth, p.health + 45);
            this.audio.vend();
            this.ui.toast('Street tacos · +45 health', 'success', 1.8);
            this.street.startCooldown(prop, STREET_COOLDOWN.foodcart);
          }
          this.ui.closeDialog();
        },
        'street:food:soda': () => {
          if (prop.state === 'ready' && p.cash >= 5) {
            this.addCash(-5);
            p.stamina = 1;
            p.health = Math.min(p.maxHealth, p.health + 8);
            this.audio.vend();
            this.ui.toast('Soda · stamina restored', 'success', 1.8);
            this.street.startCooldown(prop, STREET_COOLDOWN.foodcart);
          }
          this.ui.closeDialog();
        },
      };
      this.ui.showDialog({ speaker: 'Food Cart', text: 'Street food, hot off the grill. Cash only.', options });
      return;
    }
    if (kind === 'bench') {
      const options: DialogOption[] = [
        { id: 'street:bench:30', label: 'Sit for 30 minutes', note: 'Pass time · restore stamina' },
        { id: 'street:bench:60', label: 'Sit for 1 hour', note: 'Pass time · restore stamina', primary: true },
        { id: 'street:bench:180', label: 'Sit for 3 hours', note: 'Pass time · restore stamina' },
        { id: 'close', label: 'Not now' },
      ];
      this.dialogActions = {
        'street:bench:30': () => this.seatOnBench(prop, 30),
        'street:bench:60': () => this.seatOnBench(prop, 60),
        'street:bench:180': () => this.seatOnBench(prop, 180),
      };
      this.ui.showDialog({ speaker: 'Bench', text: 'A quiet spot to watch Port Caligo go by. Sit for a while and let the city move on.', options });
      return;
    }
    if (kind === 'payphone') {
      const dests = taxiDestinations();
      const options: DialogOption[] = dests.map((d) => ({
        id: `street:call:${d.id}`, label: `Taxi to ${d.label}`,
        note: p.cash >= TAXI_FARE ? `$${TAXI_FARE}` : 'Cab on account',
      }));
      options.push({ id: 'close', label: 'Hang up' });
      const actions: Record<string, () => void> = {};
      for (const d of dests) actions[`street:call:${d.id}`] = () => this.callTaxi(prop, d);
      this.dialogActions = actions;
      this.ui.showDialog({
        speaker: 'Payphone',
        text: `Caligo Cab dispatch · $${TAXI_FARE} flat fare. Choose a district and a cab will pick you up.`,
        options,
      });
      return;
    }
    if (kind === 'atm') {
      const options: DialogOption[] = [
        { id: 'street:atm:deposit:50', label: 'Deposit $50', note: p.cash < 50 ? 'Not enough cash' : `Wallet $${p.cash}`, disabled: p.cash < 50 },
        { id: 'street:atm:deposit:100', label: 'Deposit $100', note: p.cash < 100 ? 'Not enough cash' : `Wallet $${p.cash}`, disabled: p.cash < 100 },
        { id: 'street:atm:withdraw:50', label: 'Withdraw $50', note: p.bank < 50 ? 'Insufficient bank balance' : `Bank $${p.bank}`, disabled: p.bank < 50 },
        { id: 'street:atm:withdraw:100', label: 'Withdraw $100', note: p.bank < 100 ? 'Insufficient bank balance' : `Bank $${p.bank}`, disabled: p.bank < 100 },
        { id: 'close', label: 'Done' },
      ];
      const deposit = (amt: number) => {
        if (prop.state === 'ready' && p.cash >= amt) {
          this.addCash(-amt);
          p.bank += amt;
          this.audio.beep();
          this.audio.cash();
          this.ui.toast(`Deposited $${amt} · Bank $${p.bank}`, 'success', 2.0);
          this.street.startCooldown(prop, STREET_COOLDOWN.atm);
        }
        this.ui.closeDialog();
      };
      const withdraw = (amt: number) => {
        if (prop.state === 'ready' && p.bank >= amt) {
          p.bank -= amt;
          this.addCash(amt);
          this.audio.beep();
          this.audio.cash();
          this.ui.toast(`Withdrew $${amt} · Cash $${p.cash}`, 'success', 2.0);
          this.street.startCooldown(prop, STREET_COOLDOWN.atm);
        }
        this.ui.closeDialog();
      };
      this.dialogActions = {
        'street:atm:deposit:50': () => deposit(50),
        'street:atm:deposit:100': () => deposit(100),
        'street:atm:withdraw:50': () => withdraw(50),
        'street:atm:withdraw:100': () => withdraw(100),
      };
      this.ui.showDialog({
        speaker: 'ATM',
        text: `Caligo Savings · Wallet $${p.cash} · Bank balance $${p.bank}.`,
        options,
      });
      return;
    }
    if (kind === 'meter') {
      const options: DialogOption[] = [
        { id: 'street:meter:inspect', label: 'Inspect meter', note: 'Check remaining time', primary: true },
        { id: 'street:meter:smash', label: 'Smash meter', note: 'Break it open for coins' },
        { id: 'close', label: 'Leave' },
      ];
      this.dialogActions = {
        'street:meter:inspect': () => {
          if (prop.state === 'ready') {
            this.street.flash(prop, 1.6);
            this.audio.beep();
            const mins = prop.seed < 0.35 ? 0 : 5 + Math.floor(prop.seed * 50);
            this.ui.toast(mins > 0 ? `Parking meter · ${mins} min remaining` : 'Parking meter · expired', 'info', 2.2);
          }
          this.ui.closeDialog();
        },
        'street:meter:smash': () => {
          if (prop.state === 'ready') {
            const coins = 3 + Math.floor(prop.seed * 9);
            this.addCash(coins);
            this.street.smash(prop, STREET_COOLDOWN.meter);
            this.audio.clang();
            this.dustBurst(prop.def.x, prop.def.z, 'dust', 0.7);
            this.sparks.emit({ x: prop.def.x, y: 1.2, z: prop.def.z, count: 6, speed: 3.0, life: 0.35, size0: 0.18, size1: 0.04, color0: '#ffe0a0', color1: '#ff8a2a', gravity: -8 });
            this.ui.toast(`Meter smashed · +$${coins} in coins`, 'success', 2.2);
          }
          this.ui.closeDialog();
        },
      };
      this.ui.showDialog({
        speaker: 'Parking Meter',
        text: 'Caligo Parking Authority · 25¢ per 10 minutes. It looks fragile.',
        options,
      });
      return;
    }
    if (kind === 'mailbox') {
      const options: DialogOption[] = [
        { id: 'street:mailbox:inspect', label: 'Inspect mailbox', note: 'Check collection times', primary: true },
        { id: 'street:mailbox:smash', label: 'Smash mailbox', note: 'Pry it open' },
        { id: 'close', label: 'Leave' },
      ];
      this.dialogActions = {
        'street:mailbox:inspect': () => {
          if (prop.state === 'ready') {
            this.street.flash(prop, 1.6);
            this.audio.beep();
            this.ui.toast('Mailbox · next collection 17:00', 'info', 2.2);
          }
          this.ui.closeDialog();
        },
        'street:mailbox:smash': () => {
          if (prop.state === 'ready') {
            const loot = 5 + Math.floor(prop.seed * 21);
            this.addCash(loot);
            this.street.smash(prop, STREET_COOLDOWN.mailbox);
            this.audio.clang();
            this.dustBurst(prop.def.x, prop.def.z, 'paper', 1);
            this.ui.toast(`Mailbox smashed · +$${loot}`, 'success', 2.2);
          }
          this.ui.closeDialog();
        },
      };
      this.ui.showDialog({
        speaker: 'Mailbox',
        text: 'Caligo Post · stamped letters and parcels. The lock has seen better days.',
        options,
      });
      return;
    }
    if (kind === 'dumpster') {
      const options: DialogOption[] = [
        { id: 'street:dumpster:search', label: 'Search dumpster', note: 'Rummage for loot', primary: true },
        { id: 'street:dumpster:tip', label: 'Knock it over', note: 'Tip it with a shove' },
        { id: 'close', label: 'Leave' },
      ];
      this.dialogActions = {
        'street:dumpster:search': () => {
          if (prop.state === 'ready') {
            const loot = this.streetSearchLoot('dumpster');
            this.street.search(prop, STREET_COOLDOWN.dumpster);
            this.audio.rummage();
            this.dustBurst(prop.def.x, prop.def.z, 'trash', 0.8);
            this.ui.toast(loot.text, loot.kind, 2.4);
          }
          this.ui.closeDialog();
        },
        'street:dumpster:tip': () => {
          if (prop.state === 'ready') {
            this.street.topple(prop, STREET_COOLDOWN.dumpster);
            this.audio.clang();
            this.dustBurst(prop.def.x, prop.def.z, 'trash', 1);
            this.ui.toast('Dumpster knocked over', 'info', 1.8);
          }
          this.ui.closeDialog();
        },
      };
      this.ui.showDialog({
        speaker: 'Dumpster',
        text: 'It smells like the whole harbor. Search it, or knock it over.',
        options,
      });
      return;
    }
    if (kind === 'trashcan') {
      const options: DialogOption[] = [
        { id: 'street:trashcan:search', label: 'Search trash can', note: 'Rummage for loot', primary: true },
        { id: 'street:trashcan:tip', label: 'Knock it over', note: 'Tip it with a shove' },
        { id: 'close', label: 'Leave' },
      ];
      this.dialogActions = {
        'street:trashcan:search': () => {
          if (prop.state === 'ready') {
            const loot = this.streetSearchLoot('trashcan');
            this.street.search(prop, STREET_COOLDOWN.trashcan);
            this.audio.rummage();
            this.dustBurst(prop.def.x, prop.def.z, 'trash', 0.6);
            this.ui.toast(loot.text, loot.kind, 2.4);
          }
          this.ui.closeDialog();
        },
        'street:trashcan:tip': () => {
          if (prop.state === 'ready') {
            this.street.topple(prop, STREET_COOLDOWN.trashcan);
            this.audio.clang();
            this.dustBurst(prop.def.x, prop.def.z, 'trash', 0.8);
            this.ui.toast('Trash can knocked over', 'info', 1.8);
          }
          this.ui.closeDialog();
        },
      };
      this.ui.showDialog({
        speaker: 'Trash Can',
        text: 'A dented street can. Something might be inside.',
        options,
      });
    }
  }

  private streetSearchLoot(kind: 'dumpster' | 'trashcan'): { text: string; kind: 'success' | 'info' } {
    const p = this.player;
    const r = Math.random();
    if (kind === 'dumpster') {
      if (r < 0.5) {
        const amt = 12 + Math.floor(Math.random() * 34);
        this.addCash(amt);
        this.audio.cash();
        return { text: `Found $${amt} in the dumpster`, kind: 'success' };
      }
      if (r < 0.68) {
        if (p.medkits < 9) {
          p.medkits += 1;
          this.audio.pickup();
          return { text: 'Found a medkit in the dumpster', kind: 'success' };
        }
        const amt = 15;
        this.addCash(amt);
        this.audio.cash();
        return { text: `Found $${amt} in the dumpster`, kind: 'success' };
      }
      if (r < 0.84) {
        const max = WEAPON_BY_ID.pistol.ammoMax ?? 144;
        p.reserve.pistol = Math.min(max, (p.reserve.pistol ?? 0) + 12);
        this.audio.pickup();
        return { text: 'Found 12 pistol rounds', kind: 'success' };
      }
      return { text: 'Nothing useful — just old receipts', kind: 'info' };
    }
    if (r < 0.45) {
      const amt = 3 + Math.floor(Math.random() * 10);
      this.addCash(amt);
      this.audio.cash();
      return { text: `Found $${amt} in the trash can`, kind: 'success' };
    }
    if (r < 0.55) {
      if (p.medkits < 9) {
        p.medkits += 1;
        this.audio.pickup();
        return { text: 'Found a medkit in the trash can', kind: 'success' };
      }
      return { text: 'Nothing but crumpled wrappers', kind: 'info' };
    }
    if (r < 0.7) {
      const max = WEAPON_BY_ID.pistol.ammoMax ?? 144;
      p.reserve.pistol = Math.min(max, (p.reserve.pistol ?? 0) + 6);
      this.audio.pickup();
      return { text: 'Found 6 pistol rounds', kind: 'success' };
    }
    return { text: 'Nothing but crumpled wrappers', kind: 'info' };
  }

  private seatOnBench(prop: StreetProp, minutes: number): void {
    const p = this.player;
    if (p.inVehicle || p.insideInterior) { this.ui.closeDialog(); return; }
    this.clearSeated();
    this.seatedProp = prop;
    this.street.setOccupied(prop, true);
    p.x = prop.def.x;
    p.z = prop.def.z;
    p.y = this.floorAt(p.x, p.z, 999);
    p.heading = prop.def.ry;
    p.vx = 0; p.vz = 0; p.vy = 0; p.onGround = true; p.sprinting = false; p.aiming = false; p.swimming = false;
    this.camYaw = prop.def.ry;
    this.env.advanceTime(minutes / 60);
    p.stamina = 1;
    this.rhea.root.visible = true;
    this.rhea.root.position.set(p.x, p.y - 0.22, p.z);
    this.rhea.root.rotation.set(0, p.heading, 0);
    this.rhea.setMode('sit');
    this.rhea.setAiming(false);
    this.rhea.update(0.016, 0, {});
    this.audio.uiClick();
    const label = minutes >= 60 && minutes % 60 === 0 ? `${minutes / 60} hour${minutes === 60 ? '' : 's'}` : `${minutes} minutes`;
    this.ui.toast(`${label} pass on the bench`, 'info', 2.2);
    this.ui.closeDialog();
  }

  private standUpFromBench(): void {
    const prop = this.seatedProp;
    if (!prop) return;
    const p = this.player;
    this.seatedProp = null;
    this.street.setOccupied(prop, false);
    const fx = Math.sin(prop.def.ry), fz = Math.cos(prop.def.ry);
    let nx = prop.def.x + fx * 1.15;
    let nz = prop.def.z + fz * 1.15;
    const res = this.collision.resolveCircle(nx, nz, 0.38, 0.4, 1.6);
    nx = res.x; nz = res.z;
    p.x = nx; p.z = nz; p.y = groundHeightAt(nx, nz, 999);
    p.vx = 0; p.vz = 0; p.vy = 0; p.onGround = true;
    this.rhea.setMode('locomotion');
    this.rhea.root.position.set(p.x, p.y, p.z);
    this.street.startCooldown(prop, STREET_COOLDOWN.bench);
  }

  private callTaxi(prop: StreetProp, dest: TaxiDestination): void {
    const p = this.player;
    if (prop.state !== 'ready' || this.taxiRide || p.inVehicle || p.insideInterior) { this.ui.closeDialog(); return; }
    this.clearSeated();
    const fare = Math.min(p.cash, TAXI_FARE);
    if (fare > 0) this.addCash(-fare);
    this.street.startCooldown(prop, STREET_COOLDOWN.payphone);
    this.ui.closeDialog();
    this.audio.phone();
    this.startTaxiRide(dest);
  }

  private nearestRoadPose(x: number, z: number): { x: number; z: number; heading: number } {
    const info = ROADS.nearestRoadInfo(x, z, 30);
    if (info) {
      const edge = info.edge;
      let best: { x: number; z: number; heading: number } | null = null;
      let bd = Infinity;
      for (const dir of [1, -1] as const) {
        const lane = ROADS.lanePoints(edge.id, dir);
        for (let i = 0; i < lane.length; i++) {
          const pt = lane[i];
          const d = (pt.x - x) ** 2 + (pt.z - z) ** 2;
          if (d < bd) {
            bd = d;
            const q = lane[Math.min(lane.length - 1, i + 1)];
            const r = lane[Math.max(0, i - 1)];
            const hx = (q.x - pt.x) || (pt.x - r.x);
            const hz = (q.z - pt.z) || (pt.z - r.z);
            best = { x: pt.x, z: pt.z, heading: Math.atan2(hx, hz) };
          }
        }
      }
      if (best) return best;
    }
    return { x: x + Math.sin(this.player.heading) * 8, z: z + Math.cos(this.player.heading) * 8, heading: this.player.heading };
  }

  private startTaxiRide(dest: TaxiDestination): void {
    const p = this.player;
    const pose = this.nearestRoadPose(p.x, p.z);
    const route = ROADS.findPointRoute(pose.x, pose.z, dest.x, dest.z, true);
    const points: Array<{ x: number; z: number }> = [{ x: pose.x, z: pose.z }];
    const raw = route && route.points.length ? route.points : [{ x: dest.x, z: dest.z }];
    for (const pt of raw) {
      const last = points[points.length - 1];
      if (Math.hypot(pt.x - last.x, pt.z - last.z) > 0.6) points.push({ x: pt.x, z: pt.z });
    }
    const last = points[points.length - 1];
    if (Math.hypot(dest.x - last.x, dest.z - last.z) > 0.6) points.push({ x: dest.x, z: dest.z });
    let total = 0;
    for (let i = 1; i < points.length; i++) {
      total += Math.hypot(points[i].x - points[i - 1].x, points[i].z - points[i - 1].z);
    }
    const taxi = this.vehicles.spawn('taxi', pose.x, pose.z, pose.heading, {
      owner: 'mission', label: 'Caligo Cab', color: '#e7b51d', noDespawn: true,
    });
    const duration = clamp(total / 140, 2.4, 10);
    const speed = points.length > 1 ? total / duration : 1;
    this.taxiRide = { taxi, points, idx: 1, speed, dest, heading: pose.heading };
    if (p.inVehicle) this.exitVehicle(true);
    p.inVehicle = taxi;
    p.vx = 0; p.vz = 0; p.vy = 0; p.aiming = false; p.swimming = false; p.onGround = true;
    p.x = taxi.x; p.y = taxi.y; p.z = taxi.z; p.heading = taxi.heading;
    this.rhea.root.visible = false;
    this.ui.setMode('driving');
    this.camYaw = pose.heading; this.camPitch = 0.24; this.camDist = 6.3; this.lookIdle = 5;
    this.ui.feed(`Caligo Cab to ${dest.label} · $${TAXI_FARE}`, 'info');
  }

  private updateTaxiRide(dt: number): void {
    const ride = this.taxiRide;
    if (!ride) return;
    const p = this.player;
    const taxi = ride.taxi;
    if (!this.vehicles.vehicles.includes(taxi)) {
      this.taxiRide = null;
      if (p.inVehicle === taxi) p.inVehicle = null;
      this.rhea.root.visible = true;
      this.ui.setMode('foot');
      return;
    }
    const points = ride.points;
    let remaining = ride.speed * dt;
    let x = taxi.x;
    let z = taxi.z;
    let desired = ride.heading;
    while (ride.idx < points.length) {
      const target = points[ride.idx];
      const dx = target.x - x, dz = target.z - z;
      const d = Math.hypot(dx, dz);
      if (d < 0.001) { ride.idx++; continue; }
      desired = Math.atan2(dx, dz);
      if (d <= remaining) {
        x = target.x; z = target.z; remaining -= d; ride.idx++;
        if (remaining <= 0) break;
      } else {
        x += (dx / d) * remaining; z += (dz / d) * remaining; remaining = 0;
        break;
      }
    }
    ride.heading = turnToward(ride.heading, desired, dt * 9);
    if (ride.idx >= points.length) {
      this.finishTaxiRide();
      return;
    }
    const gy = groundHeightAt(x, z, 999);
    taxi.teleport(x, gy, z, ride.heading);
    taxi.speed = 13;
    p.x = x; p.y = gy; p.z = z; p.heading = ride.heading; p.vx = 0; p.vz = 0; p.vy = 0; p.onGround = true;
  }

  private finishTaxiRide(): void {
    const ride = this.taxiRide;
    if (!ride) return;
    const p = this.player;
    const taxi = ride.taxi;
    const dest = ride.dest;
    this.taxiRide = null;
    taxi.owner = 'parked';
    taxi.noDespawn = false;
    taxi.speed = 0; taxi.vx = 0; taxi.vz = 0; taxi.brake = 1; taxi.handbrake = true;
    const back = taxi.heading + Math.PI;
    const bx = dest.x + Math.sin(back) * 8;
    const bz = dest.z + Math.cos(back) * 8;
    const tbres = this.collision.resolveCircle(bx, bz, 1.1, 0.4, 1.5);
    taxi.teleport(tbres.x, groundHeightAt(tbres.x, tbres.z, 999), tbres.z, back);
    if (p.inVehicle === taxi) p.inVehicle = null;
    let px = dest.x, pz = dest.z;
    const res = this.collision.resolveCircle(px, pz, 0.4, 0.4, 1.6);
    px = res.x; pz = res.z;
    p.x = px; p.z = pz; p.y = groundHeightAt(px, pz, 999);
    p.vx = 0; p.vz = 0; p.vy = 0; p.onGround = true; p.swimming = false; p.aiming = false;
    p.heading = back;
    this.camYaw = back; this.camPitch = 0.24; this.camDist = 4.7; this.lookIdle = 10;
    this.rhea.root.visible = true;
    this.rhea.root.position.set(p.x, p.y, p.z);
    this.rhea.root.rotation.set(0, p.heading, 0);
    this.ui.setMode('foot');
    this.audio.uiClick();
    this.ui.toast(`Caligo Cab · arrived in ${dest.label}`, 'success', 2.6);
    this.chunks.preloadSync(p.x, p.z, 1);
    this.traffic.ensureParked(p.x, p.z);
  }

  private cancelTaxiRide(): void {
    const ride = this.taxiRide;
    if (!ride) return;
    this.taxiRide = null;
    if (this.vehicles.vehicles.includes(ride.taxi)) {
      ride.taxi.owner = 'parked';
      ride.taxi.noDespawn = false;
      ride.taxi.speed = 0;
    }
    const p = this.player;
    if (p.inVehicle === ride.taxi) {
      p.inVehicle = null;
      p.x = ride.taxi.x; p.z = ride.taxi.z; p.y = groundHeightAt(p.x, p.z, 999);
      p.vx = 0; p.vz = 0; p.vy = 0; p.onGround = true;
      this.rhea.root.visible = true;
      this.rhea.root.position.set(p.x, p.y, p.z);
      this.ui.setMode('foot');
    }
  }

  /** Use an interior object (TV, radio, light, container, bed) in the generated interior. */
  private useLifeObject(id: string): boolean {
    const res = this.interiors.useInteractable(id);
    if (!res) return false;
    const p = this.player;
    if (res.type === 'toggle') {
      this.audio.uiClick();
      this.ui.feed(`${res.label} ${res.on ? 'on' : 'off'}`, 'info');
      return true;
    }
    if (res.type === 'empty') {
      this.audio.uiClick();
      this.ui.toast(`${containerLabel(res.container)} already searched — restocks in ${Math.ceil(res.restock)}s`, 'info', 2.2);
      return true;
    }
    if (res.type === 'loot') {
      const loot = res.loot;
      if (loot.kind === 'food') {
        p.health = Math.min(p.maxHealth, p.health + loot.amount);
        this.audio.heal();
        this.ui.toast(`Found food · +${loot.amount} health`, 'success', 2.2);
      } else if (loot.kind === 'cash') {
        this.addCash(loot.amount);
        this.audio.cash();
        this.ui.toast(`Found $${loot.amount} in the ${containerLabel(res.container).toLowerCase()}`, 'success', 2.2);
      } else if (loot.kind === 'medkit') {
        p.medkits = Math.min(9, p.medkits + loot.amount);
        this.audio.pickup();
        this.ui.toast(`Found medkit${loot.amount > 1 ? 's' : ''} ×${loot.amount}`, 'success', 2.2);
      } else {
        p.reserve.pistol = Math.min(WEAPON_BY_ID.pistol.ammoMax ?? 144, (p.reserve.pistol ?? 0) + loot.amount);
        if (p.owned.has('smg')) p.reserve.smg = Math.min(WEAPON_BY_ID.smg.ammoMax ?? 270, (p.reserve.smg ?? 0) + Math.round(loot.amount * 1.4));
        if (p.owned.has('shotgun')) p.reserve.shotgun = Math.min(WEAPON_BY_ID.shotgun.ammoMax ?? 54, (p.reserve.shotgun ?? 0) + Math.round(loot.amount * 0.5));
        this.audio.pickup();
        this.ui.toast(`Found ${loot.amount} rounds`, 'success', 2.2);
      }
      return true;
    }
    if (res.type === 'bed') { this.showBedDialog(res.safehouse); return true; }
    return true;
  }

  private showBedDialog(safehouse = true): void {
    this.showDialog({
      speaker: safehouse ? 'Safehouse' : 'Bed',
      text: safehouse
        ? 'This safehouse is secure. Save your progress and sleep until morning? Your health will be restored.'
        : 'Rest here and wait until morning? Your health will recover.',
      options: [
        { id: safehouse ? 'bed:save' : 'bed:rest', label: safehouse ? 'Save & sleep until 07:00' : 'Rest until 07:00', primary: true },
        { id: 'close', label: 'Not now' },
      ],
    });
  }

  private showDialog(spec: { speaker: string; title?: string; text: string; options: DialogOption[]; accent?: string }): void {
    this.dialogActions = {};
    for (const o of spec.options) this.dialogActions[o.id] = () => { /* filled by caller when needed */ };
    this.ui.showDialog(spec);
  }

  private closeDialogWith(id: string): void {
    const fn = this.dialogActions[id];
    this.elevatorDialogOpen = false;
    if (this.ui.dialogOpen) this.ui.closeDialog();
    if (fn) fn();
  }

  private onDialogOption(id: string): void {
    if (id === 'close') { this.elevatorDialogOpen = false; this.ui.closeDialog(); return; }
    const fn = this.dialogActions[id];
    if (id.startsWith('mission:')) {
      this.ui.closeDialog();
      this.startMission(id.slice(8));
      return;
    }
    if (id === 'bed:save') {
      this.ui.closeDialog();
      const ok = this.saveGame();
      this.ui.toast(ok ? 'Saved · Health restored' : 'Save failed', ok ? 'success' : 'fail');
      if (ok) {
        this.player.health = this.player.maxHealth; this.player.armor = Math.max(this.player.armor, 25);
        this.env.setTime(7.2);
        this.env.setWeather('clear', true);
      }
      return;
    }
    if (id === 'bed:rest') {
      this.ui.closeDialog();
      this.player.health = this.player.maxHealth;
      this.player.stamina = 1;
      this.env.setTime(7.2);
      this.env.setWeather('clear', true);
      this.ui.toast('Rested · Health restored', 'success');
      return;
    }
    if (fn) { fn(); }
    else this.ui.closeDialog();
  }

  private talkTo(key: string): void {
    const p = this.player;
    const shop = this.interiors.currentShop;
    if (shop && key === 'keeper') { this.talkToShop(shop); return; }
    const lifeLine = this.interiors.npcLine(key);
    if (lifeLine) {
      this.dialogActions = {};
      this.ui.showDialog({ speaker: lifeLine.name, text: lifeLine.text, options: [{ id: 'close', label: 'Leave' }] });
      return;
    }
    const opts: DialogOption[] = [];
    let speaker = ''; let text = '';
    const addMission = (id: string, label: string) => {
      const def = MISSION_BY_ID[id];
      if (def && this.missions.isAvailable(def)) opts.push({ id: `mission:${id}`, label, note: `Start · $${def.reward}`, primary: true });
    };
    switch (key) {
      case 'jonah':
        speaker = 'Jonah';
        text = "Rhea Calloway, back from the dead. Coffee's on the house. Vanta's people have been sniffing around the harbor all week.";
        if (!this.missions.completed.has('homecoming')) text = "You look like you need a lead more than a coffee. Word is Vanta's people are moving something through Pier 4 tonight. Take a look.";
        else if (this.missions.isAvailable(MISSION_BY_ID.undertow)) text = "You were right about the ledger. A barge has been sitting out in the bay every night this week. I've got a skiff at Pier 5 if you want a closer look.";
        else if (this.missions.isAvailable(MISSION_BY_ID.bounty) || this.police.wantedStars > 0) text = "Keep your head down out there.";
        addMission('homecoming', 'Homecoming — What did you find on Pier 4?');
        addMission('undertow', 'Undertow — Take the skiff to the barge');
        break;
      case 'sol':
        speaker = 'Mama Sol';
        text = "Bienvenida, mija. You look hungry and trouble follows you like a stray dog. Sit. Eat. Or run an errand for me.";
        addMission('rustwater', 'Rustwater Run — I will haul the sealed crate');
        addMission('courier', 'Diner Courier — I will run the hot order to the Harborlight');
        opts.push({ id: 'buy:meal', label: 'Order the Rustwater plate', note: p.cash >= 25 ? '$25 · Restores health' : 'Need $25', disabled: p.cash < 25 || p.health >= p.maxHealth });
        break;
      case 'bex':
        speaker = 'Bex';
        text = "Hey, Rhea. The bay still smells like burnt oil and bad decisions. You need work? I need a favor.";
        if (!this.missions.completed.has('hotcargo')) text = "You need a ride and cash. Vanta left a courier van sitting in their Foundry Row yard. I know a buyer. Bring it to my bay.";
        else if (this.missions.isAvailable(MISSION_BY_ID.ledger)) text = "That van paid well, but I want the rest. Vanta keeps a real ledger in the yard office. Their crew will not hand it over.";
        else text = "Your car is running sweet. Bring it by the bay if it needs work.";
        addMission('ledger', 'The Ledger — I will get the books');
        opts.push({ id: 'service:repair', label: 'Repair my vehicle', note: `$${100} · Nearest car`, disabled: p.cash < 100 });
        break;
      case 'clerk':
        speaker = 'Dov at Ironworks Armory';
        text = "Cash first, questions never. What do you need?";
        if (!p.owned.has('smg')) opts.push({ id: 'buy:smg', label: `Vespid SMG`, note: `$${WEAPON_BY_ID.smg.price}`, disabled: p.cash < (WEAPON_BY_ID.smg.price ?? 0) });
        if (!p.owned.has('shotgun')) opts.push({ id: 'buy:shotgun', label: `Harbor 12 Shotgun`, note: `$${WEAPON_BY_ID.shotgun.price}`, disabled: p.cash < (WEAPON_BY_ID.shotgun.price ?? 0) });
        opts.push({ id: 'buy:ammo', label: 'Ammo refill', note: '$80', disabled: p.cash < 80 });
        opts.push({ id: 'buy:medkit', label: 'Medkit', note: p.cash >= 60 ? '$60' : 'Need $60', disabled: p.cash < 60 });
        break;
      case 'hale':
        speaker = 'Detective Hale';
        text = "Calloway. I still have a file on you thick enough to stop a door. Vanta is the one I cannot touch. Not yet.";
        if (this.missions.isAvailable(MISSION_BY_ID.emberline)) text = "The ledger, the barge, Sol's crate. It's all Vanta. If you want him gone, meet my team at the Old Refinery. Try to stay alive until then.";
        else if (!this.missions.completed.has('ledger')) text = "Bring me something that sticks. Paper. A witness. Anything with Ronan Vane's name on it.";
        else text = "Keep your nose clean and we might both live long enough to retire.";
        addMission('emberline', 'Emberline — Move on Vane tonight');
        break;
      case 'sergeant':
        speaker = 'Sgt. Okafor';
        text = "Third Precinct front desk. If you are here to report a crime, get in line.";
        if (this.police.wantedStars > 0) text = "I have your face on three cameras, Calloway. Come back when you are not wanted.";
        else text = "Vanta's crew is shaking down dock workers near the Harbor Avenue crossing. We pay for clean work. Clean-ish.";
        addMission('bounty', 'Docklands Bounty — Take out the crew');
        break;
    }
    opts.push({ id: 'close', label: key === 'sergeant' && this.police.wantedStars > 0 ? 'Leave' : 'Leave' });
    // Buy/sell handlers
    this.dialogActions = {
      'buy:meal': () => { if (p.cash >= 25) { this.addCash(-25); p.health = Math.min(p.maxHealth, p.health + 50); this.audio.heal(); this.ui.toast('Rustwater plate · +50 health', 'success'); } this.ui.closeDialog(); },
      'buy:smg': () => this.buyWeapon('smg'),
      'buy:shotgun': () => this.buyWeapon('shotgun'),
      'buy:ammo': () => this.buyAmmo(),
      'buy:medkit': () => this.buyMedkit(),
      'service:repair': () => this.serviceRepair(),
    };
    this.ui.showDialog({ speaker, text, options: opts });
  }

  private buyWeapon(id: string): void {
    const p = this.player;
    const w = WEAPON_BY_ID[id];
    if (!w || p.owned.has(id) || p.cash < (w.price ?? 0)) { this.ui.closeDialog(); return; }
    this.addCash(-(w.price ?? 0));
    p.owned.add(id);
    p.mag[id] = w.mag ?? 10;
    p.reserve[id] = Math.round((w.ammoMax ?? 60) / 2);
    p.weaponIndex = WEAPONS.findIndex((x) => x.id === id);
    this.normalizeWeapon();
    this.audio.cash();
    this.ui.toast(`Bought ${w.name}`, 'success');
    this.ui.closeDialog();
  }

  private buyAmmo(): void {
    const p = this.player;
    if (p.cash < 80) { this.ui.closeDialog(); return; }
    this.addCash(-80);
    p.reserve.pistol = Math.min(WEAPON_BY_ID.pistol.ammoMax ?? 144, (p.reserve.pistol ?? 0) + 48);
    if (p.owned.has('smg')) p.reserve.smg = Math.min(WEAPON_BY_ID.smg.ammoMax ?? 270, (p.reserve.smg ?? 0) + 90);
    if (p.owned.has('shotgun')) p.reserve.shotgun = Math.min(WEAPON_BY_ID.shotgun.ammoMax ?? 54, (p.reserve.shotgun ?? 0) + 18);
    this.audio.cash();
    this.ui.toast('Ammo refilled', 'success');
    this.ui.closeDialog();
  }

  private buyMedkit(): void {
    const p = this.player;
    if (p.cash < 60) { this.ui.closeDialog(); return; }
    this.addCash(-60);
    p.medkits = Math.min(9, p.medkits + 1);
    this.audio.pickup();
    this.ui.toast(`Medkit bought (${p.medkits})`, 'success');
    this.ui.closeDialog();
  }

  private serviceRepair(): void {
    const p = this.player;
    if (p.cash < 100) { this.ui.closeDialog(); return; }
    // Repair the player's vehicle or the nearest parked vehicle to the garage area
    let target: VehicleEntity | null = p.inVehicle;
    if (!target) {
      target = this.vehicles.nearest(POI.garageService.x, POI.garageService.z, 45, (v) => !v.isBoat) ?? this.vehicles.nearest(p.x, p.z, 30, (v) => !v.isBoat);
    }
    if (!target) { this.ui.toast('No vehicle nearby to repair', 'warn'); this.ui.closeDialog(); return; }
    this.addCash(-100);
    target.repair();
    this.audio.cash();
    this.ui.toast(`Repaired ${target.spec.name}`, 'success');
    this.ui.closeDialog();
  }

  // ===========================================================================
  // Missions
  // ===========================================================================

  startMission(id: string): boolean {
    if (!this.ready || !this.player.alive) return false;
    const def = MISSION_BY_ID[id];
    if (!def) return false;
    if (this.missions.active) { this.ui.toast('Finish your current mission first', 'warn', 1.8); return false; }
    if (id === 'bounty' && this.police.wantedStars > 0) { this.ui.toast('Sgt. Okafor: Come back when you are not wanted', 'warn', 2.2); return false; }
    if (this.taxiRide) this.cancelTaxiRide();
    this.clearSeated();
    if (this.player.insideInterior) { this.exitInteriorToWorld(true, true); }
    if (id === 'embercircuit' && this.player.inVehicle?.isBoat) { this.ui.toast('Bring a road vehicle to the circuit', 'warn'); return false; }
    return this.missions.start(id, this.missionCtx());
  }

  private spawnMissionVehicle(specId: string, x: number, z: number, heading: number, label: string): VehicleEntity {
    // Nudge the spawn point out of any static collider so the vehicle does not start embedded.
    let sx = x, sz = z;
    for (let i = 0; i < 6; i++) {
      const res = this.collision.resolveCircle(sx, sz, 1.3, 0.4, 1.4);
      if (!res.hit) break;
      sx = res.x; sz = res.z;
    }
    const v = this.vehicles.spawn(specId, sx, sz, heading, { owner: 'mission', label, noDespawn: true, colorIndex: 0 });
    return v;
  }

  private spawnMissionThug(x: number, z: number, look?: 'thug' | 'vane', maxHealth?: number): Ped {
    let sx = x, sz = z;
    for (let i = 0; i < 6; i++) {
      const res = this.collision.resolveCircle(sx, sz, 0.45, 0.4, 1.4);
      if (!res.hit) break;
      sx = res.x; sz = res.z;
    }
    const vane = look === 'vane';
    const ped = this.peds.spawnThug(sx, sz, {
      look: vane ? NAMED_LOOKS.vane : undefined,
      name: vane ? 'Ronan Vane' : 'Vanta Crew',
      maxHealth: maxHealth ?? 80,
      armed: true,
      loot: vane ? 300 : 35,
      walkSpeed: vane ? 3.2 : 2.9,
    });
    ped.heading = Math.atan2(this.player.x - sx, this.player.z - sz);
    return ped;
  }

  private releaseMissionVehicle(v: VehicleEntity | null, remove: boolean): void {
    if (!v) return;
    if (remove) {
      if (this.player.inVehicle === v) { this.player.inVehicle = null; this.ui.setMode('foot'); this.rhea.root.visible = true; }
      if (this.vehicles.vehicles.includes(v)) this.vehicles.remove(v);
      return;
    }
    if (this.player.inVehicle === v) { this.player.inVehicle = null; this.ui.setMode('foot'); this.rhea.root.visible = true; this.player.x = v.x; this.player.z = v.z; this.player.y = v.y; }
    v.owner = 'parked';
    v.sirenOn = false;
    v.noDespawn = false;
  }

  private missionCtx(): MissionCtx {
    const g = this; const p = this.player;
    return {
      px: p.x, py: p.y, pz: p.z, heading: p.heading,
      inVehicle: p.inVehicle, insideInterior: p.insideInterior !== null, alive: p.alive,
      spawnVehicle: (spec, x, z, h, label) => g.spawnMissionVehicle(spec, x, z, h, label),
      spawnThug: (x, z, look, maxHealth) => g.spawnMissionThug(x, z, look, maxHealth),
      releaseVehicle: (v, remove) => g.releaseMissionVehicle(v, !!remove),
      removePed: (ped) => { if (ped && g.peds.peds.includes(ped)) g.peds.remove(ped); },
      cash: (n) => g.addCash(n),
      toast: (t, k, d) => g.ui.toast(t, k ?? 'info', d ?? 2.8),
      subtitle: (s, t, d) => g.ui.subtitle(s, t, d),
      sound: (k) => {
        if (k === 'start') g.audio.missionStart();
        else if (k === 'pass') g.audio.missionPass();
        else if (k === 'fail') g.audio.fail();
        else g.audio.cash();
      },
      heat: (stars, x, z) => g.police.reportCrime(stars, x, z),
      clearHeat: () => g.police.clearWanted(),
      completeMission: (def, reward) => g.onMissionComplete(def, reward),
      failMission: (reason) => g.onMissionFail(reason),
    };
  }

  private onMissionComplete(def: MissionDef, reward: number): void {
    this.ui.banner('Mission Passed', `${def.title} · +$${reward}`, 'mission', 3.6);
    this.ui.toast(`Mission passed: ${def.title} (+$${reward})`, 'gold', 3.2);
    this.ui.subtitle(null, `${def.title} complete. Reward: $${reward}.`, 4.2);
    this.saveGame();
    if (def.id === 'emberline') {
      window.setTimeout(() => {
        if (this.ready) this.ui.banner('EMBERLINE', 'Campaign complete · Port Caligo is yours', 'mission', 6.0);
      }, 3800);
    }
  }

  private onMissionFail(reason: string): void {
    const title = this.missions.active?.def.title;
    this.ui.banner('Mission Failed', title ?? '', 'wasted', 3.0);
    this.ui.toast(reason, 'fail', 3.0);
    this.ui.subtitle(null, reason, 3.4);
  }

  // ===========================================================================
  // Ambient population & events
  // ===========================================================================

  private pickCitySidewalkSpot(cx: number, cz: number, out: { x: number; z: number }, minDist = 0, px = cx, pz = cz, maxDist = 0): boolean {
    const bi = Math.floor((cx - CITY.x0) / CITY.step);
    const bj = Math.floor((cz - CITY.z0) / CITY.step);
    for (let attempt = 0; attempt < 40; attempt++) {
      // Search near the anchor first, then widen the ring so edge-of-map spawns still find a sidewalk.
      const spread = attempt < 16 ? 2 : attempt < 28 ? 4 : 7;
      const i = bi + (Math.floor(Math.random() * (spread * 2 + 1)) - spread);
      const j = bj + (Math.floor(Math.random() * (spread * 2 + 1)) - spread);
      if (i < 0 || j < 0 || i >= CITY.lines - 1 || j >= CITY.lines - 1) continue;
      if (!cityNodeExists(i, j) || !cityNodeExists(i + 1, j) || !cityNodeExists(i, j + 1) || !cityNodeExists(i + 1, j + 1)) continue;
      const b = blockBounds(i, j);
      if (b.water || inHarborWater(b.cx, b.cz)) continue;
      const side = Math.floor(Math.random() * 4);
      const t = 0.1 + Math.random() * 0.8;
      let x = b.cx, z = b.cz;
      const inset = 2.6;
      if (side === 0) { x = lerp(b.minX + 4, b.maxX - 4, t); z = b.minZ + inset; }
      else if (side === 1) { x = lerp(b.minX + 4, b.maxX - 4, t); z = b.maxZ - inset; }
      else if (side === 2) { x = b.minX + inset; z = lerp(b.minZ + 4, b.maxZ - 4, t); }
      else { x = b.maxX - inset; z = lerp(b.minZ + 4, b.maxZ - 4, t); }
      const pickD = Math.hypot(x - px, z - pz);
      if (minDist > 0 && pickD < minDist) continue;
      if (maxDist > 0 && pickD > maxDist) continue;
      // Do not place a ped inside a building footprint or prop.
      const res = this.collision.resolveCircle(x, z, 0.4, 0.4, 1.7);
      if (res.hit) {
        if (Math.hypot(res.x - x, res.z - z) > 1.6) continue;
        x = res.x; z = res.z;
      }
      out.x = x; out.z = z;
      return true;
    }
    return false;
  }

  private pickSidewalkTarget(x: number, z: number, out: { x: number; z: number }): boolean {
    if (regionAt(x, z) === 'city' && x > CITY.minX && x < CITY.maxX && z > CITY.minZ && z < CITY.maxZ) {
      return this.pickCitySidewalkSpot(x, z, out);
    }
    // Towns and rural spots: short random walks that stay on dry land
    for (let i = 0; i < 4; i++) {
      const ang = Math.random() * Math.PI * 2;
      const len = 16 + Math.random() * 26;
      const tx = x + Math.sin(ang) * len, tz = z + Math.cos(ang) * len;
      if (terrainHeight(tx, tz) > WATER_LEVEL + 0.4) { out.x = tx; out.z = tz; return true; }
    }
    return false;
  }

  private spawnAmbientPeds(count: number, startup = false): void {
    const p = this.player;
    const preset = QUALITY_PRESETS[this.settings.quality];
    let civilianCount = 0;
    for (const q of this.peds.peds) if (q.kind === 'civilian') civilianCount++;
    const target = Math.min(preset.peds + 6, this.peds.maxPeds - 12);
    if (civilianCount >= target) return;
    if (p.insideInterior) return;
    const out = { x: 0, z: 0 };
    const region = regionAt(p.x, p.z);
    for (let n = 0; n < count && civilianCount < target; n++) {
      let sx = 0, sz = 0, ok = false;
      if (region === 'city') {
        ok = this.pickCitySidewalkSpot(p.x, p.z, out, startup ? 10 : 22, p.x, p.z);
        if (ok && Math.hypot(out.x - p.x, out.z - p.z) > 105) ok = false;
        if (!ok) {
          // Fallback: an open dry spot on a ring around the player (plazas, forecourts, wide sidewalks).
          for (let k = 0; k < 14 && !ok; k++) {
            const ang = Math.random() * Math.PI * 2;
            const r = 14 + Math.random() * 52;
            const tx = p.x + Math.sin(ang) * r, tz = p.z + Math.cos(ang) * r;
            if (regionAt(tx, tz) !== 'city' || terrainHeight(tx, tz) <= WATER_LEVEL + 0.4) continue;
            if (this.collision.resolveCircle(tx, tz, 0.4, 0.4, 1.7).hit) continue;
            out.x = tx; out.z = tz; ok = true;
          }
        }
        sx = out.x; sz = out.z;
      } else {
        // Rural towns / landmarks / roadside
        const anchors: Array<[number, number, number]> = [
          [PINEHAVEN.xs[0] + 250, PINEHAVEN.mainZ, 70], [RUSTWATER.xs[0] + 300, RUSTWATER.mainZ, 80],
          [AIRSTRIP.runwayX, (AIRSTRIP.minZ + AIRSTRIP.maxZ) / 2, 70], [(REFINERY.minX + REFINERY.maxX) / 2, (REFINERY.minZ + REFINERY.maxZ) / 2, 80],
          [-660, -2560, 26],
        ];
        for (const f of FARMS) anchors.push([f.x, f.z, 60]);
        anchors.push([LAKE.x, LAKE.z, 1], [p.x, p.z, 46]);
        const a = anchors[Math.floor(Math.random() * anchors.length)];
        const ang = Math.random() * Math.PI * 2, r = 8 + Math.random() * a[2];
        sx = a[0] + Math.sin(ang) * r; sz = a[1] + Math.cos(ang) * r;
        if (terrainHeight(sx, sz) > WATER_LEVEL + 0.4 && Math.hypot(sx - p.x, sz - p.z) > (startup ? 8 : 22) && Math.hypot(sx - p.x, sz - p.z) < 100) ok = true;
      }
      if (!ok) continue;
      // Resolve against static colliders
      const res = this.collision.resolveCircle(sx, sz, 0.4, 0.4, 1.6);
      sx = res.x; sz = res.z;
      const gy = groundHeightAt(sx, sz, 999);
      if (gy < WATER_LEVEL - 0.5) continue;
      const ped = this.peds.spawnCivilian(sx, sz, {});
      ped.y = gy; ped.rig.root.position.y = gy;
      ped.state = 'idle'; ped.timer = 0.2 + Math.random() * 2.5; ped.hasTarget = false;
      civilianCount++;
    }
  }

  private updateCollectibles(dt: number, time: number): void {
    const p = this.player;
    for (let i = 0; i < this.cacheMeshes.length; i++) {
      const m = this.cacheMeshes[i];
      const def = COLLECTIBLES[i];
      if (this.caches.has(def.id)) { m.visible = false; continue; }
      m.rotation.y += dt * 1.7;
      m.position.y = (m.userData.baseY as number) + Math.sin(time * 2.1 + i * 1.3) * 0.14;
      if (p.insideInterior) continue;
      if (Math.hypot(p.x - def.x, p.z - def.z) < 2.6 && Math.abs(p.y + 1 - m.position.y) < 4.5) {
        this.caches.add(def.id);
        m.visible = false;
        this.addCash(150);
        this.audio.pickup();
        this.ui.toast(`Ember Cache ${this.caches.size} / ${COLLECTIBLES.length} · +$150`, 'gold', 2.6);
        this.sparks.emit({ x: def.x, y: m.position.y, z: def.z, count: 12, speed: 2.4, life: 0.6, size0: 0.4, size1: 0.05, color0: '#ffd27a', color1: '#ff7a2a' });
      }
    }
  }

  private startRandomEvent(): void {
    const p = this.player;
    if (this.event.active || this.missions.active || p.insideInterior || !p.alive) return;
    if (regionAt(p.x, p.z) !== 'city') return;
    const out = { x: 0, z: 0 };
    const kind: 'mugging' | 'stranded' = Math.random() < 0.55 ? 'mugging' : 'stranded';
    // Try a few picks that are both out of sight-distance (38 m) and inside the 92 m event radius.
    let picked = false;
    for (let i = 0; i < 5 && !picked; i++) picked = this.pickCitySidewalkSpot(p.x, p.z, out, 38, p.x, p.z, 92);
    if (!picked) return;
    const d = Math.hypot(out.x - p.x, out.z - p.z);
    if (d > 92) return;
    if (kind === 'mugging') {
      const x = out.x, z = out.z;
      const thug = this.peds.spawnThug(x + 0.6, z + 0.3, { state: 'idle', walkSpeed: 2.2 });
      thug.timer = 60;
      const victim = this.peds.spawnCivilian(x - 0.7, z, {});
      victim.state = 'flee'; victim.timer = 45; victim.hasTarget = false;
      victim.heading = Math.atan2(thug.x - victim.x, thug.z - victim.z);
      this.event = { active: true, kind, x, z, t: 55, thug, victim, car: null, rewarded: false };
      this.ui.toast('A mugging is happening nearby', 'warn', 2.8);
    } else {
      // Broken-down car: pick a traffic edge near the player
      let sx = out.x, sz = out.z;
      let bestEdge: { x: number; z: number; heading: number } | null = null;
      const edges = ROADS.trafficEdges;
      let bestD = 70;
      for (const e of edges) {
        if (e.tunnel || e.bridge) continue;
        const lane = ROADS.lanePoints(e.id, 1);
        const m = lane[Math.floor(lane.length / 2)];
        const dd = Math.hypot(m.x - p.x, m.z - p.z);
        if (dd > 38 && dd < bestD) {
          bestD = dd;
          const q = lane[Math.min(lane.length - 1, Math.floor(lane.length / 2) + 1)];
          bestEdge = { x: m.x, z: m.z, heading: Math.atan2(q.x - m.x, q.z - m.z) };
        }
      }
      if (!bestEdge) return;
      sx = bestEdge.x; sz = bestEdge.z;
      const car = this.vehicles.spawn('sedan', sx, sz, bestEdge.heading, { owner: 'parked', label: 'Broken-down Sedan', health: 22 });
      const rx = -Math.cos(bestEdge.heading), rz = Math.sin(bestEdge.heading);
      const victim = this.peds.spawnCivilian(sx + rx * 2.2, sz + rz * 2.2, { state: 'npc', facing: bestEdge.heading + Math.PI / 2 });
      this.event = { active: true, kind, x: sx, z: sz, t: 75, thug: null, victim, car, rewarded: false };
      this.ui.toast('A driver is stranded nearby', 'warn', 2.8);
    }
  }

  private endEvent(keepPeds: boolean): void {
    const e = this.event;
    if (!keepPeds) {
      if (e.thug && this.peds.peds.includes(e.thug) && e.thug.dead) {
        // leave corpses to clean up naturally
      }
      if (e.car && this.vehicles.vehicles.includes(e.car) && e.kind === 'stranded' && !e.rewarded) {
        e.car.owner = 'parked';
      }
    }
    if (e.victim && this.peds.peds.includes(e.victim) && e.kind === 'mugging' && !keepPeds) {
      e.victim.state = 'walk'; e.victim.hasTarget = false; e.victim.timer = 0;
    }
    this.event = { active: false, kind: '', x: 0, z: 0, t: 0, thug: null, victim: null, car: null, rewarded: false };
  }

  private updateRandomEvents(dt: number): void {
    if (!this.event.active) {
      this.eventTimer -= dt;
      if (this.eventTimer <= 0) {
        this.eventTimer = 65 + Math.random() * 55;
        this.startRandomEvent();
      }
      return;
    }
    const e = this.event;
    e.t -= dt;
    if (e.kind === 'mugging') {
      if (e.thug && e.thug.dead && !e.rewarded) {
        e.rewarded = true;
        this.addCash(120);
        this.audio.cash();
        this.ui.toast('Mugging stopped · +$120', 'success', 2.6);
        if (e.victim && this.peds.peds.includes(e.victim)) { e.victim.state = 'idle'; e.victim.timer = 2; e.victim.hasTarget = false; }
        this.eventTimer = 55;
      }
    }
    if (e.t <= 0 && !(e.kind === 'mugging' && e.thug && e.thug.dead)) {
      // Expire quietly
      if (e.kind === 'stranded' && e.car && this.vehicles.vehicles.includes(e.car)) { /* leave the car */ }
      this.endEvent(false);
    }
    if (e.active && Math.hypot(this.player.x - e.x, this.player.z - e.z) > 160) this.endEvent(false);
  }

  // ===========================================================================
  // HUD, map & audio
  // ===========================================================================

  private locationName(): string {
    const p = this.player;
    if (p.insideInterior) return this.interiors.currentTitle();
    const x = p.x, z = p.z;
    const pineX1 = PINEHAVEN.xs[PINEHAVEN.xs.length - 1], pineZ1 = PINEHAVEN.zs[PINEHAVEN.zs.length - 1];
    if (x > PINEHAVEN.xs[0] - 90 && x < pineX1 + 90 && z > PINEHAVEN.zs[0] - 100 && z < pineZ1 + 100) return 'Pinehaven';
    const rwX1 = RUSTWATER.xs[RUSTWATER.xs.length - 1], rwZ1 = RUSTWATER.zs[RUSTWATER.zs.length - 1];
    if (x > RUSTWATER.xs[0] - 100 && x < rwX1 + 100 && z > RUSTWATER.zs[0] - 80 && z < rwZ1 + 80) return 'Rustwater';
    if (x > AIRSTRIP.minX - 60 && x < AIRSTRIP.maxX + 20 && z > AIRSTRIP.minZ - 80 && z < AIRSTRIP.maxZ + 60) return 'Rustwater Airstrip';
    if (x > REFINERY.minX - 50 && x < REFINERY.maxX + 40 && z > REFINERY.minZ - 40 && z < REFINERY.maxZ + 40) return 'Old Refinery';
    if (Math.hypot(x - LAKE.x, z - LAKE.z) < 560) return 'Lake Sable';
    if (regionAt(x, z) === 'city') { const d = districtAtPoint(x, z); if (d) return titleCase(d); }
    const r = regionAt(x, z);
    return r === 'desert' ? 'Rustwater Desert' : 'Pinehaven Countryside';
  }

  private missionMarkerPosition(def: MissionDef): { x: number; z: number } {
    if (!NPC_START_IDS.has(def.id)) return { x: def.startX, z: def.startZ };
    switch (def.id) {
      case 'homecoming': case 'undertow': return { x: POI.dinerDoor.exitX, z: POI.dinerDoor.exitZ + 1.0 };
      case 'ledger': return { x: POI.garageDoor.exitX, z: POI.garageDoor.exitZ + 1.0 };
      case 'rustwater': case 'courier': return { x: POI.rustwaterDinerDoor.exitX, z: POI.rustwaterDinerDoor.exitZ + 1.0 };
      default: return { x: POI.precinctDoor.exitX, z: POI.precinctDoor.exitZ + 1.0 };
    }
  }

  private buildMarkers(): MapMarker[] {
    const p = this.player;
    const ms: MapMarker[] = [];
    if (p.insideInterior) {
      const curId = p.insideInterior;
      if (this.interiors.currentShop) {
        ms.push({ x: this.interiors.currentOriginX(), z: this.interiors.currentExitZ(), kind: 'custom', label: 'Door' });
        const keeper = this.interiors.npc('keeper');
        if (keeper) ms.push({ x: keeper.x, z: keeper.z, kind: 'npc', label: keeper.name });
        return ms;
      }
      const plan = this.interiors.currentPlan();
      if (plan) {
        ms.push({ x: plan.doorX, z: plan.exitZ, kind: 'custom', label: 'Door' });
        for (const n of this.interiors.generatedNpcEntries()) {
          if (!n.dead) ms.push({ x: n.x, z: n.z, kind: 'npc', label: n.name });
        }
        const bed = this.interiors.generatedBedMarker();
        if (bed) ms.push({ x: bed.x, z: bed.z, kind: 'safehouse', label: bed.safehouse ? 'Safehouse bed' : 'Bed' });
        return ms;
      }
      const floorPlan = this.interiors.currentFloorPlan();
      if (floorPlan) {
        if (floorPlan.door) ms.push({ x: floorPlan.door.x, z: floorPlan.door.z, kind: 'custom', label: 'Door' });
        for (const n of this.interiors.generatedNpcEntries()) {
          if (!n.dead) ms.push({ x: n.x, z: n.z, kind: 'npc', label: n.name });
        }
        return ms;
      }
      if (!this.isSpecialInteriorId(curId)) {
        ms.push({ x: this.interiors.currentOriginX(), z: this.interiors.currentExitZ(), kind: 'custom', label: 'Door' });
        return ms;
      }
      ms.push({ x: INTERIORS[curId].originX, z: 5.6, kind: 'custom', label: 'Door' });
      const id: InteriorId = curId;
      const keys = id === 'precinct' ? ['hale', 'sergeant'] : id === 'safehouse' ? [] : id === 'armory' ? ['clerk'] : id === 'garage' ? ['bex'] : id === 'dinerRustwater' ? ['sol'] : ['jonah'];
      for (const k of keys) { const ped = this.interiors.npc(k); if (ped) ms.push({ x: ped.x, z: ped.z, kind: 'npc', label: ped.name }); }
      if (id === 'safehouse') ms.push({ x: INTERIORS[id].originX - 6.4, z: -3.0, kind: 'safehouse', label: 'Bed' });
      return ms;
    }
    if (this.missions.active?.marker) {
      const m = this.missions.active.marker;
      ms.push({ x: m.x, z: m.z, kind: 'target', label: m.label });
    } else {
      for (const def of this.missions.available()) {
        const pos = this.missionMarkerPosition(def);
        ms.push({ x: pos.x, z: pos.z, kind: def.kind === 'story' ? 'mission' : 'side', label: def.title });
      }
    }
    // Key places
    ms.push({ x: POI.safehouseDoor.exitX, z: POI.safehouseDoor.exitZ, kind: 'safehouse', label: 'Apartment' });
    ms.push({ x: POI.armoryDoor.exitX, z: POI.armoryDoor.exitZ, kind: 'shop', label: 'Ironworks Armory' });
    ms.push({ x: POI.dinerDoor.exitX, z: POI.dinerDoor.exitZ, kind: 'shop', label: 'Harborlight Diner' });
    ms.push({ x: POI.rustwaterDinerDoor.exitX, z: POI.rustwaterDinerDoor.exitZ, kind: 'shop', label: 'Rustwater Diner' });
    ms.push({ x: POI.garageService.x, z: POI.garageService.z, kind: 'garage', label: 'Calloway Auto' });
    ms.push({ x: POI.precinctDoor.exitX, z: POI.precinctDoor.exitZ, kind: 'precinct', label: '3rd Precinct' });
    // Nearby working shops
    for (const s of this.nearbyShops(p.x, p.z, 210, 5)) {
      ms.push({ x: s.doorX, z: s.doorZ, kind: 'shop', label: s.name });
    }
    // Nearby caches
    for (let i = 0; i < COLLECTIBLES.length; i++) {
      const c = COLLECTIBLES[i];
      if (this.caches.has(c.id)) continue;
      if (Math.hypot(c.x - p.x, c.z - p.z) < 620) ms.push({ x: c.x, z: c.z, kind: 'cache', label: c.name });
    }
    // Event
    if (this.event.active) ms.push({ x: this.event.x, z: this.event.z, kind: 'custom', label: this.event.kind === 'mugging' ? 'Mugging' : 'Stranded driver', color: '#ffd166' });
    // Active police units
    if (this.police.wantedStars > 0) {
      for (const u of this.police.units) {
        if (u.state === 'abandoned' || u.veh.dead) continue;
        if (Math.hypot(u.veh.x - p.x, u.veh.z - p.z) < 300) ms.push({ x: u.veh.x, z: u.veh.z, kind: 'police' });
      }
      for (const o of this.police.officers) if (!o.dead && Math.hypot(o.x - p.x, o.z - p.z) < 220) ms.push({ x: o.x, z: o.z, kind: 'police' });
    }
    // Nearest usable vehicle (subtle white dot)
    if (!p.inVehicle) {
      const v = this.vehicles.nearest(p.x, p.z, 26, (q) => !q.dead);
      if (v) ms.push({ x: v.x, z: v.z, kind: v.isBoat ? 'boat' : 'vehicle' });
    }
    return ms;
  }

  private updateHud(): void {
    const p = this.player;
    this.ui.updateVitals(p.health, p.armor, p.maxHealth, p.stamina);
    this.ui.updateWanted(this.police.wantedStars, this.police.searchTimer > 0 && this.police.searchTimer < 10 ? clamp(this.police.searchTimer / 10, 0, 1) : 1, this.police.searching);
    const h = this.env.timeHours;
    const hh = Math.floor(h), mm = Math.floor((h - hh) * 60);
    const clock = `${String(hh).padStart(2, '0')}:${String(mm).padStart(2, '0')}`;
    this.ui.updateClock(this.locationName(), clock, this.env.getWeatherLabel());
    this.ui.updateFloor(this.interiors.currentFloorLabel());
    this.ui.updateMoney(p.cash);
    const w = this.currentWeapon();
    if (w.kind === 'gun') this.ui.updateWeapon(w.name, p.reloadT > 0 ? 0 : (p.mag[w.id] ?? 0), p.reserve[w.id] ?? 0);
    else this.ui.updateWeapon('Fists', null, null);
    this.ui.setAiming(p.aiming && !p.inVehicle);
    this.ui.updateFps(this.fps);
    // Mission card
    const a = this.missions.active;
    if (a && a.marker) {
      const dist = Math.hypot(a.marker.x - p.x, a.marker.z - p.z);
      this.ui.updateMission({ kind: a.def.chapter ?? 'Side Activity', title: a.def.title, objective: a.objective, distance: p.insideInterior ? undefined : dist, timer: a.limit > 0 ? a.timer : undefined });
    } else {
      this.ui.updateMission(null);
    }
    // Vehicle HUD
    if (p.inVehicle) {
      const v = p.inVehicle;
      this.ui.updateVehicle({ name: v.label || v.spec.name, speedKmh: v.speedKmh, health01: v.health / v.maxHealth, sub: v.dead ? 'WRECKED' : v.spec.isBoat ? 'Boat' : 'Drive' });
    } else this.ui.updateVehicle(null);
    // Prompt
    const it = this.findInteraction();
    const key = it ? it.key : null;
    if (key !== this.lastPromptKey) {
      this.lastPromptKey = key;
      if (it) {
        this.ui.setInteractPrompt(it.prompt, this.input.isTouch ? it.label : 'E');
        this.ui.setTouchUseLabel(it.label);
      } else {
        this.ui.setInteractPrompt(null);
        this.ui.setTouchUseLabel('USE');
      }
    }
    // Minimap
    const markers = this.buildMarkers();
    if (p.insideInterior) {
      this.minimapT -= 1;
      const plan = this.interiors.currentPlan();
      const floorPlan = this.interiors.currentFloorPlan();
      if (floorPlan) {
        const x0 = floorPlan.minX, x1 = floorPlan.maxX, z0 = floorPlan.minZ, z1 = floorPlan.maxZ;
        const maxD = Math.max(
          Math.hypot(p.x - x0, p.z - z0), Math.hypot(p.x - x1, p.z - z0),
          Math.hypot(p.x - x0, p.z - z1), Math.hypot(p.x - x1, p.z - z1),
        );
        const radius = Math.max(9.5, maxD + 1.5);
        drawMinimap(this.ui.minimap, p.x, p.z, p.heading, radius, markers, performance.now() / 1000, true, floorPlan);
      } else if (plan) {
        const x0 = plan.originX - plan.width / 2, x1 = plan.originX + plan.width / 2;
        const z0 = -plan.depth / 2, z1 = plan.depth / 2;
        const maxD = Math.max(
          Math.hypot(p.x - x0, p.z - z0), Math.hypot(p.x - x1, p.z - z0),
          Math.hypot(p.x - x0, p.z - z1), Math.hypot(p.x - x1, p.z - z1),
        );
        const radius = Math.max(9.5, maxD + 1.5);
        drawMinimap(this.ui.minimap, p.x, p.z, p.heading, radius, markers, performance.now() / 1000, true, plan);
      } else {
        drawMinimap(this.ui.minimap, p.x, p.z, p.heading, 9.5, markers, performance.now() / 1000, true);
      }
      this.minimapT = 3;
    } else {
      this.minimapT -= 1;
      if (this.minimapT <= 0) {
        this.minimapT = 2;
        const zoom = p.inVehicle ? 520 : 360;
        drawMinimap(this.ui.minimap, p.x, p.z, p.heading, zoom, markers, performance.now() / 1000, false);
      }
    }
    // World map panel
    if (this.ui.panel === 'map') {
      const wb = this.interiors.currentBuilding();
      const wmx = p.insideInterior ? (wb ? wb.doorX : POI.dinerDoor.exitX) : p.x;
      const wmz = p.insideInterior ? (wb ? wb.doorZ : POI.dinerDoor.exitZ) : p.z;
      drawWorldMap(this.ui.worldMap, wmx, wmz, p.heading, markers, performance.now() / 1000);
      this.mapRefreshT -= 1;
      if (this.mapRefreshT <= 0) { this.mapRefreshT = 20; this.refreshMapSide(); }
    }
  }
  private minimapT = 0;

  private refreshMapSide(): void {
    const a = this.missions.active;
    const avail = this.missions.available();
    let html = '';
    if (a) html += `<h4>Active mission</h4><p><b>${a.def.title}</b><br>${a.objective}${a.limit > 0 ? ` · ${formatTime(a.timer)} left` : ''}</p>`;
    html += `<h4>Available</h4>`;
    if (avail.length === 0 && !a) html += '<p>No new jobs. Explore Port Caligo and look for Ember Caches.</p>';
    for (const d of avail) html += `<p><b>${d.kind === 'story' ? '◆' : '◇'} ${d.title}</b><br>${d.blurb} <span style="color:#ffcf8a">$${d.reward}</span></p>`;
    html += `<h4>Legend</h4>
      <div class="leg diamond"><i style="background:#ff9b2e"></i>Story mission</div>
      <div class="leg diamond"><i style="background:#2ce4d4"></i>Side activity</div>
      <div class="leg"><i style="background:#ff4141"></i>Current objective</div>
      <div class="leg"><i style="background:#ff7a2a"></i>Ember Cache ($150)</div>
      <div class="leg"><i style="background:#ffb347"></i>Apartment</div>
      <div class="leg"><i style="background:#ffd166"></i>Shops & diners</div>
      <div class="leg"><i style="background:#4bd6c8"></i>Garage</div>
      <div class="leg"><i style="background:#7bd3ff"></i>Precinct</div>
      <h4>Progress</h4><p>Caches ${this.caches.size} / ${COLLECTIBLES.length}<br>Missions ${this.missions.completed.size} / 6<br>Cash $${Math.round(this.player.cash).toLocaleString('en-US')}${this.missions.bestRace ? `<br>Circuit best ${formatTime(this.missions.bestRace)}` : ''}</p>`;
    this.ui.setMapSide(html);
  }

  private renderAudio(dt: number, playing: boolean): void {
    const p = this.player;
    const v = p.inVehicle;
    const region = p.insideInterior ? 'city' : regionAt(p.x, p.z);
    const depth = WATER_LEVEL - groundHeightAt(p.x, p.z, 999);
    const nearWater = clamp((depth + 4) / 9, 0, 1);
    const wId = this.env.getWeatherId();
    const rain = wId === 'rain' ? 1 : wId === 'sandstorm' ? 0.35 : 0;
    const heliDist = Math.hypot(this.police.heliX - p.x, this.police.heliZ - p.z);
    this.audio.update(dt, {
      engineOn: playing && !!v && !v.dead,
      speedRatio: v ? clamp(Math.abs(v.speed) / v.spec.maxSpeed, 0, 1.1) : 0,
      throttle: this.lastThrottle,
      region,
      rain,
      nearWater,
      siren: playing ? this.police.sirenLevel : 0,
      helicopter: playing && this.police.heliActive ? clamp(1 - heliDist / 110, 0.15, 1) : 0,
      interior: p.insideInterior !== null,
    });
  }

  // ===========================================================================
  // Debug state
  // ===========================================================================

  getDebugState(): Record<string, unknown> {
    const p = this.player;
    const w = this.currentWeapon();
    const curBuilding = this.interiors.currentBuilding();
    const curPlan = this.interiors.currentPlan();
    const nearbyBuilt = nearbyBuildings(p.x, p.z, 160).filter((b) => !(b.specialId && b.interiorId));
    // Keep the nearest non-commercial generated buildings first so callers reach a custom interior
    // even where a ground-floor shop front shares the same door.
    nearbyBuilt.sort((a, b) => (a.type === 'shop' ? 1 : 0) - (b.type === 'shop' ? 1 : 0));
    return {
      state: this.state,
      ready: this.ready,
      version: GAME_VERSION,
      fps: Math.round(this.fps),
      chunks: { ...this.chunks.stats, lamps: this.chunks.lamps.length },
      errors: this.errors.slice(),
      sites: SPECIAL_SITES.map((s) => ({ id: s.id, name: s.name, kind: s.kind, x: Math.round((s.minX + s.maxX) / 2), z: Math.round((s.minZ + s.maxZ) / 2), doorX: +s.doorX.toFixed(2), doorZ: +s.doorZ.toFixed(2), doorNX: s.doorNX, doorNZ: s.doorNZ, exitX: s.exitX !== undefined ? +s.exitX.toFixed(2) : null, exitZ: s.exitZ !== undefined ? +s.exitZ.toFixed(2) : null, interiorId: s.interiorId ?? null })),
      buildings: { count: buildingCount(), nearby: nearbyBuilt.slice(0, 16).map(buildingSummary) },
      building: curBuilding ? {
        ...buildingSummary(curBuilding),
        floor: this.interiors.currentFloorIndex(),
        floorLabel: this.interiors.currentFloorLabel(),
        floorPurpose: this.interiors.currentFloorPurpose(),
        floors: this.interiors.currentFloorCount(),
        core: this.interiors.currentCore()?.type ?? 'none',
        plan: curPlan ? {
          width: curPlan.width, depth: curPlan.depth, type: curPlan.type, wallMat: curPlan.wallMat, floorMat: curPlan.floorMat,
          doorX: +curPlan.doorX.toFixed(2), exitZ: +curPlan.exitZ.toFixed(2),
          spawnX: +curPlan.spawnX.toFixed(2), spawnZ: +curPlan.spawnZ.toFixed(2),
          rooms: curPlan.rooms.length, walls: curPlan.walls.length, fixtures: curPlan.fixtures.length,
          windows: curPlan.windows.length, lights: curPlan.lights.length, signature: curPlan.signature,
        } : null,
      } : null,
      generatedInteriorLoaded: this.interiors.hasGeneratedSlot(),
      interiorFloor: this.interiors.currentBuilding() ? {
        index: this.interiors.currentFloorIndex(),
        label: this.interiors.currentFloorLabel(),
        purpose: this.interiors.currentFloorPurpose(),
        floors: this.interiors.currentFloorCount(),
        core: this.interiors.currentCore()?.type ?? 'none',
        triggers: this.interiors.currentTriggers(),
        layout: this.interiors.currentFloorLayout() ? {
          windows: this.interiors.currentFloorLayout()!.windows.length,
          lights: this.interiors.currentFloorLayout()!.lights.length,
          furniture: this.interiors.currentFloorLayout()!.furniture.length,
          npcSpots: this.interiors.currentFloorLayout()!.npcSpots.length,
          rooms: this.interiors.currentFloorLayout()!.rooms.length,
          walls: this.interiors.currentFloorLayout()!.walls.length,
        } : (curPlan ? {
          windows: curPlan.windows.length,
          lights: curPlan.lights.length,
          furniture: curPlan.fixtures.length,
          npcSpots: this.interiors.currentFloorSpots().length,
          rooms: curPlan.rooms.length,
          walls: curPlan.walls.length,
        } : null),
      } : null,
      interiorLife: this.interiors.generatedLifeDebug(),
      shop: this.interiors.currentShop ? {
        id: this.interiors.currentShop.id,
        type: this.interiors.currentShop.type,
        name: this.interiors.currentShop.name,
        keeper: this.interiors.currentShop.keeperName,
        stock: Object.fromEntries(this.getShopStock(this.interiors.currentShop).entries()),
      } : null,
      shopsNearby: this.nearbyShops(p.x, p.z, 210, 12).map((s) => ({ id: s.id, type: s.type, name: s.name, doorX: +s.doorX.toFixed(2), doorZ: +s.doorZ.toFixed(2) })),
      player: {
        mode: p.inVehicle ? (p.inVehicle.isBoat ? 'boat' : 'driving') : 'foot',
        region: p.insideInterior ? 'interior' : regionAt(p.x, p.z),
        inside: p.insideInterior,
        floor: this.interiors.currentFloorIndex(),
        floorLabel: this.interiors.currentFloorLabel(),
        floorPurpose: this.interiors.currentFloorPurpose(),
        x: +p.x.toFixed(2), y: +p.y.toFixed(2), z: +p.z.toFixed(2), heading: +p.heading.toFixed(2),
        health: +p.health.toFixed(1), armor: +p.armor.toFixed(1), stamina: +p.stamina.toFixed(2), cash: p.cash, bank: p.bank,
        alive: p.alive, swimming: p.swimming, aiming: p.aiming, medkits: p.medkits,
        hairstyle: p.hairstyle, hat: p.hat, outfit: p.outfit,
        inVehicle: p.inVehicle ? { id: p.inVehicle.id, spec: p.inVehicle.spec.id, speedKmh: Math.round(p.inVehicle.speedKmh), health: Math.round(p.inVehicle.health), label: p.inVehicle.label } : null,
        insideInterior: p.insideInterior,
        weapon: w.id, mag: w.kind === 'gun' ? p.mag[w.id] ?? 0 : null, reserve: w.kind === 'gun' ? p.reserve[w.id] ?? 0 : null,
        owned: Array.from(p.owned),
      },
      vehicle: p.inVehicle ? { id: p.inVehicle.id, spec: p.inVehicle.spec.id, speedKmh: Math.round(p.inVehicle.speedKmh), health: Math.round(p.inVehicle.health), label: p.inVehicle.label } : null,
      wanted: { stars: this.police.wantedStars, heat: this.police.heat, searchTimer: +this.police.searchTimer.toFixed(1), units: this.police.units.length, officers: this.police.officers.size, heli: this.police.heliActive },
      mission: this.missions.active ? {
        id: this.missions.active.def.id, title: this.missions.active.def.title, stage: this.missions.active.stage,
        objective: this.missions.active.objective, marker: this.missions.active.marker, timer: +this.missions.active.timer.toFixed(1),
      } : null,
      missions: { completed: Array.from(this.missions.completed), available: this.missions.available().map((d) => d.id), bestRace: +this.missions.bestRace.toFixed(1), bestStadium: +this.missions.bestStadium.toFixed(1), bestMarket: +this.missions.bestMarket.toFixed(1) },
      caches: this.caches.size,
      bank: p.bank,
      seated: !!this.seatedProp,
      taxi: this.taxiRide ? {
        dest: this.taxiRide.dest.id,
        x: +this.taxiRide.taxi.x.toFixed(1), z: +this.taxiRide.taxi.z.toFixed(1),
      } : null,
      street: this.street.getDebugState(),
      counts: {
        vehicles: this.vehicles.vehicles.length,
        traffic: this.vehicles.vehicles.filter((v) => v.owner === 'traffic').length,
        parked: this.vehicles.vehicles.filter((v) => v.owner === 'parked').length,
        peds: this.peds.peds.length,
        civilians: this.peds.peds.filter((q) => q.kind === 'civilian').length,
        thugs: this.peds.peds.filter((q) => q.kind === 'thug' && !q.dead).length,
      },
      event: this.event.active ? { kind: this.event.kind, x: Math.round(this.event.x), z: Math.round(this.event.z), t: Math.round(this.event.t) } : null,
      ui: { panel: this.ui.panel, dialog: this.ui.dialogOpen, wasted: this.ui.wastedOpen, prompt: this.lastPromptKey },
      time: +this.env.timeHours.toFixed(2),
      weather: this.env.getWeatherId(),
      quality: this.settings.quality,
      camera: { x: +this.camera.position.x.toFixed(2), y: +this.camera.position.y.toFixed(2), z: +this.camera.position.z.toFixed(2), yaw: +this.camYaw.toFixed(2), pitch: +this.camPitch.toFixed(2) },
      renderer: {
        calls: this.renderer.info.render.calls,
        triangles: this.renderer.info.render.triangles,
        geometries: this.renderer.info.memory.geometries,
        textures: this.renderer.info.memory.textures,
      },
      settings: this.settings,
    };
  }
}

// Helpers kept outside the class.
function siteDoorHeading(siteId: string): number {
  const s = SPECIAL_SITES.find((x) => x.id === siteId);
  return s ? Math.atan2(s.doorNX, s.doorNZ) : 0;
}
function titleCase(s: string): string {
  return s.toLowerCase().replace(/\b[a-z]/g, (c) => c.toUpperCase());
}
void hash2; void START_TIME_HOURS; void VEHICLE_SPECS; void MISSION_DEFS; void lerp;
