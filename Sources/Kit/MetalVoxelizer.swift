import Foundation
import Metal
import simd
import CryptoKit

/// Bounded, source-ordered batches. Every candidate has its own output slot, so
/// overlapping faces have the same winner as a sequential CPU bake.
final class MetalVoxelizer {
    enum Library: Sendable { case automatic, source }

    struct Startup: Sendable {
        let library: String
        let deviceMS, libraryMS, pipelineMS: Double
    }

    private struct Resources: Sendable {
        let device: any MTLDevice
        let queue: any MTLCommandQueue
        let pipeline: any MTLComputePipelineState
        let startup: Startup

        init(_ policy: Library) throws {
            let begin = DispatchTime.now().uptimeNanoseconds
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
                throw StudioError("Metal voxelisation needs a GPU. Choose CPU to bake this project.")
            }
            let ready = DispatchTime.now().uptimeNanoseconds
            self.device = device
            self.queue = queue
            var path = "source"
            #if SVO_EMBEDDED_COVERAGE
            if policy == .automatic {
                if let bytes = Data(base64Encoded:EmbeddedCoverage.base64),
                   let lib = try? device.makeLibrary(data:bytes.withUnsafeBytes { DispatchData(bytes:$0) }),
                   let fn = lib.makeFunction(name:"cover") {
                    let loaded = DispatchTime.now().uptimeNanoseconds
                    if let pipeline = try? device.makeComputePipelineState(function:fn) {
                        self.pipeline = pipeline
                        startup = Startup(library:"embedded",deviceMS:Double(ready-begin)/1e6,
                                          libraryMS:Double(loaded-ready)/1e6,
                                          pipelineMS:Double(DispatchTime.now().uptimeNanoseconds-loaded)/1e6)
                        return
                    }
                }
                path = "source-fallback"
            }
            #endif
            let options = MTLCompileOptions()
            options.mathMode = .safe
            let lib = try device.makeLibrary(source: kernel, options: options)
            guard let fn = lib.makeFunction(name: "cover") else { throw StudioError("Missing Metal coverage kernel.") }
            let loaded = DispatchTime.now().uptimeNanoseconds
            pipeline = try device.makeComputePipelineState(function: fn)
            startup = Startup(library:path,deviceMS:Double(ready-begin)/1e6,
                              libraryMS:Double(loaded-ready)/1e6,
                              pipelineMS:Double(DispatchTime.now().uptimeNanoseconds-loaded)/1e6)
        }
    }

    private static let shared = Result { try Resources(.automatic) }
    private static let source = Result { try Resources(.source) }
    private let resources: Resources
    fileprivate struct Segment {
        let range: Range<Int>
        let sample: Surface
        let paint: CellPaint?
        let test: BoxTest
        let block: Int
    }
    private var segments = [Segment]()
    private var descriptors = [SIMD4<UInt32>]()
    private var planes = [SIMD4<Float>]()
    private var count = 0
    private(set) var candidates = 0
    private(set) var rechecks = 0
    private(set) var batches = 0
    static let batchSize = 1 << 20
    private static let segmentLimit = 8192
    private var tileBuffer: (any MTLBuffer)?
    private var planeBuffer: (any MTLBuffer)?
    private var keyBuffer: (any MTLBuffer)?
    private var cursor = 0
    private static let tileSize = 256

    init(_ policy: Library = .automatic) throws {
        resources = try (policy == .automatic ? Self.shared : Self.source).get()
    }

    var startup: Startup { resources.startup }

    /// Diagnostic only. The persistent benchmark keeps its single first-use
    /// measurement and schema. Run this command in a fresh process for each pair.
    static func profile(_ policy: Library,samples: Int) throws -> [String:Any] {
        var project = Project()
        project.metal = true
        func bake() throws -> (Grid,Double) {
            let start = DispatchTime.now().uptimeNanoseconds
            let surface = try Engine.grid(project,preview:false,library:policy)
            return (surface,Double(DispatchTime.now().uptimeNanoseconds-start)/1e6)
        }
        let (grid,first) = try bake()
        let details = try MetalVoxelizer(policy).startup
        let canonical = Octree.encode(grid)
        var warm = [Double]()
        for _ in 0..<samples {
            try Task.checkCancellation()
            let (candidate,time) = try bake()
            guard Octree.encode(candidate) == canonical else { throw StudioError("Metal coverage changed between bakes.") }
            warm.append(time)
        }
        project.metal = false
        guard try Octree.encode(Engine.grid(project,preview:false)) == canonical else {
            throw StudioError("Metal and CPU surface bytes disagree.")
        }
        let ordered = warm.sorted()
        let median = (ordered[(samples-1)/2]+ordered[samples/2])/2
        return ["library":details.library, "device_queue_ms":details.deviceMS, "library_ms":details.libraryMS,
                "pipeline_ms":details.pipelineMS, "first_ms":first, "warm_ms":warm, "warm_median_ms":median,
                "candidates":grid.candidates, "cells":grid.cells.count, "cpu_rechecks":grid.gpuRechecks ?? 0,
                "bytes":canonical.count, "sha256":SHA256.hash(data:canonical).map { String(format:"%02x",$0) }.joined()]
    }

    /// One source triangle's result range. Visit it before continuing to the
    /// next segment. Only ambiguous projections need a full coordinate decode.
    struct Hits: ~Copyable {
        fileprivate let segment: Segment
        fileprivate let buffer: any MTLBuffer
        fileprivate var rechecks = 0

        @inline(__always)
        mutating func forEach(_ visit: (Int) throws -> Void) rethrows {
            let output = buffer.contents().assumingMemoryBound(to: UInt32.self)
            for i in segment.range {
                let record = output[i]
                if record == .max { continue }
                let key = Int(record & 0x3fff_ffff)
                if record & 0x8000_0000 != 0 {
                    rechecks += 1
                    let center = V3(Grid.position(key)) + V3(repeating: 0.5)
                    if !segment.test.intersects(center) { continue }
                }
                try visit(key)
            }
        }
    }

    /// Single-pass meshes can span a whole batch in one triangle.
    func append(_ xs: ClosedRange<Int>, _ ys: ClosedRange<Int>, _ zs: ClosedRange<Int>,
                test: BoxTest, sample: Surface, paint: CellPaint?, cells: inout [Int: Surface]) throws {
        let total = xs.count * ys.count * zs.count
        var start = 0
        while start < total {
            if count == Self.batchSize || segments.count == Self.segmentLimit {
                try flush(into: &cells)
            }
            let n = min(Self.batchSize - count, total - start)
            enqueue(xs, ys, zs, test: test, sample: sample, paint: paint, block: 0, start: start, length: n)
            start += n
        }
    }

    func flush(into cells: inout [Int: Surface]) throws {
        guard count > 0 else { return }
        try submit()
        try consume(0) { sample, paint, hits in
            try hits.forEach { key in
                if let paint {
                    let p = Grid.position(key)
                    cells[key] = paint.sample(p.x, p.y, p.z, normal:sample.normal)
                } else {
                    cells[key] = sample
                }
                guard cells.count <= 2_000_000 else { throw StudioError("Bake exceeds two million cells. Increase cell size.") }
            }
        }
    }

    /// A clipped partition reference fits in 34³ cells including the cut
    /// margin. Keep the complete reference together, even at a batch boundary.
    func queue(_ xs: ClosedRange<Int>, _ ys: ClosedRange<Int>, _ zs: ClosedRange<Int>,
               test: BoxTest, sample: Surface, paint: CellPaint?, block: Int) -> Bool {
        let n = xs.count * ys.count * zs.count
        precondition(n <= Self.batchSize)
        guard count + n <= Self.batchSize, segments.count < Self.segmentLimit else { return false }
        enqueue(xs, ys, zs, test: test, sample: sample, paint: paint, block: block, start: 0, length: n)
        return true
    }

    /// Pull ordered segments directly from shared memory. A block can span
    /// batches. A batch can span blocks, including gaps with only solid fill.
    func cover(_ block: Int, fill: () throws -> Void,
               accept: (Surface, CellPaint?, inout Hits) throws -> Void) throws {
        while true {
            if count == 0 {
                try fill()
                guard count > 0 else { return }
                try submit()
            }
            try consume(block, accept)
            // The next reference belongs to a later block.
            if count != 0 { return }
        }
    }

    private func enqueue(_ xs: ClosedRange<Int>, _ ys: ClosedRange<Int>, _ zs: ClosedRange<Int>,
                         test: BoxTest, sample: Surface, paint: CellPaint?, block: Int, start: Int, length n: Int) {
        let offset = UInt32(planes.count)
        for p in test.intervals {
            planes.append(SIMD4(V3(p.axis),Float(p.low)))
            planes.append(SIMD4(Float(p.high),0,0,0))
        }
        segments.append(Segment(range: count..<(count+n), sample: sample, paint: paint, test: test, block: block))
        for i in stride(from: 0, to: n, by: Self.tileSize) {
            descriptors.append(SIMD4(UInt32(xs.lowerBound), UInt32(ys.lowerBound), UInt32(zs.lowerBound), UInt32(start+i)))
            descriptors.append(SIMD4(UInt32(xs.count), UInt32(ys.count), UInt32(min(Self.tileSize, n-i)), UInt32(count+i)))
            descriptors.append(SIMD4(offset, UInt32(test.intervals.count), 0, 0))
        }
        count += n
        candidates += n
    }

    private func consume(_ block: Int, _ accept: (Surface, CellPaint?, inout Hits) throws -> Void) throws {
        guard let keyBuffer else { throw StudioError("Missing Metal coverage results.") }
        assert(segments[cursor].block >= block)
        while cursor < segments.count, segments[cursor].block == block {
            try Task.checkCancellation()
            let segment = segments[cursor]
            var hits = Hits(segment: segment, buffer: keyBuffer)
            try accept(segment.sample, segment.paint, &hits)
            rechecks += hits.rechecks
            cursor += 1
        }
        if cursor == segments.count {
            segments.removeAll(keepingCapacity: true)
            cursor = 0
            count = 0
        }
    }

    private func submit() throws {
        try Task.checkCancellation()
        // Release the completed command before the next batch. The three
        // shared buffers belong to this bake and are reused only after consume.
        try autoreleasepool { try submitBatch() }
        batches += 1
        descriptors.removeAll(keepingCapacity: true)
        planes.removeAll(keepingCapacity: true)
    }

    private func submitBatch() throws {
        let device = resources.device
        func storage(_ buffer: inout (any MTLBuffer)?, _ length: Int) throws -> any MTLBuffer {
            if let buffer, buffer.length >= length { return buffer }
            guard let next = device.makeBuffer(length: length, options: .storageModeShared) else {
                throw StudioError("Unable to allocate Metal triangle data.")
            }
            buffer = next
            return next
        }
        func upload<T>(_ input: [T], _ buffer: inout (any MTLBuffer)?) throws -> any MTLBuffer {
            try input.withUnsafeBytes { raw in
                let dest = try storage(&buffer, raw.count)
                dest.contents().copyMemory(from: raw.baseAddress!, byteCount: raw.count)
                return dest
            }
        }
        let tiles = try upload(descriptors, &tileBuffer)
        let axes = try upload(planes, &planeBuffer)
        let keys = try storage(&keyBuffer, count*4)
        guard let command = resources.queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder()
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
                // The packed interval, axis and dot product each round to
                // float. Return near-boundary candidates to the original
                // double-precision CPU intervals before accepting a cell.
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
