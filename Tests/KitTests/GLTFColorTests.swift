import Foundation
import simd
import Testing
@testable import StudioKit

/// Encode fixture chunks independently of the reader. Keep declared buffer
/// lengths in the JSON so tests can also exercise malformed containers.
func voxelGLBFixture(_ object: [String:Any], bin: Data?, extra: [(UInt32,Data)] = []) throws -> Data {
    var result = Data("glTF".utf8)
    func word(_ n: UInt32) -> Data { withUnsafeBytes(of:n.littleEndian) { Data($0) } }
    func chunk(_ type: UInt32, _ data: Data, pad: UInt8 = 0) {
        var bytes = data
        while !bytes.count.isMultiple(of:4) { bytes.append(pad) }
        result.append(word(UInt32(bytes.count)))
        result.append(word(type))
        result.append(bytes)
    }
    result.append(word(2))
    result.append(word(0))
    chunk(0x4E4F534A,try JSONSerialization.data(withJSONObject:object),pad:0x20)
    if let bin { chunk(0x004E4942,bin) }
    for (type,bytes) in extra { chunk(type,bytes) }
    result.replaceSubrange(8..<12,with:word(UInt32(result.count)))
    return result
}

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

    /// Two placements of the same painted cube, with independent topology per face.
    private func surfaces(_ parts: [(Int,[UInt8]?)]) throws -> Data {
        let base = try scene(5121,4,cube:true,material:true)
        var root = try #require(JSONSerialization.jsonObject(with:base) as? [String:Any])
        var buffers = try #require(root["buffers"] as? [[String:Any]])
        var views = try #require(root["bufferViews"] as? [[String:Any]])
        var accessors = try #require(root["accessors"] as? [[String:Any]])
        var primitives = [[String:Any]]()
        for (mode,rows) in parts {
            var part: [String:Any] = ["attributes":["POSITION":0,"COLOR_0":1],"material":0,"mode":mode]
            if let rows {
                part["indices"] = accessors.count
                accessors.append(["componentType":5121,"type":"SCALAR","bufferView":views.count,"count":rows.count])
                views.append(["buffer":buffers.count,"byteLength":rows.count])
                buffers.append(["byteLength":rows.count,"uri":"data:application/octet-stream;base64,"+Data(rows).base64EncodedString()])
            }
            primitives.append(part)
        }
        root["meshes"] = [["primitives":primitives]]
        root["buffers"] = buffers
        root["bufferViews"] = views
        root["accessors"] = accessors
        root["nodes"] = [["mesh":0],["mesh":0,"scale":[-1,1,1],"translation":[3,0,0]]] as [[String:Any]]
        root["scenes"] = [["nodes":[0,1]]]
        return try JSONSerialization.data(withJSONObject:root)
    }

    @Test func stripAndFanAgreeWithMirroredPaintedSolidsAndProjectReload() throws {
        // Repeated indices join two strips. Odd triangles must use source
        // parity even when three preceding candidates have been skipped.
        let compact = try surfaces([(5,[0,2,3,3,0,3,1]), (6,[4,5,7,6]),
                                    (6,[0,1,5,4]),(6,[2,6,7,3]),(6,[0,4,6,2]),(4,[1,3,7,1,7,5])])
        let list = try surfaces([(4,[0,2,3, 0,3,1, 4,5,7, 4,7,6, 0,1,5, 0,5,4,
                                     2,6,7, 2,7,3, 0,4,6, 0,6,2, 1,3,7, 1,7,5])])
        let imported = try Engine.importing(compact,named:"Fold.gltf",into:Project())
        let faces = try Triangle.scene(Project.read(imported.encoded()))
        try #require(faces.count == 24)
        let expected = try GLTF.read(list)
        for solid in [false,true] {
            let reference = try Octree.encode(Grid(expected,size:1/16,limit:1024,solid:solid))
            #expect(try Octree.encode(Grid(faces,size:1/16,limit:1024,solid:solid)) == reference)
            #expect(try PartitionedBake.data(faces,size:1/16,solid:solid).0 == reference)
        }
    }

    @Test func unindexedStripAndFanKeepCornerOrder() throws {
        for (mode,rows) in [(5,[0,1,2,2,1,3,2,3,4,4,3,5,4,5,6,6,5,7]),
                            (6,[0,1,2,0,2,3,0,3,4,0,4,5,0,5,6,0,6,7])] {
            let expanded = try GLTF.read(surfaces([(mode,nil)]))
            let explicit = try GLTF.read(surfaces([(4,rows.map { UInt8($0) })]))
            try #require(expanded.count == 12 && explicit.count == 12)
            for (a,b) in zip(expanded,explicit) {
                #expect(a.a == b.a && a.b == b.b && a.c == b.c)
            }
        }
    }

    @Test func surfaceExpansionChargesConnectorsAndInstancesBeforeAllocating() throws {
        for (mode,rows) in [(5,[0,1]),(6,[1,1,1]),(5,[8,8,0,1,2]),(6,[0,1,2,255]),(3,[0,1,2])] {
            let data = try surfaces([(mode,rows.map { UInt8($0) })])
            #expect(throws:StudioError.self) { try GLTF.read(data) }
        }
        // Two instances, one visible triangle per strip, 500,001 candidates each.
        let input = try surfaces([(5,Array(repeating:0,count:500_001)+[1,2])])
        #expect(throws:StudioError.self) { try GLTF.read(input) }
    }

    @Test func restartMarkerCannotHideInAListOrSkippedConnector() throws {
        // All 256 positions are addressable. Only the UInt8 primitive-restart
        // value makes the second stream invalid, even in skipped triangles.
        func stream(_ connector: UInt8, mode: Int) throws -> Data {
            var data = Data(count:256 * 12)
            data[15] = 0x3f
            data[31] = 0x3f
            data.append(contentsOf:[connector,connector,0,0,1,2])
            let root: [String:Any] = [
                "asset":["version":"2.0"], "scenes":[["nodes":[0]]], "nodes":[["mesh":0]],
                "meshes":[["primitives":[["attributes":["POSITION":0],"indices":1,"mode":mode]]]],
                "buffers":[["byteLength":data.count]],
                "bufferViews":[["buffer":0,"byteLength":3072],["buffer":0,"byteOffset":3072,"byteLength":6]],
                "accessors":[["bufferView":0,"componentType":5126,"count":256,"type":"VEC3",
                              "min":[0,0,0],"max":[0.5,0.5,0]],
                             ["bufferView":1,"componentType":5121,"count":6,"type":"SCALAR"]]]
            return try voxelGLBFixture(root,bin:data)
        }
        for mode in [4,5,6] {
            #expect(try GLTF.read(stream(254,mode:mode)).count == (mode == 5 ? 1 : 2))
            let invalid = try stream(255,mode:mode)
            #expect(throws:StudioError.self) { try GLTF.read(invalid) }
        }
    }

    private func binaryScene() throws -> (json: [String:Any], bytes: Data, original: Data) {
        let original = try scene(5121,4,material:true)
        var json = try #require(JSONSerialization.jsonObject(with:original) as? [String:Any])
        let buffers = try #require(json["buffers"] as? [[String:Any]])
        let uri = try #require(buffers[0]["uri"] as? String)
        let bytes = try #require(Data(base64Encoded:String(uri.split(separator:",")[1])))
        json["buffers"] = [["byteLength":bytes.count]]
        return (json,bytes,original)
    }

    @Test func binaryGLBMatchesEmbeddedSceneInEditorCLIAndPortableRecipes() throws {
        let input = try binaryScene()
        let binary = try voxelGLBFixture(input.json,bin:input.bytes,extra:[(0x12345678,Data([1,2,3,4]))])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        let source = root.appendingPathComponent("Panel.GLB")
        let recipe = root.appendingPathComponent("Panel.svobake")
        let output = root.appendingPathComponent("Panel.svo")
        try binary.write(to:source)
        var project = Project()
        project["cell"] = 10
        let expected = try Engine.importing(input.original,named:"Panel.gltf",into:project)
        let reference = try Engine.baked(expected).bytes
        let imported = try Engine.importing(binary,named:source.lastPathComponent,into:project)
        let reopened = try Project.read(imported.encoded())
        #expect(Engine.inputExtensions.contains("glb") && Engine.recipeMeshExtension(reopened) == "glb")
        #expect(reopened.input == binary)
        #expect(try Engine.baked(reopened).bytes == reference)
        try Engine.exportRecipe(reopened,matching:source,to:recipe)
        let resolved = try PortableRecipe.load(recipe).resolve(at:recipe)
        #expect(resolved.input == binary)
        #expect(try Engine.baked(resolved).bytes == reference)
        _ = try Engine.run(["bake",source.path,"--cell-cm","10","--out",output.path])
        #expect(try Data(contentsOf:output) == reference)
    }

    @Test func binaryGLBIgnoresSparseMorphButStillRequiresDenseBasePositions() throws {
        let input = try binaryScene()
        var json = input.json, bytes = input.bytes
        var views = try #require(json["bufferViews"] as? [[String:Int]])
        var accessors = try #require(json["accessors"] as? [[String:Any]])
        // Move one vertex along Y. The other two deltas are implicitly zero.
        while !bytes.count.isMultiple(of:4) { bytes.append(0) }
        views.append(["buffer":0,"byteOffset":bytes.count,"byteLength":1])
        bytes.append(contentsOf:[1,0,0,0])
        views.append(["buffer":0,"byteOffset":bytes.count,"byteLength":12])
        bytes.append(contentsOf:[0,0,0,0, 0,0,128,63, 0,0,0,0])
        let sparse: [String:Any] = ["count":1,"indices":["bufferView":3,"componentType":5121],
                                    "values":["bufferView":4]]
        accessors.append(["componentType":5126,"count":3,"type":"VEC3",
                          "min":[0,0,0],"max":[0,1,0],"sparse":sparse])
        json["buffers"] = [["byteLength":bytes.count]]
        json["bufferViews"] = views
        json["accessors"] = accessors
        var part: [String:Any] = ["attributes":["POSITION":0,"COLOR_0":1],
                                  "indices":2,"material":0,"targets":[["POSITION":3]]]
        json["meshes"] = [["primitives":[part],"weights":[1.0]]]
        let base = try GLTF.read(input.original)
        let decoded = try GLTF.read(voxelGLBFixture(json,bin:bytes))
        let expected = try Octree.encode(Grid(base,size:1/16,limit:1024))
        #expect(try Octree.encode(Grid(decoded,size:1/16,limit:1024)) == expected)
        part["attributes"] = ["POSITION":3,"COLOR_0":1]
        json["meshes"] = [["primitives":[part]]]
        let invalid = try voxelGLBFixture(json,bin:bytes)
        #expect(throws:StudioError.self) { try GLTF.read(invalid) }
    }

    @Test func binaryGLBRejectsMalformedContainersAndInaccessibleBufferBytes() throws {
        let input = try binaryScene()
        let json = input.json, bytes = input.bytes
        let file = try voxelGLBFixture(json,bin:bytes)
        try #require(bytes.count % 4 == 3)
        for offset in [4,8,12,16,file.count-1] {
            var bad = file
            bad[offset] ^= 1
            #expect(throws:StudioError.self) { try GLTF.read(bad) }
        }
        let repeated = try voxelGLBFixture(json,bin:bytes,extra:[(0x004E4942,Data([0]))])
        let misplaced = try voxelGLBFixture(json,bin:nil,extra:[(123,Data([0])),(0x004E4942,bytes)])
        let duplicate = try voxelGLBFixture(json,bin:bytes,extra:[(0x4E4F534A,Data("{}".utf8))])
        for bad in [Data(file.prefix(12)), repeated, misplaced, duplicate, try voxelGLBFixture(json,bin:nil)] {
            #expect(throws:StudioError.self) { try GLTF.read(bad) }
        }
        var edit = json
        for length in [-1,0,bytes.count-3,bytes.count+2,Int.max] {
            edit["buffers"] = [["byteLength":length]]
            let bad = try voxelGLBFixture(edit,bin:bytes)
            #expect(throws:StudioError.self) { try GLTF.read(bad) }
        }
        edit = json
        var views = try #require(json["bufferViews"] as? [[String:Int]])
        // A valid-looking third index lies in the single zero alignment byte.
        views[2]["byteOffset"] = bytes.count - 2
        edit["bufferViews"] = views
        let overrun = try voxelGLBFixture(edit,bin:bytes)
        #expect(throws:StudioError.self) { try GLTF.read(overrun) }
        let embedded = try #require(JSONSerialization.jsonObject(with:input.original) as? [String:Any])
        let ambiguous = try voxelGLBFixture(embedded,bin:bytes)
        #expect(throws:StudioError.self) { try GLTF.read(ambiguous) }
        #expect(try GLTF.read(voxelGLBFixture(embedded,bin:nil)).count == 2)
        edit = json
        edit["buffers"] = [["uri":"../source.bin","byteLength":bytes.count]]
        #expect(throws:StudioError.self) { try GLTF.read(voxelGLBFixture(edit,bin:nil)) }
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

@Suite struct GLTFPoseTests {
    /// Two placements of a painted triangle. Only the first instance is
    /// animated. The second inherits node weights ahead of its mesh weights.
    private func animated(times: [Float] = [0,2], values: [Float] = [0,1],
                          path: String = "weights", sparse: Bool = false, mixed: Bool = false,
                          target: [String:Int] = ["POSITION":1], sparseStep: Bool = false,
                          rotation: [Float] = [0,0,1,0]) throws -> Data {
        var bin = Data()
        var views = [[String:Int]](), accessors = [[String:Any]]()
        func stream(_ rows: [Float], _ lanes: Int) {
            let view = views.count
            views.append(["buffer":0,"byteOffset":bin.count,"byteLength":rows.count*4])
            for x in rows { withUnsafeBytes(of:x.bitPattern.littleEndian) { bin.append(contentsOf:$0) } }
            var accessor: [String:Any] = ["bufferView":view,"count":rows.count/lanes,
                                          "type":lanes == 1 ? "SCALAR" : "VEC\(lanes)","componentType":5126]
            if rows.allSatisfy(\.isFinite) {
                let cols = (0..<lanes).map { channel in stride(from:channel,to:rows.count,by:lanes).map { rows[$0] } }
                accessor["min"] = cols.compactMap { $0.min() }
                accessor["max"] = cols.compactMap { $0.max() }
            }
            accessors.append(accessor)
        }
        stream([0,0,0, 1,0,0, 0,1,0],3)
        stream([0,0,1, 0,0,1, 0,0,1],3)
        stream(times,1)
        stream(values,1)
        stream([0,0,1, 0,1,0],1) // incoming tangent, value, outgoing tangent
        stream([1,0,0, 0,1,0, 0,0,1],3)
        stream([0,0,0,1] + rotation,4)
        stream([0,0,0, 2,0,0],3)
        stream([1,1,1, 3,3,3],3)
        stream(times,1)
        if sparseStep { accessors[9]["sparse"] = ["count":1] }
        if sparse { accessors[1]["sparse"] = ["count":1] }
        let part: [String:Any] = ["attributes":["POSITION":0,"COLOR_0":5],"targets":[target]]
        let channel: [String:Any] = ["sampler":0,"target":["node":0,"path":path]]
        func animation(_ method: String, _ output: Int) -> [String:Any] {
            let track: [String:Any] = ["input":method == "STEP" ? 9 : 2,"output":output,"interpolation":method]
            var channels = [channel], samplers = [track]
            if mixed {
                for (i,key) in ["rotation","translation","scale"].enumerated() {
                    channels.append(["sampler":i+1,"target":["node":0,"path":key]])
                    samplers.append(["input":2,"output":6+i])
                }
            }
            return ["channels":channels,"samplers":samplers,"name":method]
        }
        let root: [String:Any] = [
            "asset":["version":"2.0"],"scenes":[["nodes":[0,1]]],
            "nodes":[["mesh":0,"scale":[1,1,2]],["mesh":0,"translation":[3,0,0],"scale":[-1,1,1],"weights":[0.25]]],
            "meshes":[["primitives":[part],"weights":[0.75]]],
            "buffers":[["byteLength":bin.count]],"bufferViews":views,"accessors":accessors,
            "animations":[animation("LINEAR",3),animation("STEP",3),animation("CUBICSPLINE",4)]]
        return try voxelGLBFixture(root,bin:bin)
    }

    @Test func weightsAreSampledBeforeTransformsAndDoNotLeakToAnotherInstance() async throws {
        let bytes = try animated()
        let original = try GLTF.read(bytes)
        try #require(original.count == 2)
        #expect(original[0].a.z == 0 && original[1].a.z == 0)
        for (clip,time,z) in [(0,1.0,Float(1)),(1,1.99,0),(1,2,2),(2,1,1.5),(0,0,0)] {
            let posed = try GLTF.read(bytes,pose:MorphPose(clip:clip,seconds:time))
            try #require(posed.count == 2)
            #expect(posed[0].a.z == z && posed[0].c.z == z)
            #expect(posed[1].b.z == 0.25 && posed[1].b.y == original[1].b.y)
            #expect(posed[0].color == original[0].color && posed[1].color == original[1].color)
        }
        let project = try Engine.importing(bytes,named:"Take.glb",into:Project())
        let choices = try await Engine.morphClips(in:project)
        #expect(choices.map(\.duration) == [2,2,2] && choices.map(\.id) == [0,1,2])
        let mesh = try await Engine.poseMesh(MorphPose(clip:0,seconds:1),in:project)
        #expect(!mesh.vertices.isEmpty)
    }

    @Test func unavailableClipDoesNotHideOrRenumberOtherPoses() async throws {
        let data = try animated(sparseStep:true)
        let project = try Engine.importing(data,named:"Partial.glb",into:Project())
        let clips = try await Engine.morphClips(in:project)
        #expect(clips.map(\.id) == [0,2])
        #expect(throws:StudioError.self) { try GLTF.read(data,pose:MorphPose(clip:1,seconds:1)) }
        let last = try GLTF.read(data,pose:MorphPose(clip:2,seconds:1))
        #expect(last.first?.a.z == 1.5)
    }

    @Test func exactOrientationKeyMatchesAOnceRoundedFrozenTransform() throws {
        // A near-unit Float32 head rotation from an exported facial expression.
        let key: [Float] = [-0.006678495090454817,0.01794647052884102,-0.0029928304720669985,0.999812126159668]
        let bytes = try animated(mixed:true,rotation:key)
        let pose = try GLTF.read(bytes,pose:MorphPose(clip:0,seconds:2))
        try #require(pose.count == 2)
        let length = sqrt(key.reduce(0.0) { $0 + Double($1)*Double($1) })
        let r = key.map { Float(Double($0)/length) }
        var matrix = simd_float4x4(simd_quatf(ix:r[0],iy:r[1],iz:r[2],r:r[3]))
        matrix.columns.0 *= 3
        matrix.columns.1 *= 3
        matrix.columns.2 *= 3
        matrix.columns.3 = SIMD4(2,0,0,1)
        for (local,world) in [(V3(0,0,1),pose[0].a),(V3(1,0,1),pose[0].b),(V3(0,1,1),pose[0].c)] {
            let expected = matrix * SIMD4<Float>(local,1)
            #expect(world == V3(expected.x,expected.y,expected.z))
        }
    }

    @Test func facialMorphAndNodeMotionShareTheSameClock() throws {
        let data = try animated(mixed:true)
        let halfway = try GLTF.read(data,pose:MorphPose(clip:0,seconds:1))
        try #require(halfway.count == 2)
        // Half a unit of local motion, uniform double scale, a quarter turn
        // about Z and one unit of world translation. Check all three corners.
        #expect(simd_distance(halfway[0].a,V3(1,0,1)) < 0.00001)
        #expect(simd_distance(halfway[0].b,V3(1,2,1)) < 0.00001)
        #expect(simd_distance(halfway[0].c,V3(-1,0,1)) < 0.00001)
        let end = try GLTF.read(data,pose:MorphPose(clip:0,seconds:2))
        #expect(simd_distance(end[0].b,V3(-1,0,3)) < 0.00001)
    }

    @Test func poseSurvivesProjectsAndPortableRecipesAndClearsOnAnotherImport() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:folder) }
        let scene = folder.appendingPathComponent("Motion.glb")
        let portable = folder.appendingPathComponent("Motion.svobake")
        let output = folder.appendingPathComponent("Motion.svo")
        let input = try animated()
        try input.write(to:scene)
        var project = try Engine.importing(input,named:"Motion.glb",into:Project())
        project["cell"] = 10
        let base = try Engine.baked(project).bytes
        project.setMorphPose(MorphPose(clip:2,seconds:1))
        project.setShellParity(true)
        #expect(project.version == 3 && project.shellParity == true)
        let parity = try Project.read(project.encoded())
        #expect(parity == project)
        project.solid = nil
        #expect(project.version == 3 && project.shellParity == nil)
        let reopened = try Project.read(project.encoded())
        let posed = try Engine.baked(reopened).bytes
        #expect(posed != base && reopened.morphPose == project.morphPose)
        try Engine.exportRecipe(project,matching:scene,to:portable)
        let resolved = try PortableRecipe.load(portable).resolve(at:portable)
        #expect(resolved.morphPose == project.morphPose && resolved.version == 3)
        #expect(try Engine.baked(resolved).bytes == posed)
        _ = try Engine.run(["bake",portable.path,"--base-mesh","--out",output.path])
        #expect(try Data(contentsOf:output) == base)
        for args in [["--pose-seconds","nan"],["--pose-clip","0"],["--pose-seconds","3"],
                     ["--pose-seconds","1","--pose-clip","3"],["--pose-seconds","1","--base-mesh"]] {
            let command = ["bake",scene.path] + args + ["--out",output.path]
            #expect(throws:StudioError.self) { try Engine.run(command) }
            #expect(try Data(contentsOf:output) == base)
        }
        let imported = try Engine.importing(input,named:"Other.glb",into:project)
        #expect(imported.morphPose == nil && imported.version == 1)
        project.setShellParity(true)
        project.setMorphPose(nil)
        #expect(project.version == 2)
        project.setShellParity(false)
        #expect(project.version == 1)
    }

    @Test func malformedAnimationNeverFallsBackToBaseMeshWhenAPoseWasRequested() throws {
        let pose = MorphPose(clip:0,seconds:0)
        for target in [[:],["NORMAL":1]] {
            let blank = try animated(target:target)
            #expect(throws:StudioError.self) { try GLTF.read(blank,pose:MorphPose(clip:0,seconds:2)) }
        }
        for input in [try animated(times:[1,1]),try animated(times:[-1,1]),
                      try animated(values:[0,Float.infinity]),try animated(values:[0]),
                      try animated(path:"translation"),try animated(sparse:true)] {
            #expect(try GLTF.read(input).count == 2)
            #expect(throws:StudioError.self) { try GLTF.read(input,pose:pose) }
        }
        let bytes = try animated()
        for invalid in [MorphPose(clip:-1,seconds:1), MorphPose(clip:0,seconds:Double.nan),
                        MorphPose(clip:0,seconds:-0.001),MorphPose(clip:0,seconds:2.01)] {
            #expect(throws:StudioError.self) { try GLTF.read(bytes,pose:invalid) }
        }
    }
}
