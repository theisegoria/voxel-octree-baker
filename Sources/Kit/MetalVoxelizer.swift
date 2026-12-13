import Foundation
import Metal
import simd

/// Bounded, source-ordered batches. Every candidate has its own output slot, so
/// overlapping faces have the same winner as a sequential CPU bake.
final class MetalVoxelizer {
    private struct Resources: Sendable {
        let device: any MTLDevice
        let queue: any MTLCommandQueue
        let pipeline: any MTLComputePipelineState

        init() throws {
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
                throw StudioError("Metal voxelisation needs a GPU. Choose CPU to bake this project.")
            }
            let options = MTLCompileOptions()
            options.mathMode = .safe
            let lib = try device.makeLibrary(source: kernel, options: options)
            guard let fn = lib.makeFunction(name: "cover") else { throw StudioError("Missing Metal coverage kernel.") }
            self.device = device
            self.queue = queue
            pipeline = try device.makeComputePipelineState(function: fn)
        }
    }

    private static let shared = Result { try Resources() }
    private let resources: Resources
    private struct Segment {
        let range: Range<Int>
        let sample: Surface
        let test: BoxTest
    }
    private var segments = [Segment]()
    private var descriptors = [SIMD4<UInt32>]()
    private var planes = [SIMD4<Float>]()
    private var count = 0
    private(set) var candidates = 0
    private(set) var rechecks = 0
    private(set) var batches = 0
    private static let batchSize = 1 << 20
    private static let tileSize = 256

    init() throws { resources = try Self.shared.get() }

    func append(_ xs: ClosedRange<Int>, _ ys: ClosedRange<Int>, _ zs: ClosedRange<Int>,
                test: BoxTest, sample: Surface, cells: inout [Int: Surface]) throws {
        let total = xs.count * ys.count * zs.count
        var start = 0
        candidates += total
        while start < total {
            if count == Self.batchSize || segments.count == 8192 {
                try flush(into: &cells)
            }
            let n = min(Self.batchSize - count, total - start)
            let offset = UInt32(planes.count)
            for p in test.intervals {
                planes.append(SIMD4(p.axis, p.low))
                planes.append(SIMD4(p.high, 0, 0, 0))
            }
            segments.append(Segment(range: count..<(count+n), sample: sample, test: test))
            for i in stride(from: 0, to: n, by: Self.tileSize) {
                descriptors.append(SIMD4(UInt32(xs.lowerBound), UInt32(ys.lowerBound), UInt32(zs.lowerBound), UInt32(start+i)))
                descriptors.append(SIMD4(UInt32(xs.count), UInt32(ys.count), UInt32(min(Self.tileSize, n-i)), UInt32(count+i)))
                descriptors.append(SIMD4(offset, UInt32(test.intervals.count), 0, 0))
            }
            count += n
            start += n
        }
    }

    func flush(into cells: inout [Int: Surface]) throws {
        guard count > 0 else { return }
        try Task.checkCancellation()
        func upload<T>(_ input: [T]) throws -> any MTLBuffer {
            try input.withUnsafeBytes { raw in
                guard let ptr = raw.baseAddress,
                      let buffer = resources.device.makeBuffer(bytes: ptr, length: raw.count, options: .storageModeShared)
                else { throw StudioError("Unable to allocate Metal triangle data.") }
                return buffer
            }
        }
        let tiles = try upload(descriptors), axes = try upload(planes)
        guard let keys = resources.device.makeBuffer(length: count*4, options: .storageModeShared),
              let command = resources.queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder()
        else { throw StudioError("Unable to submit Metal voxelisation.") }
        encoder.setComputePipelineState(resources.pipeline)
        encoder.setBuffer(tiles, offset: 0, index: 0)
        encoder.setBuffer(axes, offset: 0, index: 1)
        encoder.setBuffer(keys, offset: 0, index: 2)
        encoder.dispatchThreadgroups(MTLSize(width: descriptors.count/3, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: resources.pipeline.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        guard command.status == .completed else { throw StudioError("Metal did not complete the voxel batch.") }
        let output = keys.contents().assumingMemoryBound(to: UInt32.self)
        for segment in segments {
            try Task.checkCancellation()
            for i in segment.range {
                let record = output[i]
                if record == .max { continue }
                let key = Int(record & 0x3fff_ffff)
                if record & 0x8000_0000 != 0 {
                    rechecks += 1
                    let center = V3(Grid.position(key)) + V3(repeating: 0.5)
                    if !segment.test.intersects(center) { continue }
                }
                cells[key] = segment.sample
                guard cells.count <= 2_000_000 else { throw StudioError("Bake exceeds two million cells. Increase cell size.") }
            }
        }
        batches += 1
        segments.removeAll(keepingCapacity: true)
        descriptors.removeAll(keepingCapacity: true)
        planes.removeAll(keepingCapacity: true)
        count = 0
    }

    private static let kernel = """
    #include <metal_stdlib>
    using namespace metal;

    inline uint spread(uint v) {
        v = (v | (v << 16)) & 0x030000ffu;
        v = (v | (v <<  8)) & 0x0300f00fu;
        v = (v | (v <<  4)) & 0x030c30c3u;
        return (v | (v << 2)) & 0x09249249u;
    }

    kernel void cover(device const uint4 *tiles [[buffer(0)]],
                      device const float4 *planes [[buffer(1)]],
                      device uint *keys [[buffer(2)]],
                      uint group [[threadgroup_position_in_grid]],
                      uint lane [[thread_index_in_threadgroup]],
                      uint lanes [[threads_per_threadgroup]]) {
        uint4 origin = tiles[3*group], span = tiles[3*group+1], list = tiles[3*group+2];
        for (uint i=lane; i<span.z; i+=lanes) {
            uint index = origin.w+i, yz = index/span.x;
            uint3 cell = origin.xyz + uint3(index%span.x, yz%span.y, yz/span.y);
            float3 p = float3(cell) + 0.5f;
            bool hit = true, edge = false;
            for (uint j=0; j<list.y; ++j) {
                float4 axis = planes[list.x+2*j];
                float hi = planes[list.x+2*j+1].x;
                float value = dot(axis.xyz, p);
                // Shared Float32 interval bounds. Near either end, the CPU
                // adjudicates any last-bit difference in the dot product.
                float slack = max(1.0f,dot(abs(axis.xyz),p))*1.907348633e-6f;
                if (value < axis.w-slack || value > hi+slack) { hit = false; break; }
                edge |= value <= axis.w+slack || value >= hi-slack;
            }
            uint key = spread(cell.x) | (spread(cell.y)<<1) | (spread(cell.z)<<2);
            keys[span.w+i] = hit ? (key | (edge ? 0x80000000u : 0u)) : 0xffffffffu;
        }
    }
    """
}
