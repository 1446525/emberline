// Final display-space grade for the WebGL composer: contrast/saturation, split toning,
// vignette and fine animated film grain. Runs after OutputPass, so it works in sRGB space.
export const FilmGradeShader = {
  uniforms: {
    tDiffuse: { value: null },
    uTime: { value: 0 },
    uVignette: { value: 0.22 },
    uGrain: { value: 0.028 },
    uContrast: { value: 1.06 },
    uSaturation: { value: 1.08 },
  },
  vertexShader: /* glsl */`
    varying vec2 vUv;
    void main() {
      vUv = uv;
      gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
    }
  `,
  fragmentShader: /* glsl */`
    uniform sampler2D tDiffuse;
    uniform float uTime;
    uniform float uVignette;
    uniform float uGrain;
    uniform float uContrast;
    uniform float uSaturation;
    varying vec2 vUv;
    float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
    void main() {
      vec3 c = texture2D(tDiffuse, vUv).rgb;
      float l = dot(c, vec3(0.2126, 0.7152, 0.0722));
      c = mix(vec3(l), c, uSaturation);
      c = (c - 0.5) * uContrast + 0.5;
      c += vec3(-0.012, 0.0, 0.018) * (1.0 - smoothstep(0.0, 0.5, l));
      c += vec3(0.014, 0.006, -0.012) * smoothstep(0.45, 1.0, l);
      vec2 q = vUv - 0.5;
      float vig = 1.0 - uVignette * smoothstep(0.25, 0.95, length(q) * 1.35);
      c *= vig;
      float g = (hash(floor(vUv * vec2(1920.0, 1080.0)) + floor(uTime * 24.0)) - 0.5) * uGrain;
      c += g;
      gl_FragColor = vec4(clamp(c, 0.0, 1.0), 1.0);
    }
  `,
};
