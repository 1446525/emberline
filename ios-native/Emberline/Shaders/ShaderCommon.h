// Shared declarations for the EMBERLINE Metal shaders.
// Layouts must match EmberRender/ShaderTypes.swift byte for byte.
#ifndef EMBER_SHADER_COMMON_H
#define EMBER_SHADER_COMMON_H

#include <metal_stdlib>
using namespace metal;

struct FrameUniforms {
    float4x4 viewProjection;
    float4x4 lightViewProjection;   // cascade 0
    float4x4 cascade1;
    float4x4 cascade2;
    float4x4 invViewProjection;
    float4x4 prevViewProjection;
    float4 cameraPos;      // xyz = eye, w = time
    float4 cameraForward;  // xyz = forward, w = tanHalfFovX
    float4 cameraRight;    // xyz = right, w = tanHalfFovY
    float4 cameraUp;       // xyz = up, w = far plane
    float4 sunDir;         // xyz = direction to dominant light, w = intensity
    float4 sunColor;       // rgb, w = exposure
    float4 skyColor;       // rgb = zenith, w = ambient intensity
    float4 groundColor;    // rgb = ground bounce, w = probe count
    float4 fogColor;       // rgb, w = density
    float4 horizonColor;   // rgb, w = sun disc visibility
    float4 sunTrue;        // xyz = true sun direction, w = moon intensity
    float4 moonDir;        // xyz, w = star visibility
    float4 cascadeSplits;  // x, y, z = cascade far distances, w = softness
    float4 env;            // x = wetness, y = rain, z = cloud cover, w = night
    float4 env2;           // x = puddles, y = lightning, z = wind, w = hour
    float4 lightGrid;      // x = origin X, y = origin Z, z = cell size, w = cells per side
    float4 lightInfo;      // x = light count, y = max per cell, z = flags, w = shadow size
    float4 screen;         // x = width, y = height, z = 1/width, w = 1/height
};

struct DrawUniforms {
    float4x4 model;
    float4 baseColor;      // rgb = tint, a = alpha
    float4 pbr;            // x = hasAlbedo, y = hasNormal, z = roughness, w = metallic
    float4 emissive;       // rgb, w = strength
    float4 extra;          // x = UV tiling, y = normal strength, z = AO strength, w = hasORM
    float4 material;       // x = shading model, y = wind, z = grime, w = parallax depth
    float4 material2;      // x = puddle receptivity, y = night emissive boost, z = clearcoat, w = flake
};

struct InstanceData {
    float4x4 model;
    float4 tint;           // rgb paint override, w = apply
    float4 params;         // x = dirt, y = damage, z = emissive multiplier, w = seed
};

struct ShadowPassUniforms {
    float4x4 viewProjection;
    float4 params;         // x = cascade, y = depth bias, z = slope bias
};

struct PostUniforms {
    float4 params;         // x = exposure, y = bloom strength, z = blur X, w = blur Y
    float4 params2;        // x = threshold, y = knee, z = aspect, w = vignette
    float4 effects;        // x = motion blur, y = DOF, z = lens flare, w = film grain
    float4 effects2;       // x = chromatic aberration, y = LUT strength, z = time, w = auto exposure
    float4 dof;            // x = focus distance, y = focus range, z = far plane, w = rain overlay
    float4 sun;            // xy = sun UV, z = sun visible
};

struct ReflectionUniforms {
    float4 params;         // x = intensity, y = max distance, z = thickness base, w = thickness growth
    float4 screen;         // x = width, y = height, z = far plane, w = max steps
};

struct VolumetricUniforms {
    float4 params;         // x = intensity, y = max distance, z = density at height 0, w = height falloff
    float4 phase;          // x = anisotropy, y = steps, z = far plane, w = local light scattering
    float4 screen;         // x = width, y = height, z = rain
};

struct LocalLight {
    float4 posRadius;      // xyz = position, w = radius
    float4 colorIntensity; // rgb, w = intensity
    float4 dirCos;         // xyz = spot direction, w = cos(cone) (<= -1 omni)
};

struct ProbeInfo {
    float4 position;       // xyz = capture position, w = radius
    float4 sh[9];
};

struct CullRecord {
    float4 boundsMin;      // w = LOD
    float4 boundsMax;      // w = shadow class
    uint4 draw;            // x = index count, y = first index, z = base vertex
};

struct CullUniforms {
    float4 planes[6];
    float4 camera;         // xyz = LOD reference, w = LOD switch distance
    uint4 info;            // x = record count, y = view kind, z = max shadow class
};

struct SceneVertex {
    float3 position [[attribute(0)]];
    float3 normal   [[attribute(1)]];
    float2 uv       [[attribute(2)]];
    float4 tangent  [[attribute(3)]];
};

constant float PI = 3.14159265359;

// Shading models (DrawUniforms.material.x).
constant int SM_STANDARD = 0;
constant int SM_SKIN = 1;
constant int SM_HAIR = 2;
constant int SM_CARPAINT = 3;
constant int SM_FOLIAGE = 4;
constant int SM_FACADE = 5;
constant int SM_WATER = 6;
constant int SM_GLASS = 7;
constant int SM_DECAL = 8;
constant int SM_EMISSIVE = 9;

static inline float2 ember_oct_encode(float3 n) {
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
    return normalize(n);
}

static inline float ember_hash(float2 p) {
    return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
}

static inline float ember_hash3(float3 p) {
    return fract(sin(dot(p, float3(127.1, 311.7, 74.7))) * 43758.5453);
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

static inline float ember_fbm3(float2 p) {
    float v = 0.0;
    float amp = 0.5;
    for (int i = 0; i < 3; i++) {
        v += amp * ember_noise(p);
        p = p * 2.07 + float2(5.3, 11.9);
        amp *= 0.5;
    }
    return v;
}

static inline float ember_ign(float2 pix) {
    return fract(52.9829189 * fract(dot(pix, float2(0.06711056, 0.00583715))));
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

static inline float3 ember_aces(float3 x) {
    const float a = 2.51, b = 0.03, c = 2.43, d = 0.59, e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
}

static inline float ember_luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

/// World-space view ray through a UV (not normalised: unit length along forward).
static inline float3 ember_view_ray(constant FrameUniforms &frame, float2 uv) {
    float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
    return frame.cameraForward.xyz + frame.cameraRight.xyz * (ndc.x * frame.cameraForward.w)
         + frame.cameraUp.xyz * (ndc.y * frame.cameraRight.w);
}

/// Analytic sky radiance for a direction (used by the sky pass, probes misses, RT misses).
static inline float3 ember_sky_radiance(constant FrameUniforms &frame, float3 dir, bool clouds, bool sunDisc) {
    float up = clamp(dir.y, 0.0, 1.0);
    float3 horizon = frame.horizonColor.rgb;
    float3 zenith = frame.skyColor.rgb * 1.25;
    float3 color = mix(horizon, zenith, pow(up, 0.5));
    if (dir.y < 0.0) {
        color = mix(horizon, frame.groundColor.rgb, clamp(-dir.y * 3.0, 0.0, 1.0));
    }
    float3 S = normalize(frame.sunTrue.xyz);
    float s = max(dot(dir, S), 0.0);
    float vis = frame.horizonColor.w;
    float3 sunC = frame.sunColor.rgb * max(frame.sunDir.w, 0.0);
    // Mie glow around the sun (also tints the horizon at golden hour).
    color += float3(1.0, 0.62, 0.32) * (pow(s, 6.0) * 0.35 + pow(s, 40.0) * 0.6) * vis * smoothstep(-0.15, 0.1, S.y);
    if (sunDisc) {
        color += sunC * pow(s, 900.0) * 40.0 * vis;
        float3 M = normalize(frame.moonDir.xyz);
        float m = max(dot(dir, M), 0.0);
        color += float3(0.7, 0.78, 1.0) * (smoothstep(0.9994, 0.9997, m) * 3.0 + pow(m, 60.0) * 0.08) * frame.env.w;
    }
    if (clouds && dir.y > 0.012) {
        float t = frame.cameraPos.w;
        float wind = 0.6 + frame.env2.z;
        float2 uv = dir.xz / (dir.y + 0.16);
        float c1 = ember_fbm(uv * 0.85 + float2(t * 0.012, t * 0.005) * wind);
        float c2 = ember_fbm(uv * 2.1 - float2(t * 0.020, 0.0) * wind);
        float cover = frame.env.z;
        float lo = mix(0.52, 0.18, cover), hi = mix(0.82, 0.55, cover);
        float cloud = smoothstep(lo, hi, c1 * 0.72 + c2 * 0.28);
        cloud *= smoothstep(0.012, 0.20, dir.y);
        float day = 1.0 - frame.env.w;
        float3 litTop = mix(float3(0.05, 0.055, 0.07), float3(1.05, 1.0, 0.98), day);
        float3 lit = mix(litTop * mix(1.0, 0.55, cover), litTop * float3(1.15, 0.80, 0.58) * 1.1, pow(s, 3.0) * (1.0 - cover));
        lit += sunC * pow(s, 8.0) * 0.25 * (1.0 - cover);
        float shade = 1.0 - (0.35 + cover * 0.35) * smoothstep(0.55, 0.95, c2);
        // Night clouds reflect the sodium city glow.
        lit += float3(0.06, 0.035, 0.015) * frame.env.w;
        color = mix(color, lit * shade, cloud * (0.82 + cover * 0.15));
    }
    if (dir.y > 0.2 && frame.moonDir.w > 0.01) {
        float2 sp = dir.xz / (dir.y + 3.2) * 190.0;
        float st = ember_hash(floor(sp));
        float tw = 0.5 + 0.5 * sin(frame.cameraPos.w * 3.0 + st * 40.0);
        color += float3(0.9, 0.92, 1.0) * step(0.9965, st) * tw * smoothstep(0.2, 0.7, dir.y) * frame.moonDir.w * 1.4;
    }
    // Lightning flash.
    color += float3(0.6, 0.65, 0.85) * frame.env2.y * smoothstep(-0.1, 0.4, dir.y);
    return max(color, 0.0);
}

#endif
