// Hardware ray-traced reflections (A13+ GPUs with Metal ray tracing). One reflection ray
// per half-resolution pixel is traced against a primitive acceleration structure built from
// the static city (one geometry per near-LOD record). Hits are shaded from the record's
// material table with the interpolated vertex normal, the sun (with a ray-traced shadow
// ray), ambient and night emissive; misses use the reflection probe or the analytic sky.
// Excluded from Simulator builds (project.yml); the renderer falls back to SSR there.
#include "ShaderCommon.h"
#include <metal_raytracing>
using namespace metal::raytracing;

struct RTRecord {
    float4 albedo;     // rgb linear albedo, w = roughness
    float4 emissive;   // rgb emissive, w = night boost
    uint4 draw;        // x = first index, y = base vertex, z = index count
};

kernel void ember_rt_reflections(texture2d<float, access::sample> sceneTex [[texture(0)]],
                                 texture2d<float, access::sample> gbufferTex [[texture(1)]],
                                 texture2d<float, access::write> outTex [[texture(2)]],
                                 texturecube<float> probeTex [[texture(3)]],
                                 constant FrameUniforms &frame [[buffer(0)]],
                                 constant ReflectionUniforms &refl [[buffer(1)]],
                                 primitive_acceleration_structure accel [[buffer(2)]],
                                 const device RTRecord *records [[buffer(3)]],
                                 const device float4 *vertices [[buffer(4)]],
                                 const device uint *indices [[buffer(5)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) { return; }
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    constexpr sampler ms(address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 size = float2(outTex.get_width(), outTex.get_height());
    float2 uv = (float2(gid) + 0.5) / size;
    float4 scene = sceneTex.sample(s, uv, level(0));
    float weight = scene.a;
    float4 gb = gbufferTex.sample(s, uv, level(0));
    float farPlane = max(refl.screen.z, 1.0);
    if (weight < 0.015 || gb.a > 0.999) { outTex.write(float4(0.0, 0.0, 0.0, 1.0), gid); return; }

    float3 eye = frame.cameraPos.xyz;
    float viewZ = gb.a * farPlane;
    float3 P = eye + ember_view_ray(frame, uv) * viewZ;
    float3 N = ember_oct_decode(gb.rg);
    float roughness = clamp(gb.b, 0.04, 1.0);
    float3 V = normalize(eye - P);
    float3 R = reflect(-V, N);
    // Glossy jitter: perturb the ray by roughness (blue-noise-ish IGN rotation).
    float j = ember_ign(float2(gid) + fract(frame.cameraPos.w * 7.0) * 64.0);
    float3 T = normalize(cross(abs(N.y) < 0.9 ? float3(0, 1, 0) : float3(1, 0, 0), N));
    float3 B = cross(N, T);
    float ang = j * 6.2831853;
    float spread = roughness * roughness * 0.35;
    R = normalize(R + (T * cos(ang) + B * sin(ang)) * spread * fract(j * 7.31));

    ray r;
    r.origin = P + N * (0.03 + viewZ * 0.001);
    r.direction = R;
    r.min_distance = 0.01;
    r.max_distance = refl.params.y * 4.0;
    intersector<triangle_data> isect;
    isect.assume_geometry_type(geometry_type::triangle);
    intersection_result<triangle_data> hit = isect.intersect(r, accel);

    float3 L = normalize(frame.sunDir.xyz);
    float3 sun = frame.sunColor.rgb * frame.sunDir.w;
    float3 color;
    if (hit.type == intersection_type::triangle) {
        RTRecord rec = records[hit.geometry_id];
        uint base = rec.draw.x + hit.primitive_id * 3u;
        uint i0 = indices[base] + rec.draw.y, i1 = indices[base + 1u] + rec.draw.y, i2 = indices[base + 2u] + rec.draw.y;
        float2 bc = hit.triangle_barycentric_coord;
        float3 n0 = vertices[i0 * 4u + 1u].xyz, n1 = vertices[i1 * 4u + 1u].xyz, n2 = vertices[i2 * 4u + 1u].xyz;
        float3 Nh = normalize(n0 * (1.0 - bc.x - bc.y) + n1 * bc.x + n2 * bc.y);
        if (dot(Nh, R) > 0.0) { Nh = -Nh; }
        float3 Ph = r.origin + R * hit.distance;
        // Sun shadow ray.
        float vis = 0.0;
        float ndl = saturate(dot(Nh, L));
        if (ndl > 0.0 && frame.sunDir.w > 0.01) {
            ray sr;
            sr.origin = Ph + Nh * 0.03;
            sr.direction = L;
            sr.min_distance = 0.01;
            sr.max_distance = 400.0;
            intersector<triangle_data> si;
            si.accept_any_intersection(true);
            si.assume_geometry_type(geometry_type::triangle);
            vis = si.intersect(sr, accel).type == intersection_type::none ? 1.0 : 0.0;
        }
        float3 amb = mix(frame.groundColor.rgb, frame.skyColor.rgb, Nh.y * 0.5 + 0.5) * frame.skyColor.a;
        float3 alb = rec.albedo.rgb;
        // Wet ground reads darker.
        if (Nh.y > 0.7) { alb *= mix(1.0, 0.6, frame.env.x); }
        color = alb * (sun * ndl * vis / PI + amb);
        float em = mix(1.0 - rec.emissive.w, 1.0, frame.env.w);
        color += rec.emissive.rgb * em;
        float fd = frame.fogColor.w * (hit.distance + viewZ);
        color = mix(color, frame.fogColor.rgb, clamp(1.0 - exp(-fd * fd), 0.0, 0.9));
    } else {
        if ((uint(frame.lightInfo.z + 0.5) & 2u) != 0u) {
            float mips = float(max(int(probeTex.get_num_mip_levels()) - 1, 0));
            color = probeTex.sample(ms, R, level(roughness * mips)).rgb;
        } else {
            color = ember_sky_radiance(frame, R, true, false);
        }
        color += sun * pow(max(dot(R, L), 0.0), mix(400.0, 8.0, roughness)) * (1.0 - roughness * 0.7) * 2.0;
    }
    float fd = frame.fogColor.w * viewZ;
    color *= 1.0 - clamp(1.0 - exp(-fd * fd), 0.0, 0.85) * 0.85;
    outTex.write(float4(max(color * weight * refl.params.x, 0.0), 1.0), gid);
}
