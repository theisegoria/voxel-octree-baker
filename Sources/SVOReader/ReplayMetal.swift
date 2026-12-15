import Foundation
import Metal

/// One immutable tree upload per opened file. Geometry, colours and depth stay
/// on the GPU. Tests can supply an offscreen colour texture and a cell attachment.
public final class ReplayMetal {
    public let device: MTLDevice
    private let tree: MTLBuffer
    private let pipeline: MTLComputePipelineState
    private let queue: MTLCommandQueue
    private var projected: MTLTexture?
    private var map: MTLTexture?
    private var previousDepth: ReplayDepth?
    public var projectedDepth: MTLTexture? { projected }

    public init?(device: MTLDevice, library: MTLLibrary, file: OctreeFile) {
        guard file.byteCount <= device.maxBufferLength, let queue = device.makeCommandQueue(),
              let function = library.makeFunction(name: "view_cast"),
              let pipeline = try? device.makeComputePipelineState(function: function),
              let tree = file.withBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) })
        else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        self.tree = tree
    }

    private func depthMap(_ depth: ReplayDepth?) -> MTLTexture? {
        if let map, depth == previousDepth { return map }
        let width = depth?.width ?? 1, height = depth?.height ?? 1
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: width, height: height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        (depth?.metres ?? [0]).withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: width * MemoryLayout<Float>.stride)
        }
        map = texture
        previousDepth = depth
        return texture
    }

    /// Encodes only. The presenter owns presentation and commit. Use a single serial owner.
    public func encode(_ scene: ReplayScene, into colour: MTLTexture, cells: MTLTexture? = nil) -> MTLCommandBuffer? {
        let width = colour.width, height = colour.height
        if let cells, cells.width != width || cells.height != height || cells.pixelFormat != .r32Uint { return nil }
        if projected?.width != width || projected?.height != height {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: width, height: height, mipmapped: false)
            desc.storageMode = .shared
            desc.usage = [.shaderWrite, .shaderRead]
            projected = device.makeTexture(descriptor: desc)
        }
        guard let projected, let depth = depthMap(scene.depth), let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(tree, offset: 0, index: 0)
        scene.parameters.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
        encoder.setTexture(colour, index: 0)
        encoder.setTexture(depth, index: 1)
        encoder.setTexture(projected, index: 2)
        encoder.setTexture(cells, index: 3)
        let w = pipeline.threadExecutionWidth
        let h = min(8, pipeline.maxTotalThreadsPerThreadgroup / w)
        encoder.dispatchThreadgroups(MTLSize(width: (width + w - 1) / w, height: (height + h - 1) / h, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        encoder.endEncoding()
        return command
    }
}
