#include <metal_stdlib>
using namespace metal;

// Layouts must match FrameUniforms / DrawUniforms / PostUniforms in EmberRender/ShaderTypes.swift.
struct FrameUniforms {
    float4x4 viewProjection;
    float4x4 lightViewProjection;
    float4 cameraPos;      // xyz = eye, w = time
    float4 cameraForward;  // xyz = forward, w = tanHalfFovX
    float4 cameraRight;    // xyz = right, w = tanHalfFovY
    float4 cameraUp;
    float4 sunDir;         // xyz = direction to sun, w = intensity
    float4 sunColor;       // rgb, w = exposure
    float4 skyColor;       // rgb = zenith, w = ambient intensity
    float4 groundColor;    // rgb = ground bounce
    float4 fogColor;       // rgb = horizon/fog, w = density
};

struct DrawUniforms {
    float4x4 model;
    float4 baseColor;      // rgb = tint
    float4 pbr;            // x = hasAlbedo, y = hasNormal, z = roughness, w = metallic
    float4 emissive;       // rgb, w = strength
};

struct PostUniforms {
    float4 params;         // x = exposure, y = bloom strength, z = blur X, w = blur Y
    float4 params2;        // x = threshold, y = knee, z = aspect, w = vignette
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
};

constant float PI = 3.14159265359;

// ===== Scene =====

vertex SceneInOut ember_scene_vertex(SceneVertex in [[stage_in]],
                                     constant FrameUniforms &frame [[buffer(1)]],
                                     constant DrawUniforms &draw [[buffer(2)]]) {
    SceneInOut out;
    float4 world = draw.model * float4(in.position, 1.0);
    out.worldPos = world.xyz;
    out.normal = normalize((draw.model * float4(in.normal, 0.0)).xyz);
    out.tangent = normalize((draw.model * float4(in.tangent.xyz, 0.0)).xyz);
    out.uv = in.uv;
    out.clip = frame.viewProjection * world;
    float4 sc = frame.lightViewProjection * float4(world.xyz, 1.0);
    out.shadowCoord = sc.xyz;
    return out;
}

static inline float ember_shadow(SceneInOut in, float3 N, float3 L, depth2d<float> shadowMap, sampler shadowSampler) {
    float2 suv = float2(in.shadowCoord.x * 0.5 + 0.5, 0.5 - in.shadowCoord.y * 0.5);
    if (suv.x <= 0.0 || suv.x >= 1.0 || suv.y <= 0.0 || suv.y >= 1.0) { return 1.0; }
    if (in.shadowCoord.z <= 0.0 || in.shadowCoord.z >= 1.0) { return 1.0; }
    const float texel = 1.0 / 2048.0;
    float ndlRaw = max(dot(N, L), 0.0);
    float bias = max(0.0005, 0.0022 * (1.0 - ndlRaw));
    float sum = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            sum += shadowMap.sample_compare(shadowSampler, suv + float2(x, y) * texel, in.shadowCoord.z - bias);
        }
    }
    return sum / 9.0;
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

fragment float4 ember_scene_fragment(SceneInOut in [[stage_in]],
                                     constant FrameUniforms &frame [[buffer(1)]],
                                     constant DrawUniforms &draw [[buffer(2)]],
                                     texture2d<float> albedoTex [[texture(0)]],
                                     texture2d<float> normalTex [[texture(1)]],
                                     texture2d<float> emissiveTex [[texture(2)]],
                                     depth2d<float> shadowMap [[texture(3)]]) {
    constexpr sampler texSampler(address::repeat, filter::linear, mip_filter::linear, max_anisotropy(8));
    constexpr sampler shadowSampler(address::clamp_to_edge, filter::linear, compare_func::less_equal);

    float3 albedo = albedoTex.sample(texSampler, in.uv).rgb * draw.baseColor.rgb;
    float3 N = normalize(in.normal);
    if (draw.pbr.y > 0.5) {
        float3 nm = normalTex.sample(texSampler, in.uv).xyz * 2.0 - 1.0;
        float3 T = normalize(in.tangent - N * dot(N, in.tangent) + 1e-5);
        float3 B = cross(N, T);
        N = normalize(T * nm.x + B * nm.y + N * nm.z);
    }
    float roughness = clamp(draw.pbr.z, 0.04, 1.0);
    float metallic = clamp(draw.pbr.w, 0.0, 1.0);

    float3 L = normalize(frame.sunDir.xyz);
    float3 V = normalize(frame.cameraPos.xyz - in.worldPos);
    float3 H = normalize(L + V);
    float ndl = max(dot(N, L), 0.0);
    float ndv = max(dot(N, V), 0.001);
    float ndh = max(dot(N, H), 0.0);
    float vdh = max(dot(V, H), 0.0);

    float shadow = ember_shadow(in, N, L, shadowMap, shadowSampler);
    float3 sun = frame.sunColor.rgb * frame.sunDir.w;
    float3 ambient = mix(frame.groundColor.rgb, frame.skyColor.rgb, N.y * 0.5 + 0.5) * frame.skyColor.a;

    float3 F0 = mix(float3(0.04), albedo, metallic);
    float3 F = F0 + (1.0 - F0) * pow(1.0 - vdh, 5.0);
    float spec = ember_ggx(ndh, ndv, max(ndl, 1e-4), roughness);
    float3 kD = (1.0 - F) * (1.0 - metallic);

    float3 direct = (kD * albedo / PI + F * spec * 0.25) * sun * ndl * shadow;
    // Simple hemispherical ambient: diffuse plus a roughness-based fake reflection.
    float3 R = reflect(-V, N);
    float fres = pow(1.0 - ndv, 5.0);
    float3 env = mix(frame.groundColor.rgb, frame.skyColor.rgb * 1.35, clamp(R.y * 0.5 + 0.5, 0.0, 1.0));
    float3 ambientSpec = env * F * (1.0 - roughness * 0.85) * (0.35 + 0.65 * fres);
    float3 color = direct + kD * albedo * ambient + ambientSpec;

    // Rim light from the sun to lift silhouettes.
    float rim = pow(1.0 - ndv, 3.0) * (0.25 + 0.5 * shadow);
    color += frame.skyColor.rgb * rim * 0.12 * (1.0 - metallic);

    color += emissiveTex.sample(texSampler, in.uv).rgb * draw.emissive.rgb * draw.emissive.w;

    float dist = distance(frame.cameraPos.xyz, in.worldPos);
    float fd = frame.fogColor.w * dist;
    float fog = 1.0 - exp(-fd * fd);
    color = mix(color, frame.fogColor.rgb * 1.05, clamp(fog, 0.0, 0.85));

    return float4(max(color, 0.0), 1.0);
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

fragment float4 ember_sky_fragment(SkyOut in [[stage_in]],
                                   constant FrameUniforms &frame [[buffer(1)]]) {
    float3 dir = normalize(frame.cameraForward.xyz
        + frame.cameraRight.xyz * (in.ndc.x * frame.cameraRight.w)
        + frame.cameraUp.xyz * (in.ndc.y * frame.cameraRight.w));
    float3 L = normalize(frame.sunDir.xyz);
    float up = clamp(dir.y, 0.0, 1.0);
    float3 horizon = frame.fogColor.rgb * 1.15;
    float3 zenith = frame.skyColor.rgb * 1.55;
    float3 color = mix(horizon, zenith, pow(up, 0.48));
    if (dir.y < 0.0) {
        color = mix(horizon, frame.groundColor.rgb, clamp(-dir.y * 3.0, 0.0, 1.0));
    }
    float s = max(dot(dir, L), 0.0);
    float3 sun = frame.sunColor.rgb * frame.sunDir.w;
    // Warm glow around the sun.
    color += sun * (pow(s, 420.0) * 9.0 + pow(s, 28.0) * 0.42 + pow(s, 5.0) * 0.14);
    // Layered clouds drifting with time (cameraPos.w).
    if (dir.y > 0.015) {
        float t = frame.cameraPos.w;
        float2 uv = dir.xz / (dir.y + 0.16);
        float c1 = ember_fbm(uv * 0.85 + float2(t * 0.012, t * 0.005));
        float c2 = ember_fbm(uv * 2.1 - float2(t * 0.020, 0.0));
        float cloud = smoothstep(0.48, 0.82, c1 * 0.72 + c2 * 0.28);
        cloud *= smoothstep(0.015, 0.20, dir.y);
        float3 lit = mix(float3(0.42, 0.44, 0.52), float3(1.15, 0.86, 0.66), pow(s, 3.0) * 0.75 + 0.25);
        lit += sun * pow(s, 8.0) * 0.35;
        float shade = 1.0 - 0.35 * smoothstep(0.55, 0.95, c2);
        color = mix(color, lit * shade, cloud * 0.82);
    }
    // A few stars high up, only visible where the sky is dark (early hint of dusk).
    if (dir.y > 0.35) {
        float2 sp = dir.xz / (dir.y + 3.2) * 190.0;
        float st = ember_hash(floor(sp));
        float tw = 0.5 + 0.5 * sin(frame.cameraPos.w * 3.0 + st * 40.0);
        color += float3(0.9, 0.92, 1.0) * step(0.9965, st) * tw * smoothstep(0.35, 0.8, dir.y) * 0.9;
    }
    return float4(max(color, 0.0), 1.0);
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

fragment float4 ember_bloom_bright(PostOut in [[stage_in]],
                                   constant PostUniforms &post [[buffer(1)]],
                                   texture2d<float> sceneTex [[texture(0)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float3 c = sceneTex.sample(s, in.uv).rgb;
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

static inline float3 ember_aces(float3 x) {
    const float a = 2.51, b = 0.03, c = 2.43, d = 0.59, e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
}

fragment float4 ember_bloom_composite(PostOut in [[stage_in]],
                                      constant PostUniforms &post [[buffer(1)]],
                                      texture2d<float> sceneTex [[texture(0)]],
                                      texture2d<float> bloomTex [[texture(1)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float3 scene = sceneTex.sample(s, in.uv).rgb;
    float3 bloom = bloomTex.sample(s, in.uv).rgb;
    float3 color = scene + bloom * post.params.y;
    color *= post.params.x;
    // Vignette.
    float2 q = in.uv - 0.5;
    q.x *= post.params2.z * 0.75 + 0.25;
    float vig = 1.0 - post.params2.w * smoothstep(0.25, 0.95, length(q) * 1.35);
    color *= vig;
    color = ember_aces(color);
    return float4(color, 1.0);
}
