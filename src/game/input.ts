// Unified input: keyboard, mouse, touch joystick, touch buttons, camera drag.
// UI controls write virtual stick / action values; the game reads a single state.

export type ActionName =
  | 'sprint' | 'jump' | 'attack' | 'interact' | 'enter' | 'reload' | 'aim' | 'switch'
  | 'handbrake' | 'horn' | 'pause' | 'map' | 'missions' | 'useItem' | 'altAttack';

const KEY_ACTIONS: Record<string, ActionName> = {
  ShiftLeft: 'sprint', ShiftRight: 'sprint',
  Space: 'jump',
  KeyE: 'interact',
  KeyF: 'enter',
  KeyR: 'reload',
  KeyQ: 'aim',
  Tab: 'switch',
  KeyH: 'horn',
  KeyM: 'map',
  KeyP: 'pause',
  Escape: 'pause',
  KeyJ: 'attack',
  KeyK: 'useItem',
  KeyG: 'altAttack',
  Enter: 'attack',
};

const BLOCK_DEFAULT: Record<string, boolean> = {
  Space: true, Tab: true, ArrowUp: true, ArrowDown: true, ArrowLeft: true, ArrowRight: true, Enter: true,
};

export interface InputSnapshot {
  moveX: number; moveY: number;
  lookX: number; lookY: number;
  sprint: boolean; jump: boolean; attack: boolean; interact: boolean; enter: boolean;
  reload: boolean; aim: boolean; switchWeapon: boolean; handbrake: boolean; horn: boolean;
  pause: boolean; map: boolean; missions: boolean; useItem: boolean; altAttack: boolean;
  sprintPressed: boolean; jumpPressed: boolean; attackPressed: boolean; interactPressed: boolean;
  enterPressed: boolean; reloadPressed: boolean; aimPressed: boolean; switchPressed: boolean;
  pausePressed: boolean; mapPressed: boolean; missionsPressed: boolean; hornPressed: boolean; altAttackPressed: boolean;
}

export class Input {
  private keys = new Set<string>();
  private actionsDown = new Set<ActionName>();
  private actionsPressed = new Set<ActionName>();
  // Virtual touch inputs
  stickX = 0; stickY = 0;
  private lookDX = 0; private lookDY = 0;
  private virtualHeld = new Set<ActionName>();
  private virtualPressed = new Set<ActionName>();
  private target: HTMLElement | null = null;
  private pointerLocked = false;
  private dragging = false;
  private dragPointer = -1;
  private lastX = 0; private lastY = 0;
  private dragMoved = 0;
  enabled = true;
  isTouch = false;
  onFirstGesture: (() => void) | null = null;
  /** When true, mouse dragging rotates the camera (desktop), while a locked pointer uses raw movement. */
  mouseLookEnabled = true;
  private gestureFired = false;

  attach(canvas: HTMLElement, overlay: HTMLElement): void {
    this.target = canvas;
    window.addEventListener('keydown', (e) => this.onKey(e, true));
    window.addEventListener('keyup', (e) => this.onKey(e, false));
    window.addEventListener('blur', () => this.clearAll());
    document.addEventListener('visibilitychange', () => { if (document.hidden) this.clearAll(); });
    document.addEventListener('pointerlockchange', () => {
      this.pointerLocked = document.pointerLockElement === canvas;
      document.body.classList.toggle('pointer-locked', this.pointerLocked);
      if (!this.pointerLocked) this.dragging = false;
    });
    // Mouse look on the game canvas
    canvas.addEventListener('pointerdown', (e) => {
      if (e.pointerType === 'touch') { this.isTouch = true; }
      if (e.pointerType === 'touch') return;
      this.fireGesture();
      if (e.button === 0 && !this.pointerLocked) {
        this.dragging = true;
        this.dragPointer = e.pointerId;
        this.lastX = e.clientX; this.lastY = e.clientY; this.dragMoved = 0;
        try { canvas.setPointerCapture(e.pointerId); } catch { /* ignore */ }
      }
      if (e.button === 0 && this.pointerLocked) this.pressAction('attack');
    });
    canvas.addEventListener('pointermove', (e) => {
      if (e.pointerType === 'touch') return;
      if (this.pointerLocked) {
        this.addLook(e.movementX || 0, e.movementY || 0);
        return;
      }
      if (this.dragging && e.pointerId === this.dragPointer) {
        const dx = e.clientX - this.lastX, dy = e.clientY - this.lastY;
        this.lastX = e.clientX; this.lastY = e.clientY;
        this.dragMoved += Math.abs(dx) + Math.abs(dy);
        if (this.mouseLookEnabled) this.addLook(dx, dy);
      }
    });
    const endDrag = (e: PointerEvent) => {
      if (e.pointerType === 'touch') return;
      if (this.dragging && e.pointerId === this.dragPointer) {
        this.dragging = false;
        if (this.dragMoved < 5 && this.pointerLocked) this.pressAction('attack');
      }
    };
    canvas.addEventListener('pointerup', endDrag);
    canvas.addEventListener('pointercancel', endDrag);
    canvas.addEventListener('contextmenu', (e) => e.preventDefault());
    canvas.addEventListener('dblclick', () => {
      if (!this.pointerLocked && canvas.requestPointerLock) {
        try { canvas.requestPointerLock(); } catch { /* ignore */ }
      }
    });
    canvas.addEventListener('wheel', (e) => {
      if (!this.enabled) return;
      e.preventDefault();
      if (e.deltaY > 0) this.pressAction('switch');
    }, { passive: false });
    overlay.addEventListener('pointerdown', () => this.fireGesture(), { passive: true });
    window.addEventListener('touchstart', () => { this.isTouch = true; this.fireGesture(); }, { passive: true });
  }

  private fireGesture(): void {
    if (this.gestureFired) return;
    this.gestureFired = true;
    this.onFirstGesture?.();
  }

  private onKey(e: KeyboardEvent, down: boolean): void {
    if (BLOCK_DEFAULT[e.code]) e.preventDefault();
    if (!this.enabled && down) return;
    if (down) {
      if (e.repeat) return;
      this.keys.add(e.code);
      const act = KEY_ACTIONS[e.code];
      if (act) this.pressAction(act);
    } else {
      this.keys.delete(e.code);
    }
  }

  private pressAction(a: ActionName): void {
    this.actionsDown.add(a);
    this.actionsPressed.add(a);
  }

  /** Called by touch UI for a button press (action fires on this frame). */
  touchPress(a: ActionName): void {
    this.pressAction(a);
    this.virtualHeld.add(a);
  }

  touchRelease(a: ActionName): void {
    this.virtualHeld.delete(a);
    if (!this.isActionKeyHeld(a)) this.actionsDown.delete(a);
  }

  private isActionKeyHeld(a: ActionName): boolean {
    for (const [code, act] of Object.entries(KEY_ACTIONS)) {
      if (act === a && this.keys.has(code)) return true;
    }
    return false;
  }

  releaseAllVirtual(): void {
    this.virtualHeld.clear();
    this.stickX = 0; this.stickY = 0;
  }

  setStick(x: number, y: number): void {
    this.stickX = Math.max(-1, Math.min(1, x));
    this.stickY = Math.max(-1, Math.min(1, y));
  }

  addLook(dx: number, dy: number): void {
    this.lookDX += dx; this.lookDY += dy;
  }

  clearLook(): void { this.lookDX = 0; this.lookDY = 0; }

  clearAll(): void {
    this.keys.clear();
    this.actionsDown.clear();
    this.actionsPressed.clear();
    this.virtualHeld.clear();
    this.virtualPressed.clear();
    this.stickX = 0; this.stickY = 0;
    this.lookDX = 0; this.lookDY = 0;
    this.dragging = false;
  }

  /** End-of-frame: clear edge events. */
  endFrame(): void {
    this.actionsPressed.clear();
    this.virtualPressed.clear();
    this.lookDX = 0; this.lookDY = 0;
    // Virtual held actions stay "down" until released by the UI; keyboard actions are derived each snapshot.
    for (const a of Array.from(this.actionsDown)) {
      if (!this.virtualHeld.has(a) && !this.isActionKeyHeld(a)) this.actionsDown.delete(a);
    }
  }

  snapshot(): InputSnapshot {
    const kx = (this.keys.has('KeyD') || this.keys.has('ArrowRight') ? 1 : 0) - (this.keys.has('KeyA') || this.keys.has('ArrowLeft') ? 1 : 0);
    const ky = (this.keys.has('KeyW') || this.keys.has('ArrowUp') ? 1 : 0) - (this.keys.has('KeyS') || this.keys.has('ArrowDown') ? 1 : 0);
    let mx = kx + this.stickX;
    let my = ky + this.stickY;
    const ml = Math.hypot(mx, my);
    if (ml > 1) { mx /= ml; my /= ml; }
    const down = (a: ActionName) => this.actionsDown.has(a) || this.virtualHeld.has(a);
    const pressed = (a: ActionName) => this.actionsPressed.has(a) || this.virtualPressed.has(a);
    // Movement keys double as controlled digital input even when not in KEY_ACTIONS.
    if (this.keys.has('Space')) this.actionsDown.add('jump');
    if (this.keys.has('ShiftLeft') || this.keys.has('ShiftRight')) this.actionsDown.add('sprint');
    return {
      moveX: mx, moveY: my,
      lookX: this.lookDX, lookY: this.lookDY,
      sprint: down('sprint'), jump: down('jump'), attack: down('attack'), interact: down('interact'), enter: down('enter'),
      reload: down('reload'), aim: down('aim'), switchWeapon: down('switch'), handbrake: down('handbrake'), horn: down('horn'),
      pause: down('pause'), map: down('map'), missions: down('missions'), useItem: down('useItem'), altAttack: down('altAttack'),
      sprintPressed: pressed('sprint'), jumpPressed: pressed('jump'), attackPressed: pressed('attack'), interactPressed: pressed('interact'),
      enterPressed: pressed('enter'), reloadPressed: pressed('reload'), aimPressed: pressed('aim'), switchPressed: pressed('switch'),
      pausePressed: pressed('pause'), mapPressed: pressed('map'), missionsPressed: pressed('missions'), hornPressed: pressed('horn'),
      altAttackPressed: pressed('altAttack'),
    };
  }
}
