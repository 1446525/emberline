// Generated names, dialogue lines, reactions and container loot for generated interiors.
import { hash2 } from '../core/rng';

export type NpcRole = 'resident' | 'office' | 'worker' | 'shopkeeper' | 'thug';
export type ContainerKind = 'fridge' | 'cupboard' | 'safe' | 'dumpster' | 'loot';
export type LootKind = 'food' | 'cash' | 'medkit' | 'ammo';

export interface LootResult {
  kind: LootKind;
  amount: number;
}

export const CONTAINER_RESTOCK_SECONDS = 60;

const FIRST_NAMES = [
  'Mara', 'Dov', 'Tobias', 'Priya', 'Kofi', 'Lena', 'Mateo', 'Sasha', 'Noor', 'Hector',
  'June', 'Omar', 'Tess', 'Ravi', 'Maeve', 'Cruz', 'Ada', 'Yusuf', 'Greta', 'Rosa',
  'Miles', 'Freya', 'Kenji', 'Ines', 'Elias', 'Nadia', 'Hugo', 'Wren', 'Sal', 'Imani',
  'Bram', 'Cleo', 'Dante', 'Esme', 'Felix', 'Gia', 'Hana', 'Ivo', 'Jules', 'Kira',
];

const LAST_NAMES = [
  'Voss', 'Calloway', 'Mercer', 'Okafor', 'Santiago', 'Lindqvist', 'Abernathy', 'Duarte',
  'Kowalski', 'Farrow', 'Bell', 'Marchetti', 'Nwosu', 'Petrov', 'Quinn', 'Reyes', 'Sato',
  'Thorne', 'Underwood', 'Vale', 'Whitlock', 'Yates', 'Zamora', 'Ashby', 'Barlow', 'Crane',
  'Dunmore', 'Ellery', 'Fisk', 'Grove', 'Halloway', 'Ives', 'Jarvis', 'Kessler',
];

export function personName(seed: number, index: number): string {
  const lo = seed & 0xffff, hi = (seed >>> 16) & 0xffff;
  const first = FIRST_NAMES[Math.floor(hash2(lo + index * 37, hi + index * 11, 0x1a2b) * FIRST_NAMES.length) % FIRST_NAMES.length];
  const last = LAST_NAMES[Math.floor(hash2(lo + index * 13, hi + index * 53, 0x2b3c) * LAST_NAMES.length) % LAST_NAMES.length];
  return `${first} ${last}`;
}

const ROLE_LINES: Record<NpcRole, string[]> = {
  resident: [
    "Make yourself at home — just don't touch the thermostat.",
    "Long shift. I'm not moving from this spot.",
    "You picked a fine time to knock.",
    "Lock the door behind you, would you?",
    "There's leftover takeout if you're hungry.",
    "Rent's due and the landlord keeps dropping by.",
    "Quiet night for once. I'll take it.",
    "Mind the rug, it never dries out.",
  ],
  office: [
    "Quarterly numbers aren't going to file themselves.",
    "If the boss asks, I've been at this desk all morning.",
    "Coffee's cold, but the spreadsheet's almost done.",
    "Another day, another stack of paperwork.",
    "Don't touch the monitor — I've got three tabs open.",
    "Deadline's at five. It's always at five.",
    "The copier jammed again. Of course it did.",
    "Take a number and wait for the meeting to end.",
  ],
  worker: [
    "Watch the crates — the pallet jack's got a mind of its own.",
    "Shift doesn't end till the truck's loaded.",
    "Somebody left the loading bay unlocked again.",
    "Mind your back around here, the floor's slick.",
    "I just move boxes. Ask the foreman about anything else.",
    "These racks were full this morning. Now look at them.",
    "Two more pallets and I'm clocking out.",
    "Keep clear of the forklift lane, yeah?",
  ],
  shopkeeper: [
    "Welcome in. Give me a shout if you need something.",
    "Cash only, no tabs — house rules.",
    "You break it, you buy it.",
    "Fresh stock came in this morning, believe it or not.",
    "Take your time looking around.",
    "Best prices on the block, mostly because I set them.",
    "We close when I say we close.",
  ],
  thug: [
    "You're a long way from the sidewalk, friend.",
    "This is our spot. Empty your pockets and leave.",
    "Keep walking and we won't have a problem.",
    "You lost? The den's off-limits.",
    "Boss said no visitors. You're a visitor.",
    "That cache belongs to the crew. Touch it and see.",
  ],
};

const ENTRY_LINES: Record<'home' | 'gang', string[]> = {
  home: [
    "Oh — company. Door's open, I guess.",
    "Hey! Wipe your feet.",
    "Did somebody knock?",
    "Well, come in then. Shut the door.",
    "You picking the lock or just visiting?",
  ],
  gang: [
    "You just walked into the wrong den.",
    "Look who wandered in. Get them!",
    "Wrong door, pal. Drop your cash.",
    "Well, well. A guest with a death wish.",
  ],
};

const BUMP_LINES = [
  "Watch it!", "Excuse me.", "Personal space, friend.", "Hey — careful.", "Oof, easy.",
  "Do you mind?", "Bumping into strangers now?", "Give a guy some room.",
];

const BOSS_BUMP_LINES = [
  "Watch it!", "Back up, pal.", "Touch me again and see what happens.", "You want trouble?",
];

export function npcLines(role: NpcRole, seed: number, index: number, place?: string): string[] {
  const list = ROLE_LINES[role];
  const lo = seed & 0xffff, hi = (seed >>> 16) & 0xffff;
  const a = Math.floor(hash2(lo + index * 17, hi + index * 7, 0x5511) * list.length) % list.length;
  const b = (a + 1 + Math.floor(hash2(lo + index * 31, hi + index * 3, 0x5522) * (list.length - 1))) % list.length;
  const lines = [list[a], list[b]];
  if (role === 'shopkeeper' && place && hash2(lo + 5, hi + index, 0x5533) > 0.5) {
    lines[0] = `Welcome to ${place}. ${lines[0]}`;
  }
  return lines;
}

export function entryLine(kind: 'home' | 'gang', seed: number): string {
  const list = ENTRY_LINES[kind];
  const lo = seed & 0xffff, hi = (seed >>> 16) & 0xffff;
  return list[Math.floor(hash2(lo + 3, hi + 9, 0x6611) * list.length) % list.length];
}

export function bumpLine(role: NpcRole, seed: number, index: number): string {
  const list = role === 'thug' ? BOSS_BUMP_LINES : BUMP_LINES;
  const lo = seed & 0xffff, hi = (seed >>> 16) & 0xffff;
  return list[Math.floor(hash2(lo + index * 29, hi + 7, 0x7722) * list.length) % list.length];
}

export function containerLabel(kind: ContainerKind): string {
  switch (kind) {
    case 'fridge': return 'Fridge';
    case 'cupboard': return 'Cupboard';
    case 'safe': return 'Safe';
    case 'dumpster': return 'Dumpster';
    default: return 'Loot cache';
  }
}

export function isGangDen(seed: number): boolean {
  const lo = seed & 0xffff, hi = (seed >>> 16) & 0xffff;
  return hash2(lo ^ 0x6a6e, hi ^ 0x9c0d, 0x4d3a) < 0.16;
}

export function isSafehouse(seed: number): boolean {
  const lo = seed & 0xffff, hi = (seed >>> 16) & 0xffff;
  return hash2(lo ^ 0x5afe, hi ^ 0x40e5, 0x71b3) < 0.15;
}

export function rollLoot(kind: ContainerKind, seed: number, rollIndex: number): LootResult {
  const lo = (seed + rollIndex * 7919) & 0xffff;
  const hi = ((seed >>> 16) + rollIndex * 104729) & 0xffff;
  const roll = hash2(lo, hi, 0x3a11);
  const amountRoll = hash2(lo + 17, hi + 31, 0x4b22);
  let selected: LootKind;
  if (kind === 'fridge') {
    selected = 'food';
  } else if (kind === 'cupboard') {
    selected = roll < 0.42 ? 'food' : roll < 0.65 ? 'cash' : roll < 0.85 ? 'medkit' : 'ammo';
  } else if (kind === 'safe') {
    selected = roll < 0.55 ? 'cash' : roll < 0.8 ? 'ammo' : 'medkit';
  } else if (kind === 'dumpster') {
    selected = roll < 0.25 ? 'food' : roll < 0.45 ? 'cash' : roll < 0.72 ? 'medkit' : 'ammo';
  } else {
    selected = roll < 0.38 ? 'cash' : roll < 0.68 ? 'ammo' : 'medkit';
  }
  switch (selected) {
    case 'food':
      return { kind: 'food', amount: 14 + Math.floor(amountRoll * 16) };
    case 'cash': {
      const base = kind === 'loot' ? 90 : kind === 'safe' ? 45 : 15;
      const span = kind === 'loot' ? 140 : kind === 'safe' ? 110 : 45;
      return { kind: 'cash', amount: Math.round((base + amountRoll * span) / 5) * 5 };
    }
    case 'medkit':
      return { kind: 'medkit', amount: kind === 'loot' && amountRoll > 0.6 ? 2 : 1 };
    default:
      return { kind: 'ammo', amount: 12 + Math.floor(amountRoll * (kind === 'loot' ? 42 : 24)) };
  }
}
