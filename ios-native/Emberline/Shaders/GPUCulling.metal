// GPU-driven culling of the static city: one thread per draw record tests the record's AABB
// against the view frustum, picks the LOD from the main camera distance and either encodes an
// indexed draw into the indirect command buffer or resets the command. The render encoder
// then executes the ICB per material range (pipeline state and buffers are inherited).
// Excluded from Simulator builds (project.yml); the renderer culls on the CPU there.
#include "ShaderCommon.h"

struct ICBContainer {
    command_buffer cmds [[id(0)]];
};

kernel void ember_cull(const device CullRecord *records [[buffer(0)]],
                       constant CullUniforms &cu [[buffer(1)]],
                       device ICBContainer &icb [[buffer(2)]],
                       device uint *indices [[buffer(3)]],
                       uint gid [[thread_position_in_grid]]) {
    if (gid >= cu.info.x) { return; }
    CullRecord r = records[gid];
    render_command cmd(icb.cmds, gid);
    bool visible = r.boundsMax.w <= float(cu.info.z) + 0.5;
    float lod = r.boundsMin.w;
    if (visible && lod > -0.5) {
        float3 d = max(max(r.boundsMin.xyz - cu.camera.xyz, float3(0.0)), cu.camera.xyz - r.boundsMax.xyz);
        int want = length(d) < cu.camera.w ? 0 : 1;
        visible = int(lod + 0.5) == want;
    }
    if (visible) {
        for (int i = 0; i < 6; i++) {
            float4 p = cu.planes[i];
            float3 v = float3(p.x >= 0.0 ? r.boundsMax.x : r.boundsMin.x,
                              p.y >= 0.0 ? r.boundsMax.y : r.boundsMin.y,
                              p.z >= 0.0 ? r.boundsMax.z : r.boundsMin.z);
            if (dot(p.xyz, v) + p.w < 0.0) { visible = false; break; }
        }
    }
    if (visible) {
        cmd.draw_indexed_primitives(primitive_type::triangle, r.draw.x, indices + r.draw.y, 1u, r.draw.z, 0u);
    } else {
        cmd.reset();
    }
}
