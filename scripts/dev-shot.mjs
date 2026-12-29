// Dev/QA helper: open the game in headless Chromium (software WebGL), capture screenshots.
// Usage: node scripts/dev-shot.mjs <outPrefix> [url] [--play]
import { chromium } from 'playwright';
import { mkdir } from 'node:fs/promises';
import path from 'node:path';

const outPrefix = process.argv[2] || 'shots/dev';
const url = process.argv[3] || 'http://127.0.0.1:3001/';
const play = process.argv.includes('--play');
const dir = path.dirname(outPrefix);
await mkdir(dir, { recursive: true });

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
page.on('console', (m) => { if (m.type() === 'error' || m.type() === 'warning') logs.push(`[${m.type()}] ${m.text()}`); });
page.on('pageerror', (e) => logs.push(`[pageerror] ${e.message}`));
await page.goto(url, { waitUntil: 'load', timeout: 60000 });
await page.waitForTimeout(2500);
await page.screenshot({ path: `${outPrefix}-title.png` });
console.log('title shot done');
if (play) {
  const t0 = Date.now();
  await page.click('#title-start');
  try {
    await page.waitForFunction(() => (window).__EMBER__?.ready?.(), null, { timeout: 180000 });
  } catch (e) {
    console.log('start timed out:', e.message);
  }
  console.log('start took ms:', Date.now() - t0);
  await page.waitForTimeout(2500);
  await page.screenshot({ path: `${outPrefix}-play.png` });
  const state = await page.evaluate(() => (window).__EMBER__?.state?.());
  console.log(JSON.stringify(state, null, 2));
}
console.log(logs.slice(0, 30).join('\n'));
await browser.close();
