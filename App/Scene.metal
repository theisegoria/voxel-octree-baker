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
    float c = cos(camera.y), s = sin(camera.y);
    float3 q(p.x, c*p.y+s*p.z, -s*p.y+c*p.z);
    c = cos(camera.x);
    s = sin(camera.x);
    return float3(c*q.x-s*q.z, q.y, s*q.x+c*q.z);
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
    float2 uv = (float2(id)+0.5f-size*0.5f) / min(size.x,size.y);
    uv.y *= -1;
    float3 dir = unrotate(float3(0,0,-1), camera);
    float3 origin = (float3(0.5f) + unrotate(float3(uv * (1.5f/camera.z),2.0f),camera))*side;
    if (eye.w > 0.5f) {
        origin = eye.xyz*side;
        dir = unrotate(normalize(float3(uv * (1.05f/camera.z),-1.f)),camera);
    }
    float4 hit = svo_trace(tree,origin,dir);
    float3 rgb = float3(0.085f,0.11f,0.15f);
    if (hit.w >= 0) {
        float3 cell = origin + (hit.w + 0.001f)*dir;
        float3 dist = abs(fract(cell + 0.5f) - 0.5f);
        float3 shade = abs(unrotate(float3(0,1,0),camera));
        float axis = dist.x < dist.y && dist.x < dist.z ? shade.x : dist.y < dist.z ? shade.y : shade.z;
        const int mode = int(camera.w);
        const float light = (0.72f + axis*0.32f);
        rgb = hit.xyz * light * clamp(1.35f - hit.w/(5*side),0.55f,1.f);
        const int3 voxel = clamp(int3(floor(cell)),int3(0),int3(side-1));
        if (mode == 1) {
            // Uniform-depth leaves have identical tree depths. Visualize the
            // projected level of detail in discrete distance bands instead.
            float d = saturate(hit.w/side - (eye.w > 0.5f ? 0.8f : 1.5f));
            float t = round(d*float(tree[3]))/float(tree[3]);
            float3 nearColor(0.10f,0.86f,0.99f), midColor(0.56f,0.33f,0.91f), farColor(1.f,0.61f,0.12f);
            rgb = light*(t < 0.5f ? mix(nearColor,midColor,t*2) : mix(midColor,farColor,t*2-1));
        } else if (mode == 2) {
            const uint index = svo_lookup(tree,voxel);
            if (index != 0xffffffffu) {
                const uint packedNormal = tree[tree[12]/4 + index*2 + 1];
                const float2 oct = float2(packedNormal & 255u,(packedNormal >> 8) & 255u)/127.5f-1;
                float3 n = float3(oct,1.f-abs(oct.x)-abs(oct.y));
                if (n.z < 0) n.xy = (1.f-abs(n.yx))*select(float2(1),float2(-1),n.xy<0);
                rgb = 0.5f*normalize(n)+0.5f;
            }
        } else if (mode == 4) {
            const uint index = svo_lookup(tree,voxel);
            if (index != 0xffffffffu) {
                const uint sample = tree[tree[12]/4 + index*2];
                rgb = float3(float(sample >> 24)/255.f);
            }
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
