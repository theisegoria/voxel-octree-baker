import Foundation
import Testing
@testable import StudioKit

@Suite struct GLTFColorTests {
    /// The panel's vertices are stored blue, red, green and indexed red, green, blue.
    /// Integer VEC3s share a padded POSITION record. Integer VEC4s are tightly packed.
    func scene(_ type: Int, _ lanes: Int, cube: Bool = false, material: Bool = false,
                       blue: Float = 1.0/3, alpha: Float = 0.5, overrides: [String:Any] = [:]) throws -> Data {
        var points: [V3] = [[0,1,0],[0,0,0],[1,0,0]]
        var colors: [V3] = [[0,0,blue],[1,0,0],[0,1,0]]
        var indices: [UInt8] = [1,2,0]
        var nodes: [[String:Any]] = [["mesh":0],["mesh":0,"scale":[-1,1,1],"translation":[3,0,0]]]
        if cube {
            points = [[0,0,0],[1,0,0],[0,1,0],[1,1,0],[0,0,1],[1,0,1],[0,1,1],[1,1,1]]
            colors = points
            indices = [0,2,3,0,3,1, 4,5,7,4,7,6, 0,1,5,0,5,4,
                       2,6,7,2,7,3, 0,4,6,0,6,2, 1,3,7,1,7,5]
            nodes = [["mesh":0,"scale":[1.0,0.125,0.125]]]
        }
        var bytes = Data()
        func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of:value.littleEndian) { bytes.append(contentsOf:$0) }
        }
        func position(_ p: V3) { for i in 0..<3 { put(p[i].bitPattern) } }
        func color(_ c: V3) {
            for i in 0..<lanes {
                let v = i == 3 ? alpha : c[i]
                if type == 5121 { put(UInt8((v*255).rounded())) }
                else if type == 5123 { put(UInt16((v*65535).rounded())) }
                else { put(v.bitPattern) }
            }
        }
        let shared = type == 5126 ? lanes == 4 : lanes == 3
        var views = [[String:Int]]()
        if shared {
            for i in points.indices {
                position(points[i])
                color(colors[i])
                while !bytes.count.isMultiple(of:4) { bytes.append(213) }
            }
            views.append(["buffer":0,"byteLength":bytes.count,"byteStride":bytes.count/points.count])
        } else {
            points.forEach(position)
            let offset = bytes.count
            colors.forEach(color)
            views = [["buffer":0,"byteLength":offset],["buffer":0,"byteOffset":offset,"byteLength":bytes.count-offset]]
        }
        views.append(["buffer":0,"byteOffset":bytes.count,"byteLength":indices.count])
        bytes.append(contentsOf:indices)
        var attribute: [String:Any] = ["bufferView":shared ? 0 : 1,"byteOffset":shared ? 12 : 0,
            "componentType":type,"type":"VEC\(lanes)","count":points.count,"normalized":type != 5126]
        attribute.merge(overrides) { _, new in new }
        let accessors: [[String:Any]] = [
            ["bufferView":0,"componentType":5126,"type":"VEC3","count":points.count,
             "min":[0,0,0],"max":[1,1,cube ? 1 : 0]], attribute,
            ["bufferView":views.count-1,"componentType":5121,"type":"SCALAR","count":indices.count]]
        var part: [String:Any] = ["attributes":["POSITION":0,"COLOR_0":1],"indices":2]
        if material { part["material"] = 0 }
        let pbr: [String:Any] = ["baseColorFactor":[0.25,0.5,1,1],"roughnessFactor":0.2,"metallicFactor":0.8]
        let file: [String:Any] = [
            "asset":["version":"2.0"],"scenes":[["nodes":Array(nodes.indices)]],"nodes":nodes,
            "meshes":[["primitives":[part]]],"materials":[["pbrMetallicRoughness":pbr]],
            "bufferViews":views,"accessors":accessors,
            "buffers":[["byteLength":bytes.count,"uri":"data:application/octet-stream;base64,"+bytes.base64EncodedString()]]]
        return try JSONSerialization.data(withJSONObject:file)
    }

    private func rgb(_ linear: V3, interior: Bool = false) -> [UInt8] {
        (0..<3).map { UInt8((pow(linear[$0],1/2.2) * (interior ? 0.62 : 1) * 255).rounded()) }
    }

    @Test func indexedColorsFollowMirroredVerticesAndInterpolateInLinearSpace() throws {
        for type in [5121,5123,5126] {
            for lanes in [3,4] {
                let triangles = try GLTF.read(scene(type,lanes))
                let grid = try Grid(triangles,size:1/32,limit:1024)
                for x in [4,92] {
                    let hit = try #require(grid.cells[Grid.morton(x,16,0)])
                    #expect(hit.normal.z > 0 && hit.roughness == 184 && hit.metalness == 0)
                    #expect(Array(hit.bytes.prefix(3)) == rgb([0.375,0.125,1.0/6]))
                }
                let split = try PartitionedBake.data(triangles,size:1/32)
                #expect(split.1.partitions > 1 && split.0 == Octree.encode(grid))
            }
        }
        let factored = try Grid(GLTF.read(scene(5126,4,material:true)),size:1/32,limit:1024)
        let hit = try #require(factored.cells[Grid.morton(8,16,0)])
        #expect(hit.roughness == 51 && hit.metalness == 204)
        #expect(Array(hit.bytes.prefix(3)) == rgb([0.0625,0.125,1.0/6]))
    }

    @Test func repeatedPlacementsSharePaintByMeshPrimitiveAndWinding() throws {
        let data = try scene(5121,3)
        var json = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
        let plain: [String:Any] = ["attributes":["POSITION":0,"COLOR_0":1],"indices":2]
        var coated = plain
        coated["material"] = 0
        let meshes = [["primitives":[plain,coated]], ["primitives":[coated,plain]]]
        var nodes = [[String:Any]]()
        for i in 0..<64 {
            let mirrored = i % 2 == 1
            nodes.append(["mesh":(i/2)%2,"translation":[2*i + (mirrored ? 1 : 0),0,0],
                          "scale":[mirrored ? -1 : 1,1,1]])
        }
        json["scenes"] = [["nodes":Array(nodes.indices)]]
        json["nodes"] = nodes
        json["meshes"] = meshes
        let faces = try GLTF.read(JSONSerialization.data(withJSONObject:json))
        try #require(faces.count == 2 * nodes.count)
        var tables = Set<ObjectIdentifier>()
        for (index, face) in faces.enumerated() {
            guard case .varying(let paint, let offset) = face.material else {
                Issue.record("A repeated primitive lost its vertex colours.")
                return
            }
            let node = index/2
            tables.insert(ObjectIdentifier(paint))
            #expect(offset == 0 && face.a.x == Float(2*node + node%2))
            #expect(face.material.roughness == ((node/2)%2 == index%2 ? 184 : 51))
            #expect(paint.colors[1] == (node%2 == 0 ? V3(0,1,0) : V3(0,0,1.0/3)))
        }
        #expect(tables.count == 2 * 2 * 2)

        // Give every placement its own mesh. Neither its corner storage nor
        // the later primitive's paint can then be shared with a previous one.
        json["meshes"] = nodes.indices.map { meshes[($0/2)%2] }
        for i in nodes.indices { nodes[i]["mesh"] = i }
        json["nodes"] = nodes
        let expanded = try GLTF.read(JSONSerialization.data(withJSONObject:json))
        let reference = try Octree.encode(Grid(expanded,size:0.25,limit:1024))
        #expect(try Octree.encode(Grid(faces,size:0.25,limit:1024)) == reference)
        #expect(try PartitionedBake.data(faces,size:0.25).0 == reference)
    }

    @Test func solidGradientSurvivesCutsAndFinishEdits() throws {
        let source = try scene(5121,4,cube:true,material:true)
        let faces = try GLTF.read(source)
        // A 3.2-cell brush cuts z=5 and leaves z=4 exposed. The sphere
        // intersects a cell as soon as it reaches that cell's near face.
        let cut = VolumeEdit(operation:.cut,center:[0.5,0.0625,0.125],radius:0.05)
        let finish = VolumeEdit(operation:.roughness,center:[0.25,0.0625,0.0625],radius:0.02,roughness:7)
        let edits = [cut,finish]
        let grid = try Grid(faces,size:1/64,limit:1024,solid:true,edits:edits)
        #expect(grid.cells[Grid.morton(32,4,5)] == nil)
        for x in [16,32,48] {
            let hit = try #require(grid.cells[Grid.morton(x,4,4)])
            let expected = rgb([Float(x)/256,0.25,0],interior:true)
            #expect(Array(hit.bytes.prefix(3)) == expected)
            #expect(hit.roughness == (x == 16 ? 7 : 51) && hit.metalness == 204)
        }
        let split = try PartitionedBake.data(faces,size:1/64,solid:true,edits:edits)
        #expect(split.1.partitions > 1 && split.0 == Octree.encode(grid))
        var project = try Engine.importing(source,named:"Gradient.gltf",into:Project())
        project["cell"] = 1.5625
        project.solid = true
        let edited = try SolidPublication(project).appending(edits)
        project.edits = edits
        project.partitioned = true
        #expect(try Engine.streamed(project).flattened == edited.stream.flattened)
    }

    @Test func malformedVertexColorsAreRejected() throws {
        for invalid: [String:Any] in [["normalized":false],["count":2],["type":"VEC2"],
                                       ["byteOffset":1000],["componentType":5122],["sparse":["count":1]]] {
            let file = try scene(5121,3,overrides:invalid)
            #expect(throws:StudioError.self) { try GLTF.read(file) }
        }
        for bad: Float in [-0.01,1.01,.infinity,.nan] {
            let file = try scene(5126,3,blue:bad)
            #expect(throws:StudioError.self) { try GLTF.read(file) }
        }
        let alpha = try scene(5126,4,alpha:.nan)
        let normalized = try scene(5126,3,overrides:["normalized":true])
        #expect(throws:StudioError.self) { try GLTF.read(alpha) }
        #expect(throws:StudioError.self) { try GLTF.read(normalized) }
    }
}
