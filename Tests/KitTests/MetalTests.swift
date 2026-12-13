import Foundation
import Metal
import Testing
@testable import StudioKit

@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func metalAndCPUAgreeOnRayDepthAndColor() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let file = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Runtime/svo_cast.metal")
    let library = try device.makeLibrary(source: String(contentsOf: file, encoding: .utf8), options: nil)
    let shader = try #require(library.makeFunction(name: "svo_cast"))
    let pipeline = try device.makeComputePipelineState(function: shader)
    let tree = try Octree(data: Octree.encode(Engine.grid(Project(), preview: false)))
    let side = 1 << tree.depth
    var rays = [SIMD4<Float>]()
    var expected = [SIMD4<Float>]()
    for y in 0..<side {
        for x in 0..<side {
            let origin = V3(Float(x) + 0.5,Float(y) + 0.5,-1)
            let direction = V3(0,0,1)
            rays.append(SIMD4(origin,0))
            rays.append(SIMD4(direction,0))
            if let hit = tree.cast(from: origin, direction: direction) {
                let rgb = V3(Float(tree.bytes[hit.offset]),Float(tree.bytes[hit.offset+1]),Float(tree.bytes[hit.offset+2])) / 255
                expected.append(SIMD4(rgb,hit.distance))
            } else { expected.append(SIMD4(0,0,0,-1)) }
        }
    }
    let mapping = tree.bytes.withUnsafeBytes { bytes in
        device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
    }
    let input = rays.withUnsafeBytes { bytes in
        device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
    }
    let output = try #require(device.makeBuffer(length: expected.count * 16, options: .storageModeShared))
    let queue = try #require(device.makeCommandQueue())
    let command = try #require(queue.makeCommandBuffer())
    let encoder = try #require(command.makeComputeCommandEncoder())
    encoder.setComputePipelineState(pipeline)
    encoder.setBuffer(mapping,offset:0,index:0)
    encoder.setBuffer(input,offset:0,index:1)
    encoder.setBuffer(output,offset:0,index:2)
    var count = UInt32(expected.count)
    encoder.setBytes(&count,length:4,index:3)
    encoder.dispatchThreads(MTLSize(width:expected.count,height:1,depth:1),
                            threadsPerThreadgroup:MTLSize(width:pipeline.threadExecutionWidth,height:1,depth:1))
    encoder.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    try #require(command.status == .completed)
    let results = output.contents().bindMemory(to: SIMD4<Float>.self, capacity: expected.count)
    let mismatches = expected.indices.filter { i in
        (0..<4).contains { abs(expected[i][$0] - results[i][$0]) > 0.0001 || !results[i][$0].isFinite }
    }
    #expect(mismatches.isEmpty)
}

@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func rayViewportMatchesCPUOccupancy() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let traversal = try String(contentsOf:root.appendingPathComponent("Runtime/svo_cast.metal"),encoding:.utf8)
    let source = try String(contentsOf:root.appendingPathComponent("App/Scene.metal"),encoding:.utf8)
        .replacingOccurrences(of:"#include \"../Runtime/svo_cast.metal\"",with:traversal)
    let library = try device.makeLibrary(source:source,options:nil)
    let shader = try #require(library.makeFunction(name:"rayViewport"))
    let pipeline = try device.makeComputePipelineState(function:shader)
    let tree = try Engine.baked(Project())
    let side = 1 << tree.depth
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:side,height:side,mipmapped:false)
    descriptor.storageMode = .shared
    descriptor.usage = [.shaderWrite]
    let texture = try #require(device.makeTexture(descriptor:descriptor))
    let mapping = tree.bytes.withUnsafeBytes { bytes in
        device.makeBuffer(bytes:bytes.baseAddress!,length:bytes.count,options:.storageModeShared)
    }
    let queue = try #require(device.makeCommandQueue())
    let command = try #require(queue.makeCommandBuffer())
    let encoder = try #require(command.makeComputeCommandEncoder())
    var camera = SIMD4<Float>(0,0,1.5,0)
    encoder.setComputePipelineState(pipeline)
    encoder.setBuffer(mapping,offset:0,index:0)
    encoder.setBytes(&camera,length:16,index:1)
    var eye = SIMD4<Float>.zero
    encoder.setBytes(&eye,length:16,index:2)
    encoder.setTexture(texture,index:0)
    encoder.dispatchThreads(MTLSize(width:side,height:side,depth:1),threadsPerThreadgroup:MTLSize(width:8,height:8,depth:1))
    encoder.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    try #require(command.status == .completed)
    var pixel = [UInt8](repeating:0,count:side*side*4)
    pixel.withUnsafeMutableBytes { bytes in
        texture.getBytes(bytes.baseAddress!,bytesPerRow:side*4,from:MTLRegionMake2D(0,0,side,side),mipmapLevel:0)
    }
    var errors = 0, occupied = 0
    for y in 0..<side {
        for x in 0..<side {
            let p = V3(Float(x) + 0.5,Float(side-y) - 0.5,Float(side) * 2.5)
            let hit = tree.cast(from:p,direction:V3(0,0,-1)) != nil
            let offset = 4 * (y * side + x)
            let empty = abs(Int(pixel[offset]) - 38) <= 1 && abs(Int(pixel[offset+1]) - 28) <= 1 &&
                abs(Int(pixel[offset+2]) - 22) <= 1
            if hit { occupied += 1 }
            if (hit == empty) || pixel[offset + 3] != 255 { errors += 1 }
        }
    }
    #expect(occupied > 0)
    #expect(occupied < side * side)
    #expect(errors == 0)
}
