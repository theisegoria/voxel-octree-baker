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

// Near a shared edge, two different crossing times can round to the
// same float. Compare their residuals at the same parameter instead of
// stepping over a thin visible neighbour. FastTwoSum retains the low
// part of (plane - p) and fma retains the low part of the ray product.
static float svo_residual(float p, float d, float plane, float reference) {
#pragma METAL fp math_mode(safe)
    const float delta = plane-p;
    const float tail = abs(p) > abs(plane) ? plane - (delta+p) : -p - (delta-plane);
    return (fma(-reference,d,delta)+tail) * (d < 0.f ? -1.f : 1.f);
}

static int svo_plane_order(float3 p, float3 d, int k, float plane, float t,
                           int other, float otherPlane, float reference) {
#pragma METAL fp math_mode(safe)
    if (other < 0 || abs(t-reference) > max(abs(t),abs(reference))*8.f*FLT_EPSILON)
        return int(t > reference) - int(t < reference);
    const float a = svo_residual(p[k],d[k],plane,reference)*abs(d[other]);
    const float b = svo_residual(p[other],d[other],otherPlane,reference)*abs(d[k]);
    return int(a > b) - int(a < b);
}

// Surface inspection uses the cell visited by the DDA. Sampling the ray
// again just beyond a hit can cross a second plane in the same pixel.
static float4 svo_trace_surface(device const uint *data, float3 p, float3 d, thread uint &cell,
                                thread int3 &voxel, thread int3 &entryFaces) {
    cell = 0xffffffffu;
    voxel = int3(0);
    entryFaces = int3(0);
    const float4 miss = float4(0,0,0,-1);
    // Explicit exponent checks also work in a fast-math pipeline.
    const uint exponent = 0x7f800000u;
    if (any((as_type<uint3>(p) & exponent) == exponent) ||
        any((as_type<uint3>(d) & exponent) == exponent)) return miss;
    const int side = 1 << data[3];
    float first = 0, firstPlane = 0;
    int firstAxis = -1;
    float3 next(MAXFLOAT);
    int3 step(0);
    for (int k = 0; k < 3; ++k) {
        if (d[k] == 0) {
            if (p[k] < 0 || p[k] >= side) return miss;
            continue;
        }
        step[k] = d[k] > 0 ? 1 : -1;
        const float plane = step[k] > 0 ? 0.f : float(side);
        const float t = (plane-p[k])/d[k];
        if (svo_plane_order(p,d,k,plane,t,firstAxis,firstPlane,first) > 0) {
            first = t;
            firstAxis = k;
            firstPlane = plane;
        }
    }
    if (all(step == 0) || (as_type<uint>(first) & exponent) == exponent) return miss;
    const float3 entry = p + first*d;
    for (int k = 0; k < 3; ++k) {
        // A stationary coordinate belongs to [lo,hi). On a moving axis
        // choose the cell just ahead, including exact negative entries.
        const float value = step[k] < 0 ? ceil(entry[k])-1.f : floor(entry[k]);
        voxel[k] = int(clamp(value,0.f,float(side-1)));
        if (!step[k]) continue;
        float boundary = float(voxel[k] + int(step[k] < 0));
        // Resolve near-plane rounding using the ray parameters themselves.
        if (svo_plane_order(p,d,k,boundary,(boundary-p[k])/d[k],firstAxis,firstPlane,first) > 0) {
            voxel[k] -= step[k];
        } else {
            const float ahead = boundary + float(step[k]);
            if (svo_plane_order(p,d,k,ahead,(ahead-p[k])/d[k],firstAxis,firstPlane,first) <= 0)
                voxel[k] += step[k];
        }
        if (voxel[k] < 0 || voxel[k] >= side) return miss;
        boundary = float(voxel[k] + int(step[k] < 0));
        if (svo_plane_order(p,d,k,boundary,(boundary-p[k])/d[k],firstAxis,firstPlane,first) == 0)
            entryFaces[k] = -step[k];
        next[k] = (float(voxel[k] + int(step[k] > 0)) - p[k]) / d[k];
    }
    for (int i = 0; i <= 3*side; ++i) {
        const uint index = svo_lookup(data,voxel);
        if (index != 0xffffffffu) {
            cell = index;
            const uint rgb = data[data[12]/4 + index*2];
            return float4(float3(rgb & 255u, (rgb >> 8) & 255u, (rgb >> 16) & 255u)/255.f,first);
        }
        first = min(next.x,min(next.y,next.z));
        if (first >= MAXFLOAT) return miss;
        // Use the wider mask only to locate candidates for refinement.
        // Advance together exclusively on a true tied crossing.
        const int3 near = select(int3(0),int3(1),next <= first*(1.f+8.f*FLT_EPSILON));
        int3 advance = near * step;
        if (near.x+near.y+near.z > 1) {
            int owner = near.x ? 0 : 1;
            const float3 plane = float3(voxel + select(int3(0),int3(1),step > 0));
            for (int k = 1; k < 3; ++k) if (near[k] && k != owner) {
                const int order = svo_plane_order(p,d,k,plane[k],next[k],owner,plane[owner],next[owner]);
                if (order < 0) {
                    advance = int3(0);
                    advance[k] = step[k];
                    owner = k;
                } else if (order > 0) advance[k] = 0;
                else advance[k] = step[k];
            }
            first = next[owner];
        }
        voxel += advance;
        if (any(voxel < 0) || any(voxel >= side)) return miss;
        entryFaces = -advance;
        for (int k = 0; k < 3; ++k) if (advance[k]) {
            next[k] = (float(voxel[k] + int(step[k] > 0)) - p[k]) / d[k];
        }
    }
    return miss;
}

static float4 svo_trace_cell(device const uint *data, float3 p, float3 d, thread uint &cell) {
    int3 voxel, entryFaces;
    return svo_trace_surface(data,p,d,cell,voxel,entryFaces);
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
