// Build script: bundles the game (JS + CSS) into dist/ and optionally stages the iOS web folder.
import { build } from 'esbuild';
import { cp, mkdir, rm, stat, readFile, writeFile } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const dist = path.join(root, 'dist');
const isIOS = process.argv.includes('--ios');
const isDev = process.argv.includes('--dev');
const minify = !isDev && !process.argv.includes('--no-minify');

async function run() {
  const t0 = Date.now();
  await rm(dist, { recursive: true, force: true });
  await mkdir(dist, { recursive: true });

  await build({
    entryPoints: [path.join(root, 'src/main.ts')],
    bundle: true,
    format: 'iife',
    target: ['es2020', 'safari15', 'chrome90'],
    outfile: path.join(dist, 'app.js'),
    minify,
    legalComments: 'none',
    sourcemap: isDev ? 'inline' : false,
    logLevel: 'info',
    define: { 'process.env.NODE_ENV': JSON.stringify(isDev ? 'development' : 'production') },
  });

  await build({
    entryPoints: [path.join(root, 'src/styles.css')],
    bundle: true,
    outfile: path.join(dist, 'app.css'),
    minify,
    logLevel: 'info',
  });

  // Static files
  const publicDir = path.join(root, 'public');
  await cp(publicDir, dist, { recursive: true });

  // Stamp the service worker / version meta
  const pkg = JSON.parse(await readFile(path.join(root, 'package.json'), 'utf8'));
  const index = await readFile(path.join(dist, 'index.html'), 'utf8');
  await writeFile(path.join(dist, 'index.html'), index.replaceAll('__VERSION__', pkg.version));
  await writeFile(path.join(dist, 'version.json'), JSON.stringify({ version: pkg.version, builtAt: new Date().toISOString() }));

  const jsStat = await stat(path.join(dist, 'app.js'));
  const cssStat = await stat(path.join(dist, 'app.css'));
  console.log(`[build] dist ready in ${Date.now() - t0} ms (app.js ${(jsStat.size / 1024).toFixed(0)} kB, app.css ${(cssStat.size / 1024).toFixed(0)} kB)`);

  if (isIOS) {
    const webDest = path.join(root, 'ios/Emberline/web');
    await rm(webDest, { recursive: true, force: true });
    await mkdir(path.dirname(webDest), { recursive: true });
    await cp(dist, webDest, { recursive: true });
    console.log(`[build] staged iOS web bundle at ${path.relative(root, webDest)}`);
  }
  if (!existsSync(path.join(dist, 'index.html'))) throw new Error('index.html missing after build');
}

run().catch((err) => {
  console.error('[build] failed:', err);
  process.exit(1);
});
