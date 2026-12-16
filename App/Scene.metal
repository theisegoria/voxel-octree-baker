#include <metal_stdlib>
using namespace metal;
struct Vertex { float3 position, normal, color; };
struct Surface { float4 position [[position]]; float3 normal, color; };

float3 rotateScene(float3 p, float4 camera) {
    float s = sin(camera.x), c = cos(camera.x);
    float3 q = float3(c*p.x+s*p.z, p.y, -s*p.x+c*p.z);
    s = sin(camera.y); c = cos(camera.y);
    return float3(q.x, c*q.y-s*q.z, s*q.y+c*q.z);
}

vertex Surface sceneVertex(const device Vertex *vertices [[buffer(0)]], constant float4 &camera [[buffer(1)]],
                          uint index [[vertex_id]]) {
    Vertex in = vertices[index];
    float3 pos = rotateScene(in.position, camera);
    float scale = min(0.78f, 0.61f * camera.w) * camera.z;
    float w = 1.0f - 0.105f * pos.z;
    float4 clip = float4(pos.x * scale / camera.w, pos.y * scale, 0.5f - 0.18f*pos.z, w);
    return { clip, rotateScene(in.normal, camera), in.color };
}

fragment float4 sceneFragment(Surface in [[stage_in]]) {
    float3 n = normalize(in.normal);
    if (n.z < 0) n = -n;
    float3 l = normalize(float3(-0.4, 0.75, 0.55));
    float diffuse = 0.48f + 0.54f * saturate(dot(n,l));
    float spec = 0.11f * pow(saturate(dot(n, normalize(l + float3(0,0,1)))), 30.0f);
    return float4(max(in.color,0.0f) * diffuse + spec,1);
}

#include "../Runtime/svo_cast.metal"

static float3 unrotate(float3 p, float4 camera) {
#pragma METAL fp math_mode(safe)
    float c = cos(camera.y), s = sin(camera.y);
    float3 q(p.x, c*p.y+s*p.z, -s*p.y+c*p.z);
    c = cos(camera.x);
    s = sin(camera.x);
    return float3(c*q.x-s*q.z, q.y, s*q.x+c*q.z);
}

struct ViewportRay { float3 origin, dir; };
static ViewportRay viewportRay(float4 camera, float4 eye, float side, float2 size, uint2 id) {
#pragma METAL fp math_mode(safe)
    float2 uv = (float2(id)+0.5f-size*0.5f) / min(size.x,size.y);
    uv.y *= -1;
    float3 dir = unrotate(float3(0,0,-1), camera);
    float3 origin = (float3(0.5f) + unrotate(float3(uv * (1.5f/camera.z),2.0f),camera))*side;
    if (eye.w > 0.5f) {
        origin = eye.xyz*side;
        dir = unrotate(normalize(float3(uv * (1.05f/camera.z),-1.f)),camera);
    }
    return {origin,dir};
}

// One exact texel per request. Rows carry the leaf address, signed entry
// faces, grid hit and original grid ray for comparison with a host reader.
kernel void rayViewportProbe(device const uint *tree [[buffer(0)]],
                             constant float4 &camera [[buffer(1)]],
                             constant float4 &eye [[buffer(2)]],
                             device const uint4 *queries [[buffer(3)]],
                             device uint4 *result [[buffer(4)]],
                             uint id [[thread_position_in_grid]]) {
    const uint4 q = queries[id];
    const auto ray = viewportRay(camera,eye,float(1u << tree[3]),float2(q.zw),q.xy);
    uint index;
    int3 voxel, faces;
    const float4 hit = svo_trace_surface(tree,ray.origin,ray.dir,index,voxel,faces);
    float3 surface = clamp(ray.origin + hit.w*ray.dir,float3(voxel),float3(voxel+1));
    // Pin the crossed axes to their integral planes, even on tied edges.
    for (int k=0;k<3;++k) if (faces[k]) surface[k] = float(voxel[k] + int(faces[k] > 0));
    result[5*id] = uint4(index,uint3(voxel));
    result[5*id+1] = uint4(as_type<uint3>(faces),as_type<uint>(hit.w));
    result[5*id+2] = as_type<uint4>(float4(surface,0));
    result[5*id+3] = as_type<uint4>(float4(ray.origin,0));
    result[5*id+4] = as_type<uint4>(float4(ray.dir,0));
}

static float3 unpackNormal(uint packed) {
    const float2 oct = float2(packed & 255u,(packed >> 8) & 255u)/127.5f-1;
    float3 n = float3(oct,1.f-abs(oct.x)-abs(oct.y));
    if (n.z < 0) n.xy = (1.f-abs(n.yx))*select(float2(1),float2(-1),n.xy<0);
    return normalize(n);
}

// Check the eight neighbours just outside the struck face. Adjacent
// walls darken creases. Opposite sides of a thin shell stay independent.
static float surfaceVisibility(device const uint *tree, int3 voxel, int3 faces) {
    const int axis = faces.x ? 0 : faces.y ? 1 : 2;
    if (!faces[axis]) return 1.f;
    int3 centre = voxel;
    centre[axis] += faces[axis];
    const int side = 1 << tree[3];
    if (centre[axis] < 0 || centre[axis] >= side) return 1.f;
    float blocked = 0;
    for (int y=-1;y<=1;++y) for (int x=-1;x<=1;++x) {
        if (x == 0 && y == 0) continue;
        int3 neighbour = centre;
        neighbour[(axis+1)%3] += x;
        neighbour[(axis+2)%3] += y;
        if (all(neighbour >= 0) && all(neighbour < side) && svo_lookup(tree,neighbour) != 0xffffffffu)
            blocked += x && y ? 0.5f : 1.f;
    }
    return 1.f - 0.10f*blocked;
}

static float3 reliefColour(device const uint *tree, uint index, int3 voxel, int3 faces,
                           float3 albedo, float3 view, float4 camera) {
    const uint address = tree[12]/4 + index*2;
    const uint props = tree[address+1];
    const float rough = float(tree[address] >> 24)/255.f;
    const float metalness = float((props >> 16) & 255u)/255.f;
    const float emission = float(props >> 24)/255.f;
    float3 normal = unpackNormal(props);
    if (dot(normal,view)<0) normal = -normal;
    const float3 face = any(faces != 0) ? normalize(float3(faces)) : view;
    const float3 n = normalize(mix(face,normal,0.79f));
    const float3 key = unrotate(normalize(float3(-0.55f,0.77f,0.58f)),camera);
    const float3 rim = unrotate(normalize(float3(0.8f,0.45f,-0.45f)),camera);
    const float diffuse = saturate((dot(n,key)+0.16f)/1.16f);
    const float specular = pow(saturate(dot(n,normalize(view+key))),mix(96.f,6.f,rough));
    const float visibility = surfaceVisibility(tree,voxel,faces);
    const float3 base = pow(albedo,float3(2.2f));
    float3 colour = base * (0.17f+0.88f*diffuse) * (1.f-0.72f*metalness);
    colour += mix(float3(0.13f),base,metalness)*specular*(1.f-0.55f*rough);
    colour += float3(0.09f,0.14f,0.21f)*pow(saturate(dot(n,rim)),2.f);
    return pow(saturate(colour*visibility+base*emission),float3(1.f/2.2f));
}

// A bounded off-screen grid keeps camera drags responsive on Retina windows.
kernel void rayViewport(device const uint *tree [[buffer(0)]],
                        constant float4 &camera [[buffer(1)]],
                        constant float4 &eye [[buffer(2)]],
                        texture2d<float,access::write> frame [[texture(0)]],
                        uint2 id [[thread_position_in_grid]]) {
    float2 size(frame.get_width(),frame.get_height());
    if (any(float2(id) >= size)) return;
    float side = float(1u << tree[3]);
    const auto ray = viewportRay(camera,eye,side,size,id);
    uint index;
    int3 voxel, faces;
    float4 hit = svo_trace_surface(tree,ray.origin,ray.dir,index,voxel,faces);
    float3 rgb = float3(0.085f,0.11f,0.15f);
    if (hit.w >= 0) {
        float3 shade = abs(unrotate(float3(0,1,0),camera));
        float axis = faces.x != 0 ? shade.x : faces.y != 0 ? shade.y : shade.z;
        const int mode = int(camera.w);
        const float light = (0.72f + axis*0.32f);
        rgb = hit.xyz * light * clamp(1.35f - hit.w/(5*side),0.55f,1.f);
        if (mode == 1) {
            // Uniform-depth leaves have identical tree depths. Visualize the
            // projected level of detail in discrete distance bands instead.
            float d = saturate(hit.w/side - (eye.w > 0.5f ? 0.8f : 1.5f));
            float t = round(d*float(tree[3]))/float(tree[3]);
            float3 nearColor(0.10f,0.86f,0.99f), midColor(0.56f,0.33f,0.91f), farColor(1.f,0.61f,0.12f);
            rgb = light*(t < 0.5f ? mix(nearColor,midColor,t*2) : mix(midColor,farColor,t*2-1));
        } else if (mode == 2) {
            rgb = 0.5f*unpackNormal(tree[tree[12]/4 + index*2 + 1])+0.5f;
        } else if (mode == 4) {
            rgb = float3(float(tree[tree[12]/4 + index*2] >> 24)/255.f);
        } else if (mode == 5) {
            rgb = reliefColour(tree,index,voxel,faces,hit.xyz,-ray.dir,camera);
        } else if (mode == 3) {
            if (tree[3] <= 6u) rgb = light*float3(0.08f,0.70f,0.85f);
            else {
                const uint3 prefix = uint3(voxel) >> (tree[3]-5u);
                const uint hash = prefix.x*73856093u ^ prefix.y*19349663u ^ prefix.z*83492791u;
                rgb = light*(float3(hash & 255u,(hash>>8) & 255u,(hash>>16) & 255u)/340.f + 0.2f);
            }
        }
    }
    frame.write(float4(rgb,1),id);
}
