#include <metal_stdlib>
using namespace metal;

// Bind an SVOB mapping validated on the CPU. Rays are pairs of float4s in grid
// coordinates. Output is (sRGB, ray parameter), with w = -1 for an empty ray.
static uint svo_lookup_extent(device const uint *data, int3 p, thread int &emptyLevel) {
    uint slot = 0;
    for (int k = int(data[3]) - 1; k >= 0; --k) {
        const uint at = 32 + 2 * slot;
        const uint mask = data[at] & 255u;
        const int3 signs = (p >> k) & 1;
        const uint bit = 1u << (signs.x + 2*signs.y + 4*signs.z);
        if (!(mask & bit)) { emptyLevel = k; return 0xffffffffu; }
        const uint base = data[at + 1];
        const uint limit = k == 0 ? data[5] : data[4];
        const uint rank = popcount(mask & (bit - 1u));
        if (base >= limit || rank >= limit - base) return 0xffffffffu;
        slot = base + rank;
    }
    return slot;
}

static uint svo_lookup(device const uint *data, int3 p) {
    int unused;
    return svo_lookup_extent(data,p,unused);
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

// Return the coordinate just ahead of an entry plane and the crossed
// face on this axis. A stationary coordinate belongs to [lo,hi).
static int2 svo_coordinate(float3 p, float3 d, int k, int step, int side,
                           int owner, float plane, float t) {
    if (!step) return int2(int(floor(p[k])),0);
    if (k == owner) return int2(int(plane)-int(step < 0),-step);
    const float point = fma(t,d[k],p[k]);
    const float edge = round(point);
    const float bound = 8.f*FLT_EPSILON*(abs(t*d[k])+abs(p[k])+1.f);
    if (abs(point-edge) > bound)
        return int2(int(clamp(floor(point),-1.f,float(side))),0);
    const float nearby = clamp(edge,-1.f,float(side+1));
    const int order = svo_plane_order(p,d,k,nearby,(nearby-p[k])/d[k],owner,plane,t);
    return int2(int(nearby)-int(step < 0)-(order > 0 ? step : 0),order == 0 ? -step : 0);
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
    for (int i = 0; i <= 3*side; ++i) {
        for (int k = 0; k < 3; ++k) {
            const int2 hit = svo_coordinate(p,d,k,step[k],side,firstAxis,firstPlane,first);
            voxel[k] = hit.x;
            entryFaces[k] = hit.y;
        }
        if (any(voxel < 0) || any(voxel >= side)) return miss;
        int level = 0;
        const uint index = svo_lookup_extent(data,voxel,level);
        if (index != 0xffffffffu) {
            cell = index;
            const uint rgb = data[data[12]/4 + index*2];
            return float4(float3(rgb & 255u, (rgb >> 8) & 255u, (rgb >> 16) & 255u)/255.f,first);
        }
        // The entire absent child is empty. Advance directly to its exit,
        // then resolve the first unit cell on the other side of that plane.
        const int3 lower = (voxel >> level) << level;
        const float3 plane = float3(lower + select(int3(0),int3(1 << level),step > 0));
        const float3 next = select(float3(MAXFLOAT),(plane-p)/select(d,float3(1.f),step == 0),step != 0);
        first = min(next.x,min(next.y,next.z));
        if (first >= MAXFLOAT) return miss;
        // Use the wider mask only to locate candidates for refinement.
        // Advance together exclusively on a true tied crossing.
        const int3 near = select(int3(0),int3(1),next <= first*(1.f+8.f*FLT_EPSILON));
        firstAxis = near.x ? 0 : (near.y ? 1 : 2);
        if (near.x+near.y+near.z > 1) {
            for (int k = 1; k < 3; ++k) if (near[k] && k != firstAxis &&
                svo_plane_order(p,d,k,plane[k],next[k],firstAxis,plane[firstAxis],next[firstAxis]) < 0) firstAxis = k;
        }
        first = next[firstAxis];
        firstPlane = plane[firstAxis];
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
