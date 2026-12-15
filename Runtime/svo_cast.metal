#include <metal_stdlib>
using namespace metal;

// Bind an SVOB mapping validated on the CPU. Rays are pairs of float4s in grid
// coordinates. Output is (sRGB, ray parameter), with w = -1 for an empty ray.
static uint svo_lookup(device const uint *data, int3 p) {
    uint slot = 0;
    for (int k = int(data[3]) - 1; k >= 0; --k) {
        const uint at = 32 + 2 * slot;
        const uint mask = data[at] & 255u;
        const int3 signs = (p >> k) & 1;
        const uint bit = 1u << (signs.x + 2*signs.y + 4*signs.z);
        if (!(mask & bit)) return 0xffffffffu;
        const uint base = data[at + 1];
        const uint limit = k == 0 ? data[5] : data[4];
        const uint rank = popcount(mask & (bit - 1u));
        if (base >= limit || rank >= limit - base) return 0xffffffffu;
        slot = base + rank;
    }
    return slot;
}

static float4 svo_trace_cell(device const uint *data, float3 p, float3 d, thread uint &cell) {
    cell = 0xffffffffu;
    const float4 miss = float4(0,0,0,-1);
    const int side = 1 << data[3];
    float first = 0, last = MAXFLOAT;
    float3 next(MAXFLOAT), delta(MAXFLOAT);
    int3 step(0);
    for (int k = 0; k < 3; ++k) {
        if (d[k] == 0) {
            if (p[k] < 0 || p[k] >= side) return miss;
            continue;
        }
        const float a = -p[k]/d[k], b = (float(side)-p[k])/d[k];
        first = max(first,min(a,b));
        last = min(last,max(a,b));
        delta[k] = abs(1.f/d[k]);
        step[k] = d[k] > 0 ? 1 : -1;
    }
    if (first >= last || last == MAXFLOAT) return miss;
    int3 voxel = clamp(int3(floor(p + (first + 0.0001f)*d)),int3(0),int3(side-1));
    for (int k = 0; k < 3; ++k)
        if (step[k]) next[k] = (float(voxel[k] + int(step[k] > 0)) - p[k]) / d[k];
    for (int i = 0; i <= 3*side; ++i) {
        const uint index = svo_lookup(data,voxel);
        if (index != 0xffffffffu) {
            cell = index;
            const uint rgb = data[data[12]/4 + index*2];
            return float4(float3(rgb & 255u, (rgb >> 8) & 255u, (rgb >> 16) & 255u)/255.f,first);
        }
        first = min(next.x,min(next.y,next.z));
        if (first >= last) return miss;
        for (int k = 0; k < 3; ++k) if (next[k] <= first) {
            voxel[k] += step[k];
            if (voxel[k] < 0 || voxel[k] >= side) return miss;
            next[k] += delta[k];
        }
    }
    return miss;
}

static float4 svo_trace(device const uint *data, float3 p, float3 d) {
    uint cell;
    return svo_trace_cell(data, p, d, cell);
}

kernel void svo_cast(device const uint *data [[buffer(0)]],
                     device const float4 *rays [[buffer(1)]],
                     device float4 *hits [[buffer(2)]],
                     constant uint &rayCount [[buffer(3)]],
                     uint id [[thread_position_in_grid]]) {
    if (id >= rayCount) return;
    const float3 p = rays[2*id].xyz, d = rays[2*id+1].xyz;
    hits[id] = svo_trace(data,p,d);
}
