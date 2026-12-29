import { test } from 'node:test';
import assert from 'node:assert/strict';
import { BRIDGE, CITY, FARMS, QUALITY_PRESETS, VEHICLE_SPECS, WEAPON_BY_ID, WORLD } from '../src/config';
import { MISSION_BY_ID, MISSION_DEFS, MissionSystem, type MissionCtx } from '../src/game/missions';
import { ROADS } from '../src/world/roads';
import { COLLECTIBLES, POI, SPECIAL_SITES, blockBounds, cityNodeExists, cityXLine, cityZLine, inHarborWater } from '../src/world/layout';
import { groundHeightAt, regionAt, terrainHeight } from '../src/world/terrain';

test('world is 8 km x 8 km (64 km2)', () => {
  assert.equal(WORLD.size, 8000);
  assert.equal((WORLD.size * WORLD.size) / 1e6, 64);
});

test('regions and city ground', () => {
  assert.equal(regionAt(-600, 1722), 'city');
  assert.equal(regionAt(-900, -1900), 'countryside');
  assert.equal(regionAt(1900, 1360), 'desert');
  assert.equal(terrainHeight(-600, 1722), 0);
  assert.equal(terrainHeight(-2100, 1700), 0);
});

test('harbor basin is below water and blocks over it are removed', () => {
  assert.ok(inHarborWater(-2700, 3600));
  assert.ok(terrainHeight(-2700, 3600) < -4);
  assert.equal(cityNodeExists(14, 23), false);
  assert.equal(cityNodeExists(14, 22), true); // quay boulevard
  assert.equal(cityNodeExists(15, 23), true); // land east of the bay
  const b = blockBounds(14, 22);
  assert.equal(b.water, true);
  const land = blockBounds(15, 22);
  assert.equal(land.water, false);
});

test('Lake Sable and the Sable Bridge deck', () => {
  assert.ok(terrainHeight(-900, -1900) < -3, 'lake bed is deep');
  assert.ok(terrainHeight(-900, -1350) > 0.2, 'south shore is land');
  const mx = (BRIDGE.ax + BRIDGE.bx) / 2;
  const mz = (BRIDGE.az + BRIDGE.bz) / 2;
  assert.equal(groundHeightAt(mx, mz, 5), BRIDGE.y);
  assert.ok(groundHeightAt(mx, mz, -0.6) < 0, 'a swimmer/boat below the bridge stays on water');
});

test('piers raise the walkable surface and tunnel cuts through the ridge', () => {
  assert.ok(Math.abs(groundHeightAt(-2760, 3540, 0.4) - 0.42) < 0.01);
  assert.equal(groundHeightAt(400, 2540, 0), 0);
  assert.ok(terrainHeight(470, 2540) > 20, 'ridge rises outside the tunnel cut');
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
    { x: 900, z: -1400 },
    { x: 3500, z: 3800 },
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
  assert.ok(CITY.lines === 25 && cityZLine(CITY.lines) === 4000);
  assert.ok(cityXLine(CITY.lines) === 400);
});

test('mission data: six story chapters, three side activities, linear story chain', () => {
  assert.equal(MISSION_DEFS.length, 9);
  assert.equal(new Set(MISSION_DEFS.map((d) => d.id)).size, 9);
  assert.equal(MISSION_DEFS.filter((d) => d.kind === 'story').length, 6);
  const chain = ['homecoming', 'hotcargo', 'ledger', 'undertow', 'rustwater', 'emberline'];
  for (let i = 1; i < chain.length; i++) assert.equal(MISSION_BY_ID[chain[i]].requires, chain[i - 1]);
  for (const d of MISSION_DEFS) assert.ok(d.reward > 0 && d.blurb.length > 10 && d.prompt.length > 3);
  assert.equal(POI.vantaYard.x, -3420);
  assert.equal(POI.vantaYard.z, 2768);
  assert.ok(WEAPON_BY_ID.pistol && WEAPON_BY_ID.smg && WEAPON_BY_ID.shotgun);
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
  assert.deepEqual(ms.available().map((d) => d.id).sort(), ['bounty', 'courier', 'embercircuit', 'homecoming']);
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
