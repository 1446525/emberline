#include <metal_stdlib>
using namespace metal;

// Layouts must match FrameUniforms / DrawUniforms / PostUniforms in EmberRender/ShaderTypes.swift.
struct FrameUniforms {
    float4x4 viewProjection;
    float4x4 lightViewProjection;
    float4x4 nearLightViewProjection;
    float4 cameraPos;      // xyz = eye, w = time
    float4 cameraForward;  // xyz = forward, w = tanHalfFovX
    float4 cameraRight;    // xyz = right, w = tanHalfFovY
    float4 cameraUp;
    float4 sunDir;         // xyz = direction to sun/moon, w = intensity
    float4 sunColor;       // rgb, w = exposure
    float4 skyColor;       // rgb = zenith, w = ambient intensity
    float4 groundColor;    // rgb = ground bounce
    float4 fogColor;       // rgb = horizon/fog, w = density
    float4 weather;        // x = wetness, y = night factor, z = rain, w = unused
};

struct DrawUniforms {
    float4x4 model;
    float4 baseColor;      // rgb = tint, a = 0 for water surfaces
    float4 pbr;            // x = hasAlbedo, y = hasNormal, z = roughness (multiplier with ORM), w = metallic (+ ORM metalness)
    float4 emissive;       // rgb, w = strength
    float4 extra;          // x = UV tiling, y = normal strength, z = AO strength, w = hasORM
};

struct PostUniforms {
    float4 params;         // x = exposure, y = bloom strength, z = blur X, w = blur Y
    float4 params2;        // x = threshold, y = knee, z = aspect, w = vignette
    float4 params3;        // x = DOF focus distance, y = DOF strength, z = motion blur, w = film grain
};

struct ReflectionUniforms {
    float4 params;         // x = intensity, y = max distance, z = thickness base, w = thickness growth
    float4 screen;         // x = reflection target width, y = height, z = far plane, w = max steps
};

struct VolumetricUniforms {
    float4 params;         // x = intensity, y = max distance, z = density at height 0, w = height falloff
    float4 phase;          // x = anisotropy, y = steps, z = far plane, w = unused
    float4 screen;         // x = target width, y = height, z, w = unused
};

struct SceneVertex {
    float3 position [[attribute(0)]];
    float3 normal   [[attribute(1)]];
    float2 uv       [[attribute(2)]];
    float4 tangent  [[attribute(3)]];
};

struct SceneInOut {
    float4 clip [[position]];
    float3 worldPos;
    float3 normal;
    float3 tangent;
    float2 uv;
    float3 shadowCoord;
    float3 nearShadowCoord;
};

constant float PI = 3.14159265359;

static inline float ember_finite(float x, float fallback) {
    return isfinite(x) ? x : fallback;
}

static inline float3 ember_finite3(float3 v, float3 fallback) {
    return float3(isfinite(v.x) ? v.x : fallback.x,
                  isfinite(v.y) ? v.y : fallback.y,
                  isfinite(v.z) ? v.z : fallback.z);
}

// Normalizes v, falling back when v is zero-length or non-finite (a NaN here reaches the HDR
// target and bloom, where it turns into a white pixel).
static inline float3 ember_safe_normalize(float3 v, float3 fallback) {
    float len2 = dot(v, v);
    if (!(len2 > 1e-12) || !isfinite(len2)) { return fallback; }
    return v * rsqrt(len2);
}

// Forward declarations of the value-noise helpers defined in the sky section; the scene shader
// uses them for the grime / puddle detail layer.
static inline float ember_hash(float2 p);
static inline float ember_noise(float2 p);
static inline float ember_fbm(float2 p);

// Scene pass writes two targets: HDR colour (alpha = reflectivity weight) and the G-buffer
// (rg = octahedral world normal in [0, 1], b = roughness, a = linear view depth / far plane).
struct SceneOut {
    float4 color [[color(0)]];
    float4 gbuffer [[color(1)]];
};

static inline float2 ember_oct_encode(float3 n) {
    n = ember_finite3(n, float3(0.0, 0.0, 1.0));
    float l = abs(n.x) + abs(n.y) + abs(n.z);
    n = l > 1e-6 ? n / l : float3(0.0, 0.0, 1.0);
    float2 e = n.z >= 0.0 ? n.xy : (1.0 - abs(n.yx)) * float2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
    return e * 0.5 + 0.5;
}

static inline float3 ember_oct_decode(float2 e) {
    e = e * 2.0 - 1.0;
    float3 n = float3(e.x, e.y, 1.0 - abs(e.x) - abs(e.y));
    if (n.z < 0.0) {
        n.xy = (1.0 - abs(n.yx)) * float2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
    }
    return ember_safe_normalize(n, float3(0.0, 0.0, 1.0));
}

// ===== Scene =====

vertex SceneInOut ember_scene_vertex(SceneVertex in [[stage_in]],
                                     constant FrameUniforms &frame [[buffer(1)]],
                                     constant DrawUniforms &draw [[buffer(2)]]) {
    SceneInOut out;
    float4 world = draw.model * float4(in.position, 1.0);
    out.worldPos = world.xyz;
    out.normal = ember_safe_normalize((draw.model * float4(in.normal, 0.0)).xyz, float3(0.0, 1.0, 0.0));
    out.tangent = ember_safe_normalize((draw.model * float4(in.tangent.xyz, 0.0)).xyz, float3(1.0, 0.0, 0.0));
    out.uv = in.uv;
    out.clip = frame.viewProjection * world;
    float4 sc = frame.lightViewProjection * float4(world.xyz, 1.0);
    out.shadowCoord = sc.xyz;
    float4 ns = frame.nearLightViewProjection * float4(world.xyz, 1.0);
    out.nearShadowCoord = ns.xyz;
    return out;
}

// Near cascade (tight box around the camera target) with 3x3 PCF; falls back to the wide far
// cascade when the fragment is outside the near box. Far cascade covers the street grid.
static inline float ember_shadow(SceneInOut in, float3 N, float3 L, float3 shadowCoord,
                                 depth2d<float> shadowMap, sampler shadowSampler) {
    float2 suv = float2(shadowCoord.x * 0.5 + 0.5, 0.5 - shadowCoord.y * 0.5);
    if (suv.x <= 0.0 || suv.x >= 1.0 || suv.y <= 0.0 || suv.y >= 1.0) { return 1.0; }
    if (shadowCoord.z <= 0.0 || shadowCoord.z >= 1.0) { return 1.0; }
    const float texel = 1.0 / 2048.0;
    float ndlRaw = max(dot(N, L), 0.0);
    float bias = max(0.00035, 0.0018 * (1.0 - ndlRaw));
    float sum = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            sum += shadowMap.sample_compare(shadowSampler, suv + float2(x, y) * texel, shadowCoord.z - bias);
        }
    }
    return sum / 9.0;
}

static inline float ember_shadow_cascaded(SceneInOut in, float3 N, float3 L,
                                          depth2d<float> shadowMap, depth2d<float> nearShadowMap,
                                          sampler shadowSampler) {
    float2 nuv = float2(in.nearShadowCoord.x * 0.5 + 0.5, 0.5 - in.nearShadowCoord.y * 0.5);
    bool inNear = nuv.x > 0.01 && nuv.x < 0.99 && nuv.y > 0.01 && nuv.y < 0.99 &&
                  in.nearShadowCoord.z > 0.0 && in.nearShadowCoord.z < 1.0;
    if (inNear) {
        const float nearTexel = 1.0 / 1024.0;
        float ndlRaw = max(dot(N, L), 0.0);
        float bias = max(0.00025, 0.0012 * (1.0 - ndlRaw));
        float sum = 0.0;
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                sum += nearShadowMap.sample_compare(shadowSampler, nuv + float2(x, y) * nearTexel, in.nearShadowCoord.z - bias);
            }
        }
        return sum / 9.0;
    }
    return ember_shadow(in, N, L, in.shadowCoord, shadowMap, shadowSampler);
}

static inline float ember_ggx(float ndh, float ndv, float ndl, float roughness) {
    float a = roughness * roughness;
    float a2 = a * a;
    float d = ndh * ndh * (a2 - 1.0) + 1.0;
    float D = a2 / (PI * d * d + 1e-5);
    float k = (roughness + 1.0);
    k = (k * k) / 8.0;
    float gv = ndv / (ndv * (1.0 - k) + k + 1e-5);
    float gl = ndl / (ndl * (1.0 - k) + k + 1e-5);
    return D * gv * gl;
}

fragment SceneOut ember_scene_fragment(SceneInOut in [[stage_in]],
                                     constant FrameUniforms &frame [[buffer(1)]],
                                     constant DrawUniforms &draw [[buffer(2)]],
                                     constant ReflectionUniforms &refl [[buffer(3)]],
                                     texture2d<float> albedoTex [[texture(0)]],
                                     texture2d<float> normalTex [[texture(1)]],
                                     texture2d<float> emissiveTex [[texture(2)]],
                                     depth2d<float> shadowMap [[texture(3)]],
                                     texture2d<float> ormTex [[texture(4)]],
                                     texture2d<float> aoTex [[texture(5)]],
                                     depth2d<float> nearShadowMap [[texture(6)]]) {
    constexpr sampler texSampler(address::repeat, filter::linear, mip_filter::linear, max_anisotropy(8));
    constexpr sampler shadowSampler(address::clamp_to_edge, filter::linear, compare_func::less_equal);

    // Photoreal textures: UVs can be tiled per material, and the packed ORM map supplies
    // ambient occlusion (r), roughness (g) and metalness (b) from the scanned material.
    float2 uv = in.uv * max(draw.extra.x, 0.001);
    float3 albedo = albedoTex.sample(texSampler, uv).rgb * draw.baseColor.rgb;
    albedo = max(ember_finite3(albedo, float3(0.0)), 0.0);
    float3 N = ember_safe_normalize(in.normal, float3(0.0, 1.0, 0.0));
    if (draw.pbr.y > 0.5) {
        float3 nm = normalTex.sample(texSampler, uv).xyz * 2.0 - 1.0;
        nm.xy *= max(draw.extra.y, 0.0);
        float3 T = ember_safe_normalize(in.tangent - N * dot(N, in.tangent) + 1e-5, float3(1.0, 0.0, 0.0));
        float3 B = cross(N, T);
        N = ember_safe_normalize(T * nm.x + B * nm.y + N * nm.z, N);
    }
    float ao = 1.0;
    float roughness = clamp(draw.pbr.z, 0.04, 1.0);
    float metallic = clamp(draw.pbr.w, 0.0, 1.0);
    // Screen-space neural AO computed from the previous frame's G-buffer (one frame lag).
    float ssao = aoTex.sample(texSampler, in.uv).r;
    ao *= mix(1.0, ssao, clamp(draw.extra.z > 0.0 ? 1.0 : 0.0, 0.0, 1.0));
    if (draw.extra.w > 0.5) {
        float3 orm = ormTex.sample(texSampler, uv).rgb;
        ao = min(ao, mix(1.0, orm.r, clamp(draw.extra.z, 0.0, 1.0)));
        roughness = clamp(draw.pbr.z * orm.g, 0.04, 1.0);
        metallic = clamp(draw.pbr.w + orm.b, 0.0, 1.0);
    }

    // Water surfaces (baseColor.a < 0.5) get animated ripples, a deep tint and a strong
    // Fresnel response so the reflection pass picks them up.
    bool isWater = draw.baseColor.a < 0.5;
    float wetness = clamp(frame.weather.x, 0.0, 1.0);
    float night = clamp(frame.weather.y, 0.0, 1.0);
    if (isWater) {
        float t = frame.cameraPos.w;
        float2 w = in.worldPos.xz;
        float3 ripple = float3(
            0.075 * sin(w.x * 0.55 + t * 1.35) + 0.045 * sin(w.y * 1.70 - t * 1.05) + 0.025 * sin((w.x + w.y) * 2.60 + t * 1.7),
            0.0,
            0.075 * sin(w.y * 0.65 + t * 1.20) + 0.045 * sin(w.x * 1.55 - t * 1.15) + 0.025 * sin((w.x - w.y) * 2.30 - t * 1.4));
        N = ember_safe_normalize(mix(N, ember_safe_normalize(float3(ripple.x, 1.0, ripple.z), float3(0.0, 1.0, 0.0)), 0.82), N);
        albedo = mix(albedo, float3(0.018, 0.065, 0.105), 0.72);
        roughness = clamp(0.07 + 0.05 * wetness, 0.03, 0.25);
        metallic = 0.28;
        ao = 1.0;
    } else {
        // Grime / surface wear layer: subtle world-space variation so repeated scans and flat
        // materials break up instead of looking identical everywhere.
        float grime = ember_fbm(in.worldPos.xz * 0.45 + in.worldPos.y * 0.61);
        albedo *= mix(0.86, 1.06, grime);
        // Wet weather: all surfaces darken and smooth, and puddles form on upward-facing ground.
        if (wetness > 0.001) {
            float puddle = smoothstep(0.52, 0.74, ember_fbm(in.worldPos.xz * 0.55 + 3.1)) * smoothstep(0.55, 0.92, N.y) * wetness;
            float damp = wetness * (0.32 + 0.4 * smoothstep(0.15, 0.7, N.y));
            albedo *= mix(1.0, 0.60, clamp(wetness * 0.7 + puddle * 0.3, 0.0, 1.0));
            roughness = mix(roughness, 0.10 + 0.16 * puddle, clamp(damp + puddle, 0.0, 0.88));
        }
    }

    float3 L = ember_safe_normalize(frame.sunDir.xyz, float3(0.0, 1.0, 0.0));
    float3 V = ember_safe_normalize(frame.cameraPos.xyz - in.worldPos, frame.cameraForward.xyz);
    // H = normalize(L + V) is undefined when the view ray is exactly opposite the light
    // (backlit silhouettes): L + V cancels to zero and normalize(0) poisons the whole pixel
    // with NaN. Fall back to N so ndh/vdh stay finite.
    float3 Hsum = L + V;
    float hlen2 = dot(Hsum, Hsum);
    float3 H = (hlen2 > 1e-8 && isfinite(hlen2)) ? Hsum * rsqrt(hlen2) : N;
    float ndl = clamp(dot(N, L), 0.0, 1.0);
    float ndv = clamp(dot(N, V), 0.001, 1.0);
    float ndh = clamp(dot(N, H), 0.0, 1.0);
    float vdh = clamp(dot(V, H), 0.0, 1.0);

    float shadow = ember_shadow_cascaded(in, N, L, shadowMap, nearShadowMap, shadowSampler);
    float3 sun = frame.sunColor.rgb * frame.sunDir.w;
    float3 ambient = mix(frame.groundColor.rgb, frame.skyColor.rgb, N.y * 0.5 + 0.5) * frame.skyColor.a;

    float3 F0 = mix(float3(0.04), albedo, metallic);
    float3 F = F0 + (1.0 - F0) * pow(max(1.0 - vdh, 0.0), 5.0);
    float spec = ember_ggx(ndh, ndv, max(ndl, 1e-4), roughness);
    float3 kD = (1.0 - F) * (1.0 - metallic);

    float3 direct = (kD * albedo / PI + F * spec * 0.25) * sun * ndl * shadow;
    // Clearcoat lobe for glossy painted / polished surfaces (low roughness + metallic paint).
    float clearcoat = clamp((0.42 - roughness) / 0.32, 0.0, 1.0) * clamp(metallic * 1.4, 0.0, 1.0);
    if (clearcoat > 0.001) {
        float ccSpec = ember_ggx(max(dot(N, H), 0.0), ndv, max(ndl, 1e-4), 0.055);
        float ccF = 0.04 + 0.96 * pow(max(1.0 - vdh, 0.0), 5.0);
        direct += float3(ccSpec * ccF) * sun * ndl * shadow * 0.20 * clearcoat;
    }
    // Simple hemispherical ambient: diffuse plus a roughness-based fake reflection.
    float3 R = reflect(-V, N);
    float fres = pow(max(1.0 - ndv, 0.0), 5.0);
    float3 env = mix(frame.groundColor.rgb, frame.skyColor.rgb * 1.35, clamp(R.y * 0.5 + 0.5, 0.0, 1.0));
    float envSun = pow(max(dot(R, L), 0.0), mix(160.0, 6.0, roughness));
    env += frame.sunColor.rgb * frame.sunDir.w * envSun * (1.0 - roughness * 0.7) * 0.22;
    float specWeight = (1.0 - roughness * 0.85) * (0.35 + 0.65 * fres);
    float3 Fv = F0 + (1.0 - F0) * fres;
    // Reflectivity weight handed to the reflection pass (alpha of the HDR colour target).
    float reflAmount = clamp(dot(Fv, float3(0.2126, 0.7152, 0.0722)) * specWeight, 0.0, 0.95);
    if (isWater) { reflAmount = clamp(0.35 + 0.6 * fres, 0.0, 0.95); }
    // Only a part of the environment reflection is added here; ember_ssr_fragment adds the
    // rest from the traced ray (or the same environment on a miss).
    float3 ambientSpec = env * F * specWeight * 0.30 * mix(1.0, ao, 0.6);
    float3 color = direct + kD * albedo * ambient * ao + ambientSpec;

    // Rim light from the sun to lift silhouettes.
    float rim = pow(max(1.0 - ndv, 0.0), 3.0) * (0.25 + 0.5 * shadow);
    color += frame.skyColor.rgb * rim * 0.12 * (1.0 - metallic);

    // Emissive surfaces (windows, signs, lamps, vehicle lights) come alive at night.
    float3 emissive = emissiveTex.sample(texSampler, uv).rgb * draw.emissive.rgb * draw.emissive.w;
    color += emissive * (1.0 + 1.5 * night);

    float dist = distance(frame.cameraPos.xyz, in.worldPos);
    float fd = frame.fogColor.w * dist;
    float fog = 1.0 - exp(-fd * fd);
    color = mix(color, frame.fogColor.rgb * 1.05, clamp(fog, 0.0, 0.85));

    float farPlane = max(refl.screen.z, 1.0);
    float viewZ = dot(in.worldPos - frame.cameraPos.xyz, frame.cameraForward.xyz);
    color = ember_finite3(color, float3(0.0));
    color = clamp(color, 0.0, 1024.0);
    float reflWeight = clamp(ember_finite(reflAmount, 0.0), 0.0, 0.95);
    SceneOut out;
    out.color = float4(color, reflWeight);
    out.gbuffer = float4(ember_oct_encode(N), clamp(ember_finite(roughness, 0.5), 0.04, 1.0), clamp(ember_finite(viewZ / farPlane, 1.0), 0.0, 1.0));
    return out;
}

// Custom G-buffer resolve for the MSAA scene pass. A standard multisample resolve averages the
// samples of every attachment; for the G-buffer that blends foreground and background depth and
// normals at every silhouette into geometry that lies on neither surface. Pick the nearest
// covered sample (smallest linear depth) instead, so SSR / SSAO / volumetrics see the front
// surface right up to the edge.
kernel void ember_resolve_gbuffer(texture2d_ms<float, access::read> src [[texture(0)]],
                                  texture2d<float, access::write> dst [[texture(1)]],
                                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    uint count = src.get_num_samples();
    float4 best = src.read(gid, 0);
    float bestDepth = ember_finite(best.a, 1.0);
    for (uint s = 1; s < count; s++) {
        float4 v = src.read(gid, s);
        float d = ember_finite(v.a, 1.0);
        if (d < bestDepth) {
            bestDepth = d;
            best = v;
        }
    }
    float3 n = ember_oct_decode(best.rg);
    dst.write(float4(ember_oct_encode(n),
                     clamp(ember_finite(best.b, 0.5), 0.0, 1.0),
                     clamp(bestDepth, 0.0, 1.0)), gid);
}

// ===== Shadow =====

vertex float4 ember_shadow_vertex(SceneVertex in [[stage_in]],
                                  constant FrameUniforms &frame [[buffer(1)]],
                                  constant DrawUniforms &draw [[buffer(2)]]) {
    return frame.lightViewProjection * draw.model * float4(in.position, 1.0);
}

// ===== Sky =====

struct SkyOut {
    float4 clip [[position]];
    float2 ndc;
};

vertex SkyOut ember_sky_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0);
    SkyOut out;
    out.clip = float4(p, 1.0, 1.0);
    out.ndc = p;
    return out;
}

static inline float ember_hash(float2 p) {
    return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
}

static inline float ember_noise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = ember_hash(i);
    float b = ember_hash(i + float2(1.0, 0.0));
    float c = ember_hash(i + float2(0.0, 1.0));
    float d = ember_hash(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static inline float ember_fbm(float2 p) {
    float v = 0.0;
    float amp = 0.5;
    for (int i = 0; i < 5; i++) {
        v += amp * ember_noise(p);
        p = p * 2.03 + float2(17.3, 9.1);
        amp *= 0.5;
    }
    return v;
}

fragment SceneOut ember_sky_fragment(SkyOut in [[stage_in]],
                                   constant FrameUniforms &frame [[buffer(1)]]) {
    float3 dir = ember_safe_normalize(frame.cameraForward.xyz
        + frame.cameraRight.xyz * (in.ndc.x * frame.cameraRight.w)
        + frame.cameraUp.xyz * (in.ndc.y * frame.cameraRight.w), float3(0.0, 0.0, 1.0));
    float3 L = ember_safe_normalize(frame.sunDir.xyz, float3(0.0, 1.0, 0.0));
    float up = clamp(dir.y, 0.0, 1.0);
    float night = clamp(frame.weather.y, 0.0, 1.0);
    float rain = clamp(frame.weather.z, 0.0, 1.0);
    float3 horizon = frame.fogColor.rgb * 1.15;
    float3 zenith = frame.skyColor.rgb * 1.55;
    float3 color = mix(horizon, zenith, pow(up, 0.48));
    // Horizon scattering: a warm / cool haze band where the view grazes the horizon.
    float haze = exp(-up * 9.0);
    color += frame.sunColor.rgb * frame.sunDir.w * haze * (0.045 + 0.035 * night);
    if (dir.y < 0.0) {
        color = mix(horizon, frame.groundColor.rgb, clamp(-dir.y * 3.0, 0.0, 1.0));
    }
    float s = max(dot(dir, L), 0.0);
    float3 sun = frame.sunColor.rgb * frame.sunDir.w;
    // Physically-inspired solar disc plus a two-lobe atmospheric glow.
    float disc = smoothstep(0.99965, 0.99987, s);
    color += sun * (disc * 26.0 + pow(s, 420.0) * 9.0 + pow(s, 28.0) * 0.42 + pow(s, 5.0) * 0.14);
    // Layered clouds drifting with time (cameraPos.w); storm clouds are thicker and darker.
    if (dir.y > 0.015) {
        float t = frame.cameraPos.w;
        float2 uv = dir.xz / (dir.y + 0.16);
        float c1 = ember_fbm(uv * 0.85 + float2(t * 0.012, t * 0.005));
        float c2 = ember_fbm(uv * 2.1 - float2(t * 0.020, 0.0));
        float cover = mix(0.48, 0.30, rain);
        float cloud = smoothstep(cover, cover + 0.34, c1 * 0.72 + c2 * 0.28);
        cloud *= smoothstep(0.015, 0.20, dir.y);
        float3 dayLit = mix(float3(0.42, 0.44, 0.52), float3(1.15, 0.86, 0.66), pow(s, 3.0) * 0.75 + 0.25);
        float3 nightLit = float3(0.055, 0.07, 0.11);
        float3 lit = mix(dayLit, nightLit, night);
        if (rain > 0.01) { lit = mix(lit, lit * 0.58, rain); }
        lit += sun * pow(s, 8.0) * 0.35;
        float shade = 1.0 - 0.35 * smoothstep(0.55, 0.95, c2);
        color = mix(color, lit * shade, cloud * 0.82);
    }
    // Stars: always a few high up, bright and plentiful at night.
    if (dir.y > 0.20) {
        float2 sp = dir.xz / (dir.y + 3.2) * 190.0;
        float st = ember_hash(floor(sp));
        float tw = 0.5 + 0.5 * sin(frame.cameraPos.w * 3.0 + st * 40.0);
        float starMask = smoothstep(0.35, 0.8, dir.y) * smoothstep(0.18, 0.85, night) * (1.0 - rain * 0.8);
        color += float3(0.9, 0.92, 1.0) * step(0.9965, st) * tw * starMask * 1.35;
    }
    SceneOut out;
    out.color = float4(clamp(ember_finite3(max(color, 0.0), float3(0.0)), 0.0, 1024.0), 0.0); // no reflectivity: the sky is not a reflector
    out.gbuffer = float4(0.5, 0.5, 0.0, 1.0);            // normal +Z, roughness 0, depth = far plane
    return out;
}

// ===== Post-processing =====

struct PostOut {
    float4 clip [[position]];
    float2 uv;
};

vertex PostOut ember_post_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0);
    PostOut out;
    out.clip = float4(p, 0.0, 1.0);
    out.uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
    return out;
}

// Full-screen sample copy used by the frame-generation pipeline: captures the resolved frame
// into a small CVPixelBuffer for RIFE and presents the interpolated frame into the drawable.
fragment float4 ember_frame_copy_fragment(PostOut in [[stage_in]],
                                          texture2d<float> srcTex [[texture(0)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    return float4(srcTex.sample(s, in.uv).rgb, 1.0);
}

// Super-resolution presentation: samples `src` (the model's 2x output, or the low-resolution
// internal frame before the first model result) inside `region` = (u0, v0, widthUV, heightUV)
// and stretches it over the whole drawable. The region crops the model's 16:9 frame to the
// drawable aspect.
fragment float4 ember_neural_sr_present_fragment(PostOut in [[stage_in]],
                                                 texture2d<float> src [[texture(0)]],
                                                 constant float4 &region [[buffer(0)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 uv = region.xy + clamp(in.uv, 0.0, 1.0) * region.zw;
    return float4(src.sample(s, uv).rgb, 1.0);
}

fragment float4 ember_bloom_bright(PostOut in [[stage_in]],
                                   constant PostUniforms &post [[buffer(1)]],
                                   texture2d<float> sceneTex [[texture(0)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float3 c = sceneTex.sample(s, in.uv).rgb;
    // Sanitize before the firefly clamp: min(NaN, 24.0) returns 24.0 on the GPU, which turns a
    // single NaN pixel into a pure-white bloom seed.
    c = clamp(ember_finite3(c, float3(0.0)), 0.0, 64.0);
    float brightness = max(c.r, max(c.g, c.b));
    float threshold = post.params2.x;
    float knee = max(post.params2.y, 1e-4);
    float w = clamp((brightness - threshold + knee) / (2.0 * knee), 0.0, 1.0);
    w = w * w;
    float3 outColor = c * w;
    // Soft clamp of fireflies.
    outColor = min(outColor, float3(24.0));
    return float4(outColor, 1.0);
}

fragment float4 ember_bloom_blur(PostOut in [[stage_in]],
                                 constant PostUniforms &post [[buffer(1)]],
                                 texture2d<float> srcTex [[texture(0)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 dir = post.params.zw;
    float3 sum = srcTex.sample(s, in.uv).rgb * 0.227027;
    float2 o1 = dir * 1.6;
    float2 o2 = dir * 3.2;
    float2 o3 = dir * 4.8;
    float2 o4 = dir * 6.4;
    sum += (srcTex.sample(s, in.uv + o1).rgb + srcTex.sample(s, in.uv - o1).rgb) * 0.1945946;
    sum += (srcTex.sample(s, in.uv + o2).rgb + srcTex.sample(s, in.uv - o2).rgb) * 0.1216216;
    sum += (srcTex.sample(s, in.uv + o3).rgb + srcTex.sample(s, in.uv - o3).rgb) * 0.054054;
    sum += (srcTex.sample(s, in.uv + o4).rgb + srcTex.sample(s, in.uv - o4).rgb) * 0.016216;
    return float4(sum, 1.0);
}

// ===== Ray-traced reflections =====

// One reflection ray per pixel (at half resolution) marched in world space against the linear
// view depth in the G-buffer (alpha), coloured from the resolved HDR scene. Rays that miss or
// leave the screen fall back to the same sky / ground environment the scene shader uses.
// The output is the reflection contribution only (already weighted and fogged); the composite
// pass adds it to the scene colour. EmberCore/Reflections.swift mirrors this march for tests.
fragment float4 ember_ssr_fragment(PostOut in [[stage_in]],
                                   constant FrameUniforms &frame [[buffer(1)]],
                                   constant ReflectionUniforms &refl [[buffer(2)]],
                                   texture2d<float> sceneTex [[texture(0)]],
                                   texture2d<float> gbufferTex [[texture(1)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    // Depth and normals are geometry data: nearest filtering keeps silhouette texels from
    // mixing foreground and background depth/normal values.
    constexpr sampler gbufSampler(address::clamp_to_edge, filter::nearest);
    float4 scene = sceneTex.sample(s, in.uv);
    float weight = ember_finite(scene.a, 0.0);
    float4 gb = gbufferTex.sample(gbufSampler, in.uv);
    float farPlane = max(refl.screen.z, 1.0);
    float depth = clamp(ember_finite(gb.a, 1.0), 0.0, 1.0);
    if (weight < 0.015 || depth > 0.999) { return float4(0.0, 0.0, 0.0, 1.0); }

    float3 eye = frame.cameraPos.xyz;
    float3 fwd = ember_safe_normalize(frame.cameraForward.xyz, float3(0.0, 0.0, 1.0));
    float3 right = ember_safe_normalize(frame.cameraRight.xyz, float3(1.0, 0.0, 0.0));
    float3 up = ember_safe_normalize(frame.cameraUp.xyz, float3(0.0, 1.0, 0.0));
    float2 ndc = float2(in.uv.x * 2.0 - 1.0, 1.0 - in.uv.y * 2.0);
    float3 dir = fwd + right * (ndc.x * frame.cameraForward.w) + up * (ndc.y * frame.cameraRight.w);
    float viewZ = depth * farPlane;
    float3 worldPos = eye + dir * viewZ;
    float3 N = ember_oct_decode(gb.rg);
    float roughness = clamp(ember_finite(gb.b, 0.5), 0.04, 1.0);
    float3 V = ember_safe_normalize(eye - worldPos, -fwd);
    // Faces are drawn double-sided: flip a normal that points away from the viewer so the
    // reflection stays on the visible side of the surface.
    if (dot(N, V) < 0.0) { N = -N; }
    float3 R = ember_safe_normalize(reflect(-V, N), N);

    // Interleaved gradient noise jitters the first step so the march does not band.
    float2 pix = in.uv * refl.screen.xy;
    float jitter = fract(52.9829189 * fract(dot(pix, float2(0.06711056, 0.00583715))));
    // Offset the origin toward the eye (in front of the depth buffer) as well as along the
    // facing normal: at a silhouette the normal is nearly parallel to the surface, so a
    // normal-only offset can leave the origin on or behind the depth it is tested against.
    float eps = 0.015 + viewZ * 0.0012;
    float3 origin = worldPos + V * eps + N * (eps * 0.25);
    float dirViewZ = dot(R, fwd);
    float originViewZ = dot(origin - eye, fwd);
    float maxDistance = refl.params.y;
    float thicknessBase = refl.params.z;
    float thicknessScale = refl.params.w;
    int maxSteps = int(max(refl.screen.w, 1.0));
    float t = 0.10 * (0.5 + jitter);
    float tPrev = 0.0;
    float prevDelta = -1.0;
    bool hasPrev = false;
    bool hit = false;
    float hitMix = 0.0;
    float3 hitColor = float3(0.0);
    for (int i = 0; i < maxSteps; i++) {
        if (t > maxDistance) { break; }
        float3 pos = origin + R * t;
        float rayZ = originViewZ + dirViewZ * t;
        if (rayZ <= 0.05) { break; }
        float4 clip = frame.viewProjection * float4(pos, 1.0);
        if (clip.w <= 0.001) { break; }
        float2 ndcS = clip.xy / clip.w;
        float2 uvS = float2(ndcS.x * 0.5 + 0.5, 0.5 - ndcS.y * 0.5);
        if (uvS.x < 0.0 || uvS.x > 1.0 || uvS.y < 0.0 || uvS.y > 1.0) { break; }
        float4 gbs = gbufferTex.sample(gbufSampler, uvS);
        float delta = rayZ - ember_finite(gbs.a, 1.0) * farPlane;
        float thickness = thicknessBase + thicknessScale * rayZ;
        // A hit is a crossing: the ray was in front of the scene at the previous step and is
        // behind it now (within the thickness), on a front face. The first step only records
        // the starting side, so a grazing pixel cannot register a self-hit at the origin.
        if (hasPrev && delta > 0.0 && delta <= thickness && prevDelta <= 0.0) {
            float3 hitN = ember_oct_decode(gbs.rg);
            // Front faces only: a surface facing away from the ray cannot reflect it.
            if (dot(hitN, R) < 0.0) {
                // Bisect between the previous step and this one for a clean hit point.
                float a = tPrev;
                float b = t;
                for (int k = 0; k < 4; k++) {
                    float m = 0.5 * (a + b);
                    float3 pm = origin + R * m;
                    float4 cm = frame.viewProjection * float4(pm, 1.0);
                    if (cm.w <= 0.001) { break; }
                    float2 uvM = float2(cm.x / cm.w * 0.5 + 0.5, 0.5 - cm.y / cm.w * 0.5);
                    float zM = originViewZ + dirViewZ * m;
                    float dM = zM - ember_finite(gbufferTex.sample(gbufSampler, uvM).a, 1.0) * farPlane;
                    if (dM > 0.0) { b = m; } else { a = m; }
                }
                float3 hp = origin + R * b;
                float4 hc = frame.viewProjection * float4(hp, 1.0);
                if (hc.w > 0.001) {
                    float2 hitUV = float2(hc.x / hc.w * 0.5 + 0.5, 0.5 - hc.y / hc.w * 0.5);
                    hitUV = clamp(hitUV, 0.0, 1.0);
                    float2 edge = smoothstep(float2(0.0), float2(0.06), hitUV) * smoothstep(float2(0.0), float2(0.06), 1.0 - hitUV);
                    float distFade = 1.0 - smoothstep(maxDistance * 0.65, maxDistance, b);
                    hitMix = clamp(edge.x * edge.y, 0.0, 1.0) * distFade;
                    hitColor = clamp(ember_finite3(sceneTex.sample(s, hitUV).rgb, float3(0.0)), 0.0, 1024.0);
                    hit = true;
                }
                break;
            }
        }
        prevDelta = delta;
        tPrev = t;
        hasPrev = true;
        t += max(0.06, 0.08 + t * 0.16);
    }

    // Environment fallback: the sky / ground gradient plus a sun highlight on the reflection ray.
    float3 env = mix(frame.groundColor.rgb, frame.skyColor.rgb * 1.35, clamp(R.y * 0.5 + 0.5, 0.0, 1.0));
    float3 L = ember_safe_normalize(frame.sunDir.xyz, float3(0.0, 1.0, 0.0));
    float sdot = max(dot(R, L), 0.0);
    env += frame.sunColor.rgb * frame.sunDir.w * pow(sdot, mix(180.0, 6.0, roughness)) * (1.0 - roughness * 0.7);
    float3 reflColor = env;
    if (hit) { reflColor = mix(env, hitColor, hitMix); }
    // Same fog as the scene pass, applied to the reflection itself (the base colour is already fogged).
    float fd = frame.fogColor.w * viewZ;
    float fog = clamp(1.0 - exp(-fd * fd), 0.0, 0.85);
    reflColor *= (1.0 - fog * 0.85);
    float3 outColor = max(reflColor * weight * refl.params.x, 0.0);
    return float4(clamp(ember_finite3(outColor, float3(0.0)), 0.0, 1024.0), 1.0);
}

// ===== Volumetric lighting =====

// Light scattered towards the camera by haze and fog along the view ray, lit by the sun.
// A half-resolution pass marches 32 steps from the eye to the scene depth (clamped to the
// maximum distance) and samples the sun shadow map at every step: air in shadow (behind a
// building, in a car's shadow) scatters nothing, so the lit parts of the air form visible
// light shafts. Height falloff makes the haze denser near the street. Each step scatters
// the fraction of light removed from the ray (1 - stepT), so the march conserves energy.
// EmberCore/Volumetrics.swift mirrors this march for tests.
static inline float ember_hg_phase(float cosTheta, float g) {
    float g2 = g * g;
    float denom = max(1.0 + g2 - 2.0 * g * clamp(cosTheta, -1.0, 1.0), 1e-4);
    return (1.0 - g2) / (4.0 * PI * denom * sqrt(denom));
}

// Sun visibility at a world point: one shadow-map compare tap. Outside the shadow box the
// point counts as lit.
static inline float ember_sun_visibility(float3 worldPos,
                                         constant FrameUniforms &frame,
                                         depth2d<float> shadowMap,
                                         sampler shadowSampler) {
    float4 sc = frame.lightViewProjection * float4(worldPos, 1.0);
    float2 suv = float2(sc.x * 0.5 + 0.5, 0.5 - sc.y * 0.5);
    if (suv.x <= 0.0 || suv.x >= 1.0 || suv.y <= 0.0 || suv.y >= 1.0) { return 1.0; }
    if (sc.z <= 0.0 || sc.z >= 1.0) { return 1.0; }
    return shadowMap.sample_compare(shadowSampler, suv, sc.z - 0.0015);
}

fragment float4 ember_volumetric_fragment(PostOut in [[stage_in]],
                                          constant FrameUniforms &frame [[buffer(1)]],
                                          constant VolumetricUniforms &vol [[buffer(2)]],
                                          texture2d<float> gbufferTex [[texture(0)]],
                                          depth2d<float> shadowMap [[texture(1)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    constexpr sampler gbufSampler(address::clamp_to_edge, filter::nearest);
    constexpr sampler shadowSampler(address::clamp_to_edge, filter::linear, compare_func::less_equal);
    float farPlane = max(vol.phase.z, 1.0);
    float3 eye = frame.cameraPos.xyz;
    float3 fwd = ember_safe_normalize(frame.cameraForward.xyz, float3(0.0, 0.0, 1.0));
    float3 right = ember_safe_normalize(frame.cameraRight.xyz, float3(1.0, 0.0, 0.0));
    float3 up = ember_safe_normalize(frame.cameraUp.xyz, float3(0.0, 1.0, 0.0));
    float2 ndc = float2(in.uv.x * 2.0 - 1.0, 1.0 - in.uv.y * 2.0);
    float3 dir = fwd + right * (ndc.x * frame.cameraForward.w) + up * (ndc.y * frame.cameraRight.w);

    // The G-buffer alpha holds linear view depth / far plane; sky pixels hold the far plane.
    float depth = clamp(ember_finite(gbufferTex.sample(gbufSampler, in.uv).a, 1.0), 0.0, 1.0);
    float maxDistance = vol.params.y;
    float tMax = min(depth * farPlane, maxDistance);
    if (tMax <= 0.01) { return float4(0.0, 0.0, 0.0, 1.0); }

    int steps = int(max(vol.phase.y, 1.0));
    float dt = tMax / float(steps);
    float rayLen = length(dir);
    float3 rd = dir / max(rayLen, 1e-6);
    float3 L = ember_safe_normalize(frame.sunDir.xyz, float3(0.0, 1.0, 0.0));
    float phase = ember_hg_phase(dot(rd, L), vol.phase.x);
    float3 sun = frame.sunColor.rgb * frame.sunDir.w;
    float intensity = vol.params.x;
    float densityAtGround = max(vol.params.z, 0.0);
    float heightFalloff = vol.params.w;

    // Interleaved gradient noise offsets the first step so the march does not band.
    float2 pix = in.uv * vol.screen.xy;
    float jitter = fract(52.9829189 * fract(dot(pix, float2(0.06711056, 0.00583715))));

    float3 scatter = float3(0.0);
    float transmittance = 1.0;
    for (int i = 0; i < steps; i++) {
        float t = (float(i) + jitter) * dt;
        float3 pos = eye + dir * t;
        float sigma = densityAtGround * exp(-heightFalloff * max(pos.y, 0.0));
        float ds = dt * rayLen;
        float stepT = exp(-sigma * ds);
        float vis = ember_sun_visibility(pos, frame, shadowMap, shadowSampler);
        scatter += sun * (transmittance * (1.0 - stepT) * vis * phase);
        transmittance *= stepT;
        if (transmittance < 0.01) { break; }
    }
    return float4(clamp(ember_finite3(max(scatter * intensity, 0.0), float3(0.0)), 0.0, 1024.0), 1.0);
}

// Half-resolution screen-space ambient occlusion (GTAO-style horizon sampling from the
// G-buffer depth + octahedral normals). Returns AO in red (1 = unoccluded); the composite pass
// applies it to the scene before bloom / tonemapping.
fragment float4 ember_ssao_fragment(PostOut in [[stage_in]],
                                    constant FrameUniforms &frame [[buffer(1)]],
                                    constant ReflectionUniforms &ao [[buffer(2)]],
                                    texture2d<float> gbufferTex [[texture(0)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    constexpr sampler gbufSampler(address::clamp_to_edge, filter::nearest);
    float4 gb = gbufferTex.sample(gbufSampler, in.uv);
    float gbDepth = clamp(ember_finite(gb.a, 1.0), 0.0, 1.0);
    if (gbDepth >= 0.999) { return float4(1.0, 1.0, 1.0, 1.0); }
    float farPlane = max(ao.screen.z, 1.0);
    float viewZ = gbDepth * farPlane;
    float3 eye = frame.cameraPos.xyz;
    float3 fwd = ember_safe_normalize(frame.cameraForward.xyz, float3(0.0, 0.0, 1.0));
    float3 right = ember_safe_normalize(frame.cameraRight.xyz, float3(1.0, 0.0, 0.0));
    float3 up = ember_safe_normalize(frame.cameraUp.xyz, float3(0.0, 1.0, 0.0));
    float tanX = frame.cameraForward.w, tanY = frame.cameraRight.w;
    float2 ndc = float2(in.uv.x * 2.0 - 1.0, 1.0 - in.uv.y * 2.0);
    float3 dir = fwd + right * (ndc.x * tanX) + up * (ndc.y * tanY);
    float3 P = eye + dir * viewZ;
    float3 N = ember_oct_decode(gb.rg);
    float radius = max(ao.params.x, 0.05);
    float2 size = float2(max(ao.screen.x, 1.0), max(ao.screen.y, 1.0));
    float2 texel = 1.0 / size;
    float radiusPx = clamp(radius * size.y / max(viewZ, 0.25) * 0.5, 2.0, size.y * 0.08);
    float noise = fract(52.9829189 * fract(dot(in.uv * size, float2(0.06711056, 0.00583715))));
    float occ = 0.0;
    const int dirs = 8;
    const int steps = 4;
    for (int i = 0; i < dirs; i++) {
        float a = (float(i) + noise) * (2.0 * PI / float(dirs));
        float2 rd = float2(cos(a), sin(a));
        for (int k = 1; k <= steps; k++) {
            float t = float(k) / float(steps);
            float2 uv2 = in.uv + rd * (radiusPx * t) * texel;
            if (uv2.x <= 0.0 || uv2.y <= 0.0 || uv2.x >= 1.0 || uv2.y >= 1.0) { continue; }
            float4 g2 = gbufferTex.sample(gbufSampler, uv2);
            float g2Depth = clamp(ember_finite(g2.a, 1.0), 0.0, 1.0);
            if (g2Depth >= 0.999) { continue; }
            float z2 = g2Depth * farPlane;
            if (z2 >= viewZ - 0.02) { continue; }
            float2 ndc2 = float2(uv2.x * 2.0 - 1.0, 1.0 - uv2.y * 2.0);
            float3 dir2 = fwd + right * (ndc2.x * tanX) + up * (ndc2.y * tanY);
            float3 P2 = eye + dir2 * z2;
            float3 v = P2 - P;
            float d = length(v);
            if (d < 0.03 || d > radius) { continue; }
            float nd = dot(N, v / d);
            float falloff = 1.0 - smoothstep(radius * 0.45, radius, d);
            occ += max(nd - 0.08, 0.0) * falloff * (1.0 - 0.55 * t);
        }
    }
    occ /= float(dirs);
    float strength = clamp(ao.params.z, 0.0, 2.0);
    float aoValue = clamp(1.0 - occ * strength * 0.85, 0.0, 1.0);
    return float4(aoValue, aoValue, aoValue, 1.0);
}

static inline float3 ember_aces(float3 x) {
    x = clamp(ember_finite3(x, float3(0.0)), 0.0, 1024.0);
    const float a = 2.51, b = 0.03, c = 2.43, d = 0.59, e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
}

static inline float3 ember_beauty(texture2d<float> sceneTex, texture2d<float> reflTex,
                                  texture2d<float> volTex, sampler s, float2 uv) {
    float3 c = sceneTex.sample(s, uv).rgb + reflTex.sample(s, uv).rgb + volTex.sample(s, uv).rgb;
    return clamp(ember_finite3(c, float3(0.0)), 0.0, 1024.0);
}

fragment float4 ember_bloom_composite(PostOut in [[stage_in]],
                                      constant PostUniforms &post [[buffer(1)]],
                                      constant FrameUniforms &frame [[buffer(2)]],
                                      texture2d<float> sceneTex [[texture(0)]],
                                      texture2d<float> bloomTex [[texture(1)]],
                                      texture2d<float> reflTex [[texture(2)]],
                                      texture2d<float> volTex [[texture(3)]],
                                      texture2d<float> aoTex [[texture(4)]],
                                      texture2d<float> gbufferTex [[texture(5)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    constexpr sampler gbufSampler(address::clamp_to_edge, filter::nearest);
    float2 sizePx = max(float2(sceneTex.get_width(), sceneTex.get_height()), float2(1.0));
    float2 texel = 1.0 / sizePx;
    float4 gb = gbufferTex.sample(gbufSampler, in.uv);
    float gbDepth = clamp(ember_finite(gb.a, 1.0), 0.0, 1.0);
    float viewZ = gbDepth * 3500.0;

    // Depth of field: the far background and very close foreground soften around the focus
    // distance while the subject stays sharp.
    float focus = max(post.params3.x, 0.5);
    float dofAmt = clamp(post.params3.y, 0.0, 1.0);
    float farCoc = smoothstep(focus * 1.6, max(focus * 5.0, focus + 12.0), viewZ);
    float nearCoc = 1.0 - smoothstep(focus * 0.35, focus * 0.9, viewZ);
    float coc = clamp(max(farCoc, nearCoc * 0.6) * dofAmt, 0.0, 1.0);
    if (gbDepth >= 0.999) { coc = 0.0; }
    float3 scene = ember_beauty(sceneTex, reflTex, volTex, s, in.uv);
    if (coc > 0.01) {
        float2 r = texel * (0.7 + 3.6 * coc);
        float3 sum = scene * 0.28;
        sum += ember_beauty(sceneTex, reflTex, volTex, s, clamp(in.uv + float2( r.x, 0.0), 0.0, 1.0)) * 0.09;
        sum += ember_beauty(sceneTex, reflTex, volTex, s, clamp(in.uv + float2(-r.x, 0.0), 0.0, 1.0)) * 0.09;
        sum += ember_beauty(sceneTex, reflTex, volTex, s, clamp(in.uv + float2(0.0,  r.y), 0.0, 1.0)) * 0.09;
        sum += ember_beauty(sceneTex, reflTex, volTex, s, clamp(in.uv + float2(0.0, -r.y), 0.0, 1.0)) * 0.09;
        sum += ember_beauty(sceneTex, reflTex, volTex, s, clamp(in.uv + float2( r.x,  r.y) * 0.7, 0.0, 1.0)) * 0.09;
        sum += ember_beauty(sceneTex, reflTex, volTex, s, clamp(in.uv + float2(-r.x,  r.y) * 0.7, 0.0, 1.0)) * 0.09;
        sum += ember_beauty(sceneTex, reflTex, volTex, s, clamp(in.uv + float2( r.x, -r.y) * 0.7, 0.0, 1.0)) * 0.09;
        sum += ember_beauty(sceneTex, reflTex, volTex, s, clamp(in.uv + float2(-r.x, -r.y) * 0.7, 0.0, 1.0)) * 0.09;
        scene = sum;
    }
    // Camera motion blur: a light radial smear when the camera is moving or turning.
    float motion = clamp(post.params3.z, 0.0, 1.0);
    if (motion > 0.01) {
        float2 axis = in.uv - 0.5;
        float3 sum = scene;
        for (int i = 1; i <= 4; i++) {
            float2 o = clamp(in.uv - axis * (float(i) * 0.007 * motion), 0.0, 1.0);
            sum += ember_beauty(sceneTex, reflTex, volTex, s, o);
        }
        scene = sum / 5.0;
    }
    // Screen-space AO deepens contact areas between the world, vehicles and characters.
    float aoSample = aoTex.sample(s, in.uv).r;
    scene *= mix(1.0, aoSample, 0.58);

    float3 bloom = bloomTex.sample(s, in.uv).rgb;
    float3 color = scene + bloom * post.params.y;

    // Rain: thin drifting screen-space streaks during wet weather.
    float rain = clamp(frame.weather.z, 0.0, 1.0);
    if (rain > 0.01) {
        float t = frame.cameraPos.w;
        float2 ruv = float2(in.uv.x * 90.0 + in.uv.y * 14.0, in.uv.y * 11.0 + t * 4.5);
        float2 cell = floor(ruv);
        float2 f = fract(ruv);
        float streak = step(0.84, ember_hash(cell)) * smoothstep(0.55, 0.95, f.y) * (1.0 - smoothstep(0.0, 0.09, abs(f.x - 0.5)));
        color += float3(0.55, 0.68, 0.82) * streak * 0.42 * rain;
    }

    // Sun glare and lens ghosts, only when the sun/moon is on screen and not behind geometry.
    float3 L = ember_safe_normalize(frame.sunDir.xyz, float3(0.0, 1.0, 0.0));
    float3 fwd = ember_safe_normalize(frame.cameraForward.xyz, float3(0.0, 0.0, 1.0));
    float3 right = ember_safe_normalize(frame.cameraRight.xyz, float3(1.0, 0.0, 0.0));
    float3 up = ember_safe_normalize(frame.cameraUp.xyz, float3(0.0, 1.0, 0.0));
    float fdot = dot(L, fwd);
    if (fdot > 0.02) {
        float lx = dot(L, right) / fdot / max(frame.cameraForward.w, 1e-4);
        float ly = dot(L, up) / fdot / max(frame.cameraRight.w, 1e-4);
        float2 sunUv = float2(lx * 0.5 + 0.5, 0.5 - ly * 0.5);
        float onScreen = smoothstep(0.0, 0.06, sunUv.x) * smoothstep(0.0, 0.06, 1.0 - sunUv.x) *
                         smoothstep(0.0, 0.06, sunUv.y) * smoothstep(0.0, 0.06, 1.0 - sunUv.y);
        float skyVis = step(0.995, clamp(ember_finite(gbufferTex.sample(gbufSampler, clamp(sunUv, 0.001, 0.999)).a, 1.0), 0.0, 1.0));
        float flare = onScreen * skyVis * smoothstep(0.1, 0.85, fdot) * (1.0 - rain * 0.7);
        float3 sunC = frame.sunColor.rgb * frame.sunDir.w;
        float dist = length(in.uv - sunUv);
        color += sunC * exp(-dist * 5.5) * 0.055 * flare;
        for (int i = 1; i <= 3; i++) {
            float2 gpos = 0.5 + (0.5 - sunUv) * (float(i) * 0.55 + 0.35);
            float gd = length((in.uv - gpos) * float2(post.params2.z, 1.0));
            float3 tint = (i == 1) ? float3(1.0, 0.72, 0.45) : ((i == 2) ? float3(0.5, 0.8, 1.0) : float3(0.85, 0.6, 1.0));
            color += tint * (1.0 - smoothstep(0.0, 0.055, gd)) * 0.011 * flare * sunC;
        }
    }

    color *= post.params.x;
    // Vignette.
    float2 q = in.uv - 0.5;
    q.x *= post.params2.z * 0.75 + 0.25;
    float vig = 1.0 - post.params2.w * smoothstep(0.25, 0.95, length(q) * 1.35);
    color *= vig;
    color = ember_aces(color);
    // Filmic grade: gentle contrast and saturation, cool shadows and warm highlights.
    float luma = dot(color, float3(0.2126, 0.7152, 0.0722));
    color = mix(float3(luma), color, 1.10);
    color = (color - 0.5) * 1.06 + 0.5;
    color += float3(-0.012, 0.0, 0.018) * (1.0 - smoothstep(0.0, 0.5, luma));
    color += float3(0.014, 0.006, -0.012) * smoothstep(0.45, 1.0, luma);
    color = clamp(color, 0.0, 1.0);
    // Fine film grain.
    float grain = (ember_hash(floor(in.uv * float2(1920.0, 1080.0)) + floor(frame.cameraPos.w * 24.0)) - 0.5) * post.params3.w;
    color = clamp(color + grain, 0.0, 1.0);
    return float4(ember_finite3(color, float3(0.0)), 1.0);
}

// ===== Neural graphics passes =====

// Motion-vector estimator: reconstructs the screen-space motion of each internal-resolution
// pixel from its depth and the previous frame's view-projection. Output: rg16Float in input
// pixels, current position to previous position (top-left origin). Used by the MetalFX
// temporal scaler and the frame interpolator.
struct MotionUniforms {
    float4x4 invCurrentViewProjection;   // inverse of the current frame's view-projection
    float4x4 prevViewProjection;         // previous frame's view-projection
    float4 scissor;                      // xy = internal size, z = valid, w = 0
};

static inline float3 ember_world_from_clip(float4x4 invVP, float2 ndc, float depth) {
    float4 w = invVP * float4(ndc, depth, 1.0);
    return w.xyz / max(w.w, 1e-6);
}

kernel void ember_neural_motion(texture2d<float, access::read> depthTex [[texture(0)]],
                                texture2d<float, access::write> motionTex [[texture(1)]],
                                constant MotionUniforms &m [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= depthTex.get_width() || gid.y >= depthTex.get_height()) { return; }
    float depth = depthTex.read(gid).r;
    float2 size = float2(depthTex.get_width(), depthTex.get_height());
    float2 uv = (float2(gid) + 0.5) / size;
    float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
    float3 world = ember_world_from_clip(m.invCurrentViewProjection, ndc, depth);
    float4 prevClip = m.prevViewProjection * float4(world, 1.0);
    if (prevClip.w <= 1e-4) {
        motionTex.write(float4(0.0, 0.0, 0.0, 0.0), gid);
        return;
    }
    float2 prevNdc = prevClip.xy / prevClip.w;
    float2 prevUv = float2(prevNdc.x * 0.5 + 0.5, 0.5 - prevNdc.y * 0.5);
    // Motion of the pixel from the previous frame to the current frame, in pixels.
    float2 motionPx = (uv - prevUv) * size;
    float valid = (prevUv.x >= 0.0 && prevUv.x <= 1.0 && prevUv.y >= 0.0 && prevUv.y <= 1.0) ? 1.0 : 0.0;
    float len = length(motionPx);
    if (len > size.x * 0.5) { valid = 0.0; motionPx = float2(0.0); }
    // The rg16Float texture takes a float4 write; b and a are ignored.
    motionTex.write(float4(motionPx, 0.0, valid), gid);
}

// Neural detail reconstruction: contrast-adaptive sharpening (edge-stopping luma sharpen with
// a 3x3 Laplacian and coring on noise). `amount` 0...1 comes from the quality preset.
kernel void ember_neural_detail(texture2d<float, access::sample> src [[texture(0)]],
                                texture2d<float, access::write> dst [[texture(1)]],
                                constant float4 &params [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 texel = 1.0 / float2(dst.get_width(), dst.get_height());
    float2 uv = (float2(gid) + 0.5) * texel;
    float3 c = src.sample(s, uv).rgb;
    float amount = params.x;
    if (amount <= 0.001) { dst.write(float4(c, 1.0), gid); return; }
    float3 n = src.sample(s, uv + float2(0.0, -texel.y)).rgb;
    float3 so = src.sample(s, uv + float2(0.0, texel.y)).rgb;
    float3 w = src.sample(s, uv + float2(-texel.x, 0.0)).rgb;
    float3 e = src.sample(s, uv + float2(texel.x, 0.0)).rgb;
    float3 laplacian = (n + so + w + e) - 4.0 * c;
    // Coring: ignore detail below a small threshold so noise is not amplified.
    float edge = abs(dot(laplacian, float3(0.2126, 0.7152, 0.0722)));
    float core = smoothstep(0.004, 0.03, edge);
    // Limit sharpening so large edges cannot overshoot (clamp to local min/max).
    float3 mn = min(min(n, so), min(w, e));
    float3 mx = max(max(n, so), max(w, e));
    float3 outC = c - laplacian * (0.5 * amount) * core;
    outC = clamp(outC, min(mn, c), max(mx, c));
    // A little lift of local contrast around the mid tones for perceived detail.
    float detail = dot(outC - c, float3(0.2126, 0.7152, 0.0722));
    outC += detail * 0.35 * amount;
    dst.write(float4(max(outC, 0.0), 1.0), gid);
}

// Motion-aware temporal + bilateral denoiser. The input is the composited image in 0..1
// (the caller converts from HDR before this pass and back after). Static pixels average with
// the history (reduced weight where motion or edge energy is high); a 5-tap bilateral with
// range sigma 0.045 does the spatial part.
kernel void ember_neural_denoise(texture2d<float, access::sample> src [[texture(0)]],
                                 texture2d<float, access::sample> hist [[texture(1)]],
                                 texture2d<float, access::write> dst [[texture(2)]],
                                 texture2d<float, access::read> motion [[texture(3)]],
                                 constant float4 &params [[buffer(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    constexpr sampler s(address::clamp_to_edge, filter::nearest);
    float2 texel = 1.0 / float2(dst.get_width(), dst.get_height());
    float2 uv = (float2(gid) + 0.5) * texel;
    float3 c = src.sample(s, uv).rgb;
    float strength = clamp(params.x, 0.0, 1.0);
    if (strength <= 0.001) { dst.write(float4(c, 1.0), gid); return; }
    // Spatial bilateral: 4 neighbours, range weight exp(-d2 / 2 sigma^2)
    float sigma = 0.06;
    float3 sum = c; float wsum = 1.0;
    for (int i = 0; i < 4; i++) {
        float2 off = float2(i == 0 ? -1.0 : (i == 1 ? 1.0 : 0.0), i == 2 ? -1.0 : (i == 3 ? 1.0 : 0.0)) * texel;
        float3 n = src.sample(s, uv + off).rgb;
        float3 d = n - c;
        float w = exp(-dot(d, d) / (2.0 * sigma * sigma));
        sum += n * w; wsum += w;
    }
    float3 spatial = sum / wsum;
    // Temporal: history confidence from motion magnitude (pixels) and confidence channel.
    float3 m = float4(motion.read(gid)).xyz;
    float motionPx = length(m.xy);
    float valid = m.z;
    float motionW = exp(-motionPx * motionPx / (2.0 * 2.5 * 2.5));
    float temporalW = valid * motionW * 0.5 * strength;
    float3 h = hist.sample(s, uv).rgb;
    float3 outC = mix(c, spatial, strength * 0.8);
    outC = mix(outC, h, temporalW);
    // Clamp temporal leak: never move more than a small neighbourhood radius from the input.
    float3 lo = min(c, spatial); float3 hi = max(c, spatial);
    outC = clamp(outC, lo - 0.03, hi + 0.03);
    dst.write(float4(outC, 1.0), gid);
}

// Ambient occlusion: 8-tap horizon-based AO against the G-buffer depth (internal resolution).
// Output is a single-channel AO factor in r (1 = no occlusion).
kernel void ember_neural_ao(texture2d<float, access::read> gbuffer [[texture(0)]],
                            texture2d<float, access::write> aoTex [[texture(1)]],
                            constant float4 &params [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= aoTex.get_width() || gid.y >= aoTex.get_height()) { return; }
    float2 size = float2(aoTex.get_width(), aoTex.get_height());
    float farPlane = params.y;
    float radiusPx = params.x;
    float depth = gbuffer.read(gid).a * farPlane;
    if (depth >= farPlane * 0.999) { aoTex.write(float4(1.0, 1.0, 1.0, 1.0), gid); return; }
    float occ = 0.0;
    const int dirs = 8;
    for (int i = 0; i < dirs; i++) {
        float a = (float(i) + 0.5) * (6.2831853 / float(dirs));
        float2 dir = float2(cos(a), sin(a));
        float best = 0.0;
        for (int k = 1; k <= 3; k++) {
            float r = radiusPx * (float(k) / 3.0);
            int2 p = int2(gid) + int2(round(dir * r));
            if (p.x < 0 || p.y < 0 || p.x >= int(size.x) || p.y >= int(size.y)) { continue; }
            float sd = gbuffer.read(uint2(p)).a * farPlane;
            // Only nearer surfaces occlude; falloff with distance.
            float diff = depth - sd;
            if (diff > 0.02) {
                float range = 1.0 - smoothstep(0.0, 1.5, diff);
                best = max(best, range * (float(k) / 3.0));
            }
        }
        occ += best;
    }
    occ /= float(dirs);
    float ao = clamp(1.0 - occ * params.z, 0.0, 1.0);
    aoTex.write(float4(ao, ao, ao, 1.0), gid);
}

// Guide textures for the MetalFX temporal denoised scaler (internal resolution): signed
// world-space normals in rgba16Float and linear roughness in a single-channel (r8Unorm) texture,
// decoded from the G-buffer of the current frame.
kernel void ember_metalfx_guides(texture2d<float, access::read> gbuffer [[texture(0)]],
                                 texture2d<float, access::write> normalTex [[texture(1)]],
                                 texture2d<float, access::write> roughnessTex [[texture(2)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= gbuffer.get_width() || gid.y >= gbuffer.get_height()) { return; }
    float4 gb = gbuffer.read(gid);
    float3 n = ember_oct_decode(gb.rg);
    normalTex.write(float4(n, 1.0), gid);
    roughnessTex.write(float4(gb.b, gb.b, gb.b, 1.0), gid);
}
