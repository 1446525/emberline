// Deterministic shop data for ground-floor commercial buildings. The city
// builder, generated shop interiors and the shopkeeper dialogue all resolve the
// same business from a building seed and its district.
import { WEAPON_BY_ID } from '../config';
import { hash2, pick } from '../core/rng';

export type ShopType = 'diner' | 'bar' | 'store' | 'pharmacy' | 'barber' | 'clothing' | 'gunshop' | 'garage';

export const SHOP_TYPES: ShopType[] = ['diner', 'bar', 'store', 'pharmacy', 'barber', 'clothing', 'gunshop', 'garage'];

export const SHOP_TYPE_INFO: Record<ShopType, { label: string; awning: string }> = {
  diner: { label: 'Diner & Cafe', awning: 'awning_red' },
  bar: { label: 'Bar', awning: 'awning_green' },
  store: { label: 'Convenience Store', awning: 'awning_orange' },
  pharmacy: { label: 'Pharmacy', awning: 'awning_teal' },
  barber: { label: 'Barber', awning: 'awning_cream' },
  clothing: { label: 'Clothing Store', awning: 'awning_teal' },
  gunshop: { label: 'Gun Shop', awning: 'awning_green' },
  garage: { label: 'Garage', awning: 'awning_red' },
};

interface ShopBrand { name: string; sub: string; accent: string }

const SHOP_BRANDS: Record<ShopType, ShopBrand[]> = {
  diner: [
    { name: 'Harbor Diner', sub: 'DINER • OPEN LATE', accent: '#ffb347' },
    { name: 'Sunset Café', sub: 'COFFEE • PAN DULCE', accent: '#4bd6c8' },
    { name: 'Marisol Grill', sub: 'PIE • COFFEE • 24H', accent: '#ff7a4a' },
    { name: 'Corner Café', sub: 'BREAKFAST ALL DAY', accent: '#ffd166' },
  ],
  bar: [
    { name: 'Copper Taproom', sub: 'BAR • LIVE MUSIC', accent: '#ffb347' },
    { name: 'The Anchor Bar', sub: 'COLD BEER • HARBOR', accent: '#7bd3ff' },
    { name: 'Ember Lounge', sub: 'COCKTAILS • LATE', accent: '#ff5b9a' },
    { name: 'Dockside Pub', sub: 'TAPROOM • SPIRITS', accent: '#ffcf6b' },
  ],
  store: [
    { name: 'Quick Stop Market', sub: 'GROCERIES • 24H', accent: '#8be09b' },
    { name: 'Marisol Bodega', sub: 'SNACKS • SUPPLIES', accent: '#ffb347' },
    { name: 'Corner Grocery', sub: 'FRESH DAILY', accent: '#7bd3ff' },
    { name: 'Night Owl Mart', sub: 'OPEN ALL NIGHT', accent: '#ffcf6b' },
  ],
  pharmacy: [
    { name: 'Caligo Pharmacy', sub: 'PRESCRIPTIONS • CARE', accent: '#5fe0b5' },
    { name: 'Blue Harbor Rx', sub: 'PHARMACY • FIRST AID', accent: '#7bd3ff' },
    { name: 'Orra Drugs', sub: 'HEALTH • WELLNESS', accent: '#5fe0b5' },
    { name: 'Carewell Pharmacy', sub: 'OPEN 7 DAYS', accent: '#8be09b' },
  ],
  barber: [
    { name: 'Cut & Run Barber', sub: 'BARBER SHOP • WALK-INS', accent: '#ff5b7a' },
    { name: 'Mercer Barber', sub: 'CUTS • SHAVES', accent: '#ffd166' },
    { name: 'Fade Room', sub: 'STYLE • GROOMING', accent: '#4bd6c8' },
    { name: 'Old Town Cuts', sub: 'BARBER • SINCE 1952', accent: '#ffb347' },
  ],
  clothing: [
    { name: 'Thread & Co.', sub: 'CLOTHING • OUTFITTERS', accent: '#ff5b9a' },
    { name: 'Marisol Threads', sub: 'STREETWEAR • TAILORING', accent: '#4bd6c8' },
    { name: 'Harbor Outfitters', sub: 'WORKWEAR • CASUAL', accent: '#ffb347' },
    { name: 'Vesper Tailoring', sub: 'BESPOKE • COLOURS', accent: '#ffd166' },
  ],
  gunshop: [
    { name: 'Ironworks Guns', sub: 'FIREARMS • AMMUNITION', accent: '#ffb347' },
    { name: 'Portside Arms', sub: 'GUNS • AMMO • GEAR', accent: '#ff8a3c' },
    { name: 'Caligo Firearms', sub: 'LICENSED DEALER', accent: '#ffd166' },
    { name: 'Foundry Surplus', sub: 'SURPLUS • AMMO', accent: '#8be09b' },
  ],
  garage: [
    { name: 'Dockside Auto', sub: 'REPAIR • SERVICE', accent: '#4bd6c8' },
    { name: 'Bayline Garage', sub: 'AUTO REPAIR • TOWING', accent: '#7bd3ff' },
    { name: 'Foundry Motors', sub: 'MECHANIC • BODY WORK', accent: '#ffb347' },
    { name: 'Vesper Service', sub: 'AUTO CARE • PARTS', accent: '#ffd166' },
  ],
};

const SHOPKEEPER_NAMES = [
  'Mara', 'Dov', 'Ines', 'Tobias', 'Priya', 'Kofi', 'Lena', 'Mateo',
  'Sasha', 'Noor', 'Hector', 'June', 'Omar', 'Tess', 'Ravi', 'Maeve',
  'Cruz', 'Ada', 'Yusuf', 'Greta', 'Rosa', 'Miles', 'Freya', 'Kenji',
];

const DEFAULT_WEIGHTS: Record<ShopType, number> = {
  diner: 16, bar: 12, store: 14, pharmacy: 12, barber: 10, clothing: 12, gunshop: 8, garage: 10,
};

// District skews: every type stays possible, but the mix reflects the area.
const DISTRICT_WEIGHTS: Record<string, Partial<Record<ShopType, number>>> = {
  downtown: { clothing: 20, barber: 14, diner: 16, bar: 14, pharmacy: 12, store: 8, gunshop: 6, garage: 6 },
  midtown: { clothing: 18, barber: 12, diner: 18, bar: 16, pharmacy: 14, store: 9, gunshop: 6, garage: 7 },
  marisol: { diner: 24, store: 20, bar: 14, pharmacy: 14, barber: 12, clothing: 12, garage: 10, gunshop: 6 },
  harbor: { bar: 24, diner: 18, store: 14, garage: 12, gunshop: 12, pharmacy: 8, clothing: 6, barber: 6 },
  foundry: { garage: 22, bar: 20, gunshop: 18, diner: 14, store: 10, pharmacy: 6, barber: 4, clothing: 4 },
  vesper: { diner: 20, clothing: 18, pharmacy: 14, barber: 12, bar: 12, store: 10, garage: 8, gunshop: 4 },
  northgate: { store: 22, pharmacy: 16, diner: 18, barber: 12, garage: 10, clothing: 8, bar: 8, gunshop: 4 },
  heights: { diner: 20, store: 18, pharmacy: 16, clothing: 14, barber: 10, bar: 8, garage: 8, gunshop: 4 },
  cinder: { diner: 24, bar: 22, store: 12, clothing: 12, barber: 8, gunshop: 8, garage: 8, pharmacy: 4 },
  oldtown: { diner: 20, bar: 22, clothing: 16, barber: 14, pharmacy: 10, store: 8, gunshop: 4, garage: 4 },
  larkfield: { diner: 22, pharmacy: 22, store: 14, barber: 10, clothing: 10, bar: 8, garage: 6, gunshop: 4 },
};

export const SHOP_GREETINGS: Record<ShopType, string> = {
  diner: "Sit anywhere. Kitchen's hot — what'll it be?",
  bar: "First round or last call? Drinks are cold.",
  store: "Shelves are stocked. Grab what you need.",
  pharmacy: "Health comes first. We have medkits and body armor.",
  barber: "Take a seat. Haircut, hat, or just passing through?",
  clothing: "Looking for a new look? Pick an outfit colour.",
  gunshop: "Cash first, questions never. What are you carrying today?",
  garage: "Bring a damaged car around and I'll sort it out.",
};

export type ShopEffect =
  | { kind: 'health'; amount: number }
  | { kind: 'drink'; health: number }
  | { kind: 'medkit' }
  | { kind: 'armor'; amount: number }
  | { kind: 'weapon'; weaponId: string }
  | { kind: 'ammo' }
  | { kind: 'hairstyle'; style: string }
  | { kind: 'hat'; hat: string }
  | { kind: 'outfit'; outfit: string; jacket: string; accent: string; pants: string }
  | { kind: 'repair' };

export interface ShopItemDef {
  id: string;
  label: string;
  price: number;
  /** Units in stock; -1 means an unlimited service. */
  stock: number;
  note: string;
  effect: ShopEffect;
}

export const OUTFIT_COLORS: Record<string, { jacket: string; accent: string; pants: string }> = {
  original: { jacket: 'fabric_dark', accent: 'fabric_orange', pants: 'fabric_blue' },
  ember: { jacket: 'fabric_orange', accent: 'fabric_dark', pants: 'fabric_dark' },
  teal: { jacket: 'fabric_teal', accent: 'fabric_white', pants: 'fabric_blue' },
  ivory: { jacket: 'fabric_white', accent: 'fabric_teal', pants: 'fabric_khaki' },
  black: { jacket: 'fabric_black', accent: 'fabric_grey', pants: 'fabric_dark' },
  red: { jacket: 'fabric_red', accent: 'fabric_orange', pants: 'fabric_black' },
};

const SMG_PRICE = WEAPON_BY_ID.smg?.price ?? 480;
const SHOTGUN_PRICE = WEAPON_BY_ID.shotgun?.price ?? 680;

const SHOP_ITEMS: Record<ShopType, ShopItemDef[]> = {
  diner: [
    { id: 'pie', label: 'Coffee & pie', price: 12, stock: 4, note: 'Restores 25 health', effect: { kind: 'health', amount: 25 } },
    { id: 'plate', label: 'Hot plate', price: 25, stock: 3, note: 'Restores 50 health', effect: { kind: 'health', amount: 50 } },
    { id: 'feast', label: 'House feast', price: 42, stock: 2, note: 'Restores full health', effect: { kind: 'health', amount: 100 } },
  ],
  bar: [
    { id: 'draft', label: 'Draft beer', price: 8, stock: 4, note: 'Restores 10 health · full stamina', effect: { kind: 'drink', health: 10 } },
    { id: 'cocktail', label: 'House cocktail', price: 16, stock: 3, note: 'Restores 20 health · full stamina', effect: { kind: 'drink', health: 20 } },
    { id: 'water', label: 'Bottled water', price: 4, stock: 5, note: 'Restores 5 health · full stamina', effect: { kind: 'drink', health: 5 } },
  ],
  store: [
    { id: 'snack', label: 'Snack pack', price: 6, stock: 5, note: 'Restores 15 health', effect: { kind: 'health', amount: 15 } },
    { id: 'energy', label: 'Energy drink', price: 8, stock: 4, note: 'Restores 10 health · full stamina', effect: { kind: 'drink', health: 10 } },
    { id: 'medkit', label: 'Medkit', price: 50, stock: 2, note: 'Carry a medkit', effect: { kind: 'medkit' } },
    { id: 'armor', label: 'Kevlar vest', price: 140, stock: 1, note: 'Adds 100 body armor', effect: { kind: 'armor', amount: 100 } },
  ],
  pharmacy: [
    { id: 'snack', label: 'Trail mix', price: 7, stock: 5, note: 'Restores 20 health', effect: { kind: 'health', amount: 20 } },
    { id: 'tonic', label: 'Vitamin tonic', price: 10, stock: 4, note: 'Restores 15 health · full stamina', effect: { kind: 'drink', health: 15 } },
    { id: 'medkit', label: 'Medkit', price: 45, stock: 3, note: 'Carry a medkit', effect: { kind: 'medkit' } },
    { id: 'armor', label: 'Body armor', price: 130, stock: 1, note: 'Adds 100 body armor', effect: { kind: 'armor', amount: 100 } },
  ],
  barber: [
    { id: 'hair_short', label: 'Short cut', price: 20, stock: -1, note: 'Short hairstyle', effect: { kind: 'hairstyle', style: 'short' } },
    { id: 'hair_long', label: 'Long style', price: 35, stock: -1, note: 'Long hairstyle', effect: { kind: 'hairstyle', style: 'long' } },
    { id: 'hair_bun', label: 'Top bun', price: 30, stock: -1, note: 'Bun hairstyle', effect: { kind: 'hairstyle', style: 'bun' } },
    { id: 'hair_mohawk', label: 'Crest cut', price: 40, stock: -1, note: 'Mohawk hairstyle', effect: { kind: 'hairstyle', style: 'mohawk' } },
    { id: 'hair_buzz', label: 'Buzz cut', price: 15, stock: -1, note: 'Buzz cut', effect: { kind: 'hairstyle', style: 'buzz' } },
    { id: 'hair_bald', label: 'Clean shave', price: 15, stock: -1, note: 'Bald', effect: { kind: 'hairstyle', style: 'bald' } },
    { id: 'hat_cap', label: 'Caligo cap', price: 45, stock: -1, note: 'Dark cap', effect: { kind: 'hat', hat: 'fabric_dark' } },
    { id: 'hat_beanie', label: 'Harbor beanie', price: 40, stock: -1, note: 'Red beanie', effect: { kind: 'hat', hat: 'fabric_red' } },
    { id: 'hat_bucket', label: 'Khaki hat', price: 50, stock: -1, note: 'Khaki bucket hat', effect: { kind: 'hat', hat: 'fabric_khaki' } },
    { id: 'hat_off', label: 'No hat', price: 0, stock: -1, note: 'Remove hat', effect: { kind: 'hat', hat: '' } },
  ],
  clothing: [
    { id: 'outfit_original', label: "Rhea's field jacket", price: 60, stock: -1, note: 'Charcoal & ember outfit', effect: { kind: 'outfit', outfit: 'original', ...OUTFIT_COLORS.original } },
    { id: 'outfit_ember', label: 'Ember orange', price: 120, stock: -1, note: 'Orange & charcoal outfit', effect: { kind: 'outfit', outfit: 'ember', ...OUTFIT_COLORS.ember } },
    { id: 'outfit_teal', label: 'Harbor teal', price: 110, stock: -1, note: 'Teal & denim outfit', effect: { kind: 'outfit', outfit: 'teal', ...OUTFIT_COLORS.teal } },
    { id: 'outfit_ivory', label: 'Ivory set', price: 130, stock: -1, note: 'White & khaki outfit', effect: { kind: 'outfit', outfit: 'ivory', ...OUTFIT_COLORS.ivory } },
    { id: 'outfit_black', label: 'Midnight black', price: 100, stock: -1, note: 'Black & grey outfit', effect: { kind: 'outfit', outfit: 'black', ...OUTFIT_COLORS.black } },
    { id: 'outfit_red', label: 'Vesper red', price: 140, stock: -1, note: 'Red & black outfit', effect: { kind: 'outfit', outfit: 'red', ...OUTFIT_COLORS.red } },
  ],
  gunshop: [
    { id: 'smg', label: 'Vespid SMG', price: SMG_PRICE, stock: 1, note: 'Automatic weapon', effect: { kind: 'weapon', weaponId: 'smg' } },
    { id: 'shotgun', label: 'Harbor 12 Shotgun', price: SHOTGUN_PRICE, stock: 1, note: 'Pump shotgun', effect: { kind: 'weapon', weaponId: 'shotgun' } },
    { id: 'ammo', label: 'Ammo box', price: 60, stock: 3, note: 'Refills ammo for owned guns', effect: { kind: 'ammo' } },
  ],
  garage: [
    { id: 'repair', label: 'Repair nearest vehicle', price: 100, stock: -1, note: 'Restores vehicle health', effect: { kind: 'repair' } },
  ],
};

export function shopItems(type: ShopType): readonly ShopItemDef[] {
  return SHOP_ITEMS[type];
}

/** Stable 32-bit seed for a building footprint and street-facing side. */
export function buildingSeed(x: number, z: number, w: number, d: number, front: number): number {
  let h = 0x811c9dc5;
  const mix = (v: number): void => {
    h ^= v & 0xffffffff;
    h = Math.imul(h, 0x01000193);
    h ^= h >>> 15;
  };
  mix(Math.round(x * 10));
  mix(Math.round(z * 10));
  mix(Math.round(w * 10));
  mix(Math.round(d * 10));
  mix(front + 17);
  h = Math.imul(h ^ (h >>> 16), 0x85ebca6b);
  h = Math.imul(h ^ (h >>> 13), 0xc2b2ae35);
  return (h ^ (h >>> 16)) >>> 0;
}

/** Pick the shop type from the building seed, weighted by its district. */
export function chooseShopType(seed: number, district: string): ShopType {
  const lo = seed & 0xffff;
  const hi = (seed >>> 16) & 0xffff;
  const roll = hash2(lo ^ 0x5bd1, hi ^ 0x9e37, 0x51a7);
  const weights: Record<ShopType, number> = { ...DEFAULT_WEIGHTS };
  const overrides = DISTRICT_WEIGHTS[district];
  if (overrides) {
    for (const t of SHOP_TYPES) {
      const v = overrides[t];
      if (typeof v === 'number') weights[t] = v;
    }
  }
  let total = 0;
  for (const t of SHOP_TYPES) total += weights[t];
  let acc = roll * total;
  for (const t of SHOP_TYPES) {
    acc -= weights[t];
    if (acc < 0) return t;
  }
  return 'store';
}

export interface ShopSite {
  id: string;
  type: ShopType;
  name: string;
  signText: string;
  sub: string;
  accent: string;
  awning: string;
  seed: number;
  district: string;
  keeperName: string;
  buildingX: number;
  buildingZ: number;
  buildingW: number;
  buildingD: number;
  doorX: number;
  doorZ: number;
  doorNX: number;
  doorNZ: number;
  exitX: number;
  exitZ: number;
}

function frontPoint(front: number, x: number, z: number, w: number, d: number): { px: number; pz: number; nx: number; nz: number } {
  switch (front) {
    case 0: return { px: x, pz: z - d / 2, nx: 0, nz: -1 };
    case 1: return { px: x, pz: z + d / 2, nx: 0, nz: 1 };
    case 2: return { px: x - w / 2, pz: z, nx: -1, nz: 0 };
    default: return { px: x + w / 2, pz: z, nx: 1, nz: 0 };
  }
}

export function makeShopSite(seed: number, district: string, x: number, z: number, w: number, d: number, front: number): ShopSite {
  const type = chooseShopType(seed, district);
  const list = SHOP_BRANDS[type];
  const brand = pick(list, hash2(seed & 0xffff, (seed >>> 16) & 0xffff, 0x6b71));
  const fp = frontPoint(front, x, z, w, d);
  const keeperName = pick(SHOPKEEPER_NAMES, hash2(seed & 0xffff, (seed >>> 16) & 0xffff, 0x7a11));
  return {
    id: `shop_${seed.toString(36)}`,
    type,
    name: brand.name,
    signText: brand.name.toUpperCase(),
    sub: brand.sub,
    accent: brand.accent,
    awning: SHOP_TYPE_INFO[type].awning,
    seed,
    district,
    keeperName,
    buildingX: x,
    buildingZ: z,
    buildingW: w,
    buildingD: d,
    doorX: fp.px,
    doorZ: fp.pz,
    doorNX: fp.nx,
    doorNZ: fp.nz,
    exitX: fp.px + fp.nx * 2.2,
    exitZ: fp.pz + fp.nz * 2.2,
  };
}
