// Entry point: boots the game, exposes the debug API used by automated tests.
import { Game } from './game/game';
import { preloadTextureAssets } from './world/textureAssets';

declare global {
  interface Window {
    __EMBER__?: Record<string, unknown>;
  }
}

async function boot(): Promise<void> {
  const root = document.getElementById('game-root');
  const uiRoot = document.getElementById('ui-root');
  if (!root || !uiRoot) throw new Error('Missing #game-root or #ui-root');
  // Rotate hint for portrait phones
  const rotate = document.createElement('div');
  rotate.className = 'rotate-overlay';
  rotate.innerHTML = '<div class="phone-icon"></div><h2>Turn your iPhone sideways</h2><p>EMBERLINE is played in landscape. Rotate your device to continue.</p>';
  document.body.appendChild(rotate);

  // Load the bundled PNG textures (textures/*.png) before the materials are built.
  const bootT0 = performance.now();
  await preloadTextureAssets();
  const assetsMs = Math.round(performance.now() - bootT0);

  let game: Game;
  try {
    game = new Game(root, uiRoot);
    console.info(`[EMBERLINE] boot: textures ${assetsMs} ms, game ${Math.round(performance.now() - bootT0 - assetsMs)} ms`);
  } catch (err) {
    console.error('[EMBERLINE] fatal boot error', err);
    uiRoot.innerHTML = `<div class="fatal-error"><h1>EMBERLINE could not start</h1><p>${String(err)}</p><p>This build needs WebGL2. Try a recent Safari or Chrome.</p></div>`;
    return;
  }
  const api: Record<string, unknown> = {
    version: '1.0.0',
    get game() { return game; },
    ready: () => game.isReady(),
    state: () => game.getDebugState(),
    buildings: () => game.debugBuildings(),
    start: () => game.startFromUI(),
    teleport: (x: number, z: number, heading?: number) => game.debugTeleport(x, z, heading),
    setTime: (h: number) => game.setTime(h),
    setWeather: (w: string) => game.setWeather(w),
    setQuality: (q: string) => game.setQuality(q),
    addCash: (n: number) => game.addCash(n),
    setHeat: (n: number) => game.debugSetHeat(n),
    errors: () => game.errors,
    interact: () => game.debugInteract(),
    startMission: (id: string) => game.debugStartMission(id),
    abortMission: () => game.debugAbortMission(),
    enterVehicle: () => game.debugEnterVehicle(),
    spawnVehicle: (spec: string, x?: number, z?: number, heading?: number) => {
      const p = game.player;
      return game.spawnVehicleAt(spec, x ?? p.x + 4, z ?? p.z, heading ?? p.heading)?.id ?? null;
    },
    setHealth: (h: number, armor?: number) => { game.player.health = Math.max(0, h); if (armor !== undefined) game.player.armor = armor; if (h <= 0) game.damagePlayer(999, 'other'); },
    hurt: (amount: number) => game.damagePlayer(amount, 'other'),
    giveWeapon: (id: string) => { game.player.owned.add(id); game.player.weaponIndex = Math.max(0, ['fists', 'pistol', 'smg', 'shotgun'].indexOf(id)); },
    openPanel: (name: string | null) => { game.ui.openPanel((name ?? null) as null); },
    save: () => game.saveGame(),
    advance: (sec: number, step?: number) => game.debugAdvance(sec, step),
    render: (on: boolean) => game.setRenderEnabled(on),
    renderOnce: () => game.debugRenderOnce(),
    press: (a: string) => game.debugPress(a as never),
    release: (a: string) => game.debugRelease(a as never),
    stick: (x: number, y: number) => game.debugStick(x, y),
    look: (dx: number, dy: number) => game.debugLook(dx, dy),
    clearSave: () => { try { localStorage.removeItem('emberline.save.v1'); } catch { /* ignore */ } },
    clearErrors: () => { game.errors.length = 0; },
  };
  window.__EMBER__ = api;
  const params = new URLSearchParams(location.search);
  if (params.get('autostart') === '1') {
    void game.startFromUI();
  }
  if (params.get('debug') === '1') {
    console.info('[EMBERLINE] debug mode');
  }
}

if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', () => { void boot(); });
} else {
  void boot();
}
