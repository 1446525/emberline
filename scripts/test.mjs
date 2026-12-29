// Bundles TypeScript tests with esbuild and runs them with the Node test runner.
import { build } from 'esbuild';
import { spawnSync } from 'node:child_process';
import { mkdirSync } from 'node:fs';

mkdirSync('.tmp', { recursive: true });
const result = await build({
  entryPoints: ['test/core.test.ts'],
  bundle: true,
  platform: 'node',
  format: 'esm',
  target: 'node20',
  outfile: '.tmp/core.test.mjs',
  sourcemap: 'inline',
  logLevel: 'info',
});
if (result.errors.length) process.exit(1);
const run = spawnSync(process.execPath, ['--test', '.tmp/core.test.mjs'], { stdio: 'inherit' });
process.exit(run.status ?? 1);
