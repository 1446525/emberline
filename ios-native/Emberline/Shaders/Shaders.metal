#include <metal_stdlib>
using namespace metal;

// Layouts must match FrameUniforms / DrawUniforms in EmberRender/ShaderTypes.swift.
struct FrameUniforms {
    float4x4 viewProjection;
    float4x4 lightViewProjection;
    float4 cameraPos;      // xyz = eye, w = time
    float4 cameraForward;  // xyz = forward, w = tanHalfFovX
    float4 cameraRight;    // xyz = right, w = tanHalfFovY
    float4 cameraUp;
    float4 sunDir;         // xyz = direction to sun, w = intensity
    float4 sunColor;       // rgb, w = exposure
    float4 skyColor;       // rgb, w = ambient intensity
    float4 groundColor;    // rgb
    float4 fogColor;       // rgb = fog/horizon colour, w = density
};

struct DrawUniforms {
    float4x4 model;
    float4 baseColor;      // rgb tint
    float4 pbr;            // x = hasAlbedo, y = hasNormal, z = roughness, w = metallic
    float4 emissive;       // rgb, w = strength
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

static inline float3 ember_tonemap(float3 color) {
    color = max(color, 0.0);
    return (color * (2.51 * color + 0.03)) / (color * (2.43 * color + 0.59) + 0.14);
}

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
    out.shadowCoord = (frame.lightViewProjection * float4(world.xyz, 1.0)).xyz;
    return out;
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
        float3 T = normalize(in.tangent);
        float3 B = cross(N, T);
        N = normalize(T * nm.x + B * nm.y + N * nm.z);
    }
    float3 L = normalize(frame.sunDir.xyz);
    float3 V = normalize(frame.cameraPos.xyz - in.worldPos);
    float roughness = clamp(draw.pbr.z, 0.04, 1.0);

    // Shadow map lookup with 3x3 PCF.
    float shadow = 1.0;
    float2 suv = float2(in.shadowCoord.x * 0.5 + 0.5, 0.5 - in.shadowCoord.y * 0.5);
    if (suv.x > 0.0 && suv.x < 1.0 && suv.y > 0.0 && suv.y < 1.0 && in.shadowCoord.z > 0.0 && in.shadowCoord.z < 1.0) {
        const float texel = 1.0 / 2048.0;
        float ndlRaw = max(dot(N, L), 0.0);
        float bias = max(0.0006, 0.0022 * (1.0 - ndlRaw));
        float sum = 0.0;
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                sum += shadowMap.sample_compare(shadowSampler, suv + float2(x, y) * texel, in.shadowCoord.z - bias);
            }
        }
        shadow = sum / 9.0;
    }

    float ndl = max(dot(N, L), 0.0);
    float3 sun = frame.sunColor.rgb * frame.sunDir.w;
    float3 ambient = mix(frame.groundColor.rgb, frame.skyColor.rgb, N.y * 0.5 + 0.5) * frame.skyColor.a;
    float3 color = albedo * (ambient + sun * ndl * shadow);

    // Blinn-Phong highlight driven by roughness (cheap stand-in until the full BRDF pass).
    float3 H = normalize(L + V);
    float specPower = mix(180.0, 6.0, pow(roughness, 1.5));
    float specStrength = mix(0.55, 0.03, roughness);
    float spec = pow(max(dot(N, H), 0.0), specPower) * specStrength * step(0.001, ndl) * shadow;
    color += sun * spec * (0.35 + 0.65 * ndl);

    color += emissiveTex.sample(texSampler, in.uv).rgb * draw.emissive.rgb * draw.emissive.a;

    float dist = distance(frame.cameraPos.xyz, in.worldPos);
    float fog = 1.0 - exp(-(dist * frame.fogColor.w) * (dist * frame.fogColor.w));
    color = mix(color, frame.fogColor.rgb, clamp(fog, 0.0, 1.0));

    color = ember_tonemap(color * frame.sunColor.a);
    return float4(clamp(color, 0.0, 1.0), 1.0);
}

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

fragment float4 ember_sky_fragment(SkyOut in [[stage_in]],
                                   constant FrameUniforms &frame [[buffer(1)]]) {
    float3 dir = normalize(frame.cameraForward.xyz
        + frame.cameraRight.xyz * (in.ndc.x * frame.cameraRight.w)
        + frame.cameraUp.xyz * (in.ndc.y * frame.cameraUp.w));
    float3 L = normalize(frame.sunDir.xyz);
    float up = clamp(dir.y, 0.0, 1.0);
    float3 horizon = frame.fogColor.rgb;
    float3 zenith = frame.skyColor.rgb * 1.25;
    float3 color = mix(horizon, zenith, pow(up, 0.5));
    if (dir.y < 0.0) {
        color = mix(horizon, frame.groundColor.rgb, clamp(-dir.y * 3.0, 0.0, 1.0));
    }
    float s = max(dot(dir, L), 0.0);
    float3 sun = frame.sunColor.rgb * frame.sunDir.w;
    color += sun * (pow(s, 600.0) * 6.0 + pow(s, 24.0) * 0.35 + pow(s, 4.0) * 0.10);
    color = ember_tonemap(color * frame.sunColor.a);
    return float4(clamp(color, 0.0, 1.0), 1.0);
}

vertex float4 ember_shadow_vertex(SceneVertex in [[stage_in]],
                                  constant FrameUniforms &frame [[buffer(1)]]) {
    return frame.lightViewProjection * float4(in.position, 1.0);
}
