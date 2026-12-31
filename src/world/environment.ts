// Sky, sun/moon lighting, shadows, time of day, dynamic weather, water, rain and distant scenery.
import * as THREE from 'three';
import { DAY_LENGTH_SECONDS, QUALITY_PRESETS, START_TIME_HOURS, WORLD, type QualityPreset } from '../config';
import { clamp, lerp, smoothstep } from '../core/rng';
import type { GameMaterials } from './materials';

export type WeatherId = 'clear' | 'overcast' | 'rain' | 'fog' | 'sandstorm';

interface WeatherDef {
  id: WeatherId;
  label: string;
  cloud: number;
  rain: number;
  dust: number;
  fogMul: number;
  sunMul: number;
  wet: number;
  wind: number;
}

const WEATHER_DEFS: Record<WeatherId, WeatherDef> = {
  clear: { id: 'clear', label: 'Clear Skies', cloud: 0.12, rain: 0, dust: 0, fogMul: 1.0, sunMul: 1.0, wet: 0, wind: 0.35 },
  overcast: { id: 'overcast', label: 'Overcast', cloud: 0.82, rain: 0, dust: 0, fogMul: 1.12, sunMul: 0.56, wet: 0.18, wind: 0.55 },
  rain: { id: 'rain', label: 'Rain', cloud: 0.96, rain: 1, dust: 0, fogMul: 1.5, sunMul: 0.4, wet: 1.0, wind: 0.75 },
  fog: { id: 'fog', label: 'Coastal Fog', cloud: 0.48, rain: 0, dust: 0, fogMul: 2.75, sunMul: 0.62, wet: 0.34, wind: 0.16 },
  sandstorm: { id: 'sandstorm', label: 'Dust Storm', cloud: 0.36, rain: 0, dust: 0.9, fogMul: 2.35, sunMul: 0.68, wet: 0, wind: 1.0 },
};

interface WeatherRuntime { cloud: number; rain: number; dust: number; fogMul: number; sunMul: number; wet: number; wind: number }

interface PaletteRaw {
  top: string; horizon: string; ground: string; sun: string;
  hemiSky: string; hemiGround: string; fog: string; cloudLit: string; cloudDark: string;
  sunI: number; hemiI: number; exposure: number; star: number;
}

interface Palette {
  top: THREE.Color; horizon: THREE.Color; ground: THREE.Color; sun: THREE.Color;
  hemiSky: THREE.Color; hemiGround: THREE.Color; fog: THREE.Color; cloudLit: THREE.Color; cloudDark: THREE.Color;
  sunI: number; hemiI: number; exposure: number; star: number;
}

const NIGHT: PaletteRaw = {
  top: '#040817', horizon: '#0b1630', ground: '#06090f', sun: '#8ea4db',
  hemiSky: '#1a2946', hemiGround: '#080a10', fog: '#0a1120', cloudLit: '#24334f', cloudDark: '#0a101d',
  sunI: 0.55, hemiI: 0.64, exposure: 1.0, star: 1.0,
};
const DAWN: PaletteRaw = {
  top: '#17264a', horizon: '#d97858', ground: '#2a2020', sun: '#ff9b68',
  hemiSky: '#5b648f', hemiGround: '#2a2226', fog: '#7a6572', cloudLit: '#e7a187', cloudDark: '#2a2c4c',
  sunI: 1.1, hemiI: 0.66, exposure: 1.02, star: 0.22,
};
const SUNRISE: PaletteRaw = {
  top: '#2d5792', horizon: '#ffb47c', ground: '#4a3a32', sun: '#ffc38e',
  hemiSky: '#8a9cc8', hemiGround: '#40352f', fog: '#d4aa92', cloudLit: '#ffd3b0', cloudDark: '#6b5b7f',
  sunI: 2.35, hemiI: 0.9, exposure: 1.04, star: 0,
};
const MORNING: PaletteRaw = {
  top: '#2e6cb6', horizon: '#bcd8ef', ground: '#5e5a4f', sun: '#fff2dc',
  hemiSky: '#bfd7f2', hemiGround: '#5d5548', fog: '#b7d0e3', cloudLit: '#ffffff', cloudDark: '#96a9bf',
  sunI: 3.0, hemiI: 1.05, exposure: 1.0, star: 0,
};
const NOON: PaletteRaw = {
  top: '#2870c4', horizon: '#c1dcf2', ground: '#666157', sun: '#fff8ec',
  hemiSky: '#c9def5', hemiGround: '#665f52', fog: '#c1d8ea', cloudLit: '#ffffff', cloudDark: '#9aaec4',
  sunI: 3.25, hemiI: 1.1, exposure: 1.0, star: 0,
};
const AFTERNOON: PaletteRaw = {
  top: '#2f6eb2', horizon: '#d8d4c2', ground: '#62584b', sun: '#ffe7c0',
  hemiSky: '#c4d4e6', hemiGround: '#615547', fog: '#ced1c7', cloudLit: '#fff5e4', cloudDark: '#9e9cab',
  sunI: 3.0, hemiI: 1.0, exposure: 1.0, star: 0,
};
const GOLDEN: PaletteRaw = {
  top: '#274883', horizon: '#ff9d5f', ground: '#4f3c34', sun: '#ffad67',
  hemiSky: '#9c9cc9', hemiGround: '#57433a', fog: '#d99c7e', cloudLit: '#ffd3a2', cloudDark: '#625076',
  sunI: 2.7, hemiI: 0.86, exposure: 1.05, star: 0.04,
};
const SUNSET: PaletteRaw = {
  top: '#1b2c60', horizon: '#f2673f', ground: '#2e2528', sun: '#ff7e49',
  hemiSky: '#7772a4', hemiGround: '#372a2c', fog: '#a46772', cloudLit: '#ff9e76', cloudDark: '#3b335b',
  sunI: 1.7, hemiI: 0.68, exposure: 1.05, star: 0.25,
};
const DUSK: PaletteRaw = {
  top: '#0b1439', horizon: '#54376c', ground: '#171520', sun: '#d07a7a',
  hemiSky: '#394372', hemiGround: '#191720', fog: '#2b2b4f', cloudLit: '#6e587f', cloudDark: '#1c1f3e',
  sunI: 0.55, hemiI: 0.63, exposure: 0.99, star: 0.72,
};

const PALETTE_KEYS: Array<{ h: number; p: PaletteRaw }> = [
  { h: 0.0, p: NIGHT }, { h: 4.7, p: NIGHT }, { h: 5.8, p: DAWN }, { h: 6.7, p: SUNRISE },
  { h: 8.6, p: MORNING }, { h: 12.5, p: NOON }, { h: 16.2, p: AFTERNOON }, { h: 17.8, p: GOLDEN },
  { h: 18.55, p: SUNSET }, { h: 19.45, p: DUSK }, { h: 20.3, p: NIGHT }, { h: 24.0, p: NIGHT },
];

const _ca = new THREE.Color();
const _cb = new THREE.Color();

function rawPalette(hour: number): Palette {
  const h = ((hour % 24) + 24) % 24;
  let a = PALETTE_KEYS[0];
  let b = PALETTE_KEYS[PALETTE_KEYS.length - 1];
  for (let i = 0; i < PALETTE_KEYS.length - 1; i++) {
    if (h >= PALETTE_KEYS[i].h && h <= PALETTE_KEYS[i + 1].h) {
      a = PALETTE_KEYS[i]; b = PALETTE_KEYS[i + 1]; break;
    }
  }
  const t = smoothstep(a.h, b.h, h);
  const P = a.p, Q = b.p;
  const col = (x: string, y: string) => new THREE.Color().copy(_ca.set(x)).lerp(_cb.set(y), t).clone();
  return {
    top: col(P.top, Q.top), horizon: col(P.horizon, Q.horizon), ground: col(P.ground, Q.ground),
    sun: col(P.sun, Q.sun), hemiSky: col(P.hemiSky, Q.hemiSky), hemiGround: col(P.hemiGround, Q.hemiGround),
    fog: col(P.fog, Q.fog), cloudLit: col(P.cloudLit, Q.cloudLit), cloudDark: col(P.cloudDark, Q.cloudDark),
    sunI: lerp(P.sunI, Q.sunI, t), hemiI: lerp(P.hemiI, Q.hemiI, t),
    exposure: lerp(P.exposure, Q.exposure, t), star: lerp(P.star, Q.star, t),
  };
}

// ---------------------------------------------------------------------------
// Sky shaders
// ---------------------------------------------------------------------------

const SKY_VERT = /* glsl */`
  varying vec3 vDir;
  void main() {
    vDir = normalize(position);
    vec4 mv = modelViewMatrix * vec4(position, 1.0);
    gl_Position = projectionMatrix * mv;
    gl_Position.z = gl_Position.w;
  }
`;

const SKY_FRAG = /* glsl */`
  uniform vec3 uTop;
  uniform vec3 uHorizon;
  uniform vec3 uGround;
  uniform vec3 uSunColor;
  uniform vec3 uMoonColor;
  uniform vec3 uSunDir;
  uniform vec3 uMoonDir;
  uniform vec3 uCloudLit;
  uniform vec3 uCloudDark;
  uniform float uCloudCover;
  uniform vec2 uCloudOffset;
  uniform float uStars;
  uniform float uTime;
  uniform float uFlash;
  varying vec3 vDir;

  float hash21(vec2 p) {
    p = fract(p * vec2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
  }
  float hash31(vec3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.yzx + 33.33);
    return fract((p.x + p.y) * p.z);
  }
  float noise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + vec2(1.0, 0.0));
    float c = hash21(i + vec2(0.0, 1.0));
    float d = hash21(i + vec2(1.0, 1.0));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
  }
  float fbm(vec2 p) {
    float v = 0.0;
    float a = 0.5;
    mat2 r = mat2(0.8, -0.6, 0.6, 0.8);
    for (int i = 0; i < 5; i++) {
      v += a * noise(p);
      p = r * p * 2.03 + vec2(1.7, 9.2);
      a *= 0.5;
    }
    return v;
  }
  void main() {
    vec3 d = normalize(vDir);
    float h = d.y;
    vec3 col = mix(uHorizon, uTop, pow(clamp(h, 0.0, 1.0), 0.48));
    col = mix(col, uGround, smoothstep(0.0, -0.2, h));

    // Sun + moon discs and glow
    float sd = max(dot(d, uSunDir), 0.0);
    float sunVis = smoothstep(-0.08, 0.04, uSunDir.y);
    col += uSunColor * (pow(sd, 700.0) * 3.4 + pow(sd, 26.0) * 0.34) * sunVis;
    float md = max(dot(d, uMoonDir), 0.0);
    col += uMoonColor * (smoothstep(0.9992, 0.99972, md) * 1.8 + pow(md, 90.0) * 0.16) * uStars;

    // Stars
    if (uStars > 0.01 && h > 0.0) {
      vec3 sp = floor(d * 270.0);
      float st = hash31(sp);
      float twinkle = 0.62 + 0.38 * sin(uTime * 2.1 + st * 110.0);
      float star = smoothstep(0.9972, 1.0, st) * twinkle;
      col += vec3(0.78, 0.87, 1.0) * star * uStars * smoothstep(0.0, 0.25, h) * 1.6;
    }

    // Layered procedural clouds
    if (h > 0.012) {
      vec2 uv = d.xz / (h + 0.17) * 0.42 + uCloudOffset;
      float n = fbm(uv * 1.22 + 3.1);
      float n2 = fbm(uv * 2.9 - uCloudOffset * 0.35 + 8.4);
      float density = n * 0.72 + n2 * 0.28;
      float th = 1.0 - uCloudCover * 0.72;
      float cov = smoothstep(th, th + 0.26, density) * smoothstep(0.0, 0.11, h);
      float lit = smoothstep(th, th + 0.48, density);
      vec3 cloudCol = mix(uCloudDark, uCloudLit, lit);
      cloudCol += uSunColor * pow(sd, 6.0) * 0.42;
      cloudCol = mix(cloudCol, uHorizon, smoothstep(0.38, 0.0, h) * 0.42);
      col = mix(col, cloudCol, cov * 0.94);
    }

    col += vec3(0.72, 0.8, 1.0) * uFlash;
    gl_FragColor = vec4(col, 1.0);
    #include <tonemapping_fragment>
    #include <colorspace_fragment>
  }
`;

const ENV_VERT = /* glsl */`
  varying vec3 vDir;
  void main() {
    vDir = normalize(position);
    gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
  }
`;

const ENV_FRAG = /* glsl */`
  uniform vec3 uTop;
  uniform vec3 uHorizon;
  uniform vec3 uGround;
  uniform vec3 uSunColor;
  uniform vec3 uSunDir;
  varying vec3 vDir;
  void main() {
    vec3 d = normalize(vDir);
    vec3 col = mix(uHorizon, uTop, pow(clamp(d.y, 0.0, 1.0), 0.5));
    col = mix(col, uGround, smoothstep(0.0, -0.25, d.y));
    float sd = max(dot(d, uSunDir), 0.0);
    col += uSunColor * (pow(sd, 64.0) * 0.8 + smoothstep(0.9995, 0.9999, sd) * 4.0) * smoothstep(-0.06, 0.05, uSunDir.y);
    gl_FragColor = vec4(col, 1.0);
  }
`;

const WATER_VERT = /* glsl */`
  uniform float uTime;
  uniform float uWaveAmp;
  varying vec3 vWorld;
  float waveH(vec2 p) {
    return sin(p.x * 0.09 + uTime * 1.05) * 0.15
         + sin(p.y * 0.13 - uTime * 0.8) * 0.11
         + sin((p.x + p.y) * 0.21 + uTime * 1.55) * 0.055;
  }
  void main() {
    vec4 wp = modelMatrix * vec4(position, 1.0);
    wp.y += waveH(wp.xz) * uWaveAmp;
    vWorld = wp.xyz;
    gl_Position = projectionMatrix * viewMatrix * wp;
  }
`;

const WATER_FRAG = /* glsl */`
  uniform float uTime;
  uniform vec3 uCamPos;
  uniform vec3 uSunDir;
  uniform vec3 uSunColor;
  uniform vec3 uSkyTop;
  uniform vec3 uSkyHorizon;
  uniform vec3 uFogColor;
  uniform float uFogDensity;
  uniform vec3 uDeep;
  uniform vec3 uShallow;
  uniform float uNight;
  uniform float uCloudy;
  uniform float uWaveAmp;
  varying vec3 vWorld;

  void main() {
    vec2 p = vWorld.xz;
    float t = uTime;
    float hx = 0.09 * cos(p.x * 0.09 + t * 1.05) * 0.15
             + 0.21 * cos((p.x + p.y) * 0.21 + t * 1.55) * 0.055;
    float hz = 0.13 * cos(p.y * 0.13 - t * 0.8) * 0.11
             + 0.21 * cos((p.x + p.y) * 0.21 + t * 1.55) * 0.055;
    // Fine ripples for shimmering highlights
    float rx = 0.55 * cos(p.x * 0.85 + p.y * 0.4 + t * 2.6) * 0.035 + 0.4 * cos(p.x * 1.7 - p.y * 0.9 - t * 3.1) * 0.022;
    float rz = 0.5 * cos(p.y * 1.1 - p.x * 0.35 + t * 2.2) * 0.035 + 0.35 * cos(p.y * 1.9 + p.x * 0.8 + t * 3.4) * 0.022;
    vec3 N = normalize(vec3(-(hx + rx) * uWaveAmp * 2.2, 1.0, -(hz + rz) * uWaveAmp * 2.2));
    vec3 V = normalize(uCamPos - vWorld);
    float ndv = max(dot(N, V), 0.0);
    float fresnel = 0.045 + 0.955 * pow(1.0 - ndv, 4.6);
    vec3 R = reflect(-V, N);
    float up = clamp(R.y * 1.25, 0.0, 1.0);
    vec3 skyRef = mix(uSkyHorizon, uSkyTop, pow(up, 0.55));
    float shallow = clamp(0.32 + 0.35 * ndv + N.x * 1.4, 0.0, 1.0);
    vec3 base = mix(uDeep, uShallow, shallow);
    base = mix(base, base * 0.55, uCloudy * 0.5);
    vec3 col = mix(base, skyRef, clamp(fresnel, 0.0, 0.9));
    // Sun glint
    float spec = pow(max(dot(R, normalize(uSunDir)), 0.0), 240.0);
    col += uSunColor * spec * (2.6 - uCloudy * 2.0) * (1.0 - uNight * 0.55);
    // Soft foam / white cap hints on steep crests
    float crest = smoothstep(0.16, 0.3, abs(N.x) + abs(N.z)) * smoothstep(40.0, 6.0, length(uCamPos.xz - p));
    col += vec3(0.75, 0.86, 0.9) * crest * (0.2 + uCloudy * 0.25) * (1.0 - uNight * 0.75);
    // Fog to blend into the horizon
    float dist = length(vWorld - uCamPos);
    float fogF = 1.0 - exp(-uFogDensity * uFogDensity * dist * dist);
    col = mix(col, uFogColor, clamp(fogF, 0.0, 1.0));
    gl_FragColor = vec4(col, 1.0);
    #include <tonemapping_fragment>
    #include <colorspace_fragment>
  }
`;

interface MountainSpec { x: number; z: number; r: number; h: number; seed: number; snow?: boolean; sides?: number }
const MOUNTAIN_SPECS: MountainSpec[] = [
  { x: -6800, z: -8400, r: 2600, h: 980, seed: 1, snow: true },
  { x: -1800, z: -9000, r: 2800, h: 1280, seed: 2, snow: true },
  { x: 3200, z: -8800, r: 2500, h: 1100, seed: 3, snow: true },
  { x: 7800, z: -7600, r: 2600, h: 920, seed: 4 },
  { x: 9300, z: -3600, r: 2700, h: 740, seed: 5 },
  { x: 9500, z: 2400, r: 2800, h: 660, seed: 6 },
  { x: -9300, z: -3600, r: 2800, h: 880, seed: 7, snow: true },
  { x: -9400, z: 1400, r: 2500, h: 680, seed: 8 },
  { x: 8200, z: 7400, r: 2600, h: 600, seed: 9 },
  { x: -3600, z: 9200, r: 2600, h: 560, seed: 10 },
];

export class Environment {
  readonly scene: THREE.Scene;
  readonly renderer: THREE.WebGLRenderer;
  readonly quality: QualityPreset;
  readonly mats: GameMaterials;

  timeHours = START_TIME_HOURS;
  nightFactor = 0;
  wetness = 0;
  autoWeather = true;
  weatherTimer = 170;
  weatherId: WeatherId = 'clear';
  weatherLabel = WEATHER_DEFS.clear.label;
  private weatherNow: WeatherRuntime = { ...WEATHER_DEFS.clear };
  private weatherTarget: WeatherDef = WEATHER_DEFS.clear;
  interior = false;
  onWeatherChange: ((id: WeatherId) => void) | null = null;
  onLightning: (() => void) | null = null;

  readonly sunLight: THREE.DirectionalLight;
  readonly hemi: THREE.HemisphereLight;
  private skyMesh: THREE.Mesh;
  private skyMat: THREE.ShaderMaterial;
  private envScene: THREE.Scene;
  private envMat: THREE.ShaderMaterial;
  private pmrem: THREE.PMREMGenerator;
  private envRT: THREE.WebGLRenderTarget | null = null;
  private envTimer = 0;
  private envFirst = true;
  private water: THREE.Mesh;
  private waterMat: THREE.ShaderMaterial;
  private rain: THREE.LineSegments;
  private rainMat: THREE.LineBasicMaterial;
  private raindrops: Float32Array;
  private maxRain: number;
  private flash = 0;
  private lightningTimer = 9;
  private cloudOffset = new THREE.Vector2(3.1, 1.7);
  private sunDir = new THREE.Vector3(0.4, 0.6, 0.3).normalize();
  private moonDir = new THREE.Vector3(-0.4, 0.6, -0.3).normalize();
  private palette!: Palette;
  private backdrop: THREE.Mesh;
  private backdropMat: THREE.MeshBasicMaterial;
  private pointLights: THREE.PointLight[] = [];
  private headlight: THREE.SpotLight;
  private headlightTarget: THREE.Object3D;
  private shadowRange: number;
  private fogColor = new THREE.Color('#b7d0e3');

  constructor(scene: THREE.Scene, renderer: THREE.WebGLRenderer, quality: QualityPreset, mats: GameMaterials) {
    this.scene = scene;
    this.renderer = renderer;
    this.quality = quality;
    this.mats = mats;

    scene.fog = new THREE.FogExp2(0xb7d0e3, quality.fogDensity);
    scene.background = new THREE.Color(0x0a1020);

    // --- Lights ---
    this.sunLight = new THREE.DirectionalLight(0xffffff, 2.5);
    this.sunLight.castShadow = quality.shadows > 0;
    this.shadowRange = quality.id === 'low' ? 36 : quality.id === 'medium' ? 46 : quality.id === 'high' ? 60 : 74;
    if (quality.shadows > 0) {
      this.sunLight.shadow.mapSize.set(quality.shadows, quality.shadows);
      const cam = this.sunLight.shadow.camera;
      cam.left = -this.shadowRange; cam.right = this.shadowRange;
      cam.top = this.shadowRange; cam.bottom = -this.shadowRange;
      cam.near = 1; cam.far = 280;
      this.sunLight.shadow.bias = -0.00035;
      this.sunLight.shadow.normalBias = 0.045;
    }
    scene.add(this.sunLight);
    scene.add(this.sunLight.target);
    this.hemi = new THREE.HemisphereLight(0xbfd7f2, 0x5d5548, 1.0);
    scene.add(this.hemi);

    // --- Sky dome ---
    this.skyMat = new THREE.ShaderMaterial({
      uniforms: {
        uTop: { value: new THREE.Color('#274883') }, uHorizon: { value: new THREE.Color('#ff9d5f') },
        uGround: { value: new THREE.Color('#4f3c34') }, uSunColor: { value: new THREE.Color('#ffad67') },
        uMoonColor: { value: new THREE.Color('#cfd9ff') }, uSunDir: { value: this.sunDir },
        uMoonDir: { value: this.moonDir }, uCloudLit: { value: new THREE.Color('#ffd3a2') },
        uCloudDark: { value: new THREE.Color('#625076') }, uCloudCover: { value: 0.3 },
        uCloudOffset: { value: new THREE.Vector2() }, uStars: { value: 0.05 }, uTime: { value: 0 }, uFlash: { value: 0 },
      },
      vertexShader: SKY_VERT,
      fragmentShader: SKY_FRAG,
      side: THREE.BackSide,
      depthWrite: false,
      depthTest: false,
      fog: false,
      toneMapped: true,
    });
    this.skyMesh = new THREE.Mesh(new THREE.SphereGeometry(1000, 40, 24), this.skyMat);
    this.skyMesh.frustumCulled = false;
    this.skyMesh.renderOrder = -100;
    scene.add(this.skyMesh);

    // --- Environment scene for PMREM reflections ---
    this.envMat = new THREE.ShaderMaterial({
      uniforms: {
        uTop: { value: new THREE.Color() }, uHorizon: { value: new THREE.Color() },
        uGround: { value: new THREE.Color() }, uSunColor: { value: new THREE.Color() },
        uSunDir: { value: new THREE.Vector3() },
      },
      vertexShader: ENV_VERT, fragmentShader: ENV_FRAG, side: THREE.BackSide, depthWrite: false,
    });
    this.envScene = new THREE.Scene();
    this.envScene.add(new THREE.Mesh(new THREE.SphereGeometry(40, 32, 16), this.envMat));
    this.pmrem = new THREE.PMREMGenerator(renderer);

    // --- Water ---
    this.waterMat = new THREE.ShaderMaterial({
      uniforms: {
        uTime: { value: 0 }, uCamPos: { value: new THREE.Vector3() }, uSunDir: { value: new THREE.Vector3() },
        uSunColor: { value: new THREE.Color() }, uSkyTop: { value: new THREE.Color() },
        uSkyHorizon: { value: new THREE.Color() }, uFogColor: { value: new THREE.Color() },
        uFogDensity: { value: quality.fogDensity }, uDeep: { value: new THREE.Color('#062d36') },
        uShallow: { value: new THREE.Color('#1d6d78') }, uNight: { value: 0 }, uCloudy: { value: 0 },
        uWaveAmp: { value: 1 },
      },
      vertexShader: WATER_VERT, fragmentShader: WATER_FRAG, toneMapped: true,
    });
    const waterGeo = new THREE.PlaneGeometry(WORLD.size + 8000, WORLD.size + 8000, 90, 90);
    this.water = new THREE.Mesh(waterGeo, this.waterMat);
    this.water.rotation.x = -Math.PI / 2;
    this.water.position.y = WORLD.waterY;
    this.water.frustumCulled = false;
    this.water.receiveShadow = false;
    this.water.renderOrder = 1;
    scene.add(this.water);

    // --- Rain / dust lines ---
    this.maxRain = Math.max(200, quality.rain);
    this.raindrops = new Float32Array(this.maxRain * 4);
    const rainPos = new Float32Array(this.maxRain * 6);
    const rnd = (() => { let s = 987654321; return () => { s = (s * 1664525 + 1013904223) | 0; return (s >>> 0) / 4294967296; }; })();
    for (let i = 0; i < this.maxRain; i++) {
      this.raindrops[i * 4] = (rnd() - 0.5) * 70;
      this.raindrops[i * 4 + 1] = rnd() * 34 - 4;
      this.raindrops[i * 4 + 2] = (rnd() - 0.5) * 70;
      this.raindrops[i * 4 + 3] = 22 + rnd() * 14;
    }
    const rainGeo = new THREE.BufferGeometry();
    rainGeo.setAttribute('position', new THREE.BufferAttribute(rainPos, 3));
    this.rainMat = new THREE.LineBasicMaterial({ color: 0xa9c2d8, transparent: true, opacity: 0.32, depthWrite: false, fog: false });
    this.rain = new THREE.LineSegments(rainGeo, this.rainMat);
    this.rain.frustumCulled = false;
    this.rain.visible = false;
    this.rain.renderOrder = 20;
    scene.add(this.rain);

    // --- Distant mountains beyond the playable 14 x 14 km region ---
    const mg = this.buildMountains();
    this.backdropMat = new THREE.MeshBasicMaterial({ vertexColors: true, fog: false, toneMapped: true });
    this.backdrop = new THREE.Mesh(mg, this.backdropMat);
    this.backdrop.frustumCulled = false;
    this.backdrop.renderOrder = 0;
    scene.add(this.backdrop);

    // --- Pooled street lights ---
    const count = quality.id === 'low' ? 2 : quality.id === 'medium' ? 3 : quality.id === 'high' ? 4 : 6;
    for (let i = 0; i < count; i++) {
      const l = new THREE.PointLight(0xffd6a0, 0, 27, 2);
      l.position.set(0, -100, 0);
      scene.add(l);
      this.pointLights.push(l);
    }

    // --- Player vehicle headlights ---
    this.headlight = new THREE.SpotLight(0xffe8be, 0, 55, 0.52, 0.55, 1.3);
    this.headlight.castShadow = false;
    this.headlightTarget = new THREE.Object3D();
    scene.add(this.headlight);
    scene.add(this.headlightTarget);
    this.headlight.target = this.headlightTarget;

    this.palette = rawPalette(this.timeHours);
    this.applyEnvironmentNow(true);
  }

  private buildMountains(): THREE.BufferGeometry {
    const geoms: THREE.BufferGeometry[] = [];
    for (const spec of MOUNTAIN_SPECS) {
      const sides = spec.sides ?? 9;
      const g = new THREE.ConeGeometry(spec.r, spec.h, sides, 5, false).toNonIndexed();
      const pos = g.attributes.position as THREE.BufferAttribute;
      const cols = new Float32Array(pos.count * 3);
      for (let i = 0; i < pos.count; i++) {
        const x = pos.getX(i), y = pos.getY(i), z = pos.getZ(i);
        const t = (y + spec.h / 2) / spec.h; // 0 base, 1 peak
        const ang = Math.atan2(z, x);
        const n = 1 + 0.16 * Math.sin(ang * 3 + spec.seed * 2.1) + 0.1 * Math.sin(ang * 5 + spec.seed * 4.7) + 0.05 * Math.sin(ang * 9 + y * 0.01);
        pos.setXYZ(i, x * n, y + spec.h / 2, z * n);
        // Vertex colour luminance. Material colour applies atmospheric haze tint.
        let lum = 0.48 + t * 0.22;
        let r = lum * 0.92, gg = lum * 0.98, b = lum * 1.08;
        if (spec.snow && t > 0.74) {
          const s = smoothstep(0.74, 0.9, t);
          r = lerp(r, 1.05, s); gg = lerp(gg, 1.08, s); b = lerp(b, 1.15, s);
        }
        cols[i * 3] = r; cols[i * 3 + 1] = gg; cols[i * 3 + 2] = b;
      }
      g.setAttribute('color', new THREE.BufferAttribute(cols, 3));
      g.translate(spec.x, -30, spec.z);
      geoms.push(g);
    }
    // Merge manually (all non-indexed with position/uv/color).
    let total = 0;
    for (const g of geoms) total += g.attributes.position.count;
    const pos = new Float32Array(total * 3), col = new Float32Array(total * 3), uv = new Float32Array(total * 2);
    let off = 0;
    for (const g of geoms) {
      const p = g.attributes.position.array as Float32Array;
      const c = g.attributes.color.array as Float32Array;
      const u = g.attributes.uv.array as Float32Array;
      pos.set(p, off * 3); col.set(c, off * 3); uv.set(u, off * 2);
      off += g.attributes.position.count;
      g.dispose();
    }
    const out = new THREE.BufferGeometry();
    out.setAttribute('position', new THREE.BufferAttribute(pos, 3));
    out.setAttribute('color', new THREE.BufferAttribute(col, 3));
    out.setAttribute('uv', new THREE.BufferAttribute(uv, 2));
    out.computeBoundingSphere();
    return out;
  }

  // --- Public controls ------------------------------------------------------

  setTime(hours: number): void {
    this.timeHours = ((hours % 24) + 24) % 24;
    this.envTimer = 999;
  }

  advanceTime(hours: number): void {
    this.timeHours = ((this.timeHours + hours) % 24 + 24) % 24;
    this.envTimer = 999;
  }

  setWeather(id: WeatherId, instant = false): void {
    if (this.weatherId === id && !instant) return;
    this.weatherId = id;
    this.weatherTarget = WEATHER_DEFS[id];
    this.weatherLabel = this.weatherTarget.label;
    if (instant) {
      this.weatherNow = { cloud: this.weatherTarget.cloud, rain: this.weatherTarget.rain, dust: this.weatherTarget.dust, fogMul: this.weatherTarget.fogMul, sunMul: this.weatherTarget.sunMul, wet: this.weatherTarget.wet, wind: this.weatherTarget.wind };
      this.wetness = this.weatherTarget.wet;
    }
    this.onWeatherChange?.(id);
  }

  private pickNextWeather(region: 'city' | 'countryside' | 'desert'): WeatherId {
    const r = Math.random();
    if (region === 'desert') {
      if (r < 0.45) return 'clear';
      if (r < 0.67) return 'overcast';
      if (r < 0.8) return 'fog';
      if (r < 0.94) return 'sandstorm';
      return 'rain';
    }
    if (region === 'countryside') {
      if (r < 0.4) return 'clear';
      if (r < 0.6) return 'overcast';
      if (r < 0.76) return 'rain';
      if (r < 0.94) return 'fog';
      return 'sandstorm';
    }
    if (r < 0.38) return 'clear';
    if (r < 0.6) return 'overcast';
    if (r < 0.82) return 'rain';
    if (r < 0.97) return 'fog';
    return 'sandstorm';
  }

  getWeatherLabel(): string { return this.weatherLabel; }
  getWeatherId(): WeatherId { return this.weatherId; }
  getSunDirection(): THREE.Vector3 { return this.sunDir; }

  // --- Palette & environment map --------------------------------------------

  private computePalette(region: 'city' | 'countryside' | 'desert'): Palette {
    const angle = ((this.timeHours - 6.5) / 24) * Math.PI * 2;
    const sy = Math.sin(angle);
    this.sunDir.set(Math.cos(angle) * 0.95, sy, 0.32 + 0.1 * sy).normalize();
    this.moonDir.set(-this.sunDir.x * 0.8, Math.max(0.32, -this.sunDir.y + 0.28), -this.sunDir.z * 0.65 + 0.18).normalize();
    this.nightFactor = 1 - smoothstep(-0.04, 0.22, this.sunDir.y);

    const raw = rawPalette(this.timeHours);
    const w = this.weatherNow;
    const desat = clamp((w.cloud - 0.14) / 0.8, 0, 1);
    const day = 1 - this.nightFactor;
    const grayTop = new THREE.Color().setRGB(lerp(0.018, 0.18, day), lerp(0.028, 0.22, day), lerp(0.06, 0.28, day));
    const grayHorizon = new THREE.Color().setRGB(lerp(0.035, 0.42, day), lerp(0.055, 0.48, day), lerp(0.09, 0.54, day));
    const graySun = new THREE.Color().setRGB(lerp(0.25, 0.8, day), lerp(0.3, 0.82, day), lerp(0.4, 0.84, day));
    raw.top.lerp(grayTop, desat * 0.72);
    raw.horizon.lerp(grayHorizon, desat * 0.68);
    raw.cloudDark.lerp(grayHorizon.clone().multiplyScalar(0.45), desat * 0.5);
    raw.sun.lerp(graySun, desat * 0.7);
    raw.sunI *= w.sunMul;
    raw.hemiI *= lerp(0.82, 1, w.sunMul);
    // Deserts get a warmer dust tint during dust storms.
    if (w.dust > 0.01) {
      const dustCol = new THREE.Color().setRGB(lerp(0.04, 0.58, day), lerp(0.03, 0.4, day), lerp(0.025, 0.24, day));
      raw.horizon.lerp(dustCol, w.dust * 0.7);
      raw.fog.lerp(dustCol, w.dust * 0.85);
      raw.sun.lerp(dustCol, w.dust * 0.55);
      raw.top.lerp(dustCol.clone().multiplyScalar(0.55), w.dust * 0.4);
    }
    raw.horizon.lerp(raw.fog, clamp((w.fogMul - 1.0) * 0.55, 0, 0.75));
    // Overcast/rainy nights are very dark; lift the night fog slightly so the player can still read the road.
    if (this.nightFactor > 0.5 && w.cloud > 0.5) {
      raw.hemiI = Math.max(raw.hemiI, 0.5);
      raw.fog.lerp(new THREE.Color(0x131c2e), 0.4);
    }
    raw.ground.copy(raw.fog).multiplyScalar(0.35);
    void region;
    return raw;
  }

  private updateEnvScene(): void {
    const p = this.palette;
    const u = this.envMat.uniforms;
    (u.uTop.value as THREE.Color).copy(p.top);
    (u.uHorizon.value as THREE.Color).copy(p.horizon);
    (u.uGround.value as THREE.Color).copy(p.ground);
    (u.uSunColor.value as THREE.Color).copy(p.sun);
    (u.uSunDir.value as THREE.Vector3).copy(this.sunDir);
    const old = this.envRT;
    this.envRT = this.pmrem.fromScene(this.envScene, 0.035, 0.1, 200);
    this.scene.environment = this.envRT.texture;
    this.scene.environmentIntensity = lerp(0.74, 1.0, 1 - this.nightFactor);
    if (old) old.dispose();
  }

  private applyEnvironmentNow(first = false): void {
    const region = 'city';
    this.palette = this.computePalette(region);
    this.updateEnvScene();
    if (first) {
      this.envTimer = 0;
    }
  }

  // --- Per-frame update ------------------------------------------------------

  update(dt: number, camera: THREE.PerspectiveCamera, focus: { x: number; y: number; z: number },
    region: 'city' | 'countryside' | 'desert', lamps: Array<{ x: number; y: number; z: number; color: number }>,
    headlightsOn: boolean, interior: boolean): { exposure: number; night: number; weather: WeatherId; speedLines: number } {
    // Time progression
    this.timeHours = (this.timeHours + dt * (24 / DAY_LENGTH_SECONDS)) % 24;

    // Weather selection and interpolation
    if (this.autoWeather) {
      this.weatherTimer -= dt;
      if (this.weatherTimer <= 0) {
        let next = this.pickNextWeather(region);
        if (next === this.weatherId) next = this.weatherId === 'clear' ? 'overcast' : 'clear';
        this.weatherId = next;
        this.weatherTarget = WEATHER_DEFS[next];
        this.weatherLabel = this.weatherTarget.label;
        this.weatherTimer = 190 + Math.random() * 150;
        this.onWeatherChange?.(next);
      }
    }
    const tgt = this.weatherTarget;
    const k = 1 - Math.exp(-dt / 3.2);
    const w = this.weatherNow;
    w.cloud += (tgt.cloud - w.cloud) * k;
    w.rain += (tgt.rain - w.rain) * k;
    w.dust += (tgt.dust - w.dust) * k;
    w.fogMul += (tgt.fogMul - w.fogMul) * k;
    w.sunMul += (tgt.sunMul - w.sunMul) * k;
    w.wet += (tgt.wet - w.wet) * k;
    w.wind += (tgt.wind - w.wind) * k;

    // Palette
    this.palette = this.computePalette(region);
    const p = this.palette;
    this.interior = interior;
    const nf = this.nightFactor;
    const cloudCover = clamp(w.cloud, 0, 1);

    // Directional sun / moon
    const sunUp = this.sunDir.y;
    const sunVis = smoothstep(-0.045, 0.09, sunUp);
    if (sunUp > -0.02) {
      this.sunLight.position.set(focus.x + this.sunDir.x * 140, focus.y + this.sunDir.y * 140 + 10, focus.z + this.sunDir.z * 140);
      this.sunLight.color.copy(p.sun);
      this.sunLight.intensity = (p.sunI * sunVis + 0.08) * (interior ? 0.06 : 1);
    } else {
      this.sunLight.position.set(focus.x + this.moonDir.x * 140, focus.y + this.moonDir.y * 140 + 10, focus.z + this.moonDir.z * 140);
      this.sunLight.color.setRGB(0.55, 0.66, 0.95);
      this.sunLight.intensity = (0.44 * nf + 0.06) * (interior ? 0.06 : 1);
    }
    const shadowTargetX = focus.x;
    const shadowTargetZ = focus.z;
    const texel = (this.shadowRange * 2) / Math.max(256, this.quality.shadows || 1024);
    this.sunLight.target.position.set(
      Math.round(shadowTargetX / texel) * texel,
      focus.y,
      Math.round(shadowTargetZ / texel) * texel,
    );
    this.sunLight.target.updateMatrixWorld();

    // Hemisphere fill
    this.hemi.color.copy(p.hemiSky);
    this.hemi.groundColor.copy(p.hemiGround);
    this.hemi.intensity = (p.hemiI + this.flash * 2.4) * (interior ? 0.28 : 1);

    // Fog
    const fog = this.scene.fog as THREE.FogExp2;
    this.fogColor.copy(p.fog);
    fog.color.copy(this.fogColor);
    fog.density = interior ? 0.00002 : this.quality.fogDensity * w.fogMul * (1 + nf * 0.12);

    // Sky uniforms
    const su = this.skyMat.uniforms;
    (su.uTop.value as THREE.Color).copy(p.top);
    (su.uHorizon.value as THREE.Color).copy(p.horizon);
    (su.uGround.value as THREE.Color).copy(p.ground);
    (su.uSunColor.value as THREE.Color).copy(p.sun);
    (su.uSunDir.value as THREE.Vector3).copy(this.sunDir);
    (su.uMoonDir.value as THREE.Vector3).copy(this.moonDir);
    (su.uCloudLit.value as THREE.Color).copy(p.cloudLit);
    (su.uCloudDark.value as THREE.Color).copy(p.cloudDark);
    su.uCloudCover.value = cloudCover + w.dust * 0.12;
    const windDt = dt * (0.011 + w.wind * 0.03);
    this.cloudOffset.x += windDt;
    this.cloudOffset.y += windDt * 0.35;
    (su.uCloudOffset.value as THREE.Vector2).set(this.cloudOffset.x, this.cloudOffset.y);
    su.uStars.value = clamp(p.star * (1 - cloudCover * 0.82), 0, 1);
    su.uTime.value += dt;
    su.uFlash.value = this.flash * 0.6;
    this.skyMesh.position.set(camera.position.x, Math.max(camera.position.y - 20, focus.y), camera.position.z);

    // Backdrop mountain haze colour
    this.backdropMat.color.copy(p.horizon).lerp(p.top, 0.35).multiplyScalar(0.8 + (1 - nf) * 0.22);

    // Water
    const wu = this.waterMat.uniforms;
    wu.uTime.value += dt;
    (wu.uCamPos.value as THREE.Vector3).copy(camera.position);
    (wu.uSunDir.value as THREE.Vector3).copy(sunUp > 0 ? this.sunDir : this.moonDir);
    (wu.uSunColor.value as THREE.Color).copy(sunUp > 0.02 ? p.sun : new THREE.Color(0.5, 0.62, 0.9));
    (wu.uSkyTop.value as THREE.Color).copy(p.top);
    (wu.uSkyHorizon.value as THREE.Color).copy(p.horizon);
    (wu.uFogColor.value as THREE.Color).copy(this.fogColor);
    wu.uFogDensity.value = fog.density;
    wu.uNight.value = nf;
    wu.uCloudy.value = clamp(cloudCover + w.rain * 0.2, 0, 1);
    wu.uWaveAmp.value = 0.75 + w.wind * 0.75 + w.rain * 0.25;
    (wu.uShallow.value as THREE.Color).setRGB(lerp(0.035, 0.18, 1 - nf), lerp(0.12, 0.5, 1 - nf), lerp(0.17, 0.56, 1 - nf));
    (wu.uDeep.value as THREE.Color).setRGB(lerp(0.008, 0.07, 1 - nf), lerp(0.035, 0.26, 1 - nf), lerp(0.06, 0.32, 1 - nf));

    // Rain / dust particles
    const eff = clamp(Math.max(w.rain, w.dust * 0.72), 0, 1);
    this.updateRain(dt, camera, eff, w.wind, w.dust > w.rain, interior);

    // Lightning
    if (!interior && w.rain > 0.55 && this.autoWeather) {
      this.lightningTimer -= dt;
      if (this.lightningTimer <= 0) {
        this.flash = 1;
        this.lightningTimer = 6 + Math.random() * 14;
        this.onLightning?.();
      }
    }
    this.flash = Math.max(0, this.flash - dt * 5.5);
    if (this.flash > 0.75) this.flash *= 0.82;

    // Wetness & night material update
    this.wetness += (tgt.wet - this.wetness) * Math.min(1, dt * 0.22);
    this.mats.setWetness(this.wetness);
    this.mats.updateNight(nf * (interior ? 0.35 : 1));

    // Street light pool
    const activeLights = !interior && nf > 0.1;
    const sorted = activeLights ? lamps
      .map((l) => ({ l, d: (l.x - focus.x) ** 2 + (l.z - focus.z) ** 2 }))
      .sort((a, b) => a.d - b.d) : [];
    for (let i = 0; i < this.pointLights.length; i++) {
      const pl = this.pointLights[i];
      if (activeLights && i < sorted.length) {
        const lamp = sorted[i].l;
        pl.position.set(lamp.x, lamp.y, lamp.z);
        pl.color.setHex(lamp.color);
        pl.intensity = nf * 36;
      } else {
        pl.intensity = 0;
        pl.position.set(focus.x, -100, focus.z);
      }
    }

    // Player headlights
    if (headlightsOn && !interior) {
      const strength = Math.max(nf, this.wetness * 0.45, w.rain * 0.5);
      this.headlight.intensity = strength * 190;
    } else {
      this.headlight.intensity = 0;
    }

    // Periodically refresh IBL reflections
    this.envTimer += dt;
    if (this.envTimer > 16) {
      this.envTimer = 0;
      this.updateEnvScene();
    }

    return { exposure: p.exposure, night: nf, weather: this.weatherId, speedLines: eff };
  }

  setHeadlightTransform(x: number, y: number, z: number, heading: number): void {
    const fx = Math.sin(heading), fz = Math.cos(heading);
    this.headlight.position.set(x + fx * 2.2, y + 0.85, z + fz * 2.2);
    this.headlightTarget.position.set(x + fx * 24, y - 0.4, z + fz * 24);
    this.headlightTarget.updateMatrixWorld();
  }

  private updateRain(dt: number, camera: THREE.PerspectiveCamera, intensity: number, wind: number, dust: boolean, interior: boolean): void {
    if (interior || intensity < 0.02) {
      this.rain.visible = false;
      return;
    }
    this.rain.visible = true;
    const count = Math.floor(this.maxRain * clamp(intensity, 0, 1));
    const geo = this.rain.geometry;
    const pos = geo.attributes.position as THREE.BufferAttribute;
    const arr = pos.array as Float32Array;
    const cx = camera.position.x, cy = camera.position.y, cz = camera.position.z;
    const drops = this.raindrops;
    const windX = dust ? -14 * wind : 2.2 * wind;
    const fall = dust ? 1.5 : 1;
    for (let i = 0; i < this.maxRain; i++) {
      const b = i * 4;
      drops[b + 1] -= drops[b + 3] * fall * dt;
      drops[b] += windX * dt;
      // Wrap around the camera volume.
      let rx = drops[b], ry = drops[b + 1], rz = drops[b + 2];
      if (ry < -5) { ry += 34; drops[b + 1] = ry; }
      if (rx > 35) drops[b] = rx -= 70;
      if (rx < -35) drops[b] = rx += 70;
      const px = cx + rx, py = cy + ry, pz = cz + rz;
      const o = i * 6;
      if (i < count) {
        if (dust) {
          const len = 0.8 + (i % 5) * 0.3;
          arr[o] = px; arr[o + 1] = py; arr[o + 2] = pz;
          arr[o + 3] = px - len * 1.6; arr[o + 4] = py + 0.08; arr[o + 5] = pz + len * 0.4;
        } else {
          const len = 0.95 + (i % 4) * 0.28;
          arr[o] = px; arr[o + 1] = py; arr[o + 2] = pz;
          arr[o + 3] = px + windX * 0.045; arr[o + 4] = py - len; arr[o + 5] = pz + 0.12;
        }
      } else {
        arr[o] = arr[o + 3] = 0; arr[o + 1] = arr[o + 4] = -100; arr[o + 2] = arr[o + 5] = 0;
      }
    }
    geo.setDrawRange(0, this.maxRain * 2);
    pos.needsUpdate = true;
    if (dust) {
      this.rainMat.color.setRGB(0.78, 0.62, 0.42);
      this.rainMat.opacity = 0.2 * clamp(intensity * 1.4, 0, 1);
    } else {
      this.rainMat.color.setRGB(0.66, 0.76, 0.86);
      this.rainMat.opacity = 0.34 * clamp(intensity * 1.4, 0, 1);
    }
  }

  dispose(): void {
    this.envRT?.dispose();
    this.pmrem.dispose();
  }
}
