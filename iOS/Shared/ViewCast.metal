// Voxel View reuses the exact portable traversal. The entry point below accepts
// validated, flattened SVOB v1 bytes only. The display texture stores sRGB bytes.
#include "../../Runtime/svo_cast.metal"

static float3 room(float3 p, float3 d, float floorY, float tile, float lens, float height) {
    if (d.y >= -0.0001f) {
        return mix(float3(.78f,.80f,.82f), float3(.90f,.92f,.94f), min(1.f, d.y * 1.5f));
    }
    float distance = (floorY - p.y) / d.y;
    int2 cell = int2(floor((p + d * distance).xz / tile));
    float3 light(.62f,.60f,.56f), dark(.50f,.48f,.45f);
    float fade = min(1.f, distance * lens * 4.f / (height * tile));
    return mix(((cell.x + cell.y) & 1) == 0 ? light : dark, (light + dark) * .5f, fade);
}

kernel void view_cast(device const uint *tree [[buffer(0)]],
                      constant float4 *view [[buffer(1)]],
                      texture2d<float, access::write> colour [[texture(0)]],
                      texture2d<float, access::read> metres [[texture(1)]],
                      texture2d<float, access::write> depth [[texture(2)]],
                      texture2d<uint, access::write> cells [[texture(3)]],
                      uint2 pixel [[thread_position_in_grid]]) {
    const uint2 size(colour.get_width(), colour.get_height());
    if (any(pixel >= size)) return;
    const float2 uv = (float2(pixel) + .5f) / float2(size);
    const float x = (2.f * uv.x - 1.f) * view[1].w * (float(size.x) / float(size.y));
    const float y = (1.f - 2.f * uv.y) * view[1].w;
    const float3 origin = view[0].xyz;
    const float3 direction = normalize(view[1].xyz + view[2].xyz * x + view[3].xyz * y);
    const float4 hit = svo_trace(tree, origin, direction);
    const float z = hit.w * view[0].w * dot(view[1].xyz, direction);
    const uint2 mapSize(metres.get_width(), metres.get_height());
    const float wall = metres.read(min(uint2(uv * float2(mapSize)), mapSize - 1u)).r;
    const bool hidden = wall > 0 && (hit.w < 0 || wall <= z);
    const bool visible = hit.w >= 0 && !hidden;
    float3 rgb = hit.xyz;
    if (hidden) rgb = float3(.32f,.43f,.51f);
    else if (!visible) {
        const float3 ray = normalize(view[5].xyz + view[6].xyz * x + view[7].xyz * y);
        rgb = room(view[4].xyz, ray, view[4].w, view[5].w, view[1].w, float(size.y));
    }
    colour.write(float4(rgb, 1.f), pixel);
    depth.write(float4(visible && z > 0 ? (view[2].w * z + view[3].w) / z : 1.f), pixel);

    // Optional cell-ID attachment, used by the offscreen parity test only.
    if (!is_null_texture(cells)) {
        uint cell = 0xffffffffu;
        if (visible) {
            int side = 1 << tree[3];
            int3 p = clamp(int3(floor(origin + (hit.w + .0001f) * direction)), int3(0), int3(side - 1));
            cell = svo_lookup(tree, p);
        }
        cells.write(uint4(cell), pixel);
    }
}
