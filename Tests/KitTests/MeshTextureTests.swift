import Foundation
import Testing
@testable import StudioKit

/// A two-row, 8-bit RGB PNG. Top: red, green. Bottom: blue, (128,64,192).
private let imageBytes = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFElEQVR4nGP4z8DAAMIM/xscDgAAHLQEfh41pHIAAAAASUVORK5CYII="

func paintTestRaster() throws -> MeshTexture.Raster {
    var remaining = 4
    let data = try #require(Data(base64Encoded:imageBytes))
    let image = try MeshTexture.Raster(data:data, mime:"image/png", remaining:&remaining)
    #expect(remaining == 0)
    #expect(throws:StudioError.self) { try MeshTexture.Raster(data:data, mime:"image/png", remaining:&remaining) }
    return image
}

@Suite struct MeshTextureTests {
    @Test func transparentPNGKeepsStraightColourAndFinishData() throws {
        // Identical RGBA texels at 8 and 16 bits. Alpha is zero then 1/255.
        for encoded in [
            "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGNQKbzJsPGkIiMADrgDC2pARH0AAAAASUVORK5CYII=",
            "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABEAYAAACksqPJAAAAGUlEQVR4nGNQUSksvHmTgWHjxpMnFRUZGQE3wwYVv9QHNQAAAABJRU5ErkJggg=="
        ] {
            var remaining = 2
            let data = try #require(Data(base64Encoded:encoded))
            let image = try MeshTexture.Raster(data:data,mime:"image/png",remaining:&remaining)
            #expect(Array(image.rgba[0...2]) == [36,113,217])
            #expect(Array(image.rgba[4...6]) == [177,201,33])
        }
    }

    @Test func texelsRespectOriginWrappingAndTextureRole() throws {
        let image = try paintTestRaster()
        let sampler = MeshTexture(image:image, s:.clamp, t:.clamp, nearest:true)
        #expect(sampler.value([-0.5,0],sRGB:true) == [1,0,0])
        #expect(sampler.value([1,0],sRGB:true) == [0,1,0])
        #expect(sampler.value([0,1.5],sRGB:true) == [0,0,1])
        let raw = sampler.value([0.75,0.75],sRGB:false)
        #expect(raw == V3(128,64,192) / 255)
        let color = sampler.value([0.75,0.75],sRGB:true)
        #expect(abs(color.x - 0.215861) < 0.00001 && abs(color.y - 0.051269) < 0.00001)
        let repeatMirror = MeshTexture(image:image, s:.tile, t:.mirror, nearest:true)
        #expect(repeatMirror.value([-0.25,-0.25],sRGB:true) == [0,1,0])
        #expect(repeatMirror.value([1,1.25],sRGB:true) == [0,0,1])
        #expect(repeatMirror.value([2,2],sRGB:true) == [1,0,0])
    }

    @Test func bilinearSeamsInterpolateLinearTexels() throws {
        let map = MeshTexture(image:try paintTestRaster(), s:.tile, t:.clamp, nearest:false)
        #expect(map.value([0,0],sRGB:true) == V3(0.5,0.5,0))
        #expect(map.value([1,0],sRGB:true) == V3(0.5,0.5,0))
        let middle = map.value([0.5,0.5],sRGB:true)
        #expect(abs(middle.x - 0.303965) < 0.00001)
        #expect(abs(middle.y - 0.262817) < 0.00001)
    }

    @Test func sharedEdgeRepeatsAtTheSameTexelInEitherDirection() throws {
        let tile = MeshTexture(image:try paintTestRaster(), s:.tile, t:.clamp, nearest:true)
        // Float weights turn 10 * 0.6 and 10 - 10 * 0.4 into values
        // on opposite sides of u=6, creating a false repeat seam.
        for reverse in [false,true] {
            let uv: [SIMD2<Float>] = reverse ? [[10,0],[0,0],[0,1]] : [[0,0],[10,0],[0,1]]
            let paint = MeshPaint(base:[1,1,1], colors:[], albedo:.init(texture:tile,uv:uv),
                                  finish:nil, roughness:1, metalness:0)
            let a = V3.zero, b = V3(10,0,0), c = V3(0,10,0)
            let face = Triangle(reverse ? b : a,reverse ? a : b,c,material:.varying(paint,0))
            let grid = try Grid([face],size:1,limit:1024)
            let sample = try #require(grid.cells[Grid.morton(6,0,0)])
            #expect(sample.color == V3(1,0,0))
        }
    }

    @Test func clippedCellsUseClosestPointOnTheSourceEdge() throws {
        let paint = MeshPaint(base:[1,1,1], colors:[[1,0,0],[0,1,0],[0,0,1]], albedo:nil,finish:nil,
                              roughness:0.5,metalness:0)
        let face = Triangle([0,0,0],[1,0,0],[0,1,0],material:.varying(paint,0))
        let frame = try GridFrame([face],size:0.25,limit:1024,scale:1,fit:false)
        let field = try #require(frame.candidate(face)?.paint)
        #expect(field.weights(at:[3.5,3.5,0.5]) == [0,0.5,0.5])
        #expect(field.weights(at:[-1,-1,0.5]) == [1,0,0])
        #expect(field.weights(at:[1.5,1.5,10]) == [0.5,0.25,0.25])
    }

    @Test func embeddedBufferViewUsesIndependentUVSetsAndFinishBytes() throws {
        let image = try #require(Data(base64Encoded:imageBytes))
        var bytes = Data()
        for v: Float in [0,0,0, 1,0,0, 0,1,0] {
            withUnsafeBytes(of:v.bitPattern.littleEndian) { bytes.append(contentsOf:$0) }
        }
        // Alternate texcoords in each interleaved vertex: blue and (128,64,192).
        for _ in 0..<3 { bytes.append(contentsOf:[0,255,255,255]) }
        let imageOffset = bytes.count
        bytes.append(image)
        let uri = "data:application/octet-stream;base64," + bytes.base64EncodedString()
        let views = [["buffer":0,"byteLength":36],
                     ["buffer":0,"byteLength":12,"byteOffset":36,"byteStride":4],
                     ["buffer":0,"byteLength":image.count,"byteOffset":imageOffset]]
        let attributes: [[String:Any]] = [
            ["bufferView":0,"componentType":5126,"type":"VEC3","count":3],
            ["bufferView":1,"componentType":5121,"normalized":true,"type":"VEC2","count":3],
            ["bufferView":1,"componentType":5121,"normalized":true,"type":"VEC2","count":3,"byteOffset":2]
        ]
        let pbr: [String:Any] = ["baseColorTexture":["index":0], "metallicRoughnessTexture":["index":0,"texCoord":1],
                                 "metallicFactor":0.5,"roughnessFactor":0.25,"baseColorFactor":[1,1,0.25,1]]
        let primitive: [String:Any] = ["attributes":["POSITION":0,"TEXCOORD_0":1,"TEXCOORD_1":2],"material":0]
        var json: [String:Any] = ["asset":["version":"2.0"], "scenes":[["nodes":[0]]], "nodes":[["mesh":0]],
                                  "meshes":[["primitives":[primitive]]], "materials":[["pbrMetallicRoughness":pbr]],
                                  "textures":[["source":0,"sampler":0]], "samplers":[["wrapS":33071,"wrapT":33071]],
                                  "buffers":[["uri":uri,"byteLength":bytes.count]],"bufferViews":views,"accessors":attributes]
        func read(_ object: [String:Any]) throws -> [Triangle] {
            try GLTF.read(JSONSerialization.data(withJSONObject:object))
        }
        json["images"] = [["bufferView":2,"mimeType":"image/png"]]
        let faces = try read(json)
        let grid = try Grid(faces,size:1/64,limit:1024)
        let sample = try #require(grid.cells[Grid.morton(1,1,0)])
        #expect(Array(sample.bytes.prefix(4)) == [0,0,136,16])
        #expect(sample.metalness == 96)
        let partitioned = try PartitionedBake.data(faces,size:1/64).0
        #expect(Octree.encode(grid) == partitioned)
        // Buffer-view offsets are relative to BIN, even when the GLB itself
        // is borrowed from another container with a nonzero start index.
        var glb = json
        glb["buffers"] = [["byteLength":bytes.count]]
        let container = try voxelGLBFixture(glb,bin:bytes)
        let slice = (Data([9,8,7]) + container).dropFirst(3)
        let textured = try GLTF.read(slice)
        #expect(try Octree.encode(Grid(textured,size:1/64,limit:1024)) == partitioned)
        glb["images"] = [["bufferView":2,"mimeType":"image/jpeg"]]
        #expect(throws:StudioError.self) { try GLTF.read(voxelGLBFixture(glb,bin:bytes)) }
        glb["images"] = [["uri":"../external.png"]]
        #expect(throws:StudioError.self) { try GLTF.read(voxelGLBFixture(glb,bin:bytes)) }
        json["images"] = [["uri":"data:image/png;base64," + imageBytes]]
        #expect(try Octree.encode(Grid(read(json),size:1/64,limit:1024)) == Octree.encode(grid))

        // Change both UV sets at corner B. A reflection swaps B with C,
        // whether inherited from a parent or applied on the mesh node.
        var repeated = json
        bytes[40] = 255
        bytes[42] = 0
        repeated["buffers"] = [["uri":"data:application/octet-stream;base64," + bytes.base64EncodedString(),
                                "byteLength":bytes.count]]
        let nodes: [[String:Any]] = [["mesh":0],["mesh":0,"scale":[-1,1,1]],["scale":[-1,1,1],"children":[3,4]],
                                     ["mesh":0],["mesh":0,"scale":[-1,1,1]]]
        repeated["nodes"] = nodes
        repeated["scenes"] = [["nodes":[0,1,2]]]
        let copies = try read(repeated)
        try #require(copies.count == 4)
        let tables = try copies.map { face in
            guard case .varying(let table, _) = face.material else { throw StudioError("Missing texture.") }
            return table
        }
        #expect(tables[0] === tables[3] && tables[1] === tables[2])
        #expect(tables[0].albedo?.uv[1] == SIMD2<Float>(1,1) && tables[1].albedo?.uv[1] == SIMD2<Float>(0,1))
        #expect(tables[0].finish?.uv[1] == SIMD2<Float>(0,1) && tables[1].finish?.uv[1] == SIMD2<Float>(1,1))

        for invalid: [String:Any] in [
            ["uri":"unlinked.png"], ["uri":"data:image/jpeg;base64," + imageBytes],
            ["bufferView":3,"mimeType":"image/png"], ["uri":"data:image/png;base64,AAAA"]
        ] {
            json["images"] = [invalid]
            #expect(throws:StudioError.self) { try read(json) }
        }
    }
}
