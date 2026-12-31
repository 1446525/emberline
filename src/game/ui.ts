// HUD, touch controls and modal panels (pause, map, settings, controls, dialogs, wasted/busted).
// Pure DOM/CSS overlay; the game feeds it state each frame and receives callbacks.
import type { ActionName, Input } from './input';
import { DEFAULT_SETTINGS, GAME_VERSION, QUALITY_PRESETS, type QualityId, type Settings } from '../config';

export type PanelName = 'pause' | 'map' | 'settings' | 'controls' | null;

const QUALITY_NOTES: Record<QualityId, string> = {
  low: 'Fastest. Simple visuals with fewer cars and people.',
  medium: 'Lighter effects for smoother play on older devices.',
  high: 'Full detail with shadows and bloom. Recommended.',
  ultra: 'Best visuals with the highest resolution and ambient occlusion.',
};

export interface DialogOption { id: string; label: string; note?: string; disabled?: boolean; primary?: boolean }
export interface DialogSpec { speaker: string; title?: string; text: string; options: DialogOption[]; accent?: string }

export interface UICallbacks {
  onPanelChange(panel: PanelName): void;
  onSetting<K extends keyof Settings>(key: K, value: Settings[K]): void;
  onSave(): void;
  onQuit(): void;
  onWastedContinue(): void;
  onDialogOption(id: string): void;
  onTouchUse(): void;
}

function el<K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string, html?: string): HTMLElementTagNameMap[K] {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (html !== undefined) e.innerHTML = html;
  return e;
}

function escapeHtml(s: string): string {
  return s.replace(/[&<>"']/g, (ch) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[ch] as string));
}

export class GameUI {
  readonly root: HTMLElement;
  readonly hud: HTMLElement;
  readonly minimap: HTMLCanvasElement;
  readonly worldMap: HTMLCanvasElement;
  cb: UICallbacks | null = null;
  panel: PanelName = null;
  dialogOpen = false;
  wastedOpen = false;
  private input: Input;
  private lookCanvas: HTMLElement | null = null;
  private mode: 'foot' | 'walkless' | 'driving' | 'boat' = 'foot';
  private touchBuilt = false;
  private stickPointer = -1;
  private stickBaseX = 0;
  private stickBaseY = 0;
  private stickRadius = 56;
  private lookPointers = new Map<number, { x: number; y: number }>();
  private toastTimer = 0;
  private subtitleTimer = 0;
  private bannerTimer = 0;
  private shotsFired = 0;
  private settings: Settings = { ...DEFAULT_SETTINGS };
  private dialogSpec: DialogSpec | null = null;
  private lastInteract: string | null = null;
  private els: Record<string, HTMLElement> = {};

  constructor(parent: HTMLElement, input: Input) {
    this.input = input;
    this.root = el('div', 'ui-root');
    parent.appendChild(this.root);

    // --- HUD ---------------------------------------------------------------
    this.hud = el('div', 'hud mode-foot');
    this.hud.innerHTML = `
      <div class="hud-tl">
        <div class="minimap-wrap"><canvas class="minimap" width="340" height="340"></canvas></div>
        <div class="status-row"><span id="ui-loc">PORT CALIGO</span><span class="dot">•</span><span id="ui-clock">18:00</span><span class="dot">•</span><span id="ui-weather">Clear</span></div>
        <div class="floor-chip hidden" id="ui-floor"></div>
        <div class="bars">
          <div class="bar hp"><i id="ui-hp"></i></div>
          <div class="bar ar"><i id="ui-ar"></i></div>
          <div class="bar st"><i id="ui-st"></i></div>
        </div>
        <div class="wanted" id="ui-wanted"></div>
      </div>
      <div class="hud-tr">
        <div class="sysbtns">
          <button class="sysbtn" data-hud="missions" title="Missions">☰</button>
          <button class="sysbtn" data-hud="map" title="Map">MAP</button>
          <button class="sysbtn" data-hud="pause" title="Pause">❚❚</button>
        </div>
        <div class="cash" id="ui-cash">$0</div>
        <div class="mission-panel hidden" id="ui-mission">
          <div class="mp-kind" id="ui-mission-kind">MISSION</div>
          <div class="mp-title" id="ui-mission-title"></div>
          <div class="mp-obj" id="ui-mission-obj"></div>
          <div class="mp-meta"><span id="ui-mission-dist"></span><span id="ui-mission-timer"></span></div>
        </div>
        <div class="feed" id="ui-feed"></div>
      </div>
      <div class="crosshair" id="ui-crosshair"></div>
      <div class="interact-prompt hidden" id="ui-interact"></div>
      <div class="weapon-hud" id="ui-weapon"><div class="w-name"></div><div class="w-ammo"></div></div>
      <div class="vehicle-hud hidden" id="ui-vehicle">
        <div class="v-speed"><b>0</b><span>KM/H</span></div>
        <div class="v-info"><div class="v-name"></div><div class="v-bar"><i></i></div><div class="v-sub"></div></div>
      </div>
      <div class="subtitle hidden" id="ui-subtitle"></div>
      <div class="toast-stack" id="ui-toasts"></div>
      <div class="banner hidden" id="ui-banner"><div class="banner-title"></div><div class="banner-sub"></div></div>
      <div class="fps hidden" id="ui-fps"></div>
      <div class="touch-ui" id="ui-touch"></div>
    `;
    this.root.appendChild(this.hud);
    this.minimap = this.hud.querySelector('.minimap') as HTMLCanvasElement;
    this.els.loc = this.hud.querySelector('#ui-loc') as HTMLElement;
    this.els.clock = this.hud.querySelector('#ui-clock') as HTMLElement;
    this.els.weather = this.hud.querySelector('#ui-weather') as HTMLElement;
    this.els.floor = this.hud.querySelector('#ui-floor') as HTMLElement;
    this.els.hp = this.hud.querySelector('#ui-hp') as HTMLElement;
    this.els.ar = this.hud.querySelector('#ui-ar') as HTMLElement;
    this.els.st = this.hud.querySelector('#ui-st') as HTMLElement;
    this.els.wanted = this.hud.querySelector('#ui-wanted') as HTMLElement;
    this.els.cash = this.hud.querySelector('#ui-cash') as HTMLElement;
    this.els.mission = this.hud.querySelector('#ui-mission') as HTMLElement;
    this.els.missionKind = this.hud.querySelector('#ui-mission-kind') as HTMLElement;
    this.els.missionTitle = this.hud.querySelector('#ui-mission-title') as HTMLElement;
    this.els.missionObj = this.hud.querySelector('#ui-mission-obj') as HTMLElement;
    this.els.missionDist = this.hud.querySelector('#ui-mission-dist') as HTMLElement;
    this.els.missionTimer = this.hud.querySelector('#ui-mission-timer') as HTMLElement;
    this.els.feed = this.hud.querySelector('#ui-feed') as HTMLElement;
    this.els.crosshair = this.hud.querySelector('#ui-crosshair') as HTMLElement;
    this.els.interact = this.hud.querySelector('#ui-interact') as HTMLElement;
    this.els.weapon = this.hud.querySelector('#ui-weapon') as HTMLElement;
    this.els.weaponName = this.hud.querySelector('#ui-weapon .w-name') as HTMLElement;
    this.els.weaponAmmo = this.hud.querySelector('#ui-weapon .w-ammo') as HTMLElement;
    this.els.vehicle = this.hud.querySelector('#ui-vehicle') as HTMLElement;
    this.els.vehSpeed = this.hud.querySelector('#ui-vehicle .v-speed b') as HTMLElement;
    this.els.vehName = this.hud.querySelector('#ui-vehicle .v-name') as HTMLElement;
    this.els.vehBar = this.hud.querySelector('#ui-vehicle .v-bar i') as HTMLElement;
    this.els.vehSub = this.hud.querySelector('#ui-vehicle .v-sub') as HTMLElement;
    this.els.subtitle = this.hud.querySelector('#ui-subtitle') as HTMLElement;
    this.els.toasts = this.hud.querySelector('#ui-toasts') as HTMLElement;
    this.els.banner = this.hud.querySelector('#ui-banner') as HTMLElement;
    this.els.bannerTitle = this.hud.querySelector('#ui-banner .banner-title') as HTMLElement;
    this.els.bannerSub = this.hud.querySelector('#ui-banner .banner-sub') as HTMLElement;
    this.els.fps = this.hud.querySelector('#ui-fps') as HTMLElement;
    this.els.touch = this.hud.querySelector('#ui-touch') as HTMLElement;

    this.hud.querySelectorAll<HTMLButtonElement>('.sysbtn').forEach((b) => {
      b.addEventListener('click', (e) => {
        e.stopPropagation();
        const name = b.dataset.hud!;
        if (name === 'pause') this.openPanel('pause');
        else if (name === 'map') this.openPanel('map');
        else if (name === 'missions') this.toggleMissionsCard();
      });
    });

    // --- Panels ------------------------------------------------------------
    this.panelRoot = el('div', 'panel-root');
    this.panelRoot.innerHTML = `
      <div class="modal pause-modal hidden" data-panel="pause">
        <div class="modal-card narrow">
          <div class="modal-kicker">EMBERLINE</div>
          <h2 class="modal-title">PAUSED</h2>
          <div class="pause-sub" id="ui-pause-sub"></div>
          <div class="menu-list">
            <button class="menu-btn primary" data-act="resume">Resume</button>
            <button class="menu-btn" data-act="map">World Map</button>
            <button class="menu-btn" data-act="save">Save Game</button>
            <button class="menu-btn" data-act="settings">Settings</button>
            <button class="menu-btn" data-act="controls">Controls</button>
            <button class="menu-btn danger" data-act="quit">Quit to Title</button>
          </div>
          <div class="modal-foot" id="ui-pause-foot"></div>
        </div>
      </div>
      <div class="modal map-modal hidden" data-panel="map">
        <div class="map-card">
          <div class="map-head"><div><div class="modal-kicker">PORT CALIGO</div><h3>World Map</h3></div><button class="menu-btn small" data-act="close">Close</button></div>
          <div class="map-body"><canvas id="ui-worldmap" width="960" height="960"></canvas>
            <div class="map-side" id="ui-map-side"></div>
          </div>
        </div>
      </div>
      <div class="modal settings-modal hidden" data-panel="settings">
        <div class="modal-card wide">
          <div class="modal-head"><div><div class="modal-kicker">OPTIONS</div><h2 class="modal-title">Settings</h2></div><button class="menu-btn small" data-act="close">Close</button></div>
          <div class="settings-grid" id="ui-settings"></div>
        </div>
      </div>
      <div class="modal controls-modal hidden" data-panel="controls">
        <div class="modal-card wide">
          <div class="modal-head"><div><div class="modal-kicker">HELP</div><h2 class="modal-title">Controls</h2></div><button class="menu-btn small" data-act="close">Close</button></div>
          <div class="controls-grid" id="ui-controls"></div>
        </div>
      </div>
      <div class="dialog-layer hidden" id="ui-dialog">
        <div class="dialog-card">
          <div class="dialog-accent"></div>
          <div class="dialog-speaker"></div>
          <div class="dialog-title"></div>
          <div class="dialog-text"></div>
          <div class="dialog-options"></div>
        </div>
      </div>
      <div class="wasted-layer hidden" id="ui-wasted">
        <div class="wasted-title"></div>
        <div class="wasted-sub"></div>
        <button class="menu-btn primary wasted-btn">Continue</button>
      </div>
    `;
    this.root.appendChild(this.panelRoot);
    this.worldMap = this.panelRoot.querySelector('#ui-worldmap') as HTMLCanvasElement;

    // Panel buttons
    this.panelRoot.querySelectorAll<HTMLButtonElement>('.pause-modal [data-act]').forEach((b) => {
      b.addEventListener('click', (e) => {
        e.stopPropagation();
        const act = b.dataset.act;
        if (act === 'resume') this.openPanel(null);
        else if (act === 'map') this.openPanel('map');
        else if (act === 'save') { this.cb?.onSave(); }
        else if (act === 'settings') this.openPanel('settings');
        else if (act === 'controls') this.openPanel('controls');
        else if (act === 'quit') { this.openPanel(null); this.cb?.onQuit(); }
      });
    });
    this.panelRoot.querySelectorAll<HTMLButtonElement>('[data-act="close"]').forEach((b) => {
      b.addEventListener('click', (e) => { e.stopPropagation(); this.openPanel('pause'); });
    });
    // Clicking the dimmed backdrop closes the panel
    this.panelRoot.querySelectorAll<HTMLElement>('.modal').forEach((m) => {
      m.addEventListener('pointerdown', (e) => {
        if (e.target === m) this.openPanel(m.dataset.panel === 'pause' ? null : 'pause');
      });
    });
    (this.panelRoot.querySelector('#ui-dialog .dialog-options') as HTMLElement).addEventListener('click', (e) => {
      const b = (e.target as HTMLElement).closest<HTMLButtonElement>('button[data-opt]');
      if (!b || b.disabled) return;
      e.stopPropagation();
      const id = b.dataset.opt!;
      this.cb?.onDialogOption(id);
    });
    (this.panelRoot.querySelector('.wasted-btn') as HTMLButtonElement).addEventListener('click', (e) => {
      e.stopPropagation();
      this.cb?.onWastedContinue();
    });

    this.buildSettings();
    this.buildControls();
    this.setSettings({ ...DEFAULT_SETTINGS });
  }

  private panelRoot: HTMLElement;
  initialised = false;

  get blocking(): boolean { return this.panel !== null || this.dialogOpen || this.wastedOpen; }

  // ---------------------------------------------------------------------------
  // Touch controls
  // ---------------------------------------------------------------------------

  bindLookCanvas(canvas: HTMLElement): void {
    if (this.lookCanvas) return;
    this.lookCanvas = canvas;
    canvas.addEventListener('pointerdown', (e) => {
      if (e.pointerType !== 'touch') return;
      if (this.blocking) return;
      this.lookPointers.set(e.pointerId, { x: e.clientX, y: e.clientY });
      try { canvas.setPointerCapture(e.pointerId); } catch { /* ignore */ }
    });
    canvas.addEventListener('pointermove', (e) => {
      if (e.pointerType !== 'touch') return;
      const p = this.lookPointers.get(e.pointerId);
      if (!p) return;
      const dx = e.clientX - p.x, dy = e.clientY - p.y;
      p.x = e.clientX; p.y = e.clientY;
      this.input.addLook(dx, dy);
    });
    const end = (e: PointerEvent) => { this.lookPointers.delete(e.pointerId); };
    canvas.addEventListener('pointerup', end);
    canvas.addEventListener('pointercancel', end);
  }

  private buildTouch(): void {
    if (this.touchBuilt) return;
    this.touchBuilt = true;
    const t = this.els.touch;
    t.innerHTML = `
      <div class="stick-zone" id="stick-zone">
        <div class="stick-base" id="stick-base"><div class="stick-knob" id="stick-knob"></div></div>
      </div>
      <div class="action-cluster">
        <button class="tbtn t-attack" data-touch="attack" aria-label="Attack">✷<span>ATTACK</span></button>
        <button class="tbtn t-aim" data-touch="aim" data-hold="1" aria-label="Aim">◎<span>AIM</span></button>
        <button class="tbtn t-jump" data-touch="jump" aria-label="Jump">⤒<span>JUMP</span></button>
        <button class="tbtn t-sprint" data-touch="sprint" data-hold="1" aria-label="Sprint">»<span>RUN</span></button>
        <button class="tbtn t-enter" data-touch="enter" id="t-enter" aria-label="Enter vehicle">⬆<span>ENTER</span></button>
        <button class="tbtn t-interact" data-touch="interact" id="t-interact" aria-label="Interact">E<span id="t-interact-label">USE</span></button>
        <div class="utility-row">
          <button class="tbtn t-heal" data-touch="useItem" aria-label="Use medkit">✚<span>MEDKIT</span></button>
          <button class="tbtn t-switch" data-touch="switch" aria-label="Switch weapon">⇄<span>SWAP</span></button>
          <button class="tbtn t-reload" data-touch="reload" aria-label="Reload">↻<span>RELOAD</span></button>
        </div>
      </div>
      <div class="drive-cluster">
        <button class="tbtn pedal gas" data-touch="throttle" data-hold="1">GAS</button>
        <button class="tbtn pedal brake" data-touch="brake" data-hold="1">BRAKE</button>
        <button class="tbtn t-hand" data-touch="handbrake" data-hold="1">H-BRAKE</button>
        <button class="tbtn t-horn" data-touch="horn">HORN</button>
        <button class="tbtn t-exit" id="t-exit" data-touch="enter" aria-label="Exit vehicle">⤓<span id="t-exit-label">EXIT</span></button>
      </div>
    `;
    t.querySelectorAll<HTMLButtonElement>('.tbtn').forEach((b) => {
      const act = b.dataset.touch as ActionName | 'throttle' | 'brake';
      const hold = b.dataset.hold === '1';
      const down = (e: PointerEvent) => {
        e.preventDefault(); e.stopPropagation();
        b.classList.add('pressed');
        try { b.setPointerCapture(e.pointerId); } catch { /* ignore */ }
        if (act === 'throttle' || act === 'brake') {
          this.heldDrive[act] = true;
        } else {
          this.input.touchPress(act);
          if (!hold) { setTimeout(() => { b.classList.remove('pressed'); }, 110); }
        }
        this.vibrate(8);
      };
      const up = (e: PointerEvent) => {
        e.preventDefault(); e.stopPropagation();
        b.classList.remove('pressed');
        if (act === 'throttle' || act === 'brake') { this.heldDrive[act] = false; return; }
        this.input.touchRelease(act);
      };
      b.addEventListener('pointerdown', down);
      b.addEventListener('pointerup', up);
      b.addEventListener('pointercancel', up);
      b.addEventListener('lostpointercapture', up);
      b.addEventListener('contextmenu', (e) => e.preventDefault());
    });

    // Joystick zone
    const zone = t.querySelector('#stick-zone') as HTMLElement;
    const base = t.querySelector('#stick-base') as HTMLElement;
    const knob = t.querySelector('#stick-knob') as HTMLElement;
    const defaultBase = () => {
      const size = this.settings.joystickSize;
      base.style.left = ''; base.style.top = '';
      base.classList.remove('active');
      knob.style.transform = 'translate(-50%, -50%)';
      t.style.setProperty('--joy', `${size}px`);
      void defaultBase;
    };
    const place = (clientX: number, clientY: number) => {
      const r = zone.getBoundingClientRect();
      const size = this.settings.joystickSize;
      this.stickRadius = size * 0.46;
      this.stickBaseX = Math.max(r.left + size / 2 + 8, Math.min(r.right - size / 2 - 8, clientX));
      this.stickBaseY = Math.max(r.top + size / 2 + 8, Math.min(r.bottom - size / 2 - 8, clientY));
      base.style.left = `${this.stickBaseX - r.left}px`;
      base.style.top = `${this.stickBaseY - r.top}px`;
      base.classList.add('active');
      knob.style.transform = 'translate(-50%, -50%)';
    };
    zone.addEventListener('pointerdown', (e) => {
      if (this.blocking) return;
      if (this.stickPointer !== -1) return;
      e.preventDefault(); e.stopPropagation();
      this.stickPointer = e.pointerId;
      place(e.clientX, e.clientY);
      try { zone.setPointerCapture(e.pointerId); } catch { /* ignore */ }
    });
    zone.addEventListener('pointermove', (e) => {
      if (e.pointerId !== this.stickPointer) return;
      e.preventDefault();
      let dx = e.clientX - this.stickBaseX, dy = e.clientY - this.stickBaseY;
      const d = Math.hypot(dx, dy);
      const R = this.stickRadius;
      if (d > R) { dx = (dx / d) * R; dy = (dy / d) * R; }
      knob.style.transform = `translate(calc(-50% + ${dx}px), calc(-50% + ${dy}px))`;
      const dead = 0.08;
      let nx = dx / R, ny = dy / R;
      const n = Math.hypot(nx, ny);
      if (n < dead) { nx = 0; ny = 0; } else { nx = (nx / Math.max(n, 1)) ; ny = (ny / Math.max(n, 1)); }
      this.input.setStick(nx, -ny);
    });
    const stickEnd = (e: PointerEvent) => {
      if (e.pointerId !== this.stickPointer) return;
      this.stickPointer = -1;
      this.input.setStick(0, 0);
      defaultBase();
    };
    zone.addEventListener('pointerup', stickEnd);
    zone.addEventListener('pointercancel', stickEnd);
    defaultBase();
    this.resetJoystickBase = defaultBase;
  }

  private heldDrive: { throttle: boolean; brake: boolean } = { throttle: false, brake: false };
  private resetJoystickBase: (() => void) | null = null;

  /** Held gas/brake from touch pedals. */
  get drivePedals(): { throttle: boolean; brake: boolean } { return this.heldDrive; }

  vibrate(ms: number): void {
    if (!this.settings.haptics) return;
    try { navigator.vibrate?.(ms); } catch { /* ignore */ }
  }

  // ---------------------------------------------------------------------------
  // Settings panel
  // ---------------------------------------------------------------------------

  private buildSettings(): void {
    const host = this.panelRoot.querySelector('#ui-settings') as HTMLElement;
    const quality = (Object.keys(QUALITY_PRESETS) as QualityId[]).map((q) =>
      `<button class="seg-btn" data-q="${q}">${QUALITY_PRESETS[q].label}</button>`).join('');
    const slider = (key: keyof Settings, label: string, min: number, max: number, step: number, fmt: (v: number) => string) => `
      <div class="set-row"><label>${label}</label>
        <input type="range" data-set="${key}" min="${min}" max="${max}" step="${step}" />
        <span class="set-val" data-val="${key}"></span></div>`;
    const toggle = (key: keyof Settings, label: string) => `
      <div class="set-row"><label>${label}</label>
        <button class="toggle" data-toggle="${key}" role="switch"><i></i></button><span class="set-val"></span></div>`;
    host.innerHTML = `
      <div class="set-section"><h4>Graphics</h4>
        <div class="set-row"><label>Graphics quality</label><div class="seg" id="ui-quality">${quality}</div></div>
        <div class="set-note" id="ui-quality-note"></div>
        ${toggle('showFps', 'Show frame rate')}
      </div>
      <div class="set-section"><h4>Controls</h4>
        ${slider('sensitivity', 'Camera sensitivity', 0.4, 2.2, 0.05, (v) => `${v.toFixed(2)}×`)}
        ${slider('fov', 'Field of view', 50, 80, 1, (v) => `${v}°`)}
        ${slider('joystickSize', 'Joystick size', 90, 160, 2, (v) => `${v}px`)}
        <div class="set-row"><label>Touch layout</label><div class="seg" id="ui-hand"><button class="seg-btn" data-hand="right">Right-handed</button><button class="seg-btn" data-hand="left">Left-handed</button></div></div>
        ${toggle('invertY', 'Invert camera Y')}
        ${toggle('autoSprint', 'Auto sprint (push stick fully)')}
        ${toggle('haptics', 'Haptic feedback')}
      </div>
      <div class="set-section"><h4>Audio & Display</h4>
        ${slider('musicVolume', 'Music volume', 0, 1, 0.05, (v) => `${Math.round(v * 100)}%`)}
        ${slider('sfxVolume', 'Sound effects volume', 0, 1, 0.05, (v) => `${Math.round(v * 100)}%`)}
        ${slider('uiOpacity', 'HUD opacity', 0.35, 1, 0.05, (v) => `${Math.round(v * 100)}%`)}
      </div>`;
    host.querySelectorAll<HTMLInputElement>('input[type=range]').forEach((inp) => {
      inp.addEventListener('input', () => {
        const key = inp.dataset.set as keyof Settings;
        const val = parseFloat(inp.value);
        this.applySetting(key, val as never);
      });
    });
    host.querySelectorAll<HTMLButtonElement>('[data-toggle]').forEach((b) => {
      b.addEventListener('click', () => {
        const key = b.dataset.toggle as keyof Settings;
        this.applySetting(key, !(this.settings[key] as boolean) as never);
      });
    });
    host.querySelectorAll<HTMLButtonElement>('#ui-quality .seg-btn').forEach((b) => {
      b.addEventListener('click', () => this.applySetting('quality', b.dataset.q as QualityId));
    });
    host.querySelectorAll<HTMLButtonElement>('#ui-hand .seg-btn').forEach((b) => {
      b.addEventListener('click', () => this.applySetting('handedness', b.dataset.hand as 'left' | 'right'));
    });
  }

  private applySetting<K extends keyof Settings>(key: K, value: Settings[K]): void {
    (this.settings as Settings)[key] = value;
    this.refreshSettingsUI();
    this.cb?.onSetting(key, value);
  }

  private refreshSettingsUI(): void {
    const host = this.panelRoot.querySelector('#ui-settings') as HTMLElement;
    const s = this.settings;
    host.querySelectorAll<HTMLInputElement>('input[type=range]').forEach((inp) => {
      const key = inp.dataset.set as keyof Settings;
      inp.value = String(s[key]);
      const out = host.querySelector(`[data-val="${key}"]`);
      if (out) out.textContent = key === 'sensitivity' ? `${Number(s[key]).toFixed(2)}×` : key === 'fov' ? `${s[key]}°` : key === 'joystickSize' ? `${s[key]}px` : `${Math.round(Number(s[key]) * 100)}%`;
    });
    host.querySelectorAll<HTMLButtonElement>('[data-toggle]').forEach((b) => {
      const key = b.dataset.toggle as keyof Settings;
      b.classList.toggle('on', !!s[key]);
      b.setAttribute('aria-checked', String(!!s[key]));
    });
    host.querySelectorAll<HTMLButtonElement>('#ui-quality .seg-btn').forEach((b) => b.classList.toggle('active', b.dataset.q === s.quality));
    host.querySelectorAll<HTMLButtonElement>('#ui-hand .seg-btn').forEach((b) => b.classList.toggle('active', b.dataset.hand === s.handedness));
    const note = host.querySelector('#ui-quality-note');
    if (note) note.textContent = QUALITY_NOTES[s.quality];
  }

  setSettings(s: Settings): void {
    this.settings = { ...s };
    this.root.style.setProperty('--hud-opacity', String(s.uiOpacity));
    this.root.style.setProperty('--joy', `${s.joystickSize}px`);
    this.root.dataset.hand = s.handedness;
    this.refreshSettingsUI();
    this.resetJoystickBase?.();
    // Re-evaluate pointer zones after class change (CSS handles layout).
  }

  private buildControls(): void {
    const host = this.panelRoot.querySelector('#ui-controls') as HTMLElement;
    const rows: Array<[string, string, string]> = [
      ['Move', 'Left stick / WASD', 'Walk, run. Push fully to sprint.'],
      ['Camera', 'Drag right side / mouse drag, double-click for mouse look', 'Orbit the camera.'],
      ['Attack', '✷ button / J or Enter / left click', 'Fire weapon or throw a punch.'],
      ['Aim', '◎ hold / Q hold', 'Steady aim and zoom the camera.'],
      ['Jump', '⤒ / Space', 'Jump. Climb ledges automatically.'],
      ['Sprint', '» hold / Shift', 'Sprint while stamina lasts.'],
      ['Enter / Exit', '⬆ or ⤓ / F', 'Get in or out of the nearest vehicle, or leave a boat.'],
      ['Interact', 'E button / E', 'Talk, shop, start missions, open doors, save at the apartment.'],
      ['Reload', '↻ / R', 'Reload the current firearm.'],
      ['Switch weapon', '⇄ / Tab or mouse wheel', 'Cycle fists, pistol, SMG, shotgun.'],
      ['Medkit', '✚ / K', 'Use a medkit (bought at diners and the armory).'],
      ['Driving', 'GAS / BRAKE pedals, stick to steer', 'Hold H-BRAKE for handbrake turns. HORN makes traffic move.'],
      ['Map', 'MAP button / M', 'Full world map with missions and points of interest.'],
      ['Pause', '❚❚ / P or Esc', 'Pause, save, settings and controls.'],
    ];
    host.innerHTML = rows.map(([k, keys, desc]) => `<div class="ctrl-row"><div class="ctrl-k">${k}</div><div class="ctrl-keys">${keys}</div><div class="ctrl-d">${desc}</div></div>`).join('') +
      `<div class="ctrl-note">Touch controls follow your chosen handedness in Settings. The left-handed layout mirrors sticks, buttons and pedals.</div>`;
  }

  // ---------------------------------------------------------------------------
  // Panels and dialogs
  // ---------------------------------------------------------------------------

  openPanel(name: PanelName): void {
    if (this.panel === name) return;
    this.panel = name;
    this.input.releaseAllVirtual();
    this.input.clearLook();
    this.heldDrive.throttle = false; this.heldDrive.brake = false;
    this.panelRoot.querySelectorAll<HTMLElement>('.modal').forEach((m) => {
      m.classList.toggle('hidden', m.dataset.panel !== name);
    });
    this.input.enabled = !this.blocking;
    if (name === 'settings') this.refreshSettingsUI();
    if (name === 'pause') {
      const sub = this.panelRoot.querySelector('#ui-pause-sub');
      if (sub) sub.textContent = 'Port Caligo · ' + 'Rhea Calloway';
      const foot = this.panelRoot.querySelector('#ui-pause-foot');
      if (foot) foot.textContent = `EMBERLINE v${GAME_VERSION}`;
    }
    this.cb?.onPanelChange(name);
  }

  togglePause(): void {
    if (this.panel) this.openPanel(null);
    else this.openPanel('pause');
  }

  private toggleMissionsCard(): void {
    const m = this.els.mission;
    if (m.classList.contains('no-mission')) return;
    m.classList.toggle('collapsed');
  }

  showDialog(spec: DialogSpec): void {
    this.dialogSpec = spec;
    this.dialogOpen = true;
    const layer = this.panelRoot.querySelector('#ui-dialog') as HTMLElement;
    (layer.querySelector('.dialog-speaker') as HTMLElement).textContent = spec.speaker;
    const titleEl = layer.querySelector('.dialog-title') as HTMLElement;
    titleEl.textContent = spec.title ?? '';
    titleEl.style.display = spec.title ? '' : 'none';
    (layer.querySelector('.dialog-text') as HTMLElement).textContent = spec.text;
    (layer.querySelector('.dialog-accent') as HTMLElement).style.background = spec.accent ?? 'var(--ember)';
    const opts = layer.querySelector('.dialog-options') as HTMLElement;
    opts.innerHTML = '';
    for (const o of spec.options) {
      const b = el('button', 'dialog-opt' + (o.primary ? ' primary' : '')) as HTMLButtonElement;
      b.dataset.opt = o.id;
      b.disabled = !!o.disabled;
      b.innerHTML = `<span class="opt-label">${escapeHtml(o.label)}</span>${o.note ? `<span class="opt-note">${escapeHtml(o.note)}</span>` : ''}`;
      opts.appendChild(b);
    }
    layer.classList.remove('hidden');
    this.input.releaseAllVirtual();
    this.input.enabled = !this.blocking;
  }

  closeDialog(): void {
    this.dialogOpen = false;
    this.dialogSpec = null;
    (this.panelRoot.querySelector('#ui-dialog') as HTMLElement).classList.add('hidden');
    this.input.enabled = !this.blocking;
  }

  get dialog(): DialogSpec | null { return this.dialogSpec; }

  showWasted(kind: 'wasted' | 'busted', text: string): void {
    this.wastedOpen = true;
    const layer = this.panelRoot.querySelector('#ui-wasted') as HTMLElement;
    layer.classList.remove('hidden');
    layer.dataset.kind = kind;
    (layer.querySelector('.wasted-title') as HTMLElement).textContent = kind === 'wasted' ? 'WASTED' : 'BUSTED';
    (layer.querySelector('.wasted-sub') as HTMLElement).textContent = text;
    this.input.releaseAllVirtual();
    this.input.enabled = false;
  }

  hideWasted(): void {
    this.wastedOpen = false;
    (this.panelRoot.querySelector('#ui-wasted') as HTMLElement).classList.add('hidden');
    this.input.enabled = !this.blocking;
  }

  setHudVisible(v: boolean): void { this.hud.style.display = v ? '' : 'none'; }
  setHudOpacity(o: number): void { this.root.style.setProperty('--hud-opacity', String(o)); }

  setMode(mode: 'foot' | 'driving' | 'boat'): void {
    if (this.mode === mode) return;
    this.mode = mode;
    this.hud.classList.remove('mode-foot', 'mode-driving', 'mode-boat');
    this.hud.classList.add(`mode-${mode}`);
    this.els.weapon.classList.toggle('hidden', mode !== 'foot');
    this.els.vehicle.classList.toggle('hidden', mode === 'foot');
    const exitLabel = this.els.touch.querySelector('#t-exit-label');
    if (exitLabel) exitLabel.textContent = mode === 'boat' ? 'DOCK' : 'EXIT';
    const enterLabel = this.els.touch.querySelector('#t-enter span');
    if (enterLabel) enterLabel.textContent = 'ENTER';
  }

  setInteractPrompt(prompt: string | null, label?: string): void {
    if (prompt === this.lastInteract && !label) return;
    this.lastInteract = prompt;
    if (!prompt) { this.els.interact.classList.add('hidden'); return; }
    this.els.interact.classList.remove('hidden');
    this.els.interact.innerHTML = `<span class="key">${escapeHtml(label ?? 'E')}</span><span>${escapeHtml(prompt)}</span>`;
  }

  setTouchUseLabel(label: string): void {
    const l = this.els.touch.querySelector('#t-interact-label');
    if (l && l.textContent !== label) l.textContent = label;
  }

  // ---------------------------------------------------------------------------
  // HUD updates
  // ---------------------------------------------------------------------------

  updateVitals(health: number, armor: number, maxHealth: number, stamina: number): void {
    const hp = Math.max(0, Math.min(1, health / maxHealth));
    this.els.hp.style.width = `${hp * 100}%`;
    this.els.hp.classList.toggle('low', hp < 0.28);
    this.els.ar.style.width = `${Math.max(0, Math.min(1, armor / 100)) * 100}%`;
    this.els.st.style.width = `${Math.max(0, Math.min(1, stamina)) * 100}%`;
    this.els.st.classList.toggle('low', stamina < 0.2);
  }

  updateWanted(heat: number, cooldown: number, searching = false): void {
    const stars = Math.max(0, Math.min(5, heat));
    let html = '';
    for (let i = 0; i < 5; i++) html += `<span class="star ${i < stars ? 'on' : ''}">★</span>`;
    this.els.wanted.innerHTML = html;
    this.els.wanted.classList.toggle('active', stars > 0);
    this.els.wanted.classList.toggle('cooldown', cooldown > 0 && cooldown < 0.999 && stars > 0);
    this.els.wanted.dataset.searching = searching ? '1' : '';
  }

  updateClock(location: string, clock: string, weatherLabel: string): void {
    if (this.els.loc.textContent !== location) this.els.loc.textContent = location;
    if (this.els.clock.textContent !== clock) this.els.clock.textContent = clock;
    if (this.els.weather.textContent !== weatherLabel) this.els.weather.textContent = weatherLabel;
  }

  updateFloor(label: string | null): void {
    const el = this.els.floor;
    if (!label) {
      if (!el.classList.contains('hidden')) el.classList.add('hidden');
      if (el.textContent) el.textContent = '';
      return;
    }
    if (el.textContent !== label) el.textContent = label;
    if (el.classList.contains('hidden')) el.classList.remove('hidden');
  }

  updateMoney(cash: number): void {
    const text = `$${Math.max(0, Math.round(cash)).toLocaleString('en-US')}`;
    if (this.els.cash.textContent !== text) this.els.cash.textContent = text;
  }

  updateWeapon(name: string, mag: number | null, reserve: number | null): void {
    this.els.weaponName.textContent = name;
    this.els.weaponAmmo.innerHTML = mag === null ? '<span class="inf">∞</span>' : `${mag}<span class="res">/ ${reserve}</span>`;
    this.els.crosshair.classList.toggle('armed', mag !== null);
  }

  setAiming(aiming: boolean): void {
    this.els.crosshair.classList.toggle('aiming', aiming);
  }

  crosshairHit(): void {
    this.els.crosshair.classList.remove('hit');
    void this.els.crosshair.offsetWidth;
    this.els.crosshair.classList.add('hit');
  }

  updateMission(m: { kind: string; title: string; objective: string; distance?: number; timer?: number } | null): void {
    const p = this.els.mission;
    if (!m) {
      p.classList.add('hidden', 'no-mission');
      return;
    }
    p.classList.remove('hidden', 'no-mission', 'collapsed');
    this.els.missionKind.textContent = m.kind;
    this.els.missionTitle.textContent = m.title;
    this.els.missionObj.textContent = m.objective;
    this.els.missionDist.textContent = m.distance !== undefined ? `${Math.round(m.distance)} m` : '';
    this.els.missionTimer.textContent = m.timer !== undefined ? formatTime(m.timer) : '';
    this.els.missionDist.parentElement!.style.display = '';
  }

  updateVehicle(v: { name: string; speedKmh: number; health01: number; sub?: string } | null): void {
    if (!v) { this.els.vehicle.classList.add('hidden'); return; }
    this.els.vehicle.classList.remove('hidden');
    this.els.vehSpeed.textContent = String(Math.round(v.speedKmh));
    this.els.vehName.textContent = v.name;
    this.els.vehBar.style.width = `${Math.max(0, Math.min(1, v.health01)) * 100}%`;
    this.els.vehBar.classList.toggle('low', v.health01 < 0.3);
    this.els.vehSub.textContent = v.sub ?? '';
  }

  updateFps(fps: number): void {
    this.els.fps.classList.toggle('hidden', !this.settings.showFps);
    if (this.settings.showFps) this.els.fps.textContent = `${Math.round(fps)} FPS`;
  }

  subtitle(speaker: string | null, text: string | null, dur = 4.2): void {
    if (!text) { this.els.subtitle.classList.add('hidden'); return; }
    this.els.subtitle.classList.remove('hidden');
    this.els.subtitle.innerHTML = speaker ? `<b style="color:var(--ember-soft)">${escapeHtml(speaker)}:</b> ${escapeHtml(text)}` : escapeHtml(text);
    this.subtitleTimer = dur;
  }

  toast(text: string, kind: 'info' | 'success' | 'warn' | 'fail' | 'gold' = 'info', dur = 2.8): void {
    const t = el('div', `toast ${kind}`);
    t.textContent = text;
    this.els.toasts.appendChild(t);
    while (this.els.toasts.children.length > 3) this.els.toasts.removeChild(this.els.toasts.firstChild!);
    setTimeout(() => { t.classList.add('out'); setTimeout(() => t.remove(), 350); }, dur * 1000);
    // Also put a compact copy in the feed
    this.feed(text, kind);
  }

  feed(text: string, kind = 'info'): void {
    const f = el('div', `feed-item ${kind}`);
    f.textContent = text;
    this.els.feed.appendChild(f);
    while (this.els.feed.children.length > 5) this.els.feed.removeChild(this.els.feed.firstChild!);
    setTimeout(() => { f.classList.add('out'); setTimeout(() => f.remove(), 400); }, 4200);
  }

  banner(title: string, sub = '', kind: 'mission' | 'wasted' | 'info' = 'mission', dur = 3.2): void {
    this.els.banner.classList.remove('hidden', 'mission', 'info', 'wasted');
    this.els.banner.classList.add(kind);
    this.els.bannerTitle.textContent = title;
    this.els.bannerSub.textContent = sub;
    this.bannerTimer = dur;
  }

  clearTransient(): void {
    this.els.toasts.innerHTML = '';
    this.els.feed.innerHTML = '';
    this.els.banner.classList.add('hidden');
    this.els.subtitle.classList.add('hidden');
    this.els.interact.classList.add('hidden');
    this.lastInteract = null;
    this.els.mission.classList.add('hidden', 'no-mission');
    this.els.feed.innerHTML = '';
    this.subtitleTimer = 0; this.bannerTimer = 0;
  }

  tick(dt: number): void {
    if (this.subtitleTimer > 0) {
      this.subtitleTimer -= dt;
      if (this.subtitleTimer <= 0) this.els.subtitle.classList.add('hidden');
    }
    if (this.bannerTimer > 0) {
      this.bannerTimer -= dt;
      if (this.bannerTimer <= 0) this.els.banner.classList.add('hidden');
    }
    void this.shotsFired;
  }

  setPauseSub(text: string): void {
    const sub = this.panelRoot.querySelector('#ui-pause-sub');
    if (sub) sub.textContent = text;
  }

  setMapSide(html: string): void {
    const side = this.panelRoot.querySelector('#ui-map-side');
    if (side) side.innerHTML = html;
  }

  ensureTouch(): void { this.buildTouch(); }

  destroy(): void {
    this.root.remove();
  }
}

export function formatTime(sec: number): string {
  const s = Math.max(0, Math.ceil(sec));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
}
