// Deep QA driver: plays every mission through to completion, then exercises combat, damage, shops,
// collectibles, vehicle types, police depth, random events, and save/settings persistence against the
// production build. Usage: node scripts/qa-deep.mjs [outDir] [url]
//
// Rendering is switched off while logic is stepped (software WebGL runs at ~1 fps in the sandbox).
// `advance(sec)` steps the real game loop. Mission/vehicle positioning uses debug teleports and direct
// vehicle placement so the test is deterministic; input, dialog options, commerce, bullets, police and
// save/reload go through the real game code paths.
import { chromium } from 'playwright';
import { mkdir, writeFile } from 'node:fs/promises';
import path from 'node:path';

const outDir = process.argv[2] || '/tmp/ember/deep';
const url = process.argv[3] || 'http://127.0.0.1:3001/';
await mkdir(outDir, { recursive: true });

const extraLibs = process.env.EMBER_LD_LIBRARY_PATH || '/tmp/chromeroot/usr/lib/x86_64-linux-gnu:/tmp/chromeroot/lib/x86_64-linux-gnu';
const browser = await chromium.launch({
  headless: true,
  env: {
    ...process.env, LD_LIBRARY_PATH: extraLibs,
    FONTCONFIG_FILE: process.env.EMBER_FONTCONFIG_FILE || '/tmp/chromeroot/etc/fonts/fonts.conf',
    FONTCONFIG_PATH: process.env.EMBER_FONTCONFIG_PATH || '/tmp/chromeroot/etc/fonts',
  },
  args: [
    '--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist',
    '--disable-gpu-sandbox', '--no-sandbox', '--autoplay-policy=no-user-gesture-required',
  ],
});
const context = await browser.newContext({ viewport: { width: 1280, height: 720 }, deviceScaleFactor: 1 });
const page = await context.newPage();
const logs = [];
page.on('console', (m) => { if (m.type() === 'error') logs.push(`[error] ${m.text()}`); });
page.on('pageerror', (e) => logs.push(`[pageerror] ${e.message}\n${(e.stack || '').split('\n').slice(0, 4).join('\n')}`));

const report = { steps: [], errors: [] };
const state = () => page.evaluate(() => window.__EMBER__.state());
const ev = (fn, arg) => page.evaluate(fn, arg);
const adv = (sec) => page.evaluate((s) => window.__EMBER__.advance(s), sec);
const shot = async (name, waitMs = 400) => {
  await adv(0.02);
  await ev(() => window.__EMBER__.renderOnce());
  await page.waitForTimeout(waitMs);
  await page.screenshot({ path: path.join(outDir, `${name}.png`), timeout: 60000 });
};
const step = async (name, fn) => {
  const t0 = Date.now();
  try {
    const info = await fn();
    report.steps.push({ name, ok: true, ms: Date.now() - t0, info: info ?? null });
    console.log(`ok   ${name} (${Date.now() - t0}ms)${info ? ' ' + JSON.stringify(info).slice(0, 300) : ''}`);
  } catch (e) {
    report.steps.push({ name, ok: false, ms: Date.now() - t0, error: String(e && e.message ? e.message : e).slice(0, 700) });
    console.log(`FAIL ${name}: ${String(e && e.message ? e.message : e).slice(0, 600)}`);
  }
};
const assert = (cond, msg) => { if (!cond) throw new Error(msg); };

// Helpers that run inside the page.
const enterSite = async (siteId) => {
  await ev((sid) => {
    const g = window.__EMBER__.game;
    const s = g.getDebugState().sites.find((x) => x.id === sid);
    g.debugTeleport(s.doorX + s.doorNX * 0.7, s.doorZ + s.doorNZ * 0.7, Math.atan2(-s.doorNX, -s.doorNZ));
  }, siteId);
  await adv(0.35);
  const ok = await ev(() => window.__EMBER__.interact());
  await adv(0.35);
  const s = await state();
  assert(ok && s.player.inside === siteId, `could not enter ${siteId} (inside=${s.player.inside}, interact=${ok})`);
  return true;
};
const leaveInterior = async () => {
  await ev(() => { const g = window.__EMBER__.game; g.player.z = 5.0; g.player.vx = 0; g.player.vz = 0; });
  await adv(0.2);
  const r = await ev(() => window.__EMBER__.interact());
  await adv(0.35);
  const s = await state();
  assert(r && !s.player.inside, `could not leave interior (inside=${s.player.inside})`);
};
const talkTo = async (key) => {
  const offsets = [[-0.5, 1.7], [0.5, 1.7], [0, 1.2], [-1.2, 0.8], [1.2, 0.8], [0, -1.3], [-1.8, 0.4], [1.8, 0.4]];
  for (const [ox, oz] of offsets) {
    const placed = await ev(([k, dx, dz]) => {
      const g = window.__EMBER__.game; const n = g.interiors.npc(k);
      if (!n) return false;
      g.player.x = n.x + dx; g.player.z = n.z + dz; g.player.y = n.y; g.player.vx = 0; g.player.vz = 0;
      g.player.heading = Math.atan2(n.x - g.player.x, n.z - g.player.z);
      g.camYaw = g.player.heading;
      return true;
    }, [key, ox, oz]);
    if (!placed) return false;
    await adv(0.06);
    const r = await ev(() => window.__EMBER__.interact());
    const open = await ev(() => window.__EMBER__.state().ui.dialog);
    if (r && open) return true;
  }
  return false;
};
const clickOpt = async (opt) => {
  const ok = await ev((o) => {
    const b = document.querySelector(`#ui-dialog .dialog-opt[data-opt="${o}"]`);
    if (!b || b.disabled) return false;
    b.click();
    return true;
  }, opt);
  await adv(0.12);
  return ok;
};

let fatal = null;
try {
  await page.goto(url, { waitUntil: 'load', timeout: 60000 });
  await page.waitForFunction(() => !!window.__EMBER__, null, { timeout: 30000 });
  await page.waitForSelector('#title-start', { timeout: 20000 });
  await page.waitForTimeout(1200);
  await page.click('#title-start');
  await page.waitForFunction(() => window.__EMBER__.ready(), null, { timeout: 180000 });
  await page.waitForTimeout(800);
  await ev(() => window.__EMBER__.render(false));
  await adv(0.2);
  await ev(() => { const g = window.__EMBER__.game; g.godMode = true; window.__EMBER__.setHeat(0); });
  report.afterStart = await state();

  // ---------------------------------------------------------------------------
  // Story campaign + side activities
  // ---------------------------------------------------------------------------

  await step('mission homecoming completes at Pier 4 (+$300)', async () => {
    const before = (await state()).player.cash;
    const r = await ev(() => window.__EMBER__.startMission('homecoming'));
    await adv(0.2);
    const mid = await state();
    assert(r && mid.mission && mid.mission.id === 'homecoming', `not started (r=${r})`);
    assert(mid.mission.marker && Math.abs(mid.mission.marker.x + 2760) < 1 && Math.abs(mid.mission.marker.z - 3470) < 1, 'wrong marker');
    await ev(() => window.__EMBER__.teleport(-2760, 3470, 0));
    await adv(0.4);
    const s = await state();
    assert(s.missions.completed.includes('homecoming'), `not completed (mission=${JSON.stringify(s.mission)})`);
    assert(s.player.cash === before + 300, `reward mismatch: +${s.player.cash - before}`);
    return { cash: s.player.cash, marker: mid.mission.marker };
  });

  await step('mission hotcargo: steal van, 2-star heat, deliver to Calloway Auto (+$500)', async () => {
    await ev(() => window.__EMBER__.setHeat(0));
    const before = (await state()).player.cash;
    const r = await ev(() => window.__EMBER__.startMission('hotcargo'));
    await adv(0.2);
    let s = await state();
    assert(r && s.mission && s.mission.id === 'hotcargo', `not started (r=${r})`);
    const van = await ev(() => { const v = window.__EMBER__.game.missions.active.vehicles[0]; return v ? { id: v.id, x: v.x, z: v.z } : null; });
    assert(van && van.id, 'no courier van spawned');
    await ev((v) => window.__EMBER__.teleport(v.x + 1.6, v.z + 1.6, 0), van);
    await adv(0.2);
    const entered = await ev(() => {
      const g = window.__EMBER__.game; const v = g.missions.active.vehicles[0];
      g.enterVehicle(v); return g.player.inVehicle === v;
    });
    await adv(0.4);
    s = await state();
    assert(entered && s.mission.stage === 1, `van not entered (stage=${s.mission && s.mission.stage}, mode=${s.player.mode})`);
    const heatAfterTheft = s.wanted.stars;
    assert(heatAfterTheft >= 2, `no heat after van theft (${heatAfterTheft})`);
    await ev(() => { const v = window.__EMBER__.game.missions.active.vehicles[0]; v.x = -397; v.z = 1703; v.vx = 0; v.vz = 0; v.speed = 0; });
    await adv(0.6);
    s = await state();
    assert(s.missions.completed.includes('hotcargo'), `not completed (stage=${s.mission && s.mission.stage}, player=${s.player.x},${s.player.z}, obj=${s.mission && s.mission.objective})`);
    assert(s.player.cash === before + 500, `reward mismatch: +${s.player.cash - before}`);
    await ev(() => window.__EMBER__.setHeat(0));
    return { heatAfterTheft, cash: s.player.cash };
  });

  await step('mission ledger: 4 thugs, ledger pickup, return to Bex (+$650)', async () => {
    await ev(() => window.__EMBER__.setHeat(0));
    const r = await ev(() => window.__EMBER__.startMission('ledger'));
    await adv(0.2);
    let s = await state();
    assert(r && s.mission && s.mission.id === 'ledger', `not started (r=${r})`);
    await ev(() => window.__EMBER__.teleport(-3420, 2768, 0));
    await adv(0.6);
    s = await state();
    assert(s.mission.stage === 1, `thugs not spawned (stage=${s.mission && s.mission.stage})`);
    const thugs = await ev(() => {
      const g = window.__EMBER__.game; const peds = g.missions.active.peds; const n = peds.length;
      for (const p of peds) g.peds.damage(p, 999, g.player.x, g.player.z, true);
      return n;
    });
    await adv(0.3);
    s = await state();
    assert(thugs === 4, `expected 4 thugs, got ${thugs}`);
    assert(s.mission.stage === 2, `stage not 2 after kills (${s.mission && s.mission.stage})`);
    await ev(() => window.__EMBER__.setHeat(0));
    await ev(() => window.__EMBER__.teleport(-3432, 2764, 0));
    await adv(0.3);
    s = await state();
    assert(s.mission.stage === 3, `ledger not picked up (stage=${s.mission && s.mission.stage})`);
    await ev(() => window.__EMBER__.setHeat(0));
    const cashBefore = (await state()).player.cash;
    await ev(() => window.__EMBER__.teleport(-395, 1702, 0));
    await adv(0.4);
    s = await state();
    assert(s.missions.completed.includes('ledger'), `not completed (stage=${s.mission && s.mission.stage}, obj=${s.mission && s.mission.objective})`);
    assert(s.player.cash === cashBefore + 650, `reward mismatch: +${s.player.cash - cashBefore}`);
    return { thugs, cash: s.player.cash };
  });

  await step('mission undertow: swim, board skiff, drive boat, barge, pier (+$800)', async () => {
    await ev(() => window.__EMBER__.setHeat(0));
    const before = (await state()).player.cash;
    const r = await ev(() => window.__EMBER__.startMission('undertow'));
    await adv(0.2);
    let s = await state();
    assert(r && s.mission && s.mission.id === 'undertow', `not started (r=${r})`);
    const boat = await ev(() => { const v = window.__EMBER__.game.missions.active.vehicles[0]; return v ? { id: v.id, x: v.x, z: v.z, spec: v.spec.id } : null; });
    assert(boat && boat.spec === 'boat', 'no skiff spawned');
    await ev((b) => window.__EMBER__.teleport(b.x, b.z, 0), boat);
    await adv(0.3);
    s = await state();
    assert(s.player.swimming, `player not swimming at the skiff (y=${s.player.y})`);
    const swim0 = s.player;
    await ev(() => window.__EMBER__.stick(0, 1));
    await adv(1.5);
    await ev(() => window.__EMBER__.stick(0, 0));
    const swim1 = (await state()).player;
    const swimMoved = Math.hypot(swim1.x - swim0.x, swim1.z - swim0.z);
    assert(swimMoved > 1.0, `swimmer did not move (${swimMoved.toFixed(2)} m)`);
    await ev(() => { const g = window.__EMBER__.game; g.enterVehicle(g.missions.active.vehicles[0]); });
    await adv(0.4);
    s = await state();
    assert(s.mission.stage === 1 && s.player.mode === 'boat', `skiff not boarded (stage=${s.mission && s.mission.stage}, mode=${s.player.mode})`);
    const b0 = await ev(() => { const v = window.__EMBER__.game.missions.active.vehicles[0]; return { x: v.x, z: v.z }; });
    await ev(() => window.__EMBER__.stick(0, 1));
    await adv(2.0);
    await ev(() => window.__EMBER__.stick(0, 0));
    const b1 = await ev(() => { const v = window.__EMBER__.game.missions.active.vehicles[0]; return { x: v.x, z: v.z, speedKmh: Math.round(v.speedKmh) }; });
    const boatMoved = Math.hypot(b1.x - b0.x, b1.z - b0.z);
    assert(boatMoved > 3, `boat did not move (${boatMoved.toFixed(1)} m, ${b1.speedKmh} km/h)`);
    await ev(() => { const v = window.__EMBER__.game.missions.active.vehicles[0]; v.x = -1925; v.z = 3828; v.vx = 0; v.vz = 0; v.speed = 0; });
    await adv(0.4);
    s = await state();
    assert(s.mission.stage === 2, `barge not reached (stage=${s.mission && s.mission.stage})`);
    await ev(() => { const v = window.__EMBER__.game.missions.active.vehicles[0]; v.x = -2360; v.z = 3494; v.vx = 0; v.vz = 0; v.speed = 0; });
    await adv(0.5);
    s = await state();
    assert(s.missions.completed.includes('undertow'), `not completed (stage=${s.mission && s.mission.stage}, x=${s.player.x}, z=${s.player.z})`);
    assert(s.player.cash === before + 800, `reward mismatch: +${s.player.cash - before}`);
    return { swimMoved: +swimMoved.toFixed(1), boatMoved: +boatMoved.toFixed(1), boatSpeedKmh: b1.speedKmh, cash: s.player.cash };
  });

  await step('mission rustwater: pickup, deliver crate to Old Refinery (+$950)', async () => {
    await ev(() => window.__EMBER__.setHeat(0));
    const r = await ev(() => window.__EMBER__.startMission('rustwater'));
    await adv(0.2);
    let s = await state();
    assert(r && s.mission && s.mission.id === 'rustwater', `not started (r=${r})`);
    const truck = await ev(() => { const v = window.__EMBER__.game.missions.active.vehicles[0]; return v ? { id: v.id, x: v.x, z: v.z } : null; });
    assert(truck && truck.id, 'no pickup spawned');
    await ev((t) => window.__EMBER__.teleport(t.x + 1.8, t.z + 1.5, 0), truck);
    await adv(0.2);
    await ev(() => { const g = window.__EMBER__.game; g.enterVehicle(g.missions.active.vehicles[0]); });
    await adv(0.4);
    s = await state();
    assert(s.mission.stage === 1, `pickup not entered (stage=${s.mission && s.mission.stage}, mode=${s.player.mode})`);
    const cashBefore = s.player.cash;
    await ev(() => { const v = window.__EMBER__.game.missions.active.vehicles[0]; v.x = 3186; v.z = 2502; v.vx = 0; v.vz = 0; v.speed = 0; });
    await adv(0.6);
    s = await state();
    assert(s.missions.completed.includes('rustwater'), `not completed (stage=${s.mission && s.mission.stage}, x=${s.player.x}, z=${s.player.z}, obj=${s.mission && s.mission.objective})`);
    assert(s.player.cash === cashBefore + 950, `reward mismatch: +${s.player.cash - cashBefore}`);
    return { cash: s.player.cash };
  });

  await step('mission emberline: Vane and 6 crew, return to precinct (+$1500)', async () => {
    await ev(() => window.__EMBER__.setHeat(0));
    const r = await ev(() => window.__EMBER__.startMission('emberline'));
    await adv(0.2);
    let s = await state();
    assert(r && s.mission && s.mission.id === 'emberline', `not started (r=${r})`);
    await ev(() => window.__EMBER__.teleport(3220, 2620, 0));
    await adv(0.6);
    s = await state();
    assert(s.mission.stage === 1, `crew not spawned (stage=${s.mission && s.mission.stage})`);
    const crew = await ev(() => {
      const g = window.__EMBER__.game; const peds = g.missions.active.peds;
      const vane = peds.find((p) => p.name === 'Ronan Vane');
      const n = peds.length; const vaneHp = vane ? vane.maxHealth : 0;
      for (const p of peds) g.peds.damage(p, 9999, g.player.x, g.player.z, true);
      return { n, vaneHp };
    });
    await adv(0.4);
    s = await state();
    assert(crew.n === 7 && crew.vaneHp === 240, `unexpected crew (${JSON.stringify(crew)})`);
    assert(s.mission.stage === 2, `stage not 2 after crew down (${s.mission && s.mission.stage})`);
    assert(s.mission.objective.includes('3rd Precinct'), `unexpected objective: ${s.mission.objective}`);
    await ev(() => window.__EMBER__.setHeat(0));
    const cashBefore = (await state()).player.cash;
    await ev(() => {
      const g = window.__EMBER__.game; const s = g.getDebugState().sites.find((x) => x.id === 'precinct');
      g.debugTeleport(s.exitX, s.exitZ, 0);
    });
    await adv(0.5);
    s = await state();
    assert(s.missions.completed.includes('emberline'), `not completed (stage=${s.mission && s.mission.stage}, obj=${s.mission && s.mission.objective})`);
    assert(s.player.cash === cashBefore + 1500, `reward mismatch: +${s.player.cash - cashBefore}`);
    return { crew, cash: s.player.cash };
  });

  await step('mission bounty: 3 Docklands thugs, collect at precinct (+$350)', async () => {
    await ev(() => window.__EMBER__.setHeat(0));
    const r = await ev(() => window.__EMBER__.startMission('bounty'));
    await adv(0.2);
    // Move away from the precinct first: the bounty pays out on arrival there, so staying put would finish it instantly.
    await ev(() => window.__EMBER__.teleport(-556, 1560, 0.4));
    await adv(0.3);
    let s = await state();
    assert(r && s.mission && s.mission.id === 'bounty', `not started (r=${r}, heat=${s.wanted.stars})`);
    const thugs = await ev(() => {
      const g = window.__EMBER__.game; const peds = g.missions.active.peds;
      for (const p of peds) g.peds.damage(p, 999, g.player.x, g.player.z, true);
      return peds.length;
    });
    await adv(0.3);
    s = await state();
    assert(thugs === 3 && s.mission.stage === 1, `stage not 1 after kills (thugs=${thugs}, stage=${s.mission && s.mission.stage})`);
    await ev(() => window.__EMBER__.setHeat(0));
    const cashBefore = (await state()).player.cash;
    await ev(() => {
      const g = window.__EMBER__.game; const s = g.getDebugState().sites.find((x) => x.id === 'precinct');
      g.debugTeleport(s.exitX, s.exitZ, 0);
    });
    await adv(0.5);
    s = await state();
    assert(s.missions.completed.includes('bounty'), `not completed (stage=${s.mission && s.mission.stage})`);
    assert(s.player.cash === cashBefore + 350, `reward mismatch: +${s.player.cash - cashBefore}`);
    return { thugs, cash: s.player.cash };
  });

  await step('mission embercircuit: 8 checkpoints by car, best time set (+$420)', async () => {
    await ev(() => { window.__EMBER__.setHeat(0); window.__EMBER__.teleport(-457, 2240, -Math.PI / 2); });
    await adv(0.2);
    const before = (await state()).player.cash;
    const id = await ev(() => window.__EMBER__.spawnVehicle('sports', -457, 2242, -Math.PI / 2));
    assert(id, 'sports car did not spawn');
    await adv(0.1);
    const r = await ev(() => window.__EMBER__.startMission('embercircuit'));
    await adv(0.1);
    await ev((vid) => { const g = window.__EMBER__.game; g.enterVehicle(g.vehicles.vehicles.find((q) => q.id === vid)); }, id);
    await adv(0.3);
    const cps = [[-480, 2240], [-832, 2240], [-832, 1888], [-480, 1888], [-480, 2240], [-832, 2240], [-832, 1888], [-480, 1888]];
    // Start line (checkpoint 1 of 8): place the car on it so checkpoint 1 registers first.
    await ev(([x, z]) => {
      const g = window.__EMBER__.game; const v = g.player.inVehicle;
      if (v) { v.x = x; v.z = z; v.vx = 0; v.vz = 0; v.speed = 0; }
    }, cps[0]);
    await adv(0.3);
    for (let i = 1; i < cps.length; i++) {
      await ev(([x, z]) => {
        const g = window.__EMBER__.game; const v = g.player.inVehicle;
        if (v) { v.x = x; v.z = z; v.vx = 0; v.vz = 0; v.speed = 0; }
      }, cps[i]);
      await adv(0.3);
    }
    const s = await state();
    assert(r, 'mission did not start');
    assert(!s.mission, `race still active (stage=${s.mission && s.mission.stage}, cp=${s.mission && s.mission.objective})`);
    assert(s.missions.bestRace > 0, `no best race time (${s.missions.bestRace})`);
    assert(s.player.cash === before + 420, `reward mismatch: +${s.player.cash - before}`);
    await ev(() => { const g = window.__EMBER__.game; if (g.player.inVehicle) g.exitVehicle(true); });
    await adv(0.2);
    return { bestRace: s.missions.bestRace, cash: s.player.cash };
  });

  await step('mission courier: timeout fails, retry delivers (+$280)', async () => {
    await ev(() => window.__EMBER__.setHeat(0));
    const r1 = await ev(() => window.__EMBER__.startMission('courier'));
    await adv(0.2);
    let s = await state();
    assert(r1 && s.mission && s.mission.id === 'courier', `courier not started (r=${r1})`);
    await ev(() => { window.__EMBER__.game.missions.active.timer = 0.2; });
    await adv(0.5);
    s = await state();
    assert(!s.mission && !s.missions.completed.includes('courier'), `timeout did not fail the mission (mission=${JSON.stringify(s.mission)}, completed=${s.missions.completed})`);
    const before = s.player.cash;
    const r2 = await ev(() => window.__EMBER__.startMission('courier'));
    await adv(0.2);
    await ev(() => {
      const g = window.__EMBER__.game; const st = g.getDebugState().sites.find((x) => x.id === 'dinerHarbor');
      g.debugTeleport(st.exitX, st.exitZ, 0);
    });
    await adv(0.5);
    s = await state();
    assert(r2 && s.missions.completed.includes('courier'), `retry not completed (r=${r2}, mission=${JSON.stringify(s.mission)})`);
    assert(s.player.cash === before + 280, `reward mismatch: +${s.player.cash - before}`);
    return { completed: s.missions.completed, cash: s.player.cash };
  });

  await step('all 9 missions exercised; story chain complete', async () => {
    const s = await state();
    const need = ['homecoming', 'hotcargo', 'ledger', 'undertow', 'rustwater', 'emberline', 'courier', 'bounty'];
    for (const id of need) assert(s.missions.completed.includes(id), `missing completed mission ${id} (${s.missions.completed})`);
    return { completed: s.missions.completed, bestRace: s.missions.bestRace };
  });

  // ---------------------------------------------------------------------------
  // Collectibles
  // ---------------------------------------------------------------------------

  await step('collect all 10 Ember Caches (+$150 each)', async () => {
    await ev(() => window.__EMBER__.setHeat(0));
    const before = (await state()).player.cash;
    const positions = await ev(() => window.__EMBER__.game.cacheMeshes.map((m) => ({ x: m.position.x, z: m.position.z, y: +(m.userData.baseY ?? 0).toFixed(2) })));
    assert(positions.length === 10, `expected 10 cache meshes, got ${positions.length}`);
    for (const c of positions) {
      await ev((p) => window.__EMBER__.teleport(p.x, p.z, 0), c);
      await adv(0.25);
    }
    const s = await state();
    assert(s.caches === 10, `only ${s.caches} / 10 caches collected (bases=${JSON.stringify(positions.map((p) => p.y))})`);
    assert(s.player.cash === before + 1500, `cache cash mismatch: +${s.player.cash - before}`);
    return { caches: s.caches, cashDelta: s.player.cash - before, heights: positions.map((p) => p.y) };
  });

  // ---------------------------------------------------------------------------
  // Combat, damage, medkits, wasted flow
  // ---------------------------------------------------------------------------

  await step('combat: melee punch and pistol hit kill peds', async () => {
    await ev(() => {
      const g = window.__EMBER__.game; window.__EMBER__.setHeat(0);
      g.debugTeleport(2500, 2250, 0);
      g.player.health = 100; g.player.armor = 0;
    });
    await adv(0.3);
    const melee = await ev(() => {
      const g = window.__EMBER__.game; const p = g.player;
      const fx = Math.sin(p.heading), fz = Math.cos(p.heading);
      const t = g.peds.spawnThug(p.x + fx * 1.5, p.z + fz * 1.5, { armed: false, hostile: false, maxHealth: 60, walkSpeed: 0 });
      // The first hit turns a thug hostile (combat AI can step out of reach); hold it in front for each swing.
      const hold = () => {
        t.x = p.x + fx * 1.5; t.z = p.z + fz * 1.5; t.vx = 0; t.vz = 0;
        t.state = 'idle'; t.timer = 30; t.hostile = false;
      };
      const punch = () => {
        hold();
        g.player.heading = p.heading; g.camYaw = p.heading;
        window.__EMBER__.press('attack'); window.__EMBER__.advance(0.05); window.__EMBER__.release('attack');
      };
      hold();
      window.__EMBER__.giveWeapon('fists');
      punch();
      const hp1 = t.health;
      let swings = 1;
      for (let i = 0; i < 8 && !t.dead; i++) {
        window.__EMBER__.advance(0.35);
        punch(); swings++;
      }
      return { hpAfterFirst: hp1, dead: t.dead, swings };
    });
    assert(melee.hpAfterFirst < 60, `fists did not damage the thug (health=${melee.hpAfterFirst})`);
    assert(melee.dead, `thug still alive after ${melee.swings} punches (health=${melee.hpAfterFirst})`);
    await ev(() => window.__EMBER__.setHeat(0));

    const gun = await ev(() => {
      const g = window.__EMBER__.game; const p = g.player;
      p.x = 2500; p.z = 2250; p.vx = 0; p.vz = 0; p.heading = 0;
      const t = g.peds.spawnThug(p.x, p.z + 6, { armed: false, hostile: false, maxHealth: 70, walkSpeed: 0 });
      t.state = 'idle'; t.timer = 30; t.hostile = false;
      window.__EMBER__.giveWeapon('pistol');
      g.camYaw = 0; g.camPitch = 0.02;
      g.player.mag.pistol = 12;
      const hp0 = t.health;
      const log = [];
      for (let i = 0; i < 6 && !t.dead; i++) {
        p.heading = 0; g.camYaw = 0; g.camPitch = 0.02;
        window.__EMBER__.advance(0.05);
        window.__EMBER__.press('attack');
        window.__EMBER__.advance(0.05);
        window.__EMBER__.release('attack');
        window.__EMBER__.advance(0.3);
        log.push({ shot: i + 1, hp: +t.health.toFixed(1), mag: g.player.mag.pistol });
      }
      return { hp0, dead: t.dead, log };
    });
    assert(gun.log.length > 0, 'pistol never fired');
    const effective = gun.log.filter((x) => x.hp < gun.hp0).length;
    assert(effective >= 1, `pistol shots missed the target: ${JSON.stringify(gun.log)}`);
    assert(gun.dead, `thug not killed by 6 pistol shots: ${JSON.stringify(gun.log)}`);
    await ev(() => window.__EMBER__.setHeat(0));
    return { melee, gunShots: gun.log.length, hits: effective, log: gun.log };
  });

  await step('health, armor, medkit and wasted → hospital respawn', async () => {
    await ev(() => { const g = window.__EMBER__.game; g.godMode = false; window.__EMBER__.setHeat(0); window.__EMBER__.teleport(-560, 1856, 0.4); });
    await adv(0.3);
    await ev(() => window.__EMBER__.setHealth(100, 0));
    await adv(0.05);
    await ev(() => window.__EMBER__.hurt(20));
    let s = await state();
    assert(Math.abs(s.player.health - 80) < 0.01, `hurt(20) gave health ${s.player.health}`);
    await ev(() => window.__EMBER__.setHealth(100, 50));
    await adv(0.05);
    await ev(() => window.__EMBER__.hurt(20));
    s = await state();
    assert(Math.abs(s.player.health - 92) < 0.01 && Math.abs(s.player.armor - 38) < 0.01, `armor absorb wrong: health=${s.player.health}, armor=${s.player.armor}`);
    const afterArmor = { health: s.player.health, armor: s.player.armor };
    await ev(() => {
      const g = window.__EMBER__.game; g.player.medkits = 1; g.player.health = 40; g.player.armor = 0;
      window.__EMBER__.press('useItem'); window.__EMBER__.advance(0.05); window.__EMBER__.release('useItem');
    });
    await adv(0.1);
    s = await state();
    assert(Math.abs(s.player.health - 95) < 0.01 && s.player.medkits === 0, `medkit wrong: health=${s.player.health}, medkits=${s.player.medkits}`);
    const cashBefore = s.player.cash;
    await ev(() => window.__EMBER__.setHealth(0));
    await adv(0.2);
    s = await state();
    assert(!s.player.alive && s.ui.wasted, `wasted screen not shown (alive=${s.player.alive}, wasted=${s.ui.wasted})`);
    const wastedText = await ev(() => document.querySelector('#ui-wasted .wasted-title')?.textContent || '');
    assert(/WASTED/i.test(wastedText), `unexpected wasted title: ${wastedText}`);
    await ev(() => document.querySelector('.wasted-btn')?.click());
    await adv(0.5);
    s = await state();
    const distHospital = Math.hypot(s.player.x + 1448, s.player.z - 2230);
    assert(s.player.alive && Math.abs(s.player.health - 70) < 0.01, `respawn wrong: alive=${s.player.alive}, health=${s.player.health}`);
    assert(s.player.cash === cashBefore - 200, `hospital fee wrong: ${cashBefore} -> ${s.player.cash}`);
    assert(distHospital < 15, `not respawned at hospital (dist=${distHospital.toFixed(1)})`);
    return { afterArmor, afterMedkitHealth: 95, wastedText, fee: cashBefore - s.player.cash, distHospital: +distHospital.toFixed(1) };
  });

  // ---------------------------------------------------------------------------
  // Police depth
  // ---------------------------------------------------------------------------

  await step('police: 4 stars → helicopter, roadblock, foot officers, busted → precinct', async () => {
    await ev(() => {
      const g = window.__EMBER__.game; g.godMode = true; window.__EMBER__.setHeat(0);
      window.__EMBER__.teleport(-556, 1560, 0.4);
    });
    await adv(0.3);
    await ev(() => window.__EMBER__.setHeat(4));
    let peak = { heli: false, blockade: 0, officers: 0, units: 0, stars: 0, states: {} };
    let waited = 0;
    for (let i = 0; i < 100; i++) {
      await adv(0.5); waited += 0.5;
      const w = await ev(() => {
        const p = window.__EMBER__.game.police; const states = {};
        for (const u of p.units) states[u.state] = (states[u.state] || 0) + 1;
        return { heli: p.heliActive, blockade: p.units.filter((u) => u.state === 'blockade').length, officers: p.officers.size, units: p.units.length, stars: p.wantedStars, states };
      });
      if (w.heli) peak.heli = true;
      peak.blockade = Math.max(peak.blockade, w.blockade); peak.officers = Math.max(peak.officers, w.officers);
      peak.units = Math.max(peak.units, w.units); peak.stars = w.stars; peak.states = w.states;
      if (w.heli && w.blockade > 0 && w.officers > 0 && w.units >= 3) break;
    }
    assert(peak.stars >= 4, `wanted stars dropped to ${peak.stars}`);
    assert(peak.heli, `helicopter never activated (states=${JSON.stringify(peak.states)}, waited=${waited}s)`);
    assert(peak.blockade > 0, `no roadblock spawned in ${waited}s (states=${JSON.stringify(peak.states)})`);
    assert(peak.officers > 0, `no foot officers deployed in ${waited}s (states=${JSON.stringify(peak.states)})`);

    // Look toward the nearest officer for a screenshot.
    await ev(() => {
      const g = window.__EMBER__.game; const p = g.player; let best = null, bd = 1e9;
      for (const o of g.police.officers) { if (o.dead) continue; const d = Math.hypot(o.x - p.x, o.z - p.z); if (d < bd) { bd = d; best = o; } }
      if (best) { g.camYaw = Math.atan2(best.x - p.x, best.z - p.z); g.player.heading = g.camYaw; g.camPitch = 0.18; }
    });
    await shot('d01-police-response', 500);

    let busted = null;
    for (let i = 0; i < 60; i++) {
      const info = await ev(() => {
        const g = window.__EMBER__.game; const p = g.player; let best = null, bd = 1e9;
        for (const o of g.police.officers) { if (o.dead) continue; const d = Math.hypot(o.x - p.x, o.z - p.z); if (d < bd) { bd = d; best = o; } }
        if (best) { p.x = best.x + 0.7; p.z = best.z + 0.7; p.vx = 0; p.vz = 0; }
        return { bd: +bd.toFixed(1), wasted: g.ui.wastedOpen, title: document.querySelector('#ui-wasted .wasted-title')?.textContent || '' };
      });
      if (info.wasted) { busted = info; break; }
      await adv(0.1);
    }
    assert(busted, 'officer never busted the player while standing next to them');
    assert(/BUSTED/i.test(busted.title), `unexpected overlay title: ${busted.title}`);
    const before = (await state()).player.cash;
    await ev(() => document.querySelector('.wasted-btn')?.click());
    await adv(0.5);
    const s = await state();
    const precinct = s.sites.find((x) => x.id === 'precinct');
    const distPrecinct = Math.hypot(s.player.x - precinct.exitX, s.player.z - precinct.exitZ);
    assert(s.player.alive && s.wanted.stars === 0, `busted respawn wrong: alive=${s.player.alive}, stars=${s.wanted.stars}`);
    assert(s.player.cash === before - Math.floor(before * 0.1), `bail fee wrong: ${before} -> ${s.player.cash}`);
    assert(distPrecinct < 15, `not released at precinct (dist=${distPrecinct.toFixed(1)})`);
    return { waited, peak: { heli: peak.heli, blockade: peak.blockade, officers: peak.officers, units: peak.units, stars: peak.stars }, bustedTitle: busted.title, bail: before - s.player.cash, distPrecinct: +distPrecinct.toFixed(1) };
  });

  // ---------------------------------------------------------------------------
  // Vehicle types
  // ---------------------------------------------------------------------------

  await step('vehicles: all 14 specs spawn; motorcycle and box truck drive', async () => {
    await ev(() => { window.__EMBER__.setHeat(0); window.__EMBER__.stick(0, 0); window.__EMBER__.teleport(-560, 1856, 0.4); });
    await adv(0.2);
    const spawned = await ev(() => {
      const specs = ['sedan', 'muscle', 'sports', 'suv', 'pickup', 'van', 'truck', 'taxi', 'police', 'policeSuv', 'ambulance', 'fire', 'moto', 'boat'];
      const g = window.__EMBER__.game; const p = g.player; const out = {};
      for (let i = 0; i < specs.length; i++) {
        const s = specs[i];
        const x = s === 'boat' ? -2368 : p.x + 26 + (i % 5) * 5.5;
        const z = s === 'boat' ? 3530 : p.z + 26 + Math.floor(i / 5) * 6.5;
        const id = window.__EMBER__.spawnVehicle(s, x, z, 0);
        out[s] = id ? !!g.vehicles.vehicles.find((v) => v.id === id) : false;
      }
      return out;
    });
    assert(Object.values(spawned).every(Boolean), `missing vehicle spawn: ${JSON.stringify(spawned)}`);
    const driveSpec = async (spec) => {
      await ev(() => { window.__EMBER__.stick(0, 0); window.__EMBER__.teleport(-457, 2240, -Math.PI / 2); });
      await adv(0.2);
      const id = await ev((sp) => window.__EMBER__.spawnVehicle(sp, -457, 2242, -Math.PI / 2), spec);
      await adv(0.1);
      await ev((vid) => { const g = window.__EMBER__.game; g.enterVehicle(g.vehicles.vehicles.find((q) => q.id === vid)); }, id);
      await adv(0.2);
      await ev(() => window.__EMBER__.stick(0, 1));
      await adv(2.0);
      await ev(() => window.__EMBER__.stick(0, 0));
      const s = await state();
      const speed = s.vehicle ? s.vehicle.speedKmh : 0;
      const mode = s.player.mode;
      await ev(() => { const g = window.__EMBER__.game; if (g.player.inVehicle) g.exitVehicle(true); });
      await adv(0.2);
      return { spec, speedKmh: speed, mode };
    };
    const moto = await driveSpec('moto');
    const truck = await driveSpec('truck');
    assert(moto.mode === 'driving' && moto.speedKmh > 8, `motorcycle did not accelerate (${moto.speedKmh} km/h)`);
    assert(truck.mode === 'driving' && truck.speedKmh > 8, `box truck did not accelerate (${truck.speedKmh} km/h)`);
    await ev(() => window.__EMBER__.setHeat(0));
    return { spawned: Object.keys(spawned).length, moto, truck };
  });

  // ---------------------------------------------------------------------------
  // Shops, interiors, services
  // ---------------------------------------------------------------------------

  await step('armory: buy SMG ($480) and medkit ($60) through dialog buttons', async () => {
    await ev(() => window.__EMBER__.setHeat(0));
    await ev(() => window.__EMBER__.addCash(1500));
    await enterSite('armory');
    const talked = await talkTo('clerk');
    assert(talked, 'clerk dialog did not open');
    let s = await state();
    const cash0 = s.player.cash;
    assert(!s.player.owned.includes('smg'), 'smg already owned before purchase');
    const boughtSmg = await clickOpt('buy:smg');
    s = await state();
    assert(boughtSmg && s.player.owned.includes('smg'), `smg not bought (clicked=${boughtSmg}, owned=${s.player.owned})`);
    assert(s.player.cash === cash0 - 480, `smg price wrong: ${cash0} -> ${s.player.cash}`);
    assert(!s.ui.dialog, 'dialog stayed open after purchase');
    await adv(0.1);
    assert(await talkTo('clerk'), 'clerk dialog did not reopen');
    const medBefore = s.player.medkits;
    const cash1 = (await state()).player.cash;
    const boughtKit = await clickOpt('buy:medkit');
    s = await state();
    assert(boughtKit && s.player.medkits === medBefore + 1, `medkit not bought (medkits=${s.player.medkits})`);
    assert(s.player.cash === cash1 - 60, `medkit price wrong: ${cash1} -> ${s.player.cash}`);
    await shot('d02-armory-purchase', 400);
    await leaveInterior();
    return { cashSpent: cash0 - s.player.cash, owned: s.player.owned, medkits: s.player.medkits };
  });

  await step('Rustwater Diner: buy a meal ($25, +50 health)', async () => {
    await enterSite('dinerRustwater');
    await ev(() => { const g = window.__EMBER__.game; g.player.health = 40; g.player.vx = 0; g.player.vz = 0; });
    const talked = await talkTo('sol');
    assert(talked, 'Mama Sol dialog did not open');
    const cash0 = (await state()).player.cash;
    const ok = await clickOpt('buy:meal');
    await adv(0.1);
    const s = await state();
    assert(ok, 'meal option missing or disabled');
    assert(Math.abs(s.player.health - 90) < 0.01, `meal did not heal +50 (health=${s.player.health})`);
    assert(s.player.cash === cash0 - 25, `meal price wrong: ${cash0} -> ${s.player.cash}`);
    await leaveInterior();
    return { health: s.player.health, cashSpent: cash0 - s.player.cash };
  });

  await step('Calloway Auto: repair nearest vehicle ($100)', async () => {
    await ev(() => window.__EMBER__.setHeat(0));
    const carId = await ev(() => {
      const g = window.__EMBER__.game;
      const id = window.__EMBER__.spawnVehicle('sedan', -395, 1702, 0);
      // The repair service fixes the nearest car: clear other vehicles from the garage lot so the test car is that car.
      for (const v of Array.from(g.vehicles.vehicles)) {
        if (v.id !== id && Math.hypot(v.x + 395, v.z - 1702) < 45) g.vehicles.remove(v);
      }
      return id;
    });
    await adv(0.2);
    const damaged = await ev((id) => {
      const g = window.__EMBER__.game; const v = g.vehicles.vehicles.find((q) => q.id === id);
      v.applyDamage(45); return { health: Math.round(v.health), max: v.maxHealth };
    }, carId);
    assert(damaged.health < damaged.max, `test car was not damaged (${JSON.stringify(damaged)})`);
    await enterSite('garage');
    assert(await talkTo('bex'), 'Bex dialog did not open');
    const cash0 = (await state()).player.cash;
    const ok = await clickOpt('service:repair');
    await adv(0.1);
    const after = await ev((id) => {
      const g = window.__EMBER__.game; const v = g.vehicles.vehicles.find((q) => q.id === id);
      return { health: Math.round(v.health), max: v.maxHealth };
    }, carId);
    const s = await state();
    assert(ok, 'repair option missing or disabled');
    assert(after.health === after.max, `car not repaired (${after.health}/${after.max})`);
    assert(s.player.cash === cash0 - 100, `repair price wrong: ${cash0} -> ${s.player.cash}`);
    await leaveInterior();
    return { damaged, repaired: after, cashSpent: cash0 - s.player.cash };
  });

  await step('safehouse: bed dialog saves, restores health, sets 07:00', async () => {
    await enterSite('safehouse');
    await ev(() => {
      const g = window.__EMBER__.game; const p = g.player;
      p.health = 30; p.armor = 0; p.x = -70 - 6.4; p.z = -3.0; p.y = 700; p.vx = 0; p.vz = 0; p.heading = 0;
    });
    await adv(0.06);
    const ok = await ev(() => window.__EMBER__.interact());
    const st = await state();
    assert(ok && st.ui.dialog, `bed dialog did not open (ok=${ok}, prompt=${st.ui.prompt})`);
    const clicked = await clickOpt('bed:save');
    await adv(0.15);
    const s = await state();
    assert(clicked, 'bed:save option not found');
    assert(Math.abs(s.player.health - 100) < 0.01 && s.player.armor >= 25, `bed did not restore health/armor (health=${s.player.health}, armor=${s.player.armor})`);
    assert(Math.abs(s.time - 7.2) < 0.15, `time not set to morning (${s.time})`);
    const saved = await ev(() => !!localStorage.getItem('emberline.save.v1'));
    assert(saved, 'save missing after bed save');
    await shot('d03-safehouse-bed', 400);
    await leaveInterior();
    return { health: s.player.health, armor: s.player.armor, time: s.time, saved };
  });

  // ---------------------------------------------------------------------------
  // Random events
  // ---------------------------------------------------------------------------

  await step('random event triggers and pays out', async () => {
    const spots = [[-560, 1856, 0.4], [-1000, 2000, 0.4], [-2000, 1700, 0.4], [-800, 2600, 0.4]];
    await ev(() => window.__EMBER__.setHeat(0));
    // A blocking overlay (dialog, panel or WASTED/BUSTED card) stops the main update loop; clear any that leaked.
    const uiAtStart = (await state()).ui;
    if (uiAtStart.panel || uiAtStart.dialog || uiAtStart.wasted) {
      await ev(() => {
        const u = window.__EMBER__.game.ui;
        if (u.dialogOpen) u.closeDialog();
        if (u.panel) u.openPanel(null);
        if (u.wastedOpen) u.hideWasted();
      });
      await adv(0.2);
    }
    await ev((s) => window.__EMBER__.teleport(s[0], s[1], s[2]), spots[0]);
    await adv(0.4);
    let evt = (await state()).event;
    let waited = 0;
    let spot = 0;
    for (let i = 0; i < 300 && !evt; i++) {
      await adv(1.0); waited += 1;
      evt = (await state()).event;
      if (!evt && i > 0 && i % 30 === 0) {
        spot = (spot + 1) % spots.length;
        await ev((s) => window.__EMBER__.teleport(s[0], s[1], s[2]), spots[spot]);
        await adv(0.4);
        evt = (await state()).event;
      }
    }
    if (!evt) {
      const s = await state();
      throw new Error(`no random event after ${waited}s of simulation (mission=${JSON.stringify(s.mission)}, ui=${JSON.stringify(s.ui)}, region=${s.player.region}, alive=${s.player.alive}, uiAtStart=${JSON.stringify(uiAtStart)})`);
    }
    let payout = 0; let detail = '';
    if (evt.kind === 'mugging') {
      const before = (await state()).player.cash;
      await ev(() => {
        const g = window.__EMBER__.game; const t = g.event.thug;
        if (t) g.peds.damage(t, 999, g.player.x, g.player.z, true);
      });
      await adv(0.3);
      payout = (await state()).player.cash - before;
      detail = 'mugging thug killed (+$120 reward +$40 thug loot)';
      assert(payout === 160, `mugging payout was $${payout}, expected $160 ($120 reward + $40 loot)`);
    } else if (evt.kind === 'stranded') {
      const before = (await state()).player.cash;
      await ev((e) => window.__EMBER__.teleport(e.x + 1, e.z + 1, 0), evt);
      await adv(0.3);
      const r = await ev(() => window.__EMBER__.interact());
      await adv(0.3);
      payout = (await state()).player.cash - before;
      detail = `stranded driver helped (interact=${r})`;
      assert(r && payout === 60, `stranded event payout ${payout} (interact=${r})`);
    } else {
      throw new Error(`unknown event kind ${evt.kind}`);
    }
    await ev(() => window.__EMBER__.setHeat(0));
    return { kind: evt.kind, waited, detail, payout, uiAtStart };
  });

  // ---------------------------------------------------------------------------
  // Save / settings persistence across reload
  // ---------------------------------------------------------------------------

  await step('settings toggle, save, reload page, Continue restores progress', async () => {
    await ev(() => { window.__EMBER__.setHeat(0); window.__EMBER__.teleport(-560, 1856, 0.4); });
    await adv(0.3);
    await ev(() => window.__EMBER__.openPanel('settings'));
    await page.waitForTimeout(200);
    const toggled = await ev(() => {
      const b = document.querySelector('#ui-settings [data-toggle="showFps"]');
      if (!b) return null;
      const before = b.classList.contains('on');
      b.click();
      return { before };
    });
    assert(toggled, 'showFps toggle not found in settings panel');
    await adv(0.05);
    const pre = await state();
    assert(pre.settings.showFps === !toggled.before, 'showFps toggle did not change the setting');
    await ev(() => window.__EMBER__.openPanel(null));
    await adv(0.2);
    const savedOk = await ev(() => window.__EMBER__.save());
    assert(savedOk === true, 'save() returned false');
    const expected = {
      cash: pre.player.cash, caches: pre.caches, completed: pre.missions.completed.slice().sort(),
      owned: pre.player.owned.slice().sort(), x: pre.player.x, z: pre.player.z, showFps: pre.settings.showFps,
    };
    await page.reload({ waitUntil: 'load', timeout: 60000 });
    await page.waitForFunction(() => !!window.__EMBER__, null, { timeout: 30000 });
    await page.waitForSelector('#title-continue', { timeout: 30000 });
    await page.click('#title-continue');
    await page.waitForFunction(() => window.__EMBER__.ready(), null, { timeout: 180000 });
    await page.waitForTimeout(900);
    await ev(() => window.__EMBER__.render(false));
    await adv(0.2);
    const s = await state();
    assert(s.player.cash === expected.cash, `cash not restored (${s.player.cash} vs ${expected.cash})`);
    assert(s.caches === expected.caches, `caches not restored (${s.caches} vs ${expected.caches})`);
    assert(JSON.stringify(s.missions.completed.slice().sort()) === JSON.stringify(expected.completed), `missions not restored (${s.missions.completed})`);
    assert(JSON.stringify(s.player.owned.slice().sort()) === JSON.stringify(expected.owned), `weapons not restored (${s.player.owned})`);
    assert(s.settings.showFps === expected.showFps, `setting not restored (${s.settings.showFps} vs ${expected.showFps})`);
    const dist = Math.hypot(s.player.x - expected.x, s.player.z - expected.z);
    assert(dist < 6, `position not restored (${s.player.x},${s.player.z} vs ${expected.x},${expected.z})`);
    await shot('d04-after-continue', 500);
    return { cash: s.player.cash, caches: s.caches, completed: s.missions.completed.length, owned: s.player.owned, showFps: s.settings.showFps, positionDelta: +dist.toFixed(2) };
  });

  await step('no runtime errors', async () => {
    const errs = await ev(() => window.__EMBER__.errors());
    report.gameErrors = errs;
    report.pageErrors = logs.slice();
    assert(errs.length === 0, 'game errors: ' + JSON.stringify(errs.slice(0, 5)));
    assert(logs.length === 0, 'page errors: ' + logs.slice(0, 3).join(' | '));
    return { errors: 0 };
  });
} catch (e) {
  fatal = String(e && e.stack ? e.stack : e).slice(0, 1500);
  console.log('FATAL', fatal);
}
report.fatal = fatal;
report.consoleErrors = logs.slice(0, 20);
await writeFile(path.join(outDir, 'report.json'), JSON.stringify(report, null, 2));
if (logs.length) console.log('--- page logs ---\n' + logs.slice(0, 20).join('\n'));
const failed = report.steps.filter((s) => !s.ok).length + (fatal ? 1 : 0);
console.log(`DONE steps=${report.steps.length} failed=${failed}`);
await browser.close();
process.exit(failed ? 1 : 0);
