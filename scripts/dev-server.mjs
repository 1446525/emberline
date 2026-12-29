// Development server: initial build, then esbuild watch + static server on port 3001.
import { context } from 'esbuild';
import { spawnSync } from 'node:child_process';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { startStaticServer } from './serve.mjs';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const dist = path.join(root, 'dist');
const port = Number(process.env.PORT || 3001);

console.log('[dev] initial build...');
const first = spawnSync(process.execPath, [path.join(root, 'scripts/build.mjs'), '--dev', '--no-minify'], { stdio: 'inherit' });
if (first.status !== 0) process.exit(first.status ?? 1);

const ctx = await context({
  entryPoints: [path.join(root, 'src/main.ts')],
  bundle: true,
  format: 'iife',
  target: ['es2020', 'safari15'],
  outfile: path.join(dist, 'app.js'),
  sourcemap: 'inline',
  logLevel: 'info',
  define: { 'process.env.NODE_ENV': '"development"' },
  plugins: [{
    name: 'notify',
    setup(b) {
      b.onEnd((result) => {
        if (result.errors.length === 0) console.log('[dev] rebuilt app.js');
      });
    },
  }],
});
await ctx.watch();

await startStaticServer(dist, port, '0.0.0.0');
console.log('[dev] watching src/main.ts for changes (CSS/HTML changes need a rebuild; run build then restart)');
