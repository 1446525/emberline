// Original story campaign and side activities set in Port Caligo.
import { blockBounds, POI } from '../world/layout';
import { clamp } from '../core/rng';
import type { Ped } from './pedestrians';
import type { VehicleEntity } from './vehiclePhysics';

export interface MissionMarker { x: number; z: number; radius: number; label: string }

export interface MissionCtx {
  px: number; py: number; pz: number; heading: number;
  inVehicle: VehicleEntity | null;
  insideInterior: boolean;
  alive: boolean;
  spawnVehicle(specId: string, x: number, z: number, heading: number, label: string): VehicleEntity;
  spawnThug(x: number, z: number, look?: 'thug' | 'vane', maxHealth?: number): Ped;
  releaseVehicle(v: VehicleEntity | null, remove?: boolean): void;
  removePed(p: Ped | null): void;
  cash(amount: number): void;
  toast(text: string, kind?: 'info' | 'success' | 'warn' | 'fail' | 'gold', dur?: number): void;
  subtitle(speaker: string, text: string, dur?: number): void;
  sound(kind: 'start' | 'pass' | 'fail' | 'cash'): void;
  heat(stars: number, x: number, z: number): void;
  clearHeat(): void;
  completeMission(def: MissionDef, reward: number): void;
  failMission(reason: string): void;
}

export interface MissionDef {
  id: string;
  kind: 'story' | 'side';
  title: string;
  blurb: string;
  reward: number;
  startX: number; startZ: number; startRadius: number;
  prompt: string;
  requires?: string;
  chapter?: string;
}

const REPEATABLE_IDS = new Set(['embercircuit', 'stadiumsprint', 'marketrun']);

// Cinder Park Stadium: a 100 m sprint lane across the north plaza between the floodlight masts.
const STADIUM_BLOCK = blockBounds(39, 37);
const STADIUM_LOT_W = STADIUM_BLOCK.lotMaxX - STADIUM_BLOCK.lotMinX;
const STADIUM_SPRINT_START = { x: STADIUM_BLOCK.lotMinX + 15, z: STADIUM_BLOCK.lotMinZ + 8 };
const STADIUM_SPRINT_CHECKPOINTS: Array<{ x: number; z: number }> = [0.25, 0.5, 0.75, 1].map((t) => ({
  x: STADIUM_SPRINT_START.x + (STADIUM_LOT_W - 30) * t,
  z: STADIUM_SPRINT_START.z,
}));

// Old Quarter market square and its three neighbouring stall corners.
const MARKET_BLOCK = blockBounds(28, 7);
const MARKET_LOT_D = MARKET_BLOCK.lotMaxZ - MARKET_BLOCK.lotMinZ;
const MARKET_START = { x: MARKET_BLOCK.cx, z: MARKET_BLOCK.cz + MARKET_LOT_D * 0.22 };
function marketDropPoint(i: number, j: number): { x: number; z: number } {
  const b = blockBounds(i, j);
  const x = Math.abs(b.minX + 2.5 - MARKET_START.x) < Math.abs(b.maxX - 2.5 - MARKET_START.x) ? b.minX + 2.5 : b.maxX - 2.5;
  const z = Math.abs(b.minZ + 2.5 - MARKET_START.z) < Math.abs(b.maxZ - 2.5 - MARKET_START.z) ? b.minZ + 2.5 : b.maxZ - 2.5;
  return { x, z };
}
const MARKET_DROPS: Array<{ x: number; z: number }> = [
  marketDropPoint(27, 7),
  marketDropPoint(28, 8),
  marketDropPoint(29, 7),
];

export const MISSION_DEFS: MissionDef[] = [
  {
    id: 'homecoming', kind: 'story', chapter: 'Chapter 1', title: 'Homecoming', reward: 300,
    blurb: 'Jonah has a lead on who set you up. Take the long way to Pier 4 and see who is waiting.',
    startX: POI.dinerDoor.exitX, startZ: POI.dinerDoor.exitZ + 1.5, startRadius: 4.2, prompt: 'Talk to Jonah inside',
  },
  {
    id: 'hotcargo', kind: 'story', chapter: 'Chapter 2', title: 'Hot Cargo', reward: 500,
    blurb: 'Vanta Logistics left a courier van unattended in the Foundry yard. Bex knows a buyer.',
    startX: POI.vantaYard.x, startZ: POI.vantaYard.z, startRadius: 9, prompt: 'Start Hot Cargo',
    requires: 'homecoming',
  },
  {
    id: 'ledger', kind: 'story', chapter: 'Chapter 3', title: 'The Ledger', reward: 650,
    blurb: 'Vanta keeps two sets of books. The real one sits in the yard office. Bex wants it.',
    startX: POI.garageDoor.exitX, startZ: POI.garageDoor.exitZ + 1.2, startRadius: 4.5, prompt: 'Talk to Bex at Calloway Auto',
    requires: 'hotcargo',
  },
  {
    id: 'undertow', kind: 'story', chapter: 'Chapter 4', title: 'Undertow', reward: 800,
    blurb: 'A barge is dumping Vanta records into Caligo Bay tonight. Jonah has a boat ready at Pier 5.',
    startX: POI.dinerDoor.exitX, startZ: POI.dinerDoor.exitZ + 1.5, startRadius: 4.2, prompt: 'Talk to Jonah inside',
    requires: 'ledger',
  },
  {
    id: 'rustwater', kind: 'story', chapter: 'Chapter 5', title: 'Rustwater Run', reward: 950,
    blurb: "Mama Sol has a sealed crate that must reach the Old Refinery before the night shift ends.",
    startX: POI.rustwaterDinerDoor.exitX, startZ: POI.rustwaterDinerDoor.exitZ + 1.5, startRadius: 4.5, prompt: 'Talk to Mama Sol inside',
    requires: 'undertow',
  },
  {
    id: 'emberline', kind: 'story', chapter: 'Finale', title: 'Emberline', reward: 1500,
    blurb: 'With the ledger and the crate, Detective Hale can move on Ronan Vane. Meet her team at the refinery.',
    startX: POI.precinctDoor.exitX, startZ: POI.precinctDoor.exitZ + 1.2, startRadius: 4.5, prompt: 'Talk to Detective Hale inside',
    requires: 'rustwater',
  },
  {
    id: 'embercircuit', kind: 'side', title: 'Ember Circuit', reward: 420,
    blurb: 'Two laps through Little Marisol against the clock. Bring a fast car.',
    startX: 40, startZ: 2900, startRadius: 7, prompt: 'Start Ember Circuit',
  },
  {
    id: 'courier', kind: 'side', title: 'Diner Courier', reward: 280,
    blurb: "Sol's hot order is getting cold. Run it from Rustwater to the Harborlight Diner.",
    startX: POI.rustwaterDinerDoor.exitX, startZ: POI.rustwaterDinerDoor.exitZ + 1.5, startRadius: 4.5, prompt: 'Take the courier order',
  },
  {
    id: 'bounty', kind: 'side', title: 'Docklands Bounty', reward: 350,
    blurb: 'A Vanta crew is shaking down dock workers at the Harbor Avenue crossing. The precinct pays cash.',
    startX: POI.precinctDoor.exitX, startZ: POI.precinctDoor.exitZ + 1.2, startRadius: 4.5, prompt: 'Take the bounty',
  },
  {
    id: 'stadiumsprint', kind: 'side', title: 'Stadium Sprint', reward: 320,
    blurb: 'Cinder Park Stadium runs an open sprint across the north plaza. On foot, through every gate, against the clock.',
    startX: STADIUM_SPRINT_START.x, startZ: STADIUM_SPRINT_START.z, startRadius: 6.5, prompt: 'Start Stadium Sprint (foot time trial)',
  },
  {
    id: 'marketrun', kind: 'side', title: 'Market Run', reward: 450,
    blurb: 'Old Quarter market orders are piling up. Carry three crates from the market square out to neighbouring stalls.',
    startX: MARKET_START.x, startZ: MARKET_START.z, startRadius: 6, prompt: 'Start Old Quarter Market Run',
  },
];

export const MISSION_BY_ID: Record<string, MissionDef> = Object.fromEntries(MISSION_DEFS.map((m) => [m.id, m]));

const RACE_CHECKPOINTS: Array<[number, number]> = [
  [40, 2900], [-312, 2900], [-312, 2548], [40, 2548],
  [40, 2900], [-312, 2900], [-312, 2548], [40, 2548],
];

export interface ActiveMission {
  def: MissionDef;
  stage: number;
  objective: string;
  marker: MissionMarker | null;
  timer: number;
  limit: number;
  data: Record<string, unknown>;
  vehicles: VehicleEntity[];
  peds: Ped[];
  time: number;
}

export class MissionSystem {
  active: ActiveMission | null = null;
  completed = new Set<string>();
  flags: Record<string, boolean> = {};
  bestRace = 0;
  bestStadium = 0;
  bestMarket = 0;

  isAvailable(def: MissionDef): boolean {
    if (this.active) return false;
    if (REPEATABLE_IDS.has(def.id)) return true;
    if (this.completed.has(def.id)) return false;
    if (def.requires && !this.completed.has(def.requires)) return false;
    return true;
  }

  available(): MissionDef[] {
    return MISSION_DEFS.filter((d) => this.isAvailable(d));
  }

  /** Find an available mission start near a point. */
  startNear(x: number, z: number, extra = 2.5): MissionDef | null {
    let best: MissionDef | null = null;
    let bd = Infinity;
    for (const d of MISSION_DEFS) {
      if (!this.isAvailable(d)) continue;
      const dist = Math.hypot(d.startX - x, d.startZ - z);
      if (dist <= d.startRadius + extra && dist < bd) { bd = dist; best = d; }
    }
    return best;
  }

  start(id: string, ctx: MissionCtx): boolean {
    const def = MISSION_BY_ID[id];
    if (!def || this.active) return false;
    if (!REPEATABLE_IDS.has(def.id) && !this.isAvailable(def)) return false;
    const m: ActiveMission = { def, stage: 0, objective: '', marker: null, timer: 0, limit: 0, data: {}, vehicles: [], peds: [], time: 0 };
    this.active = m;
    ctx.sound('start');
    ctx.toast(`${def.chapter ? def.chapter + ' · ' : ''}${def.title}`, 'gold', 2.6);
    ctx.subtitle(def.chapter ?? def.kind.toUpperCase(), def.blurb, 5.5);
    switch (id) {
      case 'homecoming':
        m.objective = 'Drive to Pier 4 on the Harbor waterfront';
        m.marker = { x: POI.pier4.x, z: POI.pier4.z, radius: 18, label: 'Pier 4' };
        m.limit = 175; m.timer = m.limit;
        break;
      case 'hotcargo': {
        const van = ctx.spawnVehicle('van', POI.courierVan.x, POI.courierVan.z, POI.courierVan.heading, 'Vanta Courier Van');
        m.vehicles.push(van);
        m.data.vanId = van.id;
        m.objective = 'Steal the Vanta courier van from the Foundry yard';
        m.marker = { x: van.x, z: van.z, radius: 6, label: 'Courier Van' };
        break;
      }
      case 'ledger':
        m.objective = 'Go to the Vanta Logistics yard in Foundry Row';
        m.marker = { x: POI.vantaYard.x, z: POI.vantaYard.z, radius: 12, label: 'Vanta Yard' };
        m.data.spawned = false;
        break;
      case 'undertow': {
        const boat = ctx.spawnVehicle('boat', POI.harborBoatStart.x, POI.harborBoatStart.z, POI.harborBoatStart.heading, 'Sable Skiff');
        m.vehicles.push(boat);
        m.data.boatId = boat.id;
        m.objective = 'Board the skiff at Pier 5';
        m.marker = { x: boat.x, z: boat.z, radius: 8, label: 'Skiff' };
        break;
      }
      case 'rustwater': {
        const truck = ctx.spawnVehicle('pickup', 3360, 1365, Math.PI / 2, "Sol's Pickup");
        m.vehicles.push(truck);
        m.data.truckId = truck.id;
        m.objective = "Take Sol's pickup parked outside the diner";
        m.marker = { x: truck.x, z: truck.z, radius: 6, label: "Sol's Pickup" };
        break;
      }
      case 'emberline':
        m.objective = "Meet Hale's team at the Old Refinery";
        m.marker = { x: POI.refineryDrop.x, z: POI.refineryDrop.z, radius: 16, label: 'Old Refinery' };
        m.data.spawned = false;
        break;
      case 'embercircuit':
        m.objective = 'Checkpoint 1 / 8 — get in a vehicle';
        m.marker = { x: RACE_CHECKPOINTS[0][0], z: RACE_CHECKPOINTS[0][1], radius: 20, label: 'Checkpoint 1' };
        m.data.cp = 0;
        m.limit = 150; m.timer = m.limit;
        break;
      case 'courier':
        m.objective = 'Deliver the hot order to the Harborlight Diner';
        m.marker = { x: POI.dinerDoor.exitX, z: POI.dinerDoor.exitZ + 1.0, radius: 14, label: 'Harborlight Diner' };
        m.limit = 360; m.timer = m.limit;
        break;
      case 'bounty': {
        for (const [tx, tz] of [[-6220, 5538], [-6190, 5546], [-6176, 5532]]) {
          const p = ctx.spawnThug(tx, tz);
          m.peds.push(p);
        }
        m.objective = 'Take down the Docklands crew (0 / 3)';
        m.marker = { x: -6200, z: 5540, radius: 16, label: 'Docklands Crew' };
        break;
      }
      case 'stadiumsprint': {
        m.objective = `Sprint to gate 1 / ${STADIUM_SPRINT_CHECKPOINTS.length} — on foot`;
        m.marker = { x: STADIUM_SPRINT_CHECKPOINTS[0].x, z: STADIUM_SPRINT_CHECKPOINTS[0].z, radius: 7, label: 'Sprint Gate 1' };
        m.data.cp = 0;
        m.limit = 45; m.timer = m.limit;
        break;
      }
      case 'marketrun': {
        m.objective = `Deliver the market crate to stall 1 / ${MARKET_DROPS.length}`;
        m.marker = { x: MARKET_DROPS[0].x, z: MARKET_DROPS[0].z, radius: 8, label: 'Market Delivery 1' };
        m.data.cp = 0;
        m.limit = 150; m.timer = m.limit;
        break;
      }
    }
    return true;
  }

  /** Force a failure (e.g. wasted / busted). */
  abort(ctx: MissionCtx, reason = 'Mission failed.'): void {
    const m = this.active;
    if (!m) return;
    this.cleanup(m, ctx, true);
    this.active = null;
    ctx.sound('fail');
    ctx.failMission(reason);
  }

  private cleanup(m: ActiveMission, ctx: MissionCtx, removeVehicles: boolean): void {
    for (const p of m.peds) ctx.removePed(p);
    m.peds.length = 0;
    for (const v of m.vehicles) ctx.releaseVehicle(v, removeVehicles);
    m.vehicles.length = 0;
  }

  private succeed(m: ActiveMission, ctx: MissionCtx): void {
    const def = m.def;
    const reward = def.reward;
    for (const p of m.peds) ctx.removePed(p);
    m.peds.length = 0;
    for (const v of m.vehicles) ctx.releaseVehicle(v, false);
    m.vehicles.length = 0;
    if (def.id === 'embercircuit') {
      const t = m.time;
      if (!this.bestRace || t < this.bestRace) this.bestRace = t;
      this.flags.raceBest = true;
    } else if (def.id === 'stadiumsprint') {
      const t = m.time;
      if (!this.bestStadium || t < this.bestStadium) this.bestStadium = t;
      this.flags.stadiumBest = true;
    } else if (def.id === 'marketrun') {
      const t = m.time;
      if (!this.bestMarket || t < this.bestMarket) this.bestMarket = t;
      this.flags.marketBest = true;
    } else {
      this.completed.add(def.id);
    }
    this.active = null;
    ctx.clearHeat();
    ctx.sound('pass');
    ctx.cash(reward);
    ctx.completeMission(def, reward);
  }

  private fail(m: ActiveMission, ctx: MissionCtx, reason: string): void {
    this.cleanup(m, ctx, true);
    this.active = null;
    ctx.sound('fail');
    ctx.failMission(reason);
  }

  update(dt: number, ctx: MissionCtx): void {
    const m = this.active;
    if (!m) return;
    if (!ctx.alive) { this.abort(ctx, 'You were taken out.'); return; }
    m.time += dt;
    if (m.limit > 0) {
      m.timer -= dt;
      if (m.timer <= 0) {
        this.fail(m, ctx, m.def.id === 'embercircuit' ? "Time's up. The circuit closed without you." : 'Too much time passed.');
        return;
      }
    }
    const dist = (x: number, z: number) => Math.hypot(ctx.px - x, ctx.pz - z);
    switch (m.def.id) {
      case 'homecoming': {
        if (dist(POI.pier4.x, POI.pier4.z) < 18) this.succeed(m, ctx);
        break;
      }
      case 'hotcargo': {
        const van = m.vehicles[0];
        if (!van || van.dead || van.submerged) { this.fail(m, ctx, 'The courier van was wrecked.'); break; }
        if (m.stage === 0) {
          m.marker = { x: van.x, z: van.z, radius: 6, label: 'Courier Van' };
          if (ctx.inVehicle === van) {
            m.stage = 1;
            m.limit = 360; m.timer = m.limit;
            m.objective = 'Deliver the van to Calloway Auto';
            ctx.subtitle('Bex', "Vanta will report that van stolen. Keep it in one piece and get it to my bay.", 4.5);
            ctx.toast('Vanta Logistics has called it in', 'warn');
            ctx.heat(2, ctx.px, ctx.pz);
          }
        } else {
          const inVan = ctx.inVehicle === van;
          m.marker = inVan ? { x: POI.garageService.x, z: POI.garageService.z, radius: 15, label: 'Calloway Auto' } : { x: van.x, z: van.z, radius: 6, label: 'Courier Van' };
          m.objective = inVan ? 'Deliver the van to Calloway Auto' : 'Get back in the courier van';
          const dVan = Math.hypot(van.x - POI.garageService.x, van.z - POI.garageService.z);
          if (dVan < 18 && dist(POI.garageService.x, POI.garageService.z) < 24) this.succeed(m, ctx);
        }
        break;
      }
      case 'ledger': {
        const yard = POI.vantaYard;
        if (m.stage === 0) {
          if (dist(yard.x, yard.z) < 46 && !m.data.spawned) {
            m.data.spawned = true;
            const spots: Array<[number, number]> = [[-6452, 4304], [-6440, 4314], [-6395, 4300], [-6380, 4315]];
            for (const [sx, sz] of spots) { const p = ctx.spawnThug(sx, sz); m.peds.push(p); }
            m.stage = 1;
            ctx.subtitle('Vanta Crew', 'Wrong yard, Calloway.', 2.6);
          }
          if (dist(yard.x, yard.z) < 12) m.objective = 'Deal with the Vanta crew at the yard office';
        } else if (m.stage === 1) {
          const alive = m.peds.filter((p) => !p.dead).length;
          const total = m.peds.length;
          m.objective = `Take down the Vanta crew (${total - alive} / ${total})`;
          m.marker = { x: yard.x, z: yard.z, radius: 10, label: 'Vanta Yard' };
          if (alive === 0) {
            m.stage = 2;
            m.objective = "Grab Vanta's ledger from the yard office";
            m.marker = { x: -6432, z: 4304, radius: 5, label: 'Ledger' };
          }
        } else if (m.stage === 2) {
          if (dist(-6432, 4304) < 5.5) {
            m.stage = 3;
            ctx.toast("Vanta's ledger secured", 'success');
            ctx.sound('cash');
            ctx.subtitle('Rhea', "Two sets of books. Let's see which one the tax office likes.", 3.6);
            m.objective = 'Bring the ledger to Calloway Auto';
            m.marker = { x: POI.garageService.x, z: POI.garageService.z, radius: 14, label: 'Calloway Auto' };
          }
        } else if (m.stage === 3) {
          if (dist(POI.garageService.x, POI.garageService.z) < 16) this.succeed(m, ctx);
        }
        break;
      }
      case 'undertow': {
        const boat = m.vehicles[0];
        if (!boat || boat.dead) { this.fail(m, ctx, 'The skiff was destroyed.'); break; }
        if (m.stage === 0) {
          m.marker = { x: boat.x, z: boat.z, radius: 8, label: 'Skiff' };
          if (ctx.inVehicle === boat) {
            m.stage = 1;
            m.limit = 95; m.timer = m.limit;
            m.objective = 'Reach the dumping barge in Caligo Bay';
            m.marker = { x: POI.harborBarge.x, z: POI.harborBarge.z, radius: 17, label: 'Barge' };
            ctx.subtitle('Jonah', "Barge is moored east of the piers. Get close, take a look, and get back.", 4.2);
          }
        } else if (m.stage === 1) {
          m.marker = { x: POI.harborBarge.x, z: POI.harborBarge.z, radius: 17, label: 'Barge' };
          if (Math.hypot(boat.x - POI.harborBarge.x, boat.z - POI.harborBarge.z) < 17) {
            m.stage = 2;
            m.limit = 85; m.timer = m.limit;
            m.objective = 'Bring the skiff back to Pier 5';
            m.marker = { x: POI.harborBoatPier.x, z: POI.harborBoatPier.z, radius: 26, label: 'Pier 5' };
            ctx.toast('Vanta records sighted on the barge', 'success');
            ctx.subtitle('Rhea', "Enough to bury him. Now back to the pier.", 3.4);
          }
        } else {
          m.marker = { x: POI.harborBoatPier.x, z: POI.harborBoatPier.z, radius: 26, label: 'Pier 5' };
          const dPier = Math.hypot(boat.x - POI.harborBoatPier.x, boat.z - POI.harborBoatPier.z);
          if (dPier < 27 && ctx.inVehicle === boat) this.succeed(m, ctx);
          else if (dPier < 27) {
            // On foot at the pier while the boat is moored: step off the boat
            this.succeed(m, ctx);
          }
        }
        break;
      }
      case 'rustwater': {
        const truck = m.vehicles[0];
        if (!truck || truck.dead) { this.fail(m, ctx, "Sol's pickup was wrecked."); break; }
        if (m.stage === 0) {
          m.marker = { x: truck.x, z: truck.z, radius: 6, label: "Sol's Pickup" };
          if (ctx.inVehicle === truck) {
            m.stage = 1;
            m.limit = 180; m.timer = m.limit;
            m.objective = 'Haul the sealed crate to the Old Refinery';
            m.marker = { x: POI.refineryDrop.x, z: POI.refineryDrop.z, radius: 16, label: 'Old Refinery' };
            ctx.subtitle('Mama Sol', "Quarry Road, then west at the refinery turn. Don't open the crate, mija.", 4.4);
          }
        } else {
          const inTruck = ctx.inVehicle === truck;
          m.marker = inTruck ? { x: POI.refineryDrop.x, z: POI.refineryDrop.z, radius: 16, label: 'Old Refinery' } : { x: truck.x, z: truck.z, radius: 6, label: "Sol's Pickup" };
          m.objective = inTruck ? 'Haul the sealed crate to the Old Refinery' : 'Get back in the pickup';
          const dDrop = Math.hypot(truck.x - POI.refineryDrop.x, truck.z - POI.refineryDrop.z);
          if (dDrop < 18 && dist(POI.refineryDrop.x, POI.refineryDrop.z) < 24) this.succeed(m, ctx);
        }
        break;
      }
      case 'emberline': {
        if (m.stage === 0) {
          m.marker = { x: POI.refineryDrop.x, z: POI.refineryDrop.z, radius: 16, label: 'Old Refinery' };
          if (dist(4620, 2620) < 62 && !m.data.spawned) {
            m.data.spawned = true;
            const spots: Array<[number, number]> = [[4600, 2580], [4685, 2545], [4745, 2625], [4662, 2692], [4785, 2525], [4632, 2668]];
            for (const [sx, sz] of spots) { const p = ctx.spawnThug(sx, sz); m.peds.push(p); }
            const vane = ctx.spawnThug(4705, 2600, 'vane', 240);
            m.peds.push(vane);
            m.stage = 1;
            ctx.subtitle('Ronan Vane', "You should have stayed out of my harbor, Calloway.", 3.8);
            ctx.heat(2, ctx.px, ctx.pz);
          }
        } else if (m.stage === 1) {
          const alive = m.peds.filter((p) => !p.dead).length;
          const total = m.peds.length;
          m.objective = `Take down Ronan Vane and his crew (${total - alive} / ${total})`;
          m.marker = { x: 4690, z: 2600, radius: 14, label: 'Vane' };
          if (alive === 0) {
            m.stage = 2;
            m.objective = 'Return to the 3rd Precinct and close the case';
            m.marker = { x: POI.precinctDoor.exitX, z: POI.precinctDoor.exitZ, radius: 14, label: '3rd Precinct' };
            ctx.toast('Ronan Vane is down', 'gold', 3.2);
            ctx.subtitle('Det. Hale', "Vane is down. Get back to the precinct and we finish this properly.", 4);
            ctx.clearHeat();
          }
        } else {
          if (dist(POI.precinctDoor.exitX, POI.precinctDoor.exitZ) < 16 && !ctx.insideInterior) this.succeed(m, ctx);
        }
        break;
      }
      case 'embercircuit': {
        const cp = m.data.cp as number;
        const target = RACE_CHECKPOINTS[Math.min(cp, RACE_CHECKPOINTS.length - 1)];
        m.marker = { x: target[0], z: target[1], radius: 20, label: `Checkpoint ${cp + 1}` };
        m.objective = ctx.inVehicle ? `Checkpoint ${cp + 1} / ${RACE_CHECKPOINTS.length}` : 'Get in a vehicle to hit the checkpoints';
        if (ctx.inVehicle && Math.hypot(ctx.px - target[0], ctx.pz - target[1]) < 21) {
          const next = cp + 1;
          if (next >= RACE_CHECKPOINTS.length) { this.succeed(m, ctx); break; }
          m.data.cp = next;
          ctx.sound('cash');
          ctx.toast(`Checkpoint ${next} / ${RACE_CHECKPOINTS.length} · ${formatClock(m.timer)} left`, 'info', 1.4);
          const nt = RACE_CHECKPOINTS[next];
          m.marker = { x: nt[0], z: nt[1], radius: 20, label: `Checkpoint ${next + 1}` };
          m.objective = `Checkpoint ${next + 1} / ${RACE_CHECKPOINTS.length}`;
        }
        break;
      }
      case 'courier': {
        if (dist(POI.dinerDoor.exitX, POI.dinerDoor.exitZ + 1.0) < 15) this.succeed(m, ctx);
        break;
      }
      case 'bounty': {
        if (m.stage === 0) {
          const alive = m.peds.filter((p) => !p.dead).length;
          m.objective = `Take down the Docklands crew (${3 - alive} / 3)`;
          if (alive === 0) {
            m.stage = 1;
            m.objective = 'Collect the bounty at the 3rd Precinct';
            m.marker = { x: POI.precinctDoor.exitX, z: POI.precinctDoor.exitZ, radius: 14, label: '3rd Precinct' };
            ctx.toast('Crew down. Return to the precinct.', 'success');
          }
        } else if (dist(POI.precinctDoor.exitX, POI.precinctDoor.exitZ) < 16) {
          this.succeed(m, ctx);
        }
        break;
      }
      case 'stadiumsprint': {
        const cp = m.data.cp as number;
        const target = STADIUM_SPRINT_CHECKPOINTS[Math.min(cp, STADIUM_SPRINT_CHECKPOINTS.length - 1)];
        m.marker = { x: target.x, z: target.z, radius: 7, label: `Sprint Gate ${cp + 1}` };
        m.objective = ctx.inVehicle ? 'Get out of the vehicle to run the stadium sprint' : `Sprint to gate ${cp + 1} / ${STADIUM_SPRINT_CHECKPOINTS.length}`;
        if (!ctx.inVehicle && Math.hypot(ctx.px - target.x, ctx.pz - target.z) < 7.5) {
          const next = cp + 1;
          if (next >= STADIUM_SPRINT_CHECKPOINTS.length) { this.succeed(m, ctx); break; }
          m.data.cp = next;
          ctx.sound('cash');
          ctx.toast(`Gate ${next} / ${STADIUM_SPRINT_CHECKPOINTS.length} · ${formatClock(m.timer)} left`, 'info', 1.4);
          const nt = STADIUM_SPRINT_CHECKPOINTS[next];
          m.marker = { x: nt.x, z: nt.z, radius: 7, label: `Sprint Gate ${next + 1}` };
          m.objective = `Sprint to gate ${next + 1} / ${STADIUM_SPRINT_CHECKPOINTS.length}`;
        }
        break;
      }
      case 'marketrun': {
        const cp = m.data.cp as number;
        const target = MARKET_DROPS[Math.min(cp, MARKET_DROPS.length - 1)];
        m.marker = { x: target.x, z: target.z, radius: 8, label: `Market Delivery ${cp + 1}` };
        m.objective = `Deliver the market crate to stall ${cp + 1} / ${MARKET_DROPS.length}`;
        if (Math.hypot(ctx.px - target.x, ctx.pz - target.z) < 8.5) {
          const next = cp + 1;
          if (next >= MARKET_DROPS.length) { this.succeed(m, ctx); break; }
          m.data.cp = next;
          ctx.sound('cash');
          ctx.toast(`Delivered ${next} / ${MARKET_DROPS.length}`, 'success', 1.8);
          const nt = MARKET_DROPS[next];
          m.marker = { x: nt.x, z: nt.z, radius: 8, label: `Market Delivery ${next + 1}` };
          m.objective = `Deliver the market crate to stall ${next + 1} / ${MARKET_DROPS.length}`;
        }
        break;
      }
    }
    void clamp;
  }
}

export function formatClock(sec: number): string {
  const s = Math.max(0, Math.ceil(sec));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
}
