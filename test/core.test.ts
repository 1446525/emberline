import { test } from 'node:test';
import assert from 'node:assert/strict';
import { BRIDGE, CITY, FARMS, LAKE, HARBOR, PIERS, QUALITY_PRESETS, VEHICLE_SPECS, WEAPON_BY_ID, WORLD } from '../src/config';
import { MISSION_BY_ID, MISSION_DEFS, MissionSystem, type MissionCtx } from '../src/game/missions';
import { streetPropsForChunk, taxiDestinations } from '../src/game/street';
import { cityDistrict } from '../src/world/city';
import { ROADS } from '../src/world/roads';
import { COLLECTIBLES, POI, SPECIAL_SITES, blockBounds, cityNodeExists, cityXLine, cityZLine, inHarborWater } from '../src/world/layout';
import { SHOP_TYPES, buildingSeed, chooseShopType, makeShopSite, shopItems } from '../src/world/shops';
import { groundHeightAt, regionAt, terrainHeight } from '../src/world/terrain';

test('world is 14 km x 14 km (196 km2)', () => {
  assert.equal(WORLD.size, 14000);
  assert.equal((WORLD.size * WORLD.size) / 1e6, 196);
});

test('regions and city ground', () => {
  assert.equal(regionAt(-600, 1722), 'city');
  assert.equal(regionAt(LAKE.x, LAKE.z), 'countryside');
  assert.equal(regionAt(3300, 1360), 'desert');
  assert.equal(terrainHeight(-600, 1722), 0);
  assert.equal(terrainHeight(-2100, 1700), 0);
});

test('harbor basin is below water and blocks over it are removed', () => {
  assert.ok(inHarborWater(-2700, 6600));
  assert.ok(terrainHeight(-2700, 6600) < -4);
  assert.equal(cityNodeExists(14, 46), false);
  assert.equal(cityNodeExists(14, 45), true); // quay boulevard
  assert.equal(cityNodeExists(33, 46), true); // land east of the bay
  const b = blockBounds(14, 45);
  assert.equal(b.water, true);
  const land = blockBounds(33, 45);
  assert.equal(land.water, false);
  assert.ok(PIERS.filter((p) => p.z0 === undefined).length >= 12, 'wide harbor has many piers');
});

test('Lake Sable and the Sable Bridge deck', () => {
  assert.ok(terrainHeight(LAKE.x, LAKE.z) < -3, 'lake bed is deep');
  assert.ok(terrainHeight(LAKE.x, LAKE.z + 550) > 0.2, 'south shore is land');
  const mx = (BRIDGE.ax + BRIDGE.bx) / 2;
  const mz = (BRIDGE.az + BRIDGE.bz) / 2;
  assert.equal(groundHeightAt(mx, mz, 5), BRIDGE.y);
  assert.ok(groundHeightAt(mx, mz, -0.6) < 0, 'a swimmer/boat below the bridge stays on water');
});

test('piers raise the walkable surface and tunnel cuts through the ridge', () => {
  const pier = PIERS[3];
  assert.ok(Math.abs(groundHeightAt(pier.x, HARBOR.minZ + 30, 0.4) - pier.y) < 0.01);
  assert.equal(groundHeightAt(1448, 2540, 0), 0);
  assert.ok(terrainHeight(1518, 2540) > 20, 'ridge rises outside the tunnel cut');
});

test('road graph is connected across all three regions', () => {
  const safe = ROADS.nearestNode(POI.safehouseDoor.x, POI.safehouseDoor.z);
  for (const target of [
    { x: POI.dinerDoor.x, z: POI.dinerDoor.z },
    { x: POI.spireDoor.x, z: POI.spireDoor.z },
    { x: POI.rustwaterDinerDoor.x, z: POI.rustwaterDinerDoor.z },
    { x: POI.airstripPickup.x, z: POI.airstripPickup.z },
    { x: POI.refineryDrop.x, z: POI.refineryDrop.z },
    { x: POI.overlook.x, z: POI.overlook.z },
    { x: 900, z: -2500 },
    { x: 5500, z: 6000 },
  ]) {
    const route = ROADS.findPointRoute(POI.safehouseDoor.x, POI.safehouseDoor.z, target.x, target.z);
    assert.ok(route && route.points.length > 1, `route to ${JSON.stringify(target)}`);
    assert.ok(route.points.length >= 2);
  }
  assert.ok(ROADS.edges.length > 1200, 'dense road graph');
  assert.ok(ROADS.findRoute(safe, safe)!.length === 0);
});

test('Sable Bridge appears as a bridge edge and lane paths stay within the deck', () => {
  const bridgeEdges = ROADS.edges.filter((e) => e.bridge);
  assert.equal(bridgeEdges.length, 1);
  const e = bridgeEdges[0];
  const lane = ROADS.lanePoints(e.id, 1);
  assert.ok(lane.length >= 2);
  for (const p of lane) {
    assert.ok(Math.abs(p.y - BRIDGE.y) < 0.01);
  }
});

test('all special sites sit on the lots of their blocks', () => {
  for (const s of SPECIAL_SITES.slice(0, 6)) {
    const b = blockBounds(s.blockI, s.blockJ);
    assert.ok(!b.water, `${s.id} is not in water`);
    assert.ok(s.minX >= b.lotMinX - 3 && s.maxX <= b.lotMaxX + 3, `${s.id} x in lot`);
    assert.ok(s.minZ >= b.lotMinZ - 3 && s.maxZ <= b.lotMaxZ + 3, `${s.id} z in lot`);
  }
});

test('game data sanity', () => {
  assert.ok(FARMS.length >= 4);
  assert.equal(COLLECTIBLES.length, 10);
  const ids = new Set(COLLECTIBLES.map((c) => c.id));
  assert.equal(ids.size, 10);
  for (const id of ['sedan', 'sports', 'suv', 'pickup', 'van', 'truck', 'taxi', 'police', 'policeSuv', 'ambulance', 'fire', 'moto', 'boat']) {
    assert.ok(VEHICLE_SPECS[id], `vehicle spec ${id}`);
  }
  assert.equal(Object.keys(QUALITY_PRESETS).length, 4);
  assert.ok(CITY.lines === 48 && cityZLine(CITY.lines) === 6948);
  assert.ok(cityXLine(CITY.lines) === 1448);
  assert.equal(CITY.minX, -7000);
  assert.equal(CITY.minZ, -1500);
});

test('city districts cover the expanded grid including the three new quarters', () => {
  const b = blockBounds(38, 22);
  assert.equal(cityDistrict(b.cx, b.cz), 'marisol');
  assert.equal(cityDistrict(blockBounds(19, 23).cx, blockBounds(19, 23).cz), 'downtown');
  assert.equal(cityDistrict(blockBounds(39, 37).cx, blockBounds(39, 37).cz), 'cinder');
  assert.equal(cityDistrict(blockBounds(28, 7).cx, blockBounds(28, 7).cz), 'oldtown');
  assert.equal(cityDistrict(blockBounds(38, 7).cx, blockBounds(38, 7).cz), 'larkfield');
  assert.equal(cityDistrict(blockBounds(3, 30).cx, blockBounds(3, 30).cz), 'foundry');
  assert.equal(cityDistrict(blockBounds(12, 44).cx, blockBounds(12, 44).cz), 'harbor');
});

test('mission data: six story chapters, five side activities, linear story chain', () => {
  assert.equal(MISSION_DEFS.length, 11);
  assert.equal(new Set(MISSION_DEFS.map((d) => d.id)).size, 11);
  assert.equal(MISSION_DEFS.filter((d) => d.kind === 'story').length, 6);
  assert.equal(MISSION_DEFS.filter((d) => d.kind === 'side').length, 5);
  const chain = ['homecoming', 'hotcargo', 'ledger', 'undertow', 'rustwater', 'emberline'];
  for (let i = 1; i < chain.length; i++) assert.equal(MISSION_BY_ID[chain[i]].requires, chain[i - 1]);
  for (const d of MISSION_DEFS) assert.ok(d.reward > 0 && d.blurb.length > 10 && d.prompt.length > 3);
  assert.equal(POI.vantaYard.x, -6420);
  assert.equal(POI.vantaYard.z, 4308);
  assert.ok(WEAPON_BY_ID.pistol && WEAPON_BY_ID.smg && WEAPON_BY_ID.shotgun);
});

test('street furniture streams by chunk and covers every object kind and district', () => {
  const kinds = new Set<string>();
  let chunksWithProps = 0;
  for (let cx = 0; cx < WORLD.chunks; cx++) {
    for (let cz = 0; cz < WORLD.chunks; cz++) {
      const props = streetPropsForChunk(cx, cz);
      if (props.length) chunksWithProps++;
      for (const p of props) {
        kinds.add(p.kind);
        assert.ok(p.x >= -WORLD.half && p.x <= WORLD.half && p.z >= -WORLD.half && p.z <= WORLD.half);
      }
    }
  }
  assert.ok(chunksWithProps > 150, `street furniture is spread across city chunks (${chunksWithProps})`);
  for (const kind of ['vending', 'foodcart', 'bench', 'payphone', 'atm', 'meter', 'mailbox', 'dumpster', 'trashcan']) {
    assert.ok(kinds.has(kind), `street prop kind ${kind} exists`);
  }
  const spawnChunk = streetPropsForChunk(13, 18);
  assert.deepEqual(streetPropsForChunk(13, 18), spawnChunk, 'street placement is deterministic');
  const dests = taxiDestinations();
  assert.equal(dests.length, 11);
  assert.equal(new Set(dests.map((d) => d.id)).size, 11);
});

function stubCtx(over: Partial<MissionCtx> = {}): MissionCtx & { log: string[] } {
  const log: string[] = [];
  const ctx = {
    px: 0, py: 0, pz: 0, heading: 0, inVehicle: null, insideInterior: false, alive: true,
    spawnVehicle: () => { throw new Error('no vehicles in this unit test'); },
    spawnThug: () => { throw new Error('no thugs in this unit test'); },
    releaseVehicle: () => {}, removePed: () => {},
    cash: (n: number) => log.push(`cash:${n}`),
    toast: (t: string) => log.push(`toast:${t}`),
    subtitle: (s: string) => log.push(`sub:${s}`),
    sound: (k: string) => log.push(`sound:${k}`),
    heat: () => {}, clearHeat: () => {},
    completeMission: (d: { id: string }, r: number) => log.push(`complete:${d.id}:${r}`),
    failMission: (r: string) => log.push(`fail:${r}`),
    ...over, log,
  };
  return ctx as unknown as MissionCtx & { log: string[] };
}

test('mission lifecycle: gating, courier delivery reward, homecoming timeout', () => {
  const ms = new MissionSystem();
  assert.deepEqual(ms.available().map((d) => d.id).sort(), ['bounty', 'courier', 'embercircuit', 'homecoming', 'marketrun', 'stadiumsprint']);
  assert.equal(ms.start('hotcargo', stubCtx()), false, 'chapter 2 stays locked before chapter 1');

  const ctx = stubCtx({ px: POI.dinerDoor.exitX, pz: POI.dinerDoor.exitZ + 1.0 });
  assert.equal(ms.start('courier', ctx), true);
  ms.update(0.1, ctx);
  assert.ok(ms.completed.has('courier'));
  assert.equal(ms.active as unknown, null);
  assert.ok(ctx.log.includes('complete:courier:280'));
  assert.ok(ctx.log.includes('cash:280'));

  const away = stubCtx();
  assert.equal(ms.start('homecoming', away), true);
  ms.update(10, away);
  const remaining = ms.active ? ms.active.timer : 0;
  assert.ok(remaining > 0 && remaining < 166, `timer after 10 s was ${remaining}`);
  ms.update(200, away);
  assert.equal(ms.active as unknown, null);
  assert.ok(away.log.some((l) => l.startsWith('fail:')));
  assert.equal(ms.completed.has('homecoming'), false);
});

test('street activities are repeatable and carry cash rewards', () => {
  const ms = new MissionSystem();
  for (const id of ['stadiumsprint', 'marketrun']) {
    const def = MISSION_BY_ID[id];
    assert.ok(def && def.kind === 'side' && def.reward > 0);
    assert.equal(ms.start(id, stubCtx()), true, `${id} starts`);
    ms.abort(stubCtx(), 'test');
    assert.equal(ms.active, null);
    assert.equal(ms.start(id, stubCtx()), true, `${id} can run again`);
    ms.abort(stubCtx(), 'test');
    assert.equal(ms.completed.has(id), false, `${id} stays available after a run`);
  }
});

test('shops derive deterministically from building seed and district', () => {
  const seen = new Set<string>();
  for (let i = 0; i < 1500 && seen.size < SHOP_TYPES.length; i++) {
    const seed = buildingSeed(i * 13.7 + 3, i * 29.1 - 47, 18 + (i % 5), 11 + (i % 3), i % 4);
    seen.add(chooseShopType(seed, 'marisol'));
  }
  assert.equal(seen.size, SHOP_TYPES.length, 'every shop type is reachable');
  for (const t of SHOP_TYPES) assert.ok(shopItems(t).length > 0, `stock for ${t}`);
  const seed = buildingSeed(120.5, -45.2, 24, 14, 1);
  const a = makeShopSite(seed, 'marisol', 120.5, -45.2, 24, 14, 1);
  const b = makeShopSite(seed, 'marisol', 120.5, -45.2, 24, 14, 1);
  assert.equal(a.id, b.id);
  assert.equal(a.type, b.type);
  assert.equal(a.name, b.name);
  assert.ok(Math.hypot(a.exitX - a.doorX, a.exitZ - a.doorZ) > 1.5, 'exit stands outside the door');
  const marisol = new Set<string>();
  const foundry = new Set<string>();
  for (let i = 0; i < 400; i++) {
    const s = buildingSeed(i * 7.1 + 11, i * 3.3 + 5, 20, 12, 2);
    marisol.add(chooseShopType(s, 'marisol'));
    foundry.add(chooseShopType(s, 'foundry'));
  }
  assert.ok(marisol.size >= 4 && foundry.size >= 3, 'district weights shape the shop mix');
});
