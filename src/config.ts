// EMBERLINE - global configuration and original game data.
// Port Caligo is a fictional region. All names, characters and places are original.

export const GAME_VERSION = '1.0.0';
export const GAME_TITLE = 'EMBERLINE';
export const GAME_CITY = 'Port Caligo';

export const WORLD = {
  size: 14000,
  half: 7000,
  chunk: 500,
  chunks: 28,
  waterY: -0.6,
  seed: 18871,
} as const;

// City: 8.4 km x 8.4 km (48 x 48 blocks at 176 m pitch), south-west of the map.
export const CITY = {
  x0: -7000,
  z0: -1500,
  step: 176,
  lines: 48,
  minX: -7000,
  maxX: 1448,
  minZ: -1500,
  maxZ: 6948,
  avenueEvery: 5,
  streetHalf: 7,
  avenueHalf: 12,
  highwayHalf: 14,
} as const;

// Countryside is the northern 5.5 km band; desert is the eastern 5.5 km band.
export const COUNTRYSIDE = { maxZ: -1500 } as const;
export const DESERT = { minX: 1448, minZ: -1500 } as const;

export const LAKE = { x: -900, z: -3000, r: 500 } as const;

// Caligo Bay cuts a 5.6 km x 0.52 km basin out of the southern city blocks.
export const HARBOR = { minX: -7000, maxX: -1404, minZ: 6432, maxZ: 6948, floorY: -5 } as const;

export const BRIDGE = {
  ax: -1440,
  az: -2620,
  bx: -360,
  bz: -3380,
  width: 18,
  y: 5,
} as const;

export const TUNNEL = { x: 1448, minZ: 2380, maxZ: 2700, halfW: 26, wallX: 14 } as const;

export const AIRSTRIP = { minX: 4580, maxX: 4960, minZ: 500, maxZ: 1100, runwayX: 4780, y: 0.15 } as const;
export const REFINERY = { minX: 4530, maxX: 4880, minZ: 2360, maxZ: 2720, y: 0.15 } as const;

export interface Pier {
  x: number;
  length: number;
  width: number;
  y: number;
  /** Start of the pier; defaults to the harbor quay line (6432). The lake pier uses -2560. */
  z0?: number;
}

// Piers extend south from the Docklands Boulevard quay into Caligo Bay.
export const PIERS: Pier[] = [
  { x: -6820, length: 84, width: 12, y: 0.42 },
  { x: -6420, length: 74, width: 12, y: 0.42 },
  { x: -6020, length: 92, width: 13, y: 0.42 },
  { x: -5620, length: 100, width: 14, y: 0.42 },
  { x: -5220, length: 82, width: 12, y: 0.42 },
  { x: -4820, length: 72, width: 12, y: 0.42 },
  { x: -4420, length: 88, width: 13, y: 0.42 },
  { x: -4020, length: 96, width: 14, y: 0.42 },
  { x: -3620, length: 76, width: 12, y: 0.42 },
  { x: -3220, length: 84, width: 12, y: 0.42 },
  { x: -2820, length: 90, width: 13, y: 0.42 },
  { x: -2420, length: 68, width: 11, y: 0.42 },
  { x: -2020, length: 74, width: 12, y: 0.42 },
  { x: -1660, length: 62, width: 10, y: 0.42 },
  { x: -660, length: 104, width: 9, y: 0.5, z0: -2560 },
];

export interface Farm {
  id: string;
  name: string;
  x: number;
  z: number;
  w: number;
  d: number;
  height: number;
  crop: 'wheat' | 'green' | 'soil';
  banner?: string;
}

export const FARMS: Farm[] = [
  { id: 'farm-a', name: 'Kessler Farm', x: -1260, z: -1860, w: 150, d: 104, height: 5.2, crop: 'wheat' },
  { id: 'farm-b', name: 'Bramble Field', x: 220, z: -2130, w: 132, d: 92, height: 4.0, crop: 'green' },
  { id: 'farm-c', name: 'Eastwind Acres', x: 1430, z: -3060, w: 150, d: 108, height: 5.0, crop: 'soil' },
  { id: 'farm-d', name: 'Northlake Farm', x: -260, z: -3540, w: 134, d: 94, height: 6.0, crop: 'wheat' },
];

export interface TownDef {
  name: string;
  xs: number[];
  zs: number[];
  mainZ: number;
  roadHalf: number;
  mainHalf: number;
}

export const PINEHAVEN: TownDef = {
  name: 'Pinehaven',
  xs: [650, 750, 850, 950, 1050, 1150],
  zs: [-2700, -2600, -2500, -2400, -2300],
  mainZ: -2500,
  roadHalf: 4,
  mainHalf: 5,
};

export const RUSTWATER: TownDef = {
  name: 'Rustwater',
  xs: [3000, 3120, 3240, 3360, 3480, 3600],
  zs: [1120, 1240, 1360, 1480, 1600, 1720],
  mainZ: 1360,
  roadHalf: 4.5,
  mainHalf: 9,
};

export interface QualityPreset {
  id: QualityId;
  label: string;
  pixelRatio: number;
  shadows: number;
  chunkRadius: number;
  highRadius: number;
  fogDensity: number;
  peds: number;
  traffic: number;
  rain: number;
  bloom: boolean;
  ao: boolean;
  anisotropy: number;
  particles: number;
  grass: boolean;
  viewDistance: number;
  antialias: boolean;
}

export type QualityId = 'low' | 'medium' | 'high' | 'ultra';

export const QUALITY_PRESETS: Record<QualityId, QualityPreset> = {
  low: {
    id: 'low', label: 'Low', pixelRatio: 0.62, shadows: 0, chunkRadius: 1, highRadius: -1,
    fogDensity: 0.0017, peds: 8, traffic: 8, rain: 500, bloom: false, ao: false, anisotropy: 2,
    particles: 110, grass: false, viewDistance: 1250, antialias: false,
  },
  medium: {
    id: 'medium', label: 'Medium', pixelRatio: 1.0, shadows: 1024, chunkRadius: 2, highRadius: 0,
    fogDensity: 0.00128, peds: 14, traffic: 14, rain: 950, bloom: false, ao: false, anisotropy: 4,
    particles: 180, grass: false, viewDistance: 1900, antialias: true,
  },
  high: {
    id: 'high', label: 'High', pixelRatio: 1.35, shadows: 2048, chunkRadius: 2, highRadius: 1,
    fogDensity: 0.00102, peds: 22, traffic: 20, rain: 1500, bloom: true, ao: false, anisotropy: 8,
    particles: 260, grass: true, viewDistance: 2500, antialias: true,
  },
  ultra: {
    id: 'ultra', label: 'Ultra', pixelRatio: 2.0, shadows: 4096, chunkRadius: 2, highRadius: 1,
    fogDensity: 0.00086, peds: 28, traffic: 26, rain: 2200, bloom: true, ao: true, anisotropy: 16,
    particles: 360, grass: true, viewDistance: 2900, antialias: true,
  },
};

export interface VehicleSpec {
  id: string;
  name: string;
  kind: 'sedan' | 'muscle' | 'sports' | 'suv' | 'pickup' | 'van' | 'truck' | 'taxi' | 'police' | 'policeSuv' | 'ambulance' | 'fire' | 'moto' | 'boat';
  length: number;
  width: number;
  height: number;
  mass: number;
  maxSpeed: number;
  accel: number;
  brake: number;
  grip: number;
  steer: number;
  maxHealth: number;
  wheelbase: number;
  track: number;
  wheelRadius: number;
  colors: string[];
  label: string;
  isEmergency?: boolean;
  isBoat?: boolean;
}

export const VEHICLE_SPECS: Record<string, VehicleSpec> = {
  sedan: {
    id: 'sedan', name: 'Caligo L4', label: 'Sedan', kind: 'sedan', length: 4.65, width: 1.86, height: 1.42,
    mass: 1400, maxSpeed: 40, accel: 9.6, brake: 22, grip: 8.0, steer: 0.62, maxHealth: 100,
    wheelbase: 2.75, track: 1.56, wheelRadius: 0.34,
    colors: ['#203a52', '#8b9298', '#b9b3a4', '#7a1f24', '#e6e2d8', '#1c1e22', '#3d5a45', '#5b4a7a'],
  },
  muscle: {
    id: 'muscle', name: 'Caligo Ember GT', label: 'Muscle car', kind: 'muscle', length: 4.72, width: 1.94, height: 1.3,
    mass: 1520, maxSpeed: 48, accel: 13.2, brake: 25, grip: 8.6, steer: 0.58, maxHealth: 115,
    wheelbase: 2.82, track: 1.64, wheelRadius: 0.35,
    colors: ['#c4461c', '#111418', '#ece7da', '#1f4b70', '#6b2020', '#d5a021'],
  },
  sports: {
    id: 'sports', name: 'Vesper V12', label: 'Sports car', kind: 'sports', length: 4.56, width: 1.98, height: 1.16,
    mass: 1380, maxSpeed: 56, accel: 15.6, brake: 27, grip: 9.8, steer: 0.56, maxHealth: 105,
    wheelbase: 2.66, track: 1.68, wheelRadius: 0.34,
    colors: ['#b8bcc2', '#a3231d', '#e3b21f', '#16324f', '#e8e8e4', '#202226'],
  },
  suv: {
    id: 'suv', name: 'Northgate Trail', label: 'SUV', kind: 'suv', length: 4.86, width: 2.0, height: 1.82,
    mass: 2000, maxSpeed: 38, accel: 8.8, brake: 21, grip: 7.6, steer: 0.55, maxHealth: 130,
    wheelbase: 2.9, track: 1.68, wheelRadius: 0.39,
    colors: ['#2c3136', '#e8e6e0', '#304c3e', '#6a2a24', '#4b5d73', '#8a7a62'],
  },
  pickup: {
    id: 'pickup', name: 'Foundry 250', label: 'Pickup', kind: 'pickup', length: 5.4, width: 2.05, height: 1.86,
    mass: 2100, maxSpeed: 36, accel: 8.2, brake: 20, grip: 7.2, steer: 0.52, maxHealth: 135,
    wheelbase: 3.3, track: 1.72, wheelRadius: 0.4,
    colors: ['#5a2a22', '#2d3c4e', '#d9d5c8', '#3e4d3a', '#1c1d20', '#b26a2c'],
  },
  van: {
    id: 'van', name: 'Vanta Courier Van', label: 'Van', kind: 'van', length: 5.5, width: 2.05, height: 2.34,
    mass: 2300, maxSpeed: 33, accel: 7.2, brake: 19, grip: 7.0, steer: 0.5, maxHealth: 150,
    wheelbase: 3.3, track: 1.72, wheelRadius: 0.38,
    colors: ['#e6e3da', '#2a6d73', '#353b45', '#c46a22'],
  },
  truck: {
    id: 'truck', name: 'Heavy Box Truck', label: 'Box truck', kind: 'truck', length: 7.2, width: 2.45, height: 3.15,
    mass: 5200, maxSpeed: 26, accel: 5.2, brake: 16, grip: 6.6, steer: 0.45, maxHealth: 220,
    wheelbase: 4.4, track: 2.0, wheelRadius: 0.48,
    colors: ['#d7d4cc', '#6f757c', '#3d586b', '#8a5c32'],
  },
  taxi: {
    id: 'taxi', name: 'Caligo Cab', label: 'Taxi', kind: 'taxi', length: 4.68, width: 1.86, height: 1.46,
    mass: 1420, maxSpeed: 41, accel: 10, brake: 22, grip: 8.0, steer: 0.62, maxHealth: 110,
    wheelbase: 2.75, track: 1.56, wheelRadius: 0.34,
    colors: ['#e7b51d'],
  },
  police: {
    id: 'police', name: 'Caligo PD Interceptor', label: 'Police car', kind: 'police', length: 4.82, width: 1.93, height: 1.5,
    mass: 1650, maxSpeed: 49, accel: 13.8, brake: 26, grip: 9.2, steer: 0.6, maxHealth: 140,
    wheelbase: 2.85, track: 1.62, wheelRadius: 0.35,
    colors: ['#171b20'], isEmergency: true,
  },
  policeSuv: {
    id: 'policeSuv', name: 'Caligo PD Rook', label: 'Police SUV', kind: 'policeSuv', length: 4.95, width: 2.05, height: 1.85,
    mass: 2150, maxSpeed: 43, accel: 11, brake: 23, grip: 8.2, steer: 0.54, maxHealth: 170,
    wheelbase: 3.0, track: 1.7, wheelRadius: 0.4,
    colors: ['#171b20'], isEmergency: true,
  },
  ambulance: {
    id: 'ambulance', name: 'St. Orra Ambulance', label: 'Ambulance', kind: 'ambulance', length: 5.7, width: 2.15, height: 2.55,
    mass: 2600, maxSpeed: 38, accel: 8.2, brake: 21, grip: 7.3, steer: 0.5, maxHealth: 180,
    wheelbase: 3.4, track: 1.8, wheelRadius: 0.4,
    colors: ['#e9e9e4'], isEmergency: true,
  },
  fire: {
    id: 'fire', name: 'Caligo Fire Engine', label: 'Fire truck', kind: 'fire', length: 8.4, width: 2.5, height: 3.3,
    mass: 7000, maxSpeed: 30, accel: 6.2, brake: 18, grip: 6.8, steer: 0.45, maxHealth: 260,
    wheelbase: 5.2, track: 2.06, wheelRadius: 0.52,
    colors: ['#b7221d'], isEmergency: true,
  },
  moto: {
    id: 'moto', name: 'Marrow 650', label: 'Motorcycle', kind: 'moto', length: 2.15, width: 0.82, height: 1.25,
    mass: 230, maxSpeed: 52, accel: 15.5, brake: 24, grip: 7.0, steer: 0.75, maxHealth: 65,
    wheelbase: 1.45, track: 0.2, wheelRadius: 0.31,
    colors: ['#b7291f', '#14171c', '#dad7cd', '#24556e', '#c78c1a'],
  },
  boat: {
    id: 'boat', name: 'Sable Skiff', label: 'Boat', kind: 'boat', length: 6.2, width: 2.45, height: 1.3,
    mass: 900, maxSpeed: 26, accel: 8.5, brake: 10, grip: 3.2, steer: 0.6, maxHealth: 120,
    wheelbase: 3.5, track: 1.8, wheelRadius: 0.3,
    colors: ['#e8e4d8', '#1e5c6a', '#b52d25', '#2f3a45'], isBoat: true,
  },
};

export const TRAFFIC_MIX = ['sedan', 'sedan', 'suv', 'taxi', 'pickup', 'muscle', 'van', 'taxi', 'suv', 'sedan'];
export const PARKED_MIX = ['sedan', 'suv', 'pickup', 'muscle', 'van', 'taxi', 'moto', 'sports'];

export interface WeaponSpec {
  id: string;
  name: string;
  kind: 'melee' | 'gun';
  damage: number;
  pellets?: number;
  range: number;
  rate: number;
  mag?: number;
  ammoMax?: number;
  spread?: number;
  auto?: boolean;
  price?: number;
  ammoPrice?: number;
}

export const WEAPONS: WeaponSpec[] = [
  { id: 'fists', name: 'Fists', kind: 'melee', damage: 20, range: 2.0, rate: 0.42 },
  { id: 'pistol', name: 'P-9 Sidearm', kind: 'gun', damage: 26, range: 58, rate: 0.3, mag: 12, ammoMax: 144, spread: 0.018, auto: false, price: 0, ammoPrice: 36 },
  { id: 'smg', name: 'Vespid SMG', kind: 'gun', damage: 17, range: 50, rate: 0.085, mag: 30, ammoMax: 270, spread: 0.034, auto: true, price: 480, ammoPrice: 64 },
  { id: 'shotgun', name: 'Harbor 12', kind: 'gun', damage: 13, pellets: 7, range: 26, rate: 0.82, mag: 6, ammoMax: 54, spread: 0.075, auto: false, price: 680, ammoPrice: 58 },
];

export const WEAPON_BY_ID: Record<string, WeaponSpec> = Object.fromEntries(WEAPONS.map((w) => [w.id, w]));

// ---------------------------------------------------------------------------
// Saveable settings
// ---------------------------------------------------------------------------

export interface Settings {
  quality: QualityId;
  sensitivity: number;
  invertY: boolean;
  fov: number;
  handedness: 'right' | 'left';
  joystickSize: number;
  uiOpacity: number;
  haptics: boolean;
  musicVolume: number;
  sfxVolume: number;
  showFps: boolean;
  autoSprint: boolean;
}

export const DEFAULT_SETTINGS: Settings = {
  quality: 'high',
  sensitivity: 1.0,
  invertY: false,
  fov: 62,
  handedness: 'right',
  joystickSize: 118,
  uiOpacity: 0.86,
  haptics: true,
  musicVolume: 0.55,
  sfxVolume: 0.8,
  showFps: false,
  autoSprint: false,
};

export const START_TIME_HOURS = 17.9; // golden hour, shortly before sunset
export const DAY_LENGTH_SECONDS = 1440; // 24 real minutes = 24 game hours (1 min/sec)

// All displays are landscape on iPhone.
export const SPAWN = { x: -256, z: 2382, heading: Math.PI };
