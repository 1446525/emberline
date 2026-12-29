// QA driver for the iPhone-style touch layer: landscape phone viewport, synthetic touch pointers on the
// joystick, action buttons and driving pedals. Usage: node scripts/qa-touch.mjs [outDir] [url]
import { chromium } from 'playwright';
import { mkdir, writeFile } from 'node:fs/promises';
import path from 'node:path';

const outDir = process.argv[2] || '/tmp/ember/touch';
const url = process.argv[3] || 'http://127.0.0.1:3001/';
await mkdir(outDir, { recursive: true });
const extraLibs = process.env.EMBER_LD_LIBRARY_PATH || '/tmp/chromeroot/usr/lib/x86_64-linux-gnu:/tmp/chromeroot/lib/x86_64-linux-gnu';
const browser = await chromium.launch({
  headless: true,
  env: { ...process.env, LD_LIBRARY_PATH: extraLibs, FONTCONFIG_FILE: '/tmp/chromeroot/etc/fonts/fonts.conf', FONTCONFIG_PATH: '/tmp/chromeroot/etc/fonts' },
  args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist', '--disable-gpu-sandbox', '--no-sandbox', '--autoplay-policy=no-user-gesture-required'],
});
// iPhone 13/14 landscape logical viewport (844 x 390) with touch + mobile media queries; DPR 1 for fast software rendering.
const context = await browser.newContext({ viewport: { width: 844, height: 390 }, deviceScaleFactor: 1, hasTouch: true, isMobile: true });
const page = await context.newPage();
const logs = [];
page.on('console', (m) => { if (m.type() === 'error') logs.push(`[error] ${m.text()}`); });
page.on('pageerror', (e) => logs.push(`[pageerror] ${e.message}`));
const report = { steps: [], consoleErrors: [] };
const state = () => page.evaluate(() => window.__EMBER__.state());
const adv = (sec) => page.evaluate((s) => window.__EMBER__.advance(s), sec);
const shot = async (name) => {
  await adv(0.02);
  await page.evaluate(() => window.__EMBER__.renderOnce());
  await page.waitForTimeout(300);
  await page.screenshot({ path: path.join(outDir, `${name}.png`), timeout: 60000 });
};
const step = async (name, fn) => {
  try { const info = await fn(); report.steps.push({ name, ok: true, info: info ?? null }); console.log(`ok   ${name} ${JSON.stringify(info ?? null).slice(0, 240)}`); }
  catch (e) { report.steps.push({ name, ok: false, error: String(e && e.message ? e.message : e).slice(0, 400) }); console.log(`FAIL ${name}: ${String(e && e.message ? e.message : e).slice(0, 300)}`); }
};
const assert = (c, m) => { if (!c) throw new Error(m); };
// Dispatch synthetic touch pointers on an element found by selector.
const touch = async (selector, type, dx = 0, dy = 0) => page.evaluate(([sel, t, ox, oy]) => {
  const el = document.querySelector(sel);
  if (!el) throw new Error('missing ' + sel);
  const r = el.getBoundingClientRect();
  const cx = r.left + r.width / 2 + ox, cy = r.top + r.height / 2 + oy;
  const target = t === 'down' ? el : el;
  target.dispatchEvent(new PointerEvent('pointer' + t, { bubbles: true, cancelable: true, pointerId: 71, pointerType: 'touch', isPrimary: true, clientX: cx, clientY: cy, button: 0, buttons: 1 }));
  return [cx, cy];
}, [selector, type, dx, dy]);

let fatal = null;
try {
  await page.goto(url, { waitUntil: 'load', timeout: 60000 });
  await page.waitForFunction(() => !!window.__EMBER__, null, { timeout: 30000 });
  await page.waitForSelector('#title-start', { timeout: 20000 });
  await page.waitForTimeout(1500);
  await page.screenshot({ path: path.join(outDir, 't01-title.png') });
  await page.tap('#title-start');
  await page.waitForFunction(() => window.__EMBER__.ready(), null, { timeout: 180000 });
  await page.evaluate(() => window.__EMBER__.render(false));
  await adv(1.0);
  await shot('t02-hud');

  await step('touch joystick moves Rhea', async () => {
    const a = (await state()).player;
    const [cx, cy] = await touch('#stick-zone', 'down', -100, 60);
    await page.evaluate(([x, y]) => {
      const z = document.querySelector('#stick-zone');
      z.dispatchEvent(new PointerEvent('pointermove', { bubbles: true, cancelable: true, pointerId: 71, pointerType: 'touch', clientX: x, clientY: y - 46, buttons: 1 }));
    }, [cx, cy]);
    await adv(1.4);
    const mid = (await state()).player;
    await page.evaluate(([x, y]) => {
      const z = document.querySelector('#stick-zone');
      z.dispatchEvent(new PointerEvent('pointerup', { bubbles: true, cancelable: true, pointerId: 71, pointerType: 'touch', clientX: x, clientY: y - 46 }));
    }, [cx, cy]);
    await adv(0.2);
    const moved = Math.hypot(mid.x - a.x, mid.z - a.z);
    assert(moved > 1.5, `joystick did not move player (${moved.toFixed(2)} m)`);
    return { moved: +moved.toFixed(2) };
  });
  await step('ATTACK button fires pistol', async () => {
    const before = (await state()).player.mag;
    await touch('.t-attack', 'down');
    await adv(0.05);
    await touch('.t-attack', 'up');
    await adv(0.4);
    const after = (await state()).player;
    assert(after.mag < before || before === null, `mag did not decrease (${before} -> ${after.mag})`);
    return { magBefore: before, magAfter: after.mag };
  });
  await step('ENTER button + GAS pedal driving', async () => {
    await page.evaluate(() => { const g = window.__EMBER__.game; const p = g.player; g.spawnVehicleAt('taxi', p.x + 3.2, p.z + 1.5, p.heading); });
    await adv(0.2);
    await touch('#t-enter', 'down'); await adv(0.05); await touch('#t-enter', 'up'); await adv(0.2);
    let s = await state();
    assert(s.player.mode === 'driving', `did not enter vehicle (${s.player.mode})`);
    await touch('.pedal.gas', 'down');
    await adv(2.0);
    s = await state();
    const speed = s.vehicle.speedKmh;
    await shot('t03-driving');
    await touch('.pedal.gas', 'up');
    await adv(0.5);
    assert(speed > 10, `taxi not accelerating (${speed} km/h)`);
    return { vehicle: s.vehicle.label, speedKmh: speed };
  });
  await step('EXIT button leaves vehicle', async () => {
    await touch('#t-exit', 'down'); await adv(0.05); await touch('#t-exit', 'up'); await adv(0.4);
    const s = await state();
    assert(s.player.mode === 'foot', `still driving (${s.player.mode})`);
    return { mode: s.player.mode };
  });
  await step('MAP + PAUSE buttons open panels', async () => {
    await page.tap('.sysbtn[data-hud="map"]');
    await page.waitForTimeout(500);
    let s = await state();
    const mapOpen = s.ui.panel;
    await shot('t04-map');
    await page.evaluate(() => window.__EMBER__.openPanel(null));
    await page.waitForTimeout(300);
    await page.tap('.sysbtn[data-hud="pause"]');
    await page.waitForTimeout(500);
    s = await state();
    const pauseOpen = s.ui.panel;
    await shot('t05-pause');
    await page.evaluate(() => window.__EMBER__.openPanel(null));
    await page.waitForTimeout(300);
    assert(mapOpen === 'map' && pauseOpen === 'pause', `panels: map=${mapOpen} pause=${pauseOpen}`);
    return { mapOpen, pauseOpen };
  });
  await step('no runtime errors', async () => {
    const errs = await page.evaluate(() => window.__EMBER__.errors());
    assert(errs.length === 0, 'game errors: ' + JSON.stringify(errs.slice(0, 3)));
    return { errors: errs.length };
  });
} catch (e) {
  fatal = String(e && e.stack ? e.stack : e);
  console.log('FATAL', fatal);
}
report.fatal = fatal;
report.consoleErrors = logs.slice(0, 10);
await writeFile(path.join(outDir, 'report.json'), JSON.stringify(report, null, 2));
if (logs.length) console.log('--- page logs ---\n' + logs.slice(0, 10).join('\n'));
const failed = report.steps.filter((s) => !s.ok).length + (fatal ? 1 : 0);
console.log(`DONE steps=${report.steps.length} failed=${failed}`);
await browser.close();
process.exit(failed ? 1 : 0);
