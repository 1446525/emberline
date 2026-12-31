// Procedural WebAudio: engine, siren, weapons, impacts, ambiance, weather and UI cues.
// No audio files are downloaded; every sound is synthesised at runtime.

export interface AudioFrameState {
  engineOn: boolean;
  speedRatio: number;
  throttle: number;
  region: 'city' | 'countryside' | 'desert';
  rain: number;
  nearWater: number;
  siren: number;
  helicopter: number;
  interior: boolean;
}

export class AudioSystem {
  private ctx: AudioContext | null = null;
  private master!: GainNode;
  private sfx!: GainNode;
  private music!: GainNode;
  private noise: AudioBuffer | null = null;
  private engine!: { osc1: OscillatorNode; osc2: OscillatorNode; gain: GainNode; filter: BiquadFilterNode };
  private siren!: { osc: OscillatorNode; osc2: OscillatorNode; gain: GainNode; filter: BiquadFilterNode };
  private amb!: { src: AudioBufferSourceNode; filter: BiquadFilterNode; gain: GainNode };
  private rain!: { src: AudioBufferSourceNode; filter: BiquadFilterNode; gain: GainNode };
  private ocean!: { src: AudioBufferSourceNode; filter: BiquadFilterNode; gain: GainNode };
  private rotor!: { osc: OscillatorNode; gain: GainNode };
  private started = false;
  private sirenPhase = 0;
  musicVolume = 0.55;
  sfxVolume = 0.8;
  private lastStep = 0;
  private lastShot = 0;

  get running(): boolean { return !!this.ctx && this.ctx.state === 'running'; }

  async init(): Promise<void> {
    if (this.started) { try { await this.ctx?.resume(); } catch { /* ignore */ } return; }
    this.started = true;
    try {
      const AC = window.AudioContext || (window as unknown as { webkitAudioContext: typeof AudioContext }).webkitAudioContext;
      const ctx = new AC();
      this.ctx = ctx;
      this.master = ctx.createGain();
      this.master.gain.value = 0.9;
      this.master.connect(ctx.destination);
      this.sfx = ctx.createGain(); this.sfx.gain.value = this.sfxVolume; this.sfx.connect(this.master);
      this.music = ctx.createGain(); this.music.gain.value = this.musicVolume; this.music.connect(this.master);
      // 2 s white-noise buffer
      const len = ctx.sampleRate * 2;
      const buf = ctx.createBuffer(1, len, ctx.sampleRate);
      const d = buf.getChannelData(0);
      let s = 0x1234567;
      for (let i = 0; i < len; i++) { s = (s * 1664525 + 1013904223) | 0; d[i] = ((s >>> 0) / 4294967296) * 2 - 1; }
      this.noise = buf;

      // Engine (two detuned oscillators through a low-pass)
      const eGain = ctx.createGain(); eGain.gain.value = 0;
      const eFilter = ctx.createBiquadFilter(); eFilter.type = 'lowpass'; eFilter.frequency.value = 420; eFilter.Q.value = 1.4;
      const osc1 = ctx.createOscillator(); osc1.type = 'sawtooth'; osc1.frequency.value = 60;
      const osc2 = ctx.createOscillator(); osc2.type = 'square'; osc2.frequency.value = 30;
      const o2g = ctx.createGain(); o2g.gain.value = 0.45;
      osc1.connect(eFilter); osc2.connect(o2g); o2g.connect(eFilter); eFilter.connect(eGain); eGain.connect(this.sfx);
      osc1.start(); osc2.start();
      this.engine = { osc1, osc2, gain: eGain, filter: eFilter };

      // Siren
      const sGain = ctx.createGain(); sGain.gain.value = 0;
      const sFilter = ctx.createBiquadFilter(); sFilter.type = 'bandpass'; sFilter.frequency.value = 1000; sFilter.Q.value = 2.2;
      const sOsc = ctx.createOscillator(); sOsc.type = 'sawtooth'; sOsc.frequency.value = 720;
      const sOsc2 = ctx.createOscillator(); sOsc2.type = 'sine'; sOsc2.frequency.value = 960;
      const s2g = ctx.createGain(); s2g.gain.value = 0.5;
      sOsc.connect(sFilter); sOsc2.connect(s2g); s2g.connect(sFilter); sFilter.connect(sGain); sGain.connect(this.sfx);
      sOsc.start(); sOsc2.start();
      this.siren = { osc: sOsc, osc2: sOsc2, gain: sGain, filter: sFilter };

      // Ambiance loop (wind / city hum)
      this.amb = this.makeLoop('bandpass', 420, 0.7);
      // Rain
      this.rain = this.makeLoop('highpass', 1100, 0.4);
      // Ocean surf
      this.ocean = this.makeLoop('lowpass', 340, 0.5);
      // Helicopter rotor
      const rOsc = ctx.createOscillator(); rOsc.type = 'sawtooth'; rOsc.frequency.value = 17;
      const rF = ctx.createBiquadFilter(); rF.type = 'lowpass'; rF.frequency.value = 190;
      const rG = ctx.createGain(); rG.gain.value = 0;
      rOsc.connect(rF); rF.connect(rG); rG.connect(this.sfx); rOsc.start();
      this.rotor = { osc: rOsc, gain: rG };

      try { await ctx.resume(); } catch { /* ignore */ }
    } catch (err) {
      console.warn('[audio] unavailable', err);
      this.ctx = null;
    }
  }

  private makeLoop(type: BiquadFilterType, freq: number, q: number): { src: AudioBufferSourceNode; filter: BiquadFilterNode; gain: GainNode } {
    const ctx = this.ctx!;
    const src = ctx.createBufferSource();
    src.buffer = this.noise;
    src.loop = true;
    const filter = ctx.createBiquadFilter();
    filter.type = type; filter.frequency.value = freq; filter.Q.value = q;
    const gain = ctx.createGain(); gain.gain.value = 0;
    src.connect(filter); filter.connect(gain); gain.connect(this.master);
    src.start();
    return { src, filter, gain };
  }

  setVolumes(musicVol: number, sfxVol: number): void {
    this.musicVolume = musicVol; this.sfxVolume = sfxVol;
    if (this.ctx) {
      this.music.gain.setTargetAtTime(musicVol, this.ctx.currentTime, 0.05);
      this.sfx.gain.setTargetAtTime(sfxVol, this.ctx.currentTime, 0.05);
    }
  }

  update(dt: number, st: AudioFrameState): void {
    const ctx = this.ctx;
    if (!ctx || ctx.state !== 'running') return;
    const t = ctx.currentTime;
    // Engine
    const sp = Math.min(1, Math.max(0, st.speedRatio));
    const engOn = st.engineOn && !st.interior ? 1 : 0;
    const rpm = 0.18 + sp * 0.82 + st.throttle * 0.12;
    const f = 46 + rpm * 112 + (Math.sin(t * 0.001) * 0);
    this.engine.osc1.frequency.setTargetAtTime(f, t, 0.05);
    this.engine.osc2.frequency.setTargetAtTime(f * 0.5, t, 0.05);
    this.engine.filter.frequency.setTargetAtTime(280 + sp * 1500 + st.throttle * 600, t, 0.06);
    this.engine.gain.gain.setTargetAtTime(engOn * (0.045 + sp * 0.05 + st.throttle * 0.045) * (st.region === 'city' ? 1 : 0.85), t, 0.08);
    // Siren wail
    this.sirenPhase += dt;
    const sirenVol = Math.min(1, st.siren) * (st.interior ? 0.4 : 1);
    const wail = 640 + 300 * (0.5 + 0.5 * Math.sin(this.sirenPhase * 3.4));
    this.siren.osc.frequency.setTargetAtTime(wail, t, 0.03);
    this.siren.osc2.frequency.setTargetAtTime(wail * 1.5, t, 0.03);
    this.siren.filter.frequency.setTargetAtTime(wail * 1.3, t, 0.05);
    this.siren.gain.gain.setTargetAtTime(sirenVol * 0.075, t, 0.08);
    // Ambiance
    const ambLevel = st.interior ? 0.014 : st.region === 'city' ? 0.035 : st.region === 'desert' ? 0.045 : 0.03;
    this.amb.filter.type = st.region === 'city' ? 'lowpass' : 'bandpass';
    this.amb.filter.frequency.setTargetAtTime(st.region === 'city' ? 320 : st.region === 'desert' ? 620 : 480, t, 0.3);
    this.amb.gain.gain.setTargetAtTime(ambLevel * (1 + st.rain * 0.5), t, 0.3);
    this.rain.gain.gain.setTargetAtTime(st.interior ? 0 : st.rain * 0.085, t, 0.25);
    this.ocean.gain.gain.setTargetAtTime(st.interior ? 0 : Math.min(1, st.nearWater) * (0.03 + 0.025 * Math.sin(t * 0.7)), t, 0.3);
    this.rotor.gain.gain.setTargetAtTime(Math.min(1, st.helicopter) * (st.interior ? 0 : 0.045), t, 0.15);
    this.rotor.osc.frequency.setTargetAtTime(15 + Math.sin(t * 2) * 1.2, t, 0.05);
  }

  private noiseBurst(dur: number, gain: number, filterType: BiquadFilterType, freq: number, freqEnd: number, q = 1, delay = 0): void {
    const ctx = this.ctx; if (!ctx || !this.noise || ctx.state !== 'running') return;
    const t = ctx.currentTime + delay;
    const src = ctx.createBufferSource();
    src.buffer = this.noise;
    src.loop = true;
    const f = ctx.createBiquadFilter(); f.type = filterType; f.frequency.setValueAtTime(freq, t);
    f.frequency.exponentialRampToValueAtTime(Math.max(30, freqEnd), t + dur); f.Q.value = q;
    const g = ctx.createGain();
    g.gain.setValueAtTime(0.0001, t);
    g.gain.exponentialRampToValueAtTime(Math.max(0.0002, gain), t + 0.006);
    g.gain.exponentialRampToValueAtTime(0.0001, t + dur);
    src.connect(f); f.connect(g); g.connect(this.sfx);
    src.start(t, Math.random() * 1.5, dur + 0.05);
  }

  private tone(freq: number, dur: number, gain: number, type: OscillatorType = 'sine', freqEnd = freq, delay = 0): void {
    const ctx = this.ctx; if (!ctx || ctx.state !== 'running') return;
    const t = ctx.currentTime + delay;
    const o = ctx.createOscillator(); o.type = type;
    o.frequency.setValueAtTime(freq, t);
    o.frequency.exponentialRampToValueAtTime(Math.max(20, freqEnd), t + dur);
    const g = ctx.createGain();
    g.gain.setValueAtTime(0.0001, t);
    g.gain.exponentialRampToValueAtTime(Math.max(0.0002, gain), t + 0.008);
    g.gain.exponentialRampToValueAtTime(0.0001, t + dur);
    o.connect(g); g.connect(this.sfx);
    o.start(t); o.stop(t + dur + 0.03);
  }

  shoot(kind: 'pistol' | 'smg' | 'shotgun'): void {
    if (!this.ctx) return;
    if (kind === 'shotgun') {
      this.noiseBurst(0.34, 0.55, 'lowpass', 2600, 180, 0.8);
      this.tone(120, 0.22, 0.4, 'square', 42);
    } else if (kind === 'smg') {
      this.noiseBurst(0.09, 0.34, 'bandpass', 2100, 700, 1.1);
      this.tone(190, 0.07, 0.22, 'square', 70);
    } else {
      this.noiseBurst(0.16, 0.42, 'lowpass', 3000, 420, 0.9);
      this.tone(170, 0.11, 0.3, 'square', 60);
    }
  }

  neutralShot(): void { this.noiseBurst(0.12, 0.2, 'lowpass', 1800, 400); }
  dryFire(): void { this.tone(900, 0.035, 0.08, 'square', 500); }
  punch(): void { this.noiseBurst(0.08, 0.22, 'lowpass', 500, 140, 1); this.tone(110, 0.08, 0.2, 'sine', 55); }
  impact(strength: number): void {
    const v = Math.min(1, strength / 14);
    this.noiseBurst(0.2 + v * 0.2, 0.22 + v * 0.4, 'lowpass', 700 + v * 900, 110, 0.9);
    this.tone(85, 0.16, 0.15 + v * 0.3, 'square', 36);
  }
  explosion(): void {
    this.noiseBurst(1.3, 0.75, 'lowpass', 1400, 60, 0.7);
    this.tone(70, 0.9, 0.55, 'sawtooth', 24);
    this.noiseBurst(0.35, 0.4, 'highpass', 1800, 700);
  }
  horn(): void { this.tone(415, 0.34, 0.14, 'square', 410); this.tone(523, 0.34, 0.1, 'square', 518); }
  splash(): void { this.noiseBurst(0.5, 0.3, 'bandpass', 900, 380, 0.8); }
  footstep(surface: string): void {
    if (!this.ctx) return;
    const now = performance.now();
    if (now - this.lastStep < 170) return;
    this.lastStep = now;
    const f = surface === 'grass' || surface === 'sand' ? 380 : surface === 'water' ? 900 : 700;
    this.noiseBurst(0.055, 0.09, 'lowpass', f, f * 0.5, 0.7);
  }
  hitMarker(): void { this.tone(1180, 0.05, 0.1, 'triangle', 900); }
  heal(): void { this.tone(520, 0.12, 0.1, 'sine', 780); this.tone(780, 0.2, 0.08, 'sine', 1040, 0.1); }
  cash(): void { this.tone(1320, 0.07, 0.1, 'triangle', 1760); this.tone(1760, 0.12, 0.1, 'triangle', 2090, 0.07); }
  pickup(): void { this.tone(660, 0.09, 0.11, 'triangle', 990); this.tone(990, 0.16, 0.1, 'triangle', 1320, 0.08); }
  fail(): void { this.tone(320, 0.3, 0.12, 'sawtooth', 160); this.tone(240, 0.45, 0.12, 'sawtooth', 110, 0.18); }
  uiClick(): void { this.tone(820, 0.035, 0.06, 'triangle', 640); }
  missionStart(): void {
    this.tone(392, 0.16, 0.1, 'triangle', 392); this.tone(523, 0.16, 0.1, 'triangle', 523, 0.14);
    this.tone(659, 0.28, 0.11, 'triangle', 659, 0.28);
  }
  missionPass(): void {
    const notes = [523, 659, 784, 1047, 1319];
    notes.forEach((n, i) => this.tone(n, 0.32, 0.11, 'triangle', n, i * 0.11));
  }
  alarm(): void { this.tone(880, 0.2, 0.08, 'square', 660); this.tone(660, 0.2, 0.08, 'square', 880, 0.2); }
  thunder(): void { this.noiseBurst(1.8, 0.4, 'lowpass', 380, 60, 0.6); }
  clang(): void {
    this.noiseBurst(0.42, 0.36, 'bandpass', 1900, 420, 1.2);
    this.tone(135, 0.34, 0.24, 'square', 64);
    this.tone(360, 0.22, 0.1, 'triangle', 190, 0.02);
  }
  rummage(): void {
    this.noiseBurst(0.55, 0.2, 'bandpass', 880, 460, 0.7);
    this.noiseBurst(0.34, 0.14, 'bandpass', 2500, 1200, 1.1, 0.12);
  }
  beep(): void { this.tone(980, 0.08, 0.09, 'triangle', 1040); }
  vend(): void {
    this.tone(140, 0.22, 0.16, 'square', 58);
    this.noiseBurst(0.28, 0.12, 'lowpass', 620, 220, 0.8);
    this.tone(880, 0.09, 0.07, 'triangle', 1180, 0.16);
  }
  phone(): void { this.tone(660, 0.1, 0.08, 'triangle', 880); this.tone(880, 0.14, 0.08, 'triangle', 660, 0.12); }
  dispose(): void { try { this.ctx?.close(); } catch { /* ignore */ } this.ctx = null; this.started = false; }
}
