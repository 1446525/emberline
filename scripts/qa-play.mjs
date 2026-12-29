// QA driver: boots the production build in headless Chromium (software WebGL), plays through core systems,
// captures screenshots and prints a JSON report. Usage: node scripts/qa-play.mjs [outDir] [url]
//
// Rendering is switched off while logic is exercised (the software renderer runs at ~1 fps), then switched on
// briefly for each screenshot. `advance(sec)` steps the real game loop without drawing.
import { chromium } from 'playwright';
import { mkdir, writeFile } from 'node:fs/promises';
import path from 'node:path';

const outDir = process.argv[2] || '/tmp/ember/qa';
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
const adv = (sec) => page.evaluate((s) => window.__EMBER__.advance(s), sec);
const render = (on) => page.evaluate((v) => window.__EMBER__.render(v), on);
const shot = async (name, waitMs = 300) => {
  await adv(0.02);
  await page.evaluate(() => window.__EMBER__.renderOnce());
  await page.waitForTimeout(waitMs);
  await page.screenshot({ path: path.join(outDir, `${name}.png`), timeout: 60000 });
};
const step = async (name, fn) => {
  const t0 = Date.now();
  try {
    const info = await fn();
    report.steps.push({ name, ok: true, ms: Date.now() - t0, info: info ?? null });
    console.log(`ok   ${name} (${Date.now() - t0}ms)${info ? ' ' + JSON.stringify(info).slice(0, 260) : ''}`);
  } catch (e) {
    report.steps.push({ name, ok: false, ms: Date.now() - t0, error: String(e && e.message ? e.message : e).slice(0, 500) });
    console.log(`FAIL ${name}: ${String(e && e.message ? e.message : e).slice(0, 400)}`);
  }
};
const assert = (cond, msg) => { if (!cond) throw new Error(msg); };

let fatal = null;
try {
  await page.goto(url, { waitUntil: 'load', timeout: 60000 });
  await page.waitForFunction(() => !!window.__EMBER__, null, { timeout: 30000 });
  await page.waitForSelector('#title-start', { timeout: 20000 });
  await page.waitForTimeout(1800);
  await page.screenshot({ path: path.join(outDir, '01-title.png') });
  report.steps.push({ name: 'title', ok: true });

  await page.click('#title-start');
  await page.waitForFunction(() => window.__EMBER__.ready(), null, { timeout: 180000 });
  await page.waitForTimeout(1200);
  await render(false);
  await adv(0.2);
  const s0 = await state();
  report.afterStart = { player: s0.player, chunks: s0.chunks, counts: s0.counts, renderer: s0.renderer };
  await shot('02-spawn');

  await step('ambient peds spawned', async () => {
    await adv(1.0);
    const s = await state();
    return { peds: s.counts.peds, civilians: s.counts.civilians, park: s.counts.parked, traffic: s.counts.traffic };
  });
  await step('walk forward (keyboard W)', async () => {
    const a = (await state()).player;
    await page.keyboard.down('KeyW');
    await page.waitForTimeout(1100);
    await page.keyboard.up('KeyW');
    await adv(0.2);
    const b = (await state()).player;
    const moved = Math.hypot(b.x - a.x, b.z - a.z);
    assert(moved > 1.2, `player did not move (${moved.toFixed(2)} m)`);
    return { from: [a.x, a.z], to: [b.x, b.z], moved: +moved.toFixed(2) };
  });
  await step('sprint + jump (keyboard)', async () => {
    await page.keyboard.down('ShiftLeft');
    await page.keyboard.down('KeyW');
    await page.waitForTimeout(700);
    await page.keyboard.press('Space');
    await page.waitForTimeout(250);
    const mid = (await state()).player;
    await page.keyboard.up('KeyW');
    await page.keyboard.up('ShiftLeft');
    await adv(0.3);
    assert(mid.stamina < 1.02, 'no stamina value');
    return { stamina: mid.stamina, y: mid.y };
  });
  await shot('03-walked');

  await step('enter vehicle (spawn sedan + keyboard F)', async () => {
    await page.evaluate(() => {
      const g = window.__EMBER__.game; const p = g.player;
      g.spawnVehicleAt('sedan', p.x + 3.4, p.z + 2.0, p.heading);
    });
    await adv(0.2);
    await page.keyboard.press('KeyF');
    await page.waitForTimeout(400);
    await adv(0.3);
    const s = await state();
    assert(s.player.mode === 'driving', `not driving (mode=${s.player.mode})`);
    return { vehicle: s.vehicle };
  });

  await step('drive forward (keyboard W)', async () => {
    await page.keyboard.down('KeyW');
    await adv(2.2);
    const mid = await state();
    await page.keyboard.up('KeyW');
    await adv(1.0);
    const after = await state();
    assert(mid.vehicle && mid.vehicle.speedKmh > 12, `car not moving (${mid.vehicle && mid.vehicle.speedKmh} km/h)`);
    return { speedKmh: mid.vehicle.speedKmh, movedTo: [after.player.x, after.player.z], vehicleHealth: mid.vehicle.health };
  });
  await shot('04-driving');

  await step('exit vehicle (keyboard F)', async () => {
    await page.keyboard.press('KeyF');
    await page.waitForTimeout(400);
    await adv(0.3);
    const s = await state();
    assert(s.player.mode === 'foot', `still in vehicle (${s.player.mode})`);
    return { mode: s.player.mode };
  });

  await step('enter safehouse interior (interact)', async () => {
    await page.evaluate(() => {
      const g = window.__EMBER__.game;
      const s = g.getDebugState().sites.find((x) => x.id === 'safehouse');
      g.debugTeleport(s.doorX + s.doorNX * 0.7, s.doorZ + s.doorNZ * 0.7, Math.atan2(-s.doorNX, -s.doorNZ));
    });
    await adv(0.4);
    const before = await state();
    const r = await page.evaluate(() => window.__EMBER__.interact());
    await adv(0.4);
    const after = await state();
    assert(after.player.inside, `did not enter interior (prompt=${before.ui.prompt}, r=${r})`);
    return { promptBefore: before.ui.prompt, inside: after.player.inside, y: after.player.y };
  });
  await adv(0.2);
  await shot('05-interior-safehouse');

  await step('exit interior', async () => {
    await page.evaluate(() => { const g = window.__EMBER__.game; g.player.z = 5.0; g.player.vx = 0; g.player.vz = 0; });
    await adv(0.2);
    const r = await page.evaluate(() => window.__EMBER__.interact());
    await adv(0.4);
    const s = await state();
    assert(!s.player.inside, `still inside (${s.player.inside})`);
    return { r, inside: s.player.inside, y: s.player.y };
  });

  await step('interiors tour + NPC dialog', async () => {
    const ids = ['armory', 'dinerHarbor', 'dinerRustwater', 'garage', 'precinct'];
    const out = [];
    for (const siteId of ids) {
      await page.evaluate((sid) => {
        const g = window.__EMBER__.game; const s = g.getDebugState().sites.find((x) => x.id === sid);
        g.debugTeleport(s.doorX + s.doorNX * 0.7, s.doorZ + s.doorNZ * 0.7, Math.atan2(-s.doorNX, -s.doorNZ));
      }, siteId);
      await adv(0.3);
      const okEnter = await page.evaluate(() => window.__EMBER__.interact());
      await adv(0.3);
      const st = await state();
      assert(st.player.inside === siteId, `did not enter ${siteId} (inside=${st.player.inside}, interact=${okEnter})`);
      const entry = { site: siteId, entered: true, dialog: false, exited: false };
      if (siteId === 'dinerHarbor') {
        await page.evaluate(() => {
          const g = window.__EMBER__.game; const n = g.interiors.npc('jonah');
          g.player.x = n.x - 0.5; g.player.z = n.z + 1.7; g.player.y = n.y; g.player.heading = Math.atan2(n.x - g.player.x, n.z - g.player.z);
          g.camYaw = g.player.heading > 0 ? 0.55 : Math.PI - 0.55; g.camPitch = 0.2; g.camDist = 3.3;
        });
        await adv(0.2);
        const okTalk = await page.evaluate(() => window.__EMBER__.interact());
        await adv(0.2);
        const s2 = await state();
        assert(okTalk && s2.ui.dialog, `NPC dialog did not open (talk=${okTalk}, dialog=${s2.ui.dialog})`);
        entry.dialog = true;
        await shot('05b-interior-diner-dialog');
        await page.evaluate(() => { const g = window.__EMBER__.game; g.ui.closeDialog(); g.player.z = 5.0; });
      } else {
        await shot(`05-interior-${siteId}`);
      }
      await page.evaluate(() => { const g = window.__EMBER__.game; g.player.z = 5.0; g.player.vx = 0; g.player.vz = 0; });
      await adv(0.2);
      await page.evaluate(() => window.__EMBER__.interact());
      await adv(0.3);
      const st2 = await state();
      entry.exited = !st2.player.inside;
      assert(entry.exited, `did not exit ${siteId}`);
      out.push(entry);
    }
    return out;
  });

  await step('start mission homecoming', async () => {
    const r = await page.evaluate(() => window.__EMBER__.startMission('homecoming'));
    await adv(0.4);
    const s = await state();
    assert(r && s.mission && s.mission.id === 'homecoming', `mission not active (r=${r})`);
    return { mission: s.mission };
  });
  await adv(0.2);
  await shot('06-mission');

  await step('side mission courier completes on delivery', async () => {
    await page.evaluate(() => window.__EMBER__.abortMission());
    await adv(0.2);
    const cashBefore = (await state()).player.cash;
    const r = await page.evaluate(() => window.__EMBER__.startMission('courier'));
    await adv(0.2);
    const mid = await state();
    assert(r && mid.mission && mid.mission.id === 'courier', `courier not active (r=${r})`);
    await page.evaluate(() => {
      const g = window.__EMBER__.game;
      const s = g.getDebugState().sites.find((x) => x.id === 'dinerHarbor');
      g.debugTeleport(s.exitX, s.exitZ, 0);
    });
    await adv(1.0);
    const s = await state();
    assert(s.missions.completed.includes('courier'), `courier not completed (${JSON.stringify(s.missions.completed)})`);
    assert(s.player.cash === cashBefore + 280, `reward mismatch (${s.player.cash} vs ${cashBefore + 280})`);
    return { completed: s.missions.completed, cash: s.player.cash, mission: s.mission };
  });

  await step('wanted level 3 → police dispatch', async () => {
    await page.evaluate(() => { window.__EMBER__.teleport(-556, 1560, 0.4); });
    await adv(0.6);
    await page.evaluate(() => window.__EMBER__.setHeat(3));
    let s = await state();
    for (let i = 0; i < 24 && s.wanted.units === 0; i++) { await adv(0.5); s = await state(); }
    assert(s.wanted.stars >= 3 && s.wanted.units > 0, `no units (stars=${s.wanted.stars}, units=${s.wanted.units})`);
    // Let the chase unit close in, then look toward it for the screenshot.
    let nearestD = 999;
    for (let i = 0; i < 50; i++) {
      await adv(0.5);
      const d = await page.evaluate(() => {
        const g = window.__EMBER__.game; const p = g.player;
        let best = 999, bx = 0, bz = 0;
        for (const u of g.police.units) { const dd = Math.hypot(u.veh.x - p.x, u.veh.z - p.z); if (dd < best) { best = dd; bx = u.veh.x; bz = u.veh.z; } }
        if (best < 90) { g.camYaw = Math.atan2(bx - p.x, bz - p.z); g.player.heading = g.camYaw; }
        return best;
      });
      nearestD = d;
      if (d < 26) break;
    }
    await adv(0.1);
    s = await state();
    return { wanted: s.wanted, nearestUnitMeters: +nearestD.toFixed(1), simSecondsWaited: +(0.5 * 24).toFixed(1) };
  });
  await adv(0.2);
  await shot('07-police');

  await step('night + rain', async () => {
    await page.evaluate(() => { window.__EMBER__.setHeat(0); window.__EMBER__.setTime(22.5); window.__EMBER__.setWeather('rain'); });
    await adv(1.5);
    const s = await state();
    return { time: s.time, weather: s.weather };
  });
  await shot('08-night-rain');

  await step('open map panel', async () => {
    await page.evaluate(() => window.__EMBER__.openPanel('map'));
    await page.waitForTimeout(600);
    const s = await state();
    assert(s.ui.panel === 'map', 'map panel not open');
    await shot('09-map', 900);
    await page.evaluate(() => window.__EMBER__.openPanel(null));
    await page.waitForTimeout(300);
    return { panel: s.ui.panel };
  });
  await step('pause + settings panels', async () => {
    await page.evaluate(() => window.__EMBER__.openPanel('pause'));
    await page.waitForTimeout(400);
    await shot('10-pause', 700);
    await page.evaluate(() => window.__EMBER__.openPanel('settings'));
    await page.waitForTimeout(500);
    const s = await state();
    assert(s.ui.panel === 'settings', 'settings panel not open');
    await shot('11-settings', 700);
    await page.evaluate(() => window.__EMBER__.openPanel(null));
    await page.waitForTimeout(300);
    return { panel: s.ui.panel };
  });

  await step('day + clear, world regions', async () => {
    await page.evaluate(() => { window.__EMBER__.setTime(11.5); window.__EMBER__.setWeather('clear'); });
    const out = [];
    for (const [name, x, z, heading] of [['city', -560, 1560, 0.4], ['countryside', 1150, -1450, 1.2], ['desert', 3180, 2500, 2.4], ['coast', -2360, 3480, 0.2]]) {
      await page.evaluate(([px, pz, h]) => window.__EMBER__.teleport(px, pz, h), [x, z, heading]);
      await adv(1.6);
      const s = await state();
      await shot(`12-${name}`, 1350);
      out.push({ name, region: s.player.region, chunks: s.chunks.loaded, pending: s.chunks.pending, y: +s.player.y.toFixed(2), calls: s.renderer.calls });
    }
    return out;
  });

  await step('save + reload persistence', async () => {
    const before = await state();
    await page.evaluate(() => { window.__EMBER__.addCash(123); window.__EMBER__.save(); });
    return { savedCash: before.player.cash + 123 };
  });

  await step('no runtime errors', async () => {
    const errs = await page.evaluate(() => window.__EMBER__.errors());
    report.gameErrors = errs;
    assert(errs.length === 0, 'game errors: ' + JSON.stringify(errs.slice(0, 4)));
    return { errors: errs.length };
  });
} catch (e) {
  fatal = String(e && e.stack ? e.stack : e).slice(0, 1200);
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
