import Foundation
import Metal

/// Both viewport kernels bind the tree read-only. The uploader completes all
/// writes before publication and always allocates a new buffer for the next edit.
public struct ViewerMapping: @unchecked Sendable {
    let buffer: MTLBuffer
    public var device: MTLDevice { buffer.device }

    fileprivate init(_ buffer: MTLBuffer) { self.buffer = buffer }

    public init?(copying snapshot: EngineExportSnapshot, device: MTLDevice) {
        guard let buffer = snapshot.viewportBytes.withUnsafeBytes({ bytes -> MTLBuffer? in
            guard let address = bytes.baseAddress else { return nil }
            return device.makeBuffer(bytes: address, length: bytes.count, options: .storageModeShared)
        }) else { return nil }
        self.init(buffer)
    }

    public func bind(to encoder: MTLComputeCommandEncoder) {
        encoder.setBuffer(buffer, offset: 0, index: 0)
    }
}

/// One serial worker per window. Keep chunk comparisons, buffer copies, kernel
/// compilation and the GPU completion wait off the main actor. The old frame
/// stays drawable on its own queue until the entire new frame is ready.
public actor ViewerBaker {
    private var queue: MTLCommandQueue?
    private var chunks: ViewerUpload?

    public init() {}
    init(queue: MTLCommandQueue) { self.queue = queue }

    public func clear() {
        if !Task.isCancelled { chunks = nil }
    }

    public func bake(_ project: Project, mode: Int, previous: Preview?) throws -> (preview: Preview, mapping: ViewerMapping?) {
        try Task.checkCancellation()
        do {
            let preview = try Engine.preview(project, mode: mode, time: 0.25, previous: previous)
            let mapping = try stage(preview)
            try Task.checkCancellation()
            return (preview, mapping)
        } catch {
            chunks = nil
            throw error
        }
    }

    func stage(_ preview: Preview) throws -> ViewerMapping? {
        try Task.checkCancellation()
        guard let snapshot = preview.engineSnapshot else { chunks = nil; return nil }
        if queue == nil { queue = MTLCreateSystemDefaultDevice()?.makeCommandQueue() }
        guard let queue else { return nil }
        if let publication = preview.publication {
            do {
                let cache = try chunks ?? ViewerUpload(queue: queue)
                let buffer = try cache.upload(publication)
                chunks = cache
                return ViewerMapping(buffer)
            } catch {
                // Devices without the relocation kernel can use a full copy.
                try Task.checkCancellation()
            }
        }
        chunks = nil
        return ViewerMapping(copying: snapshot, device: queue.device)
    }
}

/// One cache per viewport and command queue. Each prefix owns two ranges of a
/// packed buffer. A new mapping lets in-flight pick and render commands retain
/// their exact generation without writing into a live buffer.
public final class ViewerUpload {
    private struct Slice {
        let entry: StreamedOctree.Entry
        let node, leaf: UInt32
    }
    private let queue: MTLCommandQueue
    private var pipeline: MTLComputePipelineState?
    private var previous: Data?
    private var oldAttributes: UInt32 = 0
    private var mapping: MTLBuffer?
    private var slots = [Int:Slice]()
    public private(set) var payloadBytes = 0
    public private(set) var controlBytes = 0
    public private(set) var reused = 0

    // The renderer and its measurement kernel both use global v1 node and
    // attribute indices. Adjust them on the GPU when an earlier block shrinks.
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void relocate(device const uint2 *oldTree [[buffer(0)]],
                         device uint2 *newTree [[buffer(1)]],
                         device const uint4 *ranges [[buffer(2)]],
                         uint group [[threadgroup_position_in_grid]],
                         uint lane [[thread_index_in_threadgroup]]) {
        uint4 n = ranges[group*2], a = ranges[group*2+1];
        for (uint i=lane; i<n.z; i+=64) {
            uint2 node = oldTree[16+n.x+i];
            node.y += (node.x & 0xff00u) ? a.y-a.x : n.y-n.x;
            newTree[16+n.y+i] = node;
        }
        for (uint i=lane; i<a.z; i+=64)
            newTree[a.w+a.y+i] = oldTree[n.w+a.x+i];
    }
    """

    public init(queue: MTLCommandQueue) throws {
        self.queue = queue
    }

    /// A first upload is a single copy. Only a later edit with reusable chunks
    /// needs the relocation kernel.
    private func relocationPipeline() throws -> MTLComputePipelineState {
        if let pipeline { return pipeline }
        let library = try queue.device.makeLibrary(source:Self.source,options:nil)
        guard let function = library.makeFunction(name:"relocate") else {
            throw StudioError("Cannot initialise the voxel chunk uploader.")
        }
        let state = try queue.device.makeComputePipelineState(function:function)
        pipeline = state
        return state
    }

    public func upload(_ publication: SolidPublication) throws -> MTLBuffer {
        try upload(publication.stream)
    }

    func upload(_ stream: StreamedOctree) throws -> MTLBuffer {
        let canonical = stream.flattened
        let failure = StudioError("Cannot prepare the updated Metal octree.")
        let attributes = stream.tree.attributeStart, directory = stream.tree.directoryStart
        guard let target = queue.device.makeBuffer(length:directory,options:.storageModeShared) else { throw failure }
        // Only the header, nodes and attributes are used by the viewport.
        var uploaded = 0, updated = [Int:Slice](), ranges = [SIMD4<UInt32>]()
        updated.reserveCapacity(stream.tree.chunks - 1)
        let initial = slots.isEmpty
        try canonical.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
            func word(_ offset: Int) -> Int {
                Int(UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:offset,as:UInt32.self)))
            }
            func copy(_ at: Int, _ count: Int) {
                if count == 0 { return }
                target.contents().advanced(by:at).copyMemory(from:raw.baseAddress!.advanced(by:at),byteCount:count)
                uploaded += count
            }
            copy(0,initial ? directory : 128)
            var index = 0
            for e in stream.entries where !e.isEmpty {
                if index.isMultiple(of: 256) { try Task.checkCancellation() }
                let at = directory + index*24
                index += 1
                guard word(at) == e.prefix, word(at+12) == e.nodes, word(at+20) == e.leaves else { throw failure }
                let node = UInt32(word(at+8)), leaf = UInt32(word(at+16))
                if e.level != 0 {
                    updated[e.prefix] = Slice(entry:e,node:node,leaf:leaf)
                    // Versions alone are not unique across separate documents.
                    if let prior = slots[e.prefix], let previous, prior.entry.version == e.version,
                       prior.entry.nodes == e.nodes, prior.entry.leaves == e.leaves, prior.entry.crc == e.crc,
                       previous[prior.entry.offset..<(prior.entry.offset+e.byteCount)] ==
                           stream.bytes[e.offset..<(e.offset+e.byteCount)] {
                        ranges.append(SIMD4(prior.node,node,UInt32(e.nodes),oldAttributes))
                        ranges.append(SIMD4(prior.leaf,leaf,UInt32(e.leaves),UInt32(attributes/8)))
                        continue
                    }
                }
                if initial { continue }
                copy(128+Int(node)*8,e.nodes*8)
                copy(attributes+Int(leaf)*8,e.leaves*8)
            }
        }
        let planSize = ranges.count * MemoryLayout<SIMD4<UInt32>>.stride
        if !ranges.isEmpty {
            try Task.checkCancellation()
            let pipeline = try relocationPipeline()
            guard let mapping,
                  let plan = queue.device.makeBuffer(bytes:ranges,length:planSize,options:.storageModeShared),
                  let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder()
            else { throw failure }
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(mapping,offset:0,index:0)
            encoder.setBuffer(target,offset:0,index:1)
            encoder.setBuffer(plan,offset:0,index:2)
            encoder.dispatchThreadgroups(MTLSize(width:ranges.count/2,height:1,depth:1),
                                         threadsPerThreadgroup:MTLSize(width:64,height:1,depth:1))
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed else { throw failure }
        }
        payloadBytes = uploaded - 128
        controlBytes = 128 + planSize
        reused = ranges.count/2
        mapping = target
        slots = updated
        previous = updated.isEmpty ? nil : stream.bytes
        oldAttributes = UInt32(attributes/8)
        return target
    }
}
