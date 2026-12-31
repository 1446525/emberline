// EMBERLINE Metal shaders: scene (instanced, clustered local lights, cascaded PCSS shadows,
// weather, parallax facades, car paint, skin, hair, foliage, water, glass, decals), sky,
// reflection probe, SSR, volumetrics, bloom, eye adaptation, depth of field, composite
// (motion blur, lens flare, grain, chromatic aberration, 3D LUT, rain), frame generation
// and the neural helper kernels. Shared structs live in ShaderCommon.h.
#include "ShaderCommon.h"

// Scene pass writes two targets: HDR colour (alpha = reflectivity weight) and the G-buffer
// (rg = octahedral world normal in [0, 1], b = roughness, a = linear view depth / far plane).
struct SceneOut {
    float4 color [[color(0)]];
    float4 gbuffer [[color(1)]];
};

struct SceneInOut {
    float4 clip [[position]];
    float3 worldPos;
    float3 normal;
    float4 tangent;
    float2 uv;
    float4 tint;
    float4 iparams;
    float3 localPos;
    float viewZ;
};

constant float2 kDisk8[8] = {
    float2(-0.326, -0.406), float2(-0.840, -0.074), float2(-0.696, 0.457), float2(-0.203, 0.621),
    float2(0.962, -0.195), float2(0.473, -0.480), float2(0.519, 0.767), float2(0.185, -0.893)
};
constant float2 kDisk12[12] = {
    float2(-0.326, -0.406), float2(-0.840, -0.074), float2(-0.696, 0.457), float2(-0.203, 0.621),
    float2(0.962, -0.195), float2(0.473, -0.480), float2(0.519, 0.767), float2(0.185, -0.893),
    float2(0.507, 0.064), float2(0.896, 0.412), float2(-0.322, -0.933), float2(-0.792, -0.598)
};

// ===== Scene vertex (instanced) =====

static inline float ember_wind_amount(constant DrawUniforms &draw) {
    int sm = int(draw.material.x + 0.5);
    float y = draw.material.y;
    if (sm == SM_FOLIAGE) { return y; }
    return (y > 0.0 && y < 0.999) ? y : 0.0;
}

static inline float3 ember_apply_wind(constant FrameUniforms &frame, constant DrawUniforms &draw, float3 world) {
    float wind = ember_wind_amount(draw);
    if (wind <= 0.0) { return world; }
    int sm = int(draw.material.x + 0.5);
    float t = frame.cameraPos.w;
    float w = wind * (0.35 + frame.env2.z * 1.4);
    float h = max(world.y - 1.0, 0.0);
    float ph = dot(world.xz, float2(0.13, 0.17));
    float sway = sin(t * 1.4 + ph) * 0.6 + sin(t * 2.3 + ph * 1.7) * 0.3;
    float flutter = sm == SM_FOLIAGE ? sin(t * 9.0 + dot(world, float3(3.1, 2.7, 3.3))) * 0.025 : 0.0;
    world.xz += float2(sway, sway * 0.6) * h * 0.012 * w + flutter * w;
    return world;
}

vertex SceneInOut ember_scene_vertex(SceneVertex in [[stage_in]],
                                     constant FrameUniforms &frame [[buffer(1)]],
                                     constant DrawUniforms &draw [[buffer(2)]],
                                     const device InstanceData *instances [[buffer(4)]],
                                     uint iid [[instance_id]]) {
    InstanceData inst = instances[iid];
    float4x4 M = inst.model * draw.model;
    float3 pos = in.position;
    int sm = int(draw.material.x + 0.5);
    // Body damage: noise dents pushed into the panel along the normal.
    if (sm == SM_CARPAINT && inst.params.y > 0.001) {
        float n = ember_noise(pos.xz * 3.1 + pos.y * 2.3 + inst.params.w * 13.0);
        pos -= in.normal * (n * n) * inst.params.y * 0.07 * smoothstep(0.35, 0.8, n);
    }
    float3 world = (M * float4(pos, 1.0)).xyz;
    world = ember_apply_wind(frame, draw, world);
    SceneInOut out;
    out.worldPos = world;
    out.normal = normalize((M * float4(in.normal, 0.0)).xyz);
    out.tangent = float4(normalize((M * float4(in.tangent.xyz, 0.0)).xyz + 1e-6), in.tangent.w);
    out.uv = in.uv;
    out.tint = inst.tint;
    out.iparams = inst.params;
    out.localPos = pos;
    out.clip = frame.viewProjection * float4(world, 1.0);
    out.viewZ = dot(world - frame.cameraPos.xyz, frame.cameraForward.xyz);
    return out;
}

// ===== Shadows (3 cascades, PCSS-lite) =====

static inline float ember_shadow_cascades(constant FrameUniforms &frame, float3 P, float3 N, float3 L, float viewZ,
                                          depth2d_array<float> shadowMap, float2 pix) {
    int c = viewZ < frame.cascadeSplits.x ? 0 : (viewZ < frame.cascadeSplits.y ? 1 : (viewZ < frame.cascadeSplits.z ? 2 : 3));
    if (c > 2) { return 1.0; }
    float4x4 m = c == 0 ? frame.lightViewProjection : (c == 1 ? frame.cascade1 : frame.cascade2);
    float ndl = saturate(dot(N, L));
    float3 Po = P + N * (0.03 + 0.05 * float(c)) * (1.5 - ndl);
    float4 sc = m * float4(Po, 1.0);
    float2 uv = float2(sc.x * 0.5 + 0.5, 0.5 - sc.y * 0.5);
    float z = sc.z;
    if (uv.x <= 0.0 || uv.x >= 1.0 || uv.y <= 0.0 || uv.y >= 1.0 || z <= 0.0 || z >= 1.0) { return 1.0; }
    constexpr sampler cmp(address::clamp_to_edge, filter::linear, compare_func::less_equal);
    constexpr sampler pt(address::clamp_to_edge, filter::nearest);
    float texel = 1.0 / max(frame.lightInfo.w, 256.0);
    float bias = 0.0004 * (1.0 + float(c)) + 0.0012 * (1.0 - ndl);
    float ang = ember_ign(pix) * 6.2831853;
    float ca = cos(ang), sa = sin(ang);
    float2x2 rot = float2x2(float2(ca, sa), float2(-sa, ca));
    float searchR = texel * 6.0 / (1.0 + float(c));
    float blk = 0.0, nb = 0.0;
    for (int i = 0; i < 8; i++) {
        float d = shadowMap.sample(pt, uv + rot * kDisk8[i] * searchR, uint(c));
        if (d < z - bias) { blk += d; nb += 1.0; }
    }
    if (nb < 0.5) { return 1.0; }
    blk /= nb;
    float soft = max(frame.cascadeSplits.w, 0.0);
    float pen = clamp(1.0 + (z - blk) * 400.0 * soft / (1.0 + float(c) * 1.5), 1.0, 8.0) * texel;
    float sum = 0.0;
    for (int i = 0; i < 12; i++) {
        sum += shadowMap.sample_compare(cmp, uv + rot * kDisk12[i] * pen, uint(c), z - bias);
    }
    float s = sum / 12.0;
    // Fade the last cascade out at its far edge.
    if (c == 2) { s = mix(s, 1.0, smoothstep(frame.cascadeSplits.z * 0.85, frame.cascadeSplits.z, viewZ)); }
    return s;
}

// ===== Clustered local lights =====

static inline float3 ember_local_lights(constant FrameUniforms &frame, const device LocalLight *lights, const device uint *cells,
                                        float3 P, float3 N, float3 V, float3 albedo, float roughness, float metallic, float3 F0, int sm) {
    if (frame.lightInfo.x < 0.5) { return float3(0.0); }
    float cs = max(frame.lightGrid.z, 0.01);
    int n = int(frame.lightGrid.w);
    int cx = int(floor((P.x - frame.lightGrid.x) / cs));
    int cz = int(floor((P.z - frame.lightGrid.y) / cs));
    if (cx < 0 || cz < 0 || cx >= n || cz >= n) { return float3(0.0); }
    uint stride = uint(frame.lightInfo.y) + 1u;
    uint base = uint(cz * n + cx) * stride;
    uint count = min(cells[base], stride - 1u);
    float3 sum = float3(0.0);
    for (uint i = 0; i < count; i++) {
        LocalLight Lt = lights[cells[base + 1u + i]];
        float3 d = Lt.posRadius.xyz - P;
        float dist2 = dot(d, d);
        float r = Lt.posRadius.w;
        if (dist2 > r * r) { continue; }
        float dist = sqrt(dist2);
        float3 l = d / max(dist, 1e-4);
        float x = dist / r;
        float fall = saturate(1.0 - x * x * x * x);
        fall = fall * fall / (dist2 + 1.0);
        if (Lt.dirCos.w > -1.0) {
            float cd = dot(-l, normalize(Lt.dirCos.xyz));
            fall *= smoothstep(Lt.dirCos.w, min(Lt.dirCos.w + 0.12, 0.999), cd);
        }
        if (fall <= 1e-5) { continue; }
        float3 radiance = Lt.colorIntensity.rgb * Lt.colorIntensity.w * fall;
        float ndlRaw = dot(N, l);
        float ndl = sm == SM_SKIN ? saturate((ndlRaw + 0.35) / 1.35) : (sm == SM_FOLIAGE ? abs(ndlRaw) * 0.8 + 0.2 : saturate(ndlRaw));
        float3 H = normalize(l + V);
        float ndh = saturate(dot(N, H));
        float ndv = max(dot(N, V), 0.001);
        float vdh = saturate(dot(V, H));
        float3 F = F0 + (1.0 - F0) * pow(1.0 - vdh, 5.0);
        float spec = ember_ggx(ndh, ndv, max(saturate(ndlRaw), 1e-4), max(roughness, 0.08));
        float3 kD = (1.0 - F) * (1.0 - metallic);
        sum += (kD * albedo / PI + F * spec * 0.25 * saturate(ndlRaw) / max(ndl, 1e-3)) * radiance * ndl;
    }
    return sum * PI;
}

// ===== Weather helpers =====

/// Animated rain ripple normal offset on horizontal water films (xy = tangent-plane slope).
static inline float2 ember_rain_ripples(float2 p, float t, float rain) {
    if (rain < 0.02) { return float2(0.0); }
    float2 slope = float2(0.0);
    for (int layer = 0; layer < 2; layer++) {
        float scale = layer == 0 ? 1.6 : 2.7;
        float2 q = p * scale + float2(layer * 7.1, layer * 3.3);
        float2 cell = floor(q);
        float2 f = fract(q) - 0.5;
        float h = ember_hash(cell + float2(layer * 13.0, 0.0));
        float phase = fract(t * (0.9 + h * 0.6) + h * 11.0);
        float2 off = float2(ember_hash(cell + 3.1), ember_hash(cell + 7.7)) - 0.5;
        float2 v = f - off * 0.5;
        float d = length(v);
        float rr = phase * 0.45;
        float ring = sin((d - rr) * 48.0) * smoothstep(0.09, 0.0, abs(d - rr)) * (1.0 - phase);
        slope += (d > 1e-4 ? v / d : float2(0.0)) * ring * 0.55;
    }
    return slope * saturate(rain * 1.5);
}

// ===== Scene fragment =====

fragment SceneOut ember_scene_fragment(SceneInOut in [[stage_in]],
                                       constant FrameUniforms &frame [[buffer(1)]],
                                       constant DrawUniforms &draw [[buffer(2)]],
                                       const device LocalLight *lights [[buffer(5)]],
                                       const device uint *cells [[buffer(6)]],
                                       texture2d<float> albedoTex [[texture(0)]],
                                       texture2d<float> normalTex [[texture(1)]],
                                       texture2d<float> emissiveTex [[texture(2)]],
                                       depth2d_array<float> shadowMap [[texture(3)]],
                                       texture2d<float> ormTex [[texture(4)]],
                                       texture2d<float> aoTex [[texture(5)]],
                                       texture2d<float> heightTex [[texture(6)]],
                                       texturecube<float> probeTex [[texture(7)]]) {
    constexpr sampler texSampler(address::repeat, filter::linear, mip_filter::linear, max_anisotropy(8));
    constexpr sampler clampSampler(address::clamp_to_edge, filter::linear, mip_filter::linear);
    const int sm = int(draw.material.x + 0.5);
    const float t = frame.cameraPos.w;
    const uint flags = uint(frame.lightInfo.z + 0.5);
    const float night = frame.env.w;

    float3 P = in.worldPos;
    float3 Ng = normalize(in.normal);
    float3 V = normalize(frame.cameraPos.xyz - P);
    float2 uv = in.uv * max(draw.extra.x, 0.001);

    // Cotangent frame from screen derivatives: robust T (+u) and B (+v) for parallax.
    float3 dp1 = dfdx(P), dp2 = dfdy(P);
    float2 duv1 = dfdx(uv), duv2 = dfdy(uv);
    float3 dp2perp = cross(dp2, Ng), dp1perp = cross(Ng, dp1);
    float3 Tc = dp2perp * duv1.x + dp1perp * duv2.x;
    float3 Bc = dp2perp * duv1.y + dp1perp * duv2.y;
    float invmax = rsqrt(max(max(dot(Tc, Tc), dot(Bc, Bc)), 1e-12));
    Tc *= invmax; Bc *= invmax;

    // Parallax occlusion mapping (facades: recessed windows, curtain panels).
    float pomDepth = draw.material.w;
    if (sm == SM_FACADE && pomDepth > 0.0 && (flags & 4u) != 0u && in.viewZ < 140.0) {
        float3 Vt = float3(dot(V, Tc), dot(V, Bc), dot(V, Ng));
        float steps = mix(16.0, 6.0, saturate(abs(Vt.z)));
        float2 delta = -Vt.xy / max(Vt.z, 0.15) * pomDepth / steps;
        float layer = 1.0 / steps;
        float cur = 0.0;
        float2 cuv = uv;
        float2 gx = dfdx(uv), gy = dfdy(uv);
        float hgt = 1.0 - heightTex.sample(texSampler, cuv, gradient2d(gx, gy)).r;
        float prevH = hgt, prevD = 0.0;
        for (int i = 0; i < 16; i++) {
            if (cur >= hgt || float(i) >= steps) { break; }
            prevH = hgt; prevD = cur;
            cuv += delta;
            cur += layer;
            hgt = 1.0 - heightTex.sample(texSampler, cuv, gradient2d(gx, gy)).r;
        }
        // Linear refinement between the last two layers.
        float after = hgt - cur, before = prevH - prevD;
        float w = after / min(after - before, -1e-5);
        uv = mix(cuv, cuv - delta, saturate(w));
        uv = mix(in.uv * max(draw.extra.x, 0.001), uv, smoothstep(140.0, 90.0, in.viewZ));
    }

    float4 albedoSample = albedoTex.sample(texSampler, uv);
    float3 albedo = albedoSample.rgb * draw.baseColor.rgb;
    float alpha = albedoSample.a * draw.baseColor.a;
    // Per-instance paint colour (vehicles drawn instanced share one draw per spec and part).
    if (sm == SM_CARPAINT && in.tint.w > 0.5) { albedo *= in.tint.rgb; }

    float3 N = Ng;
    if (draw.pbr.y > 0.5) {
        float3 nm = normalTex.sample(texSampler, uv).xyz * 2.0 - 1.0;
        nm.xy *= max(draw.extra.y, 0.0);
        float3 T = normalize(in.tangent.xyz - N * dot(N, in.tangent.xyz) + 1e-5);
        float3 B = cross(N, T) * (in.tangent.w < 0.0 ? -1.0 : 1.0);
        N = normalize(T * nm.x + B * nm.y + N * nm.z);
    }
    float ao = 1.0;
    float roughness = clamp(draw.pbr.z, 0.04, 1.0);
    float metallic = clamp(draw.pbr.w, 0.0, 1.0);
    // Screen-space AO (r) and contact shadows (g) from the AO kernel, sampled in screen UV.
    float2 suv = in.clip.xy * frame.screen.zw;
    float4 aoS = aoTex.sample(clampSampler, suv);
    if (draw.extra.z > 0.0) { ao *= aoS.r; }
    float contact = (flags & 8u) != 0u ? aoS.g : 1.0;
    if (draw.extra.w > 0.5) {
        float3 orm = ormTex.sample(texSampler, uv).rgb;
        ao = min(ao, mix(1.0, orm.r, clamp(draw.extra.z, 0.0, 1.0)));
        roughness = clamp(draw.pbr.z * orm.g, 0.04, 1.0);
        metallic = clamp(draw.pbr.w + orm.b, 0.0, 1.0);
    }

    // ---- Grime: soot near the ground, streaks under ledges, darker roofs.
    float grime = draw.material.z;
    if (grime > 0.0) {
        float g = ember_fbm3(P.xz * 0.35 + P.y * 0.12);
        float streak = ember_fbm3(float2((P.x + P.z) * 2.4, P.y * 0.22));
        float base = smoothstep(4.5, 0.0, P.y) * 0.6;
        float m = saturate((g * 0.6 + streak * 0.5 - 0.35) + base) * grime;
        albedo *= 1.0 - m * 0.42;
        roughness = mix(roughness, 1.0, m * 0.3);
    }

    // ---- Car paint dirt and scratches.
    float clearcoat = draw.material2.z;
    if (sm == SM_CARPAINT) {
        float dirt = in.iparams.x;
        float low = smoothstep(0.9, 0.15, in.localPos.y);
        float n = ember_fbm3(in.localPos.xz * 4.0 + in.localPos.y * 3.0 + in.iparams.w);
        float dm = saturate(dirt * (low * 0.8 + n * 0.5));
        albedo = mix(albedo, float3(0.16, 0.13, 0.10), dm * 0.75);
        roughness = mix(roughness, 0.85, dm);
        clearcoat *= 1.0 - dm * 0.85;
        float dmg = in.iparams.y;
        float scratch = step(0.86, ember_noise(float2(in.localPos.x * 60.0 + in.localPos.z * 13.0, in.localPos.y * 4.0))) * dmg;
        albedo = mix(albedo, float3(0.55), scratch * 0.6);
        clearcoat *= 1.0 - scratch;
    }

    // ---- Wetness, puddles, rain ripples, wall drips.
    float wet = frame.env.x;
    float puddleR = draw.material2.x;
    float puddle = 0.0;
    if (wet > 0.01 && sm != SM_WATER && sm != SM_GLASS && sm != SM_EMISSIVE) {
        float up = saturate(Ng.y);
        float porous = 1.0 - metallic;
        // Vertical drips on walls in rain.
        float drip = 0.0;
        if (up < 0.3 && frame.env.y > 0.02) {
            float lane = ember_noise(float2(P.x * 6.0 + P.z * 6.0, 0.0));
            drip = smoothstep(0.6, 0.9, ember_noise(float2((P.x + P.z) * 9.0, P.y * 0.6 + t * (1.0 + lane * 2.0)))) * frame.env.y;
        }
        float w = saturate(wet * (0.55 + 0.45 * up) + drip * 0.5);
        albedo *= mix(1.0, 0.6, w * porous);
        roughness = mix(roughness, max(0.06, roughness * 0.35), w * 0.85);
        if (puddleR > 0.0 && up > 0.75) {
            float pn = ember_fbm(P.xz * 0.17 + 3.7);
            puddle = smoothstep(0.62 - frame.env2.x * 0.22, 0.70 - frame.env2.x * 0.2, pn) * puddleR * frame.env2.x;
            if (puddle > 0.001) {
                float2 rip = ember_rain_ripples(P.xz, t, frame.env.y);
                float3 Np = normalize(float3(rip.x, 1.0, rip.y));
                N = normalize(mix(N, Np, puddle));
                albedo *= mix(1.0, 0.45, puddle);
                roughness = mix(roughness, 0.03, puddle);
                metallic = mix(metallic, 0.0, puddle);
                ao = mix(ao, 1.0, puddle * 0.5);
            }
        }
    }

    // ---- Water bodies: layered waves + rain ripples.
    if (sm == SM_WATER) {
        float2 w1 = float2(sin(P.x * 0.35 + t * 0.9), cos(P.z * 0.31 + t * 0.7));
        float2 w2 = float2(ember_noise(P.xz * 0.9 + t * 0.35), ember_noise(P.xz * 0.9 - t * 0.31)) - 0.5;
        float2 rip = ember_rain_ripples(P.xz, t, frame.env.y);
        float2 slope = w1 * 0.06 * (0.6 + frame.env2.z) + w2 * 0.25 + rip;
        N = normalize(float3(slope.x, 1.0, slope.y));
        roughness = 0.03 + frame.env.y * 0.05;
        metallic = 0.0;
    }
    if (sm == SM_GLASS) {
        roughness = min(roughness, 0.08);
    }

    float3 L = normalize(frame.sunDir.xyz);
    float3 H = normalize(L + V);
    float ndlRaw = dot(N, L);
    float ndl = max(ndlRaw, 0.0);
    float ndv = max(dot(N, V), 0.001);
    float ndh = max(dot(N, H), 0.0);
    float vdh = max(dot(V, H), 0.0);

    float shadow = ember_shadow_cascades(frame, P, Ng, L, in.viewZ, shadowMap, in.clip.xy) * contact;
    float3 sun = frame.sunColor.rgb * frame.sunDir.w;

    float3 F0 = mix(float3(0.04), albedo, metallic);
    if (sm == SM_WATER) { F0 = float3(0.02); }
    float3 F = F0 + (1.0 - F0) * pow(1.0 - vdh, 5.0);
    float spec = ember_ggx(ndh, ndv, max(ndl, 1e-4), roughness);
    float3 kD = (1.0 - F) * (1.0 - metallic);

    float3 diffuseTerm;
    if (sm == SM_SKIN) {
        // Wrapped diffuse with a red-shifted scatter band around the terminator.
        float wrap = saturate((ndlRaw + 0.35) / 1.35);
        float band = saturate(wrap - ndl);
        diffuseTerm = albedo / PI * (ndl + band * float3(0.9, 0.32, 0.18));
    } else if (sm == SM_FOLIAGE) {
        // Leaves: two-sided wrap plus translucency when back-lit.
        float back = pow(saturate(dot(-V, L)), 4.0) * saturate(-ndlRaw + 0.4);
        diffuseTerm = albedo / PI * (saturate(abs(ndlRaw) * 0.75 + 0.25) + back * float3(1.4, 1.7, 0.6));
    } else {
        diffuseTerm = albedo / PI * ndl;
    }
    float3 specTerm = F * spec * 0.25 * ndl;
    if (sm == SM_HAIR) {
        // Kajiya-Kay: two shifted lobes along the strand tangent.
        float3 T = normalize(in.tangent.xyz);
        float3 T1 = normalize(T + N * 0.08), T2 = normalize(T - N * 0.12);
        float th1 = dot(T1, H), th2 = dot(T2, H);
        float s1 = pow(sqrt(saturate(1.0 - th1 * th1)), 80.0);
        float s2 = pow(sqrt(saturate(1.0 - th2 * th2)), 18.0);
        specTerm = (float3(0.22) * s1 + albedo * 0.6 * s2) * smoothstep(-0.1, 0.3, ndlRaw);
    }
    float3 direct = (kD * diffuseTerm + specTerm) * sun * shadow;
    // Clear coat (car paint, glossy plastics): a second sharp GGX lobe on top.
    if (clearcoat > 0.0) {
        float cs = ember_ggx(ndh, ndv, max(ndl, 1e-4), 0.05);
        float Fc = 0.04 + 0.96 * pow(1.0 - vdh, 5.0);
        direct = direct * (1.0 - Fc * clearcoat) + sun * shadow * cs * Fc * clearcoat * 0.25 * ndl;
    }
    // Metallic flake sparkle.
    if (draw.material2.w > 0.0) {
        float3 fp = floor(in.localPos * 900.0);
        float fl = ember_hash3(fp);
        float3 fn = normalize(float3(ember_hash3(fp + 1.3), ember_hash3(fp + 2.7), ember_hash3(fp + 5.1)) - 0.5 + N * 2.0);
        float sparkle = pow(saturate(dot(fn, H)), 400.0) * step(0.7, fl);
        direct += sun * shadow * sparkle * draw.material2.w * 3.0;
    }

    // Clustered local lights (street lamps, shop windows, headlights, beacons, muzzle flash).
    direct += ember_local_lights(frame, lights, cells, P, N, V, albedo, roughness, metallic, F0, sm);

    // Ambient: reflection probe (when present) or the analytic hemisphere.
    float3 R = reflect(-V, N);
    float fres = pow(1.0 - ndv, 5.0);
    float3 ambient;
    float3 env;
    if ((flags & 2u) != 0u) {
        float mips = float(max(int(probeTex.get_num_mip_levels()) - 1, 0));
        ambient = probeTex.sample(clampSampler, N, level(mips)).rgb * 1.1;
        env = probeTex.sample(clampSampler, R, level(roughness * mips)).rgb;
    } else {
        ambient = mix(frame.groundColor.rgb, frame.skyColor.rgb, N.y * 0.5 + 0.5) * frame.skyColor.a;
        env = mix(frame.groundColor.rgb, frame.skyColor.rgb * 1.35, clamp(R.y * 0.5 + 0.5, 0.0, 1.0));
    }
    float specWeight = (1.0 - roughness * 0.85) * (0.35 + 0.65 * fres);
    float3 Fv = F0 + (1.0 - F0) * fres;
    if (clearcoat > 0.0) { Fv = max(Fv, float3((0.04 + 0.96 * fres) * clearcoat)); specWeight = max(specWeight, clearcoat * (0.4 + 0.6 * fres)); }
    if (sm == SM_GLASS || sm == SM_WATER) { specWeight = max(specWeight, 0.55 + 0.45 * fres); }
    float reflAmount = clamp(dot(Fv, float3(0.2126, 0.7152, 0.0722)) * specWeight, 0.0, 0.95);
    if (sm == SM_GLASS || sm == SM_WATER) { reflAmount = clamp(0.08 + 0.85 * fres, 0.0, 0.95); }
    float3 ambientSpec = env * Fv * specWeight * 0.30 * mix(1.0, ao, 0.6);
    float3 color = direct + kD * albedo * ambient * ao + ambientSpec;

    // Rim light lifts silhouettes (daytime only).
    float rim = pow(1.0 - ndv, 3.0) * (0.25 + 0.5 * shadow);
    color += frame.skyColor.rgb * rim * 0.12 * (1.0 - metallic) * (1.0 - night * 0.8);

    // ---- Emissive with night boost and per-window lights on facades.
    float3 em = emissiveTex.sample(texSampler, uv).rgb * draw.emissive.rgb;
    float emStrength = draw.emissive.w;
    float boost = draw.material2.y;
    if (boost > 0.0) { emStrength *= mix(1.0 - boost, 1.0, night); }
    if (sm == SM_FACADE) {
        // Each window bay switches on and off with the hour.
        float2 cell = floor(uv * float2(4.0, 4.0)) + floor(P.xz / 16.0) * 7.0;
        float hr = floor(frame.env2.w * 0.5);
        float lit = step(ember_hash(cell + hr * 3.7), 0.35 + night * 0.4);
        float warm = ember_hash(cell + 17.0);
        em *= lit * mix(float3(1.0), float3(0.75, 0.85, 1.15), step(0.75, warm)) * (0.6 + warm * 0.8);
    }
    // Vehicle emissive roles (material.y >= 1): 1 brake lamp, 2 red beacon, 3 blue beacon.
    if (sm != SM_FOLIAGE && draw.material.y >= 0.999) {
        int role = int(draw.material.y + 0.5);
        if (role == 1) { emStrength *= in.iparams.z > 0.5 ? 4.67 : 1.0; }
        else if (role == 2) { emStrength *= (abs(in.iparams.w - 1.0) < 0.25) ? 1.0 : 0.025; }
        else if (role == 3) { emStrength *= (abs(in.iparams.w - 2.0) < 0.25) ? 1.0 : 0.025; }
    }
    color += em * emStrength;

    // ---- Height fog with sun in-scatter.
    float dist = distance(frame.cameraPos.xyz, P);
    float fd = frame.fogColor.w * dist;
    float heightK = exp(-max(P.y, 0.0) * 0.012);
    float fog = clamp((1.0 - exp(-fd * fd)) * (0.55 + 0.45 * heightK), 0.0, 0.92);
    float3 fogC = frame.fogColor.rgb * 1.05 + sun * pow(saturate(dot(-V, L)), 8.0) * 0.12;
    color = mix(color, fogC, fog);

    float farPlane = max(frame.cameraUp.w, 1.0);
    SceneOut out;
    if (sm == SM_DECAL) {
        out.color = float4(max(color, 0.0), alpha * (1.0 - fog));
    } else {
        out.color = float4(max(color, 0.0), reflAmount * (1.0 - fog));
    }
    out.gbuffer = float4(ember_oct_encode(N), roughness, clamp(in.viewZ / farPlane, 0.0, 1.0));
    return out;
}

// ===== Shadow depth =====

vertex float4 ember_shadow_vertex(SceneVertex in [[stage_in]],
                                  constant FrameUniforms &frame [[buffer(1)]],
                                  constant DrawUniforms &draw [[buffer(2)]],
                                  constant ShadowPassUniforms &sp [[buffer(3)]],
                                  const device InstanceData *instances [[buffer(4)]],
                                  uint iid [[instance_id]]) {
    float3 world = (instances[iid].model * draw.model * float4(in.position, 1.0)).xyz;
    world = ember_apply_wind(frame, draw, world);
    return sp.viewProjection * float4(world, 1.0);
}

// ===== Reflection probe (cubemap face, forward-lit, simplified) =====

struct ProbeOut {
    float4 color [[color(0)]];
};

fragment ProbeOut ember_probe_fragment(SceneInOut in [[stage_in]],
                                       constant FrameUniforms &frame [[buffer(1)]],
                                       constant DrawUniforms &draw [[buffer(2)]],
                                       texture2d<float> albedoTex [[texture(0)]],
                                       texture2d<float> emissiveTex [[texture(2)]]) {
    constexpr sampler s(address::repeat, filter::linear, mip_filter::linear);
    float2 uv = in.uv * max(draw.extra.x, 0.001);
    float3 albedo = albedoTex.sample(s, uv).rgb * draw.baseColor.rgb;
    float3 N = normalize(in.normal);
    float3 L = normalize(frame.sunDir.xyz);
    float3 sun = frame.sunColor.rgb * frame.sunDir.w;
    float3 amb = mix(frame.groundColor.rgb, frame.skyColor.rgb, N.y * 0.5 + 0.5) * frame.skyColor.a;
    float3 c = albedo * (sun * saturate(dot(N, L)) / PI * 0.85 + amb);
    float em = draw.emissive.w;
    if (draw.material2.y > 0.0) { em *= mix(1.0 - draw.material2.y, 1.0, frame.env.w); }
    c += emissiveTex.sample(s, uv).rgb * draw.emissive.rgb * em;
    float dist = distance(frame.cameraPos.xyz, in.worldPos);
    float fd = frame.fogColor.w * dist;
    c = mix(c, frame.fogColor.rgb, clamp(1.0 - exp(-fd * fd), 0.0, 0.9));
    ProbeOut o;
    o.color = float4(max(c, 0.0), 1.0);
    return o;
}

struct ProbeSkyOut {
    float4 clip [[position]];
    float2 ndc;
};

vertex ProbeSkyOut ember_probe_sky_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0);
    ProbeSkyOut o;
    o.clip = float4(p, 1.0, 1.0);
    o.ndc = p;
    return o;
}

fragment ProbeOut ember_probe_sky_fragment(ProbeSkyOut in [[stage_in]],
                                           constant FrameUniforms &frame [[buffer(1)]]) {
    float2 uv = float2(in.ndc.x * 0.5 + 0.5, 0.5 - in.ndc.y * 0.5);
    float3 dir = normalize(ember_view_ray(frame, uv));
    ProbeOut o;
    o.color = float4(ember_sky_radiance(frame, dir, true, false), 1.0);
    return o;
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

fragment SceneOut ember_sky_fragment(SkyOut in [[stage_in]],
                                     constant FrameUniforms &frame [[buffer(1)]]) {
    float2 uv = float2(in.ndc.x * 0.5 + 0.5, 0.5 - in.ndc.y * 0.5);
    float3 dir = normalize(ember_view_ray(frame, uv));
    SceneOut out;
    out.color = float4(ember_sky_radiance(frame, dir, true, true), 0.0);  // the sky is not a reflector
    out.gbuffer = float4(0.5, 0.5, 0.0, 1.0);                              // depth = far plane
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

fragment float4 ember_copy_fragment(PostOut in [[stage_in]], texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    return float4(src.sample(s, in.uv).rgb, 1.0);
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
    return float4(min(c * w, float3(24.0)), 1.0);
}

fragment float4 ember_bloom_blur(PostOut in [[stage_in]],
                                 constant PostUniforms &post [[buffer(1)]],
                                 texture2d<float> srcTex [[texture(0)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 dir = post.params.zw;
    float3 sum = srcTex.sample(s, in.uv).rgb * 0.227027;
    float2 o1 = dir * 1.6, o2 = dir * 3.2, o3 = dir * 4.8, o4 = dir * 6.4;
    sum += (srcTex.sample(s, in.uv + o1).rgb + srcTex.sample(s, in.uv - o1).rgb) * 0.1945946;
    sum += (srcTex.sample(s, in.uv + o2).rgb + srcTex.sample(s, in.uv - o2).rgb) * 0.1216216;
    sum += (srcTex.sample(s, in.uv + o3).rgb + srcTex.sample(s, in.uv - o3).rgb) * 0.054054;
    sum += (srcTex.sample(s, in.uv + o4).rgb + srcTex.sample(s, in.uv - o4).rgb) * 0.016216;
    return float4(sum, 1.0);
}

// ===== Screen-space reflections (fallback when hardware ray tracing is unavailable) =====

fragment float4 ember_ssr_fragment(PostOut in [[stage_in]],
                                   constant FrameUniforms &frame [[buffer(1)]],
                                   constant ReflectionUniforms &refl [[buffer(2)]],
                                   texture2d<float> sceneTex [[texture(0)]],
                                   texture2d<float> gbufferTex [[texture(1)]],
                                   texturecube<float> probeTex [[texture(2)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    constexpr sampler ms(address::clamp_to_edge, filter::linear, mip_filter::linear);
    float4 scene = sceneTex.sample(s, in.uv);
    float weight = scene.a;
    float4 gb = gbufferTex.sample(s, in.uv);
    float farPlane = max(refl.screen.z, 1.0);
    float depth = gb.a;
    if (weight < 0.015 || depth > 0.999) { return float4(0.0, 0.0, 0.0, 1.0); }

    float3 eye = frame.cameraPos.xyz;
    float3 fwd = normalize(frame.cameraForward.xyz);
    float3 dir = ember_view_ray(frame, in.uv);
    float viewZ = depth * farPlane;
    float3 worldPos = eye + dir * viewZ;
    float3 N = ember_oct_decode(gb.rg);
    float roughness = clamp(gb.b, 0.04, 1.0);
    float3 V = normalize(eye - worldPos);
    float3 R = normalize(reflect(-V, N));

    float2 pix = in.uv * refl.screen.xy;
    float jitter = ember_ign(pix);
    float3 origin = worldPos + N * (0.04 + viewZ * 0.0015);
    float dirViewZ = dot(R, fwd);
    float originViewZ = dot(origin - eye, fwd);
    float maxDistance = refl.params.y;
    float thicknessBase = refl.params.z;
    float thicknessScale = refl.params.w;
    int maxSteps = int(max(refl.screen.w, 1.0));
    float t = 0.10 * (0.5 + jitter);
    float tPrev = 0.0;
    float prevDelta = -1.0;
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
        float4 gbs = gbufferTex.sample(s, uvS);
        float delta = rayZ - gbs.a * farPlane;
        float thickness = thicknessBase + thicknessScale * rayZ;
        if (delta > 0.0 && delta <= thickness && prevDelta <= 0.0) {
            float3 hitN = ember_oct_decode(gbs.rg);
            if (dot(hitN, R) < 0.0) {
                float a = tPrev, b = t;
                for (int k = 0; k < 4; k++) {
                    float m = 0.5 * (a + b);
                    float3 pm = origin + R * m;
                    float4 cm = frame.viewProjection * float4(pm, 1.0);
                    if (cm.w <= 0.001) { break; }
                    float2 uvM = float2(cm.x / cm.w * 0.5 + 0.5, 0.5 - cm.y / cm.w * 0.5);
                    float zM = originViewZ + dirViewZ * m;
                    float dM = zM - gbufferTex.sample(s, uvM).a * farPlane;
                    if (dM > 0.0) { b = m; } else { a = m; }
                }
                float3 hp = origin + R * b;
                float4 hc = frame.viewProjection * float4(hp, 1.0);
                float2 hitUV = clamp(float2(hc.x / hc.w * 0.5 + 0.5, 0.5 - hc.y / hc.w * 0.5), 0.0, 1.0);
                float2 edge = smoothstep(float2(0.0), float2(0.06), hitUV) * smoothstep(float2(0.0), float2(0.06), 1.0 - hitUV);
                float distFade = 1.0 - smoothstep(maxDistance * 0.65, maxDistance, b);
                hitMix = clamp(edge.x * edge.y, 0.0, 1.0) * distFade;
                hitColor = sceneTex.sample(s, hitUV).rgb;
                hit = true;
                break;
            }
        }
        prevDelta = delta;
        tPrev = t;
        t += max(0.06, 0.08 + t * 0.16);
    }

    float3 env;
    if ((uint(frame.lightInfo.z + 0.5) & 2u) != 0u) {
        float mips = float(max(int(probeTex.get_num_mip_levels()) - 1, 0));
        env = probeTex.sample(ms, R, level(roughness * mips)).rgb;
    } else {
        env = ember_sky_radiance(frame, R, false, false);
    }
    float3 L = normalize(frame.sunDir.xyz);
    env += frame.sunColor.rgb * frame.sunDir.w * pow(max(dot(R, L), 0.0), mix(180.0, 6.0, roughness)) * (1.0 - roughness * 0.7);
    float3 reflColor = hit ? mix(env, hitColor, hitMix) : env;
    float fd = frame.fogColor.w * viewZ;
    float fog = clamp(1.0 - exp(-fd * fd), 0.0, 0.85);
    reflColor *= (1.0 - fog * 0.85);
    return float4(max(reflColor * weight * refl.params.x, 0.0), 1.0);
}

// ===== Volumetric lighting =====

static inline float ember_hg_phase(float cosTheta, float g) {
    float g2 = g * g;
    float denom = max(1.0 + g2 - 2.0 * g * clamp(cosTheta, -1.0, 1.0), 1e-4);
    return (1.0 - g2) / (4.0 * PI * denom * sqrt(denom));
}

static inline float ember_sun_visibility(float3 worldPos, constant FrameUniforms &frame, depth2d_array<float> shadowMap, sampler shadowSampler, float viewZ) {
    int c = viewZ < frame.cascadeSplits.x ? 0 : (viewZ < frame.cascadeSplits.y ? 1 : 2);
    float4x4 m = c == 0 ? frame.lightViewProjection : (c == 1 ? frame.cascade1 : frame.cascade2);
    float4 sc = m * float4(worldPos, 1.0);
    float2 suv = float2(sc.x * 0.5 + 0.5, 0.5 - sc.y * 0.5);
    if (suv.x <= 0.0 || suv.x >= 1.0 || suv.y <= 0.0 || suv.y >= 1.0) { return 1.0; }
    if (sc.z <= 0.0 || sc.z >= 1.0) { return 1.0; }
    return shadowMap.sample_compare(shadowSampler, suv, uint(c), sc.z - 0.0015);
}

fragment float4 ember_volumetric_fragment(PostOut in [[stage_in]],
                                          constant FrameUniforms &frame [[buffer(1)]],
                                          constant VolumetricUniforms &vol [[buffer(2)]],
                                          const device LocalLight *lights [[buffer(5)]],
                                          const device uint *cells [[buffer(6)]],
                                          texture2d<float> gbufferTex [[texture(0)]],
                                          depth2d_array<float> shadowMap [[texture(1)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    constexpr sampler shadowSampler(address::clamp_to_edge, filter::linear, compare_func::less_equal);
    float farPlane = max(vol.phase.z, 1.0);
    float3 eye = frame.cameraPos.xyz;
    float3 dir = ember_view_ray(frame, in.uv);
    float depth = gbufferTex.sample(s, in.uv).a;
    float maxDistance = vol.params.y;
    float tMax = min(depth * farPlane, maxDistance);
    if (tMax <= 0.01) { return float4(0.0, 0.0, 0.0, 1.0); }

    int steps = int(max(vol.phase.y, 1.0));
    float dt = tMax / float(steps);
    float rayLen = length(dir);
    float3 rd = dir / rayLen;
    float3 L = normalize(frame.sunDir.xyz);
    float phase = ember_hg_phase(dot(rd, L), vol.phase.x);
    float3 sun = frame.sunColor.rgb * frame.sunDir.w;
    float intensity = vol.params.x;
    float densityAtGround = max(vol.params.z, 0.0);
    float heightFalloff = vol.params.w;
    float localK = vol.phase.w;
    float rain = vol.screen.z;
    float jitter = ember_ign(in.uv * vol.screen.xy);

    int gridN = int(frame.lightGrid.w);
    float cs = max(frame.lightGrid.z, 0.01);
    uint stride = uint(frame.lightInfo.y) + 1u;

    float3 scatter = float3(0.0);
    float transmittance = 1.0;
    for (int i = 0; i < steps; i++) {
        float t = (float(i) + jitter) * dt;
        float3 pos = eye + dir * t;
        float sigma = densityAtGround * exp(-heightFalloff * max(pos.y, 0.0)) * (1.0 + rain * 1.5);
        float ds = dt * rayLen;
        float stepT = exp(-sigma * ds);
        float vis = ember_sun_visibility(pos, frame, shadowMap, shadowSampler, t);
        float3 inscatter = sun * vis * phase;
        // Light cones of street lamps and headlights in the haze (every other step).
        if (localK > 0.0 && frame.lightInfo.x > 0.5 && (i & 1) == 0) {
            int cx = int(floor((pos.x - frame.lightGrid.x) / cs));
            int cz = int(floor((pos.z - frame.lightGrid.y) / cs));
            if (cx >= 0 && cz >= 0 && cx < gridN && cz < gridN) {
                uint base = uint(cz * gridN + cx) * stride;
                uint count = min(cells[base], min(stride - 1u, 6u));
                float3 acc = float3(0.0);
                for (uint k = 0; k < count; k++) {
                    LocalLight Lt = lights[cells[base + 1u + k]];
                    float3 d = Lt.posRadius.xyz - pos;
                    float d2 = dot(d, d);
                    float r = Lt.posRadius.w;
                    if (d2 > r * r) { continue; }
                    float dist = sqrt(d2);
                    float3 l = d / max(dist, 1e-3);
                    float x = dist / r;
                    float fall = saturate(1.0 - x * x * x * x);
                    fall = fall * fall / (d2 + 1.0);
                    if (Lt.dirCos.w > -1.0) { fall *= smoothstep(Lt.dirCos.w, min(Lt.dirCos.w + 0.12, 0.999), dot(-l, normalize(Lt.dirCos.xyz))); }
                    acc += Lt.colorIntensity.rgb * Lt.colorIntensity.w * fall * ember_hg_phase(dot(rd, -l), 0.35);
                }
                inscatter += acc * localK * 2.0;
            }
        }
        scatter += inscatter * (transmittance * (1.0 - stepT));
        transmittance *= stepT;
        if (transmittance < 0.01) { break; }
    }
    return float4(max(scatter * intensity, 0.0), 1.0);
}

// ===== Eye adaptation =====

// One threadgroup of 16x16 threads samples a 64x64 grid of the HDR scene, reduces the
// log-average luminance and moves the adapted exposure towards it (stored in buffer 0:
// [0] adapted luminance, [1] last target).
kernel void ember_luminance(texture2d<float, access::sample> scene [[texture(0)]],
                            device float *adapt [[buffer(0)]],
                            constant float4 &params [[buffer(1)]],
                            uint2 tid [[thread_position_in_threadgroup]],
                            uint lid [[thread_index_in_threadgroup]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    threadgroup float partial[256];
    float sum = 0.0;
    for (uint y = 0; y < 4; y++) {
        for (uint x = 0; x < 4; x++) {
            float2 uv = (float2(tid * 4u + uint2(x, y)) + 0.5) / 64.0;
            // Centre-weighted metering.
            float w = 1.0 - 0.5 * saturate(length(uv - 0.5) * 1.4);
            float l = ember_luma(scene.sample(s, uv, level(0)).rgb);
            sum += log(max(l, 1e-4)) * w;
        }
    }
    partial[lid] = sum / 16.0;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 128; stride > 0; stride >>= 1) {
        if (lid < stride) { partial[lid] += partial[lid + stride]; }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (lid == 0) {
        float avg = exp(partial[0] / 256.0 / 0.8);
        float target = clamp(avg, params.y, params.z);
        float cur = adapt[0];
        if (!(cur > 0.0) || isinf(cur)) { cur = target; }
        float rate = target > cur ? 1.6 : 0.9;
        float k = 1.0 - exp(-params.x * rate);
        adapt[0] = cur + (target - cur) * k;
        adapt[1] = target;
    }
}

// ===== Depth of field (half resolution gather) =====

fragment float4 ember_dof_fragment(PostOut in [[stage_in]],
                                   constant PostUniforms &post [[buffer(1)]],
                                   texture2d<float> sceneTex [[texture(0)]],
                                   texture2d<float> gbufferTex [[texture(1)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float farPlane = max(post.dof.z, 1.0);
    float z = gbufferTex.sample(s, in.uv).a * farPlane;
    // Gameplay DOF: only the distant background softens (GTA-style), never the play space.
    float coc = saturate((z - post.dof.x - post.dof.y) / 900.0) * 0.6;
    float2 texel = 1.0 / float2(sceneTex.get_width(), sceneTex.get_height());
    float radius = coc * 9.0;
    float3 sum = sceneTex.sample(s, in.uv).rgb;
    float wsum = 1.0;
    float ang = ember_ign(in.clip.xy) * 6.2831853;
    float ca = cos(ang), sa = sin(ang);
    float2x2 rot = float2x2(float2(ca, sa), float2(-sa, ca));
    for (int i = 0; i < 12; i++) {
        float2 o = rot * kDisk12[i] * radius * texel;
        float zs = gbufferTex.sample(s, in.uv + o).a * farPlane;
        float cs = saturate((zs - post.dof.x - post.dof.y) / 900.0) * 0.6;
        // Sharp foreground must not bleed into a blurred background.
        float w = zs < z ? cs : 1.0;
        sum += sceneTex.sample(s, in.uv + o).rgb * w;
        wsum += w;
    }
    return float4(sum / wsum, coc);
}

// ===== Composite =====

fragment float4 ember_bloom_composite(PostOut in [[stage_in]],
                                      constant PostUniforms &post [[buffer(1)]],
                                      const device float *adapt [[buffer(2)]],
                                      texture2d<float> sceneTex [[texture(0)]],
                                      texture2d<float> bloomTex [[texture(1)]],
                                      texture2d<float> reflTex [[texture(2)]],
                                      texture2d<float> volTex [[texture(3)]],
                                      texture2d<float> dofTex [[texture(4)]],
                                      texture2d<float> motionTex [[texture(5)]],
                                      texture3d<float> lutTex [[texture(6)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    float time = post.effects2.z;

    // Chromatic aberration: radial offset of red and blue.
    float ca = post.effects2.x;
    float2 cav = (uv - 0.5) * ca * 0.006;

    float3 scene;
    if (ca > 0.0) {
        scene.r = sceneTex.sample(s, uv + cav).r;
        scene.g = sceneTex.sample(s, uv).g;
        scene.b = sceneTex.sample(s, uv - cav).b;
    } else {
        scene = sceneTex.sample(s, uv).rgb;
    }
    // Camera motion blur along the per-pixel motion vector (pixels at internal resolution).
    if (post.effects.x > 0.0) {
        float2 size = float2(motionTex.get_width(), motionTex.get_height());
        float4 mv = motionTex.sample(s, uv);
        float2 m = mv.xy / max(size, float2(1.0)) * post.effects.x * mv.w;
        float len = length(m);
        if (len > 0.0008) {
            m *= min(1.0, 0.06 / len);
            float3 acc = scene;
            float jitter = ember_ign(in.clip.xy);
            for (int i = 1; i <= 7; i++) {
                float k = (float(i) + jitter - 0.5) / 7.0 - 0.5;
                acc += sceneTex.sample(s, uv - m * k).rgb;
            }
            scene = acc / 8.0;
        }
    }
    float3 extra = reflTex.sample(s, uv).rgb + volTex.sample(s, uv).rgb;
    if (post.effects.y > 0.0) {
        float4 d = dofTex.sample(s, uv);
        scene = mix(scene, d.rgb, saturate(d.a) * post.effects.y);
    }
    scene += extra;
    float3 bloom = bloomTex.sample(s, uv).rgb;
    float3 color = scene + bloom * post.params.y;

    // Lens flare: ghosts and a halo from the bright pass, mirrored through the centre.
    if (post.effects.z > 0.0) {
        float2 g = 1.0 - uv;
        float2 gv = (0.5 - g) * 0.42;
        float3 fl = float3(0.0);
        for (int i = 0; i < 4; i++) {
            float2 o = fract(g + gv * float(i));
            float w = pow(1.0 - saturate(length(0.5 - o) / 0.7071), 6.0);
            fl += bloomTex.sample(s, o).rgb * w * float3(0.9 + 0.1 * float(i), 0.75, 0.6 + 0.15 * float(i));
        }
        float2 hv = normalize(0.5 - g + 1e-5) * 0.42;
        float hw = pow(1.0 - saturate(length(0.5 - fract(g + hv)) / 0.7071), 5.0);
        fl += bloomTex.sample(s, fract(g + hv)).rgb * hw * 0.5;
        color += fl * post.effects.z * 0.06;
        // Sun starburst when the sun is on screen.
        if (post.sun.z > 0.0) {
            float2 d = (uv - post.sun.xy) * float2(post.params2.z, 1.0);
            float r = length(d);
            float a = atan2(d.y, d.x);
            float rays = pow(abs(cos(a * 6.0)), 40.0) * 0.6 + 0.4;
            color += float3(1.0, 0.85, 0.65) * exp(-r * 9.0) * rays * post.sun.z * post.effects.z * 0.35;
        }
    }

    // Exposure: manual factor times automatic adaptation (key luminance in sun.w / adapted luminance).
    float exposure = post.params.x;
    if (post.effects2.w > 0.0) {
        float a = max(adapt[0], 1e-4);
        exposure *= mix(1.0, clamp(max(post.sun.w, 0.01) / a, 0.5, 2.0), post.effects2.w);
    }
    color *= exposure;
    float2 q = uv - 0.5;
    q.x *= post.params2.z * 0.75 + 0.25;
    color *= 1.0 - post.params2.w * smoothstep(0.25, 0.95, length(q) * 1.35);
    color = ember_aces(color);

    // Colour grading through the 3D LUT (time-of-day and weather).
    if (post.effects2.y > 0.0) {
        float n = float(lutTex.get_width());
        float3 coord = color * ((n - 1.0) / n) + 0.5 / n;
        color = mix(color, lutTex.sample(s, coord).rgb, post.effects2.y);
    }
    // Rain streaks on the lens / in the air.
    if (post.dof.w > 0.0) {
        float2 p = float2(uv.x * 90.0 * post.params2.z, uv.y * 3.0 - time * 3.2);
        float col = floor(p.x);
        float h = ember_hash(float2(col, 1.7));
        float y = fract(p.y + h * 7.0);
        float streak = smoothstep(0.0, 0.02, y) * smoothstep(0.18, 0.02, y) * step(0.72, h);
        float xw = smoothstep(0.5, 0.0, abs(fract(p.x) - 0.5) * 2.0 - 0.6);
        color = mix(color, float3(0.75, 0.8, 0.85), streak * xw * post.dof.w * 0.18);
    }
    // Film grain (luminance-weighted, animated).
    if (post.effects.w > 0.0) {
        float gn = ember_hash(in.clip.xy + fract(time * 17.0) * 100.0) - 0.5;
        color += gn * post.effects.w * 0.05 * (1.0 - ember_luma(color) * 0.6);
    }
    return float4(saturate(color), 1.0);
}

// ===== Frame generation: motion-vector warp =====

// Builds the intermediate frame halfway between `prevTex` (frame k-1) and `curTex` (frame k)
// from the camera motion vectors of frame k (pixels at the motion texture size, prev -> cur).
// Each output pixel q samples cur at q + (1 - t) m and prev at q - t m; disocclusions (where
// the two disagree) are clamped to the neighbourhood of the current-frame sample.
kernel void ember_framegen_warp(texture2d<float, access::sample> prevTex [[texture(0)]],
                                texture2d<float, access::sample> curTex [[texture(1)]],
                                texture2d<float, access::sample> motionTex [[texture(2)]],
                                texture2d<float, access::write> outTex [[texture(3)]],
                                constant float4 &params [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) { return; }
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 size = float2(outTex.get_width(), outTex.get_height());
    float2 uv = (float2(gid) + 0.5) / size;
    float tpos = params.x;
    float2 msize = float2(motionTex.get_width(), motionTex.get_height());
    float4 mv = motionTex.sample(s, uv);
    float2 m = mv.xy / max(msize, float2(1.0)) * mv.w;   // UV units
    float2 uvCur = uv + (1.0 - tpos) * m;
    float2 uvPrev = uv - tpos * m;
    float3 c = curTex.sample(s, uvCur).rgb;
    float3 p = prevTex.sample(s, uvPrev).rgb;
    float2 tx = 1.0 / size;
    float3 n0 = curTex.sample(s, uvCur + float2(tx.x, 0)).rgb;
    float3 n1 = curTex.sample(s, uvCur - float2(tx.x, 0)).rgb;
    float3 n2 = curTex.sample(s, uvCur + float2(0, tx.y)).rgb;
    float3 n3 = curTex.sample(s, uvCur - float2(0, tx.y)).rgb;
    float3 lo = min(c, min(min(n0, n1), min(n2, n3)));
    float3 hi = max(c, max(max(n0, n1), max(n2, n3)));
    float3 pc = clamp(p, lo - 0.02, hi + 0.02);
    float agree = 1.0 - saturate(length(p - pc) * 8.0);
    float3 outC = mix(c, mix(pc, c, 0.5), agree * mv.w);
    outTex.write(float4(outC, 1.0), gid);
}

// ===== Neural graphics passes =====

// Motion-vector estimator: reconstructs the screen-space motion of each internal-resolution
// pixel from its depth and the previous frame's view-projection. Output: rg32Float in pixels
// (x, y), a = 1 when the reprojection is inside the screen and on a surface (valid history),
// 0 otherwise. Used by the MetalFX temporal scaler and the denoiser.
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

// Ambient occlusion (r): 8-direction horizon AO against the G-buffer depth. Contact shadows
// (g): a short screen-space march from each pixel towards the sun catches the small
// occluders the shadow cascades miss (kerbs, wheels under cars, window ledges).
kernel void ember_neural_ao(texture2d<float, access::read> gbuffer [[texture(0)]],
                            texture2d<float, access::write> aoTex [[texture(1)]],
                            constant float4 &params [[buffer(0)]],
                            constant FrameUniforms &frame [[buffer(1)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= aoTex.get_width() || gid.y >= aoTex.get_height()) { return; }
    float2 size = float2(aoTex.get_width(), aoTex.get_height());
    float farPlane = params.y;
    float radiusPx = params.x;
    float depth = gbuffer.read(gid).a * farPlane;
    if (depth >= farPlane * 0.999) { aoTex.write(float4(1.0, 1.0, 1.0, 1.0), gid); return; }
    float occ = 0.0;
    float ao = 1.0;
    if (params.z > 0.0) {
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
                float diff = depth - sd;
                if (diff > 0.02) {
                    float range = 1.0 - smoothstep(0.0, 1.5, diff);
                    best = max(best, range * (float(k) / 3.0));
                }
            }
            occ += best;
        }
        occ /= float(dirs);
        ao = clamp(1.0 - occ * params.z, 0.0, 1.0);
    }
    float contact = 1.0;
    if (params.w > 0.0 && depth < 60.0) {
        float2 uv = (float2(gid) + 0.5) / size;
        float3 P = frame.cameraPos.xyz + ember_view_ray(frame, uv) * depth;
        float3 N = ember_oct_decode(gbuffer.read(gid).rg);
        float3 L = normalize(frame.sunDir.xyz);
        if (dot(N, L) > 0.0) {
            float jitter = ember_ign(float2(gid));
            float3 o = P + N * 0.02;
            for (int i = 1; i <= 10; i++) {
                float tt = (float(i) - jitter) / 10.0 * 0.6;
                float3 q = o + L * tt;
                float4 c = frame.viewProjection * float4(q, 1.0);
                if (c.w <= 0.01) { break; }
                float2 quv = float2(c.x / c.w * 0.5 + 0.5, 0.5 - c.y / c.w * 0.5);
                if (any(quv < 0.0) || any(quv > 1.0)) { break; }
                uint2 qp = uint2(quv * size);
                float sceneZ = gbuffer.read(qp).a * farPlane;
                float rayZ = dot(q - frame.cameraPos.xyz, frame.cameraForward.xyz);
                float d = rayZ - sceneZ;
                if (d > 0.02 && d < 0.35) { contact = 1.0 - 0.85 * (1.0 - float(i) / 11.0); break; }
            }
            contact = mix(contact, 1.0, smoothstep(40.0, 60.0, depth));
        }
    }
    aoTex.write(float4(ao, contact, 1.0, 1.0), gid);
}
