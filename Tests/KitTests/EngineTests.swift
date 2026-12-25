import Foundation
import Testing
@testable import StudioKit

@Test func mortonRoundTrip() {
    for value in 0...1023 {
        let p = SIMD3(value, (value * 17) % 1024, 1023 - value)
        #expect(Grid.position(Grid.morton(p.x,p.y,p.z)) == p)
    }
}

@Test func thinSheetHasNoHolesAndRayDepthMatches() throws {
    let source = try Triangle.obj(Data("v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nf -4 -3 -2 -1\n".utf8))
    let grid = try Grid(source, size: 0.01, limit: 1024)
    let bytes = Octree.encode(grid)
    #expect(bytes == Octree.encode(grid))
    let tree = try Octree(data: bytes)
    #expect(tree.chunks > 1)
    #expect(tree.leaves == 101 * 101)
    for key in grid.cells.keys {
        let offset = try #require(tree.attribute(key))
        #expect(Array(bytes[offset..<(offset+8)]) == grid.cells[key]?.bytes)
    }
    let ray = try #require(tree.cast(from: V3(4.5,3.5,42), direction: V3(0,0,-1)))
    #expect(abs(ray.distance - 41) < 0.001)
    #expect(tree.cast(from: V3(108,5,42), direction: V3(0,0,-1)) == nil)
    #expect(tree.render(width: 12).count == "P6\n12 12\n255\n".utf8.count + 12 * 12 * 3)
}

@Test func rejectsInvalidInputs() throws {
    #expect(throws: StudioError.self) { try Triangle.obj(Data("f 1 2 3".utf8)) }
    #expect(throws: StudioError.self) { try Grid([],size:0.02,limit:1024) }
    let grid = try Grid(Triangle.demo(), size:0.08,limit:1024)
    var data = Octree.encode(grid)
    #expect(throws: StudioError.self) { try Octree(data: data.dropLast()) }
    data[132] = 0
    #expect(throws: StudioError.self) { try Octree(data: data) }
    data[0] = 0
    #expect(throws: StudioError.self) { try Octree(data: data) }
}

@Test func embeddedGLTFUsesTransformsAndIndices() throws {
    let p: [Float] = [0,0,0, 1,0,0, 0,1,0]
    let bytes = p.withUnsafeBytes { Data($0) } + Data([0,1,2])
    let json = """
    {"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
    "nodes":[{"translation":[1,2,3],"children":[1]},{"mesh":0}],
    "meshes":[{"primitives":[{"indices":1,"attributes":{"POSITION":0}}]}],
    "buffers":[{"uri":"data:application/octet-stream;base64,\(bytes.base64EncodedString())","byteLength":39}],
    "bufferViews":[{"buffer":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":3}],
    "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},
    {"bufferView":1,"componentType":5121,"count":3,"type":"SCALAR"}]}
    """
    let tris = try GLTF.read(Data(json.utf8))
    #expect(tris.count == 1)
    #expect(tris.first?.a == V3(1,2,3))
    #expect(tris.first?.b == V3(2,2,3))
    let malformed = json.replacingOccurrences(of: "\"byteOffset\":36", with: "\"byteOffset\":38")
    #expect(throws: StudioError.self) { try GLTF.read(Data(malformed.utf8)) }
}

/// Two instances of one mesh. The parent's reflection affects the first child,
/// while a second reflection on the other child restores the original winding.
private func mirroredGLTF(indexType: Int?, lastIndex: UInt32 = 0) throws -> Data {
    // A leading float in each interleaved record must not become a coordinate.
    let positions: [Float] = indexType == nil
        ? [9,0,0,0, 9,1,0,0, 9,0,1,0]
        : [9,0,1,0, 9,0,0,0, 9,1,0,0]
    var bytes = positions.withUnsafeBytes { Data($0) }
    var views = [["buffer":0,"byteLength":48,"byteStride":16]]
    var accessors: [[String:Any]] = [["bufferView":0,"byteOffset":4,"componentType":5126,"count":3,"type":"VEC3",
                                     "min":[0,0,0],"max":[1,1,0]]]
    var primitive: [String:Any] = ["attributes":["POSITION":0]]
    if let indexType {
        let width = indexType == 5121 ? 1 : (indexType == 5123 ? 2 : 4)
        views.append(["buffer":0,"byteOffset":48,"byteLength":4*width])
        accessors.append(["bufferView":1,"byteOffset":width,"componentType":indexType,"count":3,"type":"SCALAR"])
        for value: UInt32 in [7,1,2,lastIndex] {
            withUnsafeBytes(of:value.littleEndian) { bytes.append(contentsOf:$0.prefix(width)) }
        }
        primitive["indices"] = 1
    }
    let nodes: [[String:Any]] = [
        ["matrix":[-1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1],"children":[1,2]],
        ["mesh":0], ["mesh":0,"scale":[-1,1,1],"translation":[-1,0,0]]
    ]
    let file: [String:Any] = [
        "asset":["version":"2.0"], "scenes":[["nodes":[0]]], "nodes":nodes,
        "meshes":[["primitives":[primitive]]], "bufferViews":views, "accessors":accessors,
        "buffers":[["byteLength":bytes.count,"uri":"data:application/octet-stream;base64," + bytes.base64EncodedString()]]
    ]
    return try JSONSerialization.data(withJSONObject:file)
}

@Test func mirroredGLTFInstancesKeepOutwardNormalsAcrossBakers() throws {
    let color = V3(0.67,0.75,0.79)
    let expected = [Triangle(.zero,V3(0,1,0),V3(-1,0,0),color),
                    Triangle(V3(1,0,0),V3(2,0,0),V3(1,1,0),color)]
    let reference = try Octree.encode(Grid(expected,size:0.05,limit:1024))
    for type: Int? in [nil,5121,5123,5125] {
        let triangles = try GLTF.read(mirroredGLTF(indexType:type))
        let grid = try Grid(triangles,size:0.05,limit:1024)
        #expect(triangles.count == 2 && grid.cells.values.allSatisfy { $0.normal.z > 0 })
        #expect(Octree.encode(grid) == reference)
        #expect(try PartitionedBake.data(triangles,size:0.05).0 == reference)
        if let type {
            let invalid = try mirroredGLTF(indexType:type,lastIndex:3)
            #expect(throws:StudioError.self) { try GLTF.read(invalid) }
        }
    }
}

@Test func mirroredGLTFKeepsItsOrientationWhenNestedScalesUnderflow() throws {
    // The X and Y coordinates of the face survive, even when the product
    // of the Z scales is too small to store in the Float position matrix.
    let bytes = try mirroredGLTF(indexType:nil)
    let object = try JSONSerialization.jsonObject(with:bytes)
    var json = try #require(object as? [String:Any])
    let nodes: [[String:Any]] = [["scale":[1,1,-1e-24],"children":[1]], ["mesh":0,"scale":[1,1,1e-24]]]
    json["nodes"] = nodes
    let scene = try GLTF.read(JSONSerialization.data(withJSONObject:json))
    let grid = try Grid(scene,size:0.05,limit:1024)
    #expect(scene.count == 1 && grid.cells.values.allSatisfy { $0.normal.z < 0 })
}

@Test func cancelledGLTFImportStopsBeforeExpandingInstances() async throws {
    let scene = try mirroredGLTF(indexType:5125)
    let task = Task.detached {
        withUnsafeCurrentTask { $0?.cancel() }
        return try GLTF.read(scene).count
    }
    await #expect(throws:CancellationError.self) { try await task.value }
}

@Suite struct GLTFMaterialTests {
    // Repeat one primitive with different materials on two mirrored instances.
    private func layers(_ factors: [[String:Any]], using ids: [Int]) throws -> Data {
        let data = try mirroredGLTF(indexType:nil)
        var scene = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
        scene["materials"] = factors.map { ["pbrMetallicRoughness":$0] }
        let parts: [[String:Any]] = ids.map { ["attributes":["POSITION":0], "material":$0] }
        scene["meshes"] = [["primitives":parts]]
        return try JSONSerialization.data(withJSONObject:scene)
    }

    @Test func lastSurfaceCarriesTheWholeMaterialAcrossPartitions() throws {
        #expect(MemoryLayout<Triangle>.stride == 64)
        #expect(MemoryLayout<Surface>.stride == 48)
        let data = try layers([
            ["baseColorFactor":[1,0,0,1], "roughnessFactor":0, "metallicFactor":1],
            ["baseColorFactor":[0,1,0,1], "roughnessFactor":0.5, "metallicFactor":0.75]
        ], using:[0,1])
        let faces = try GLTF.read(data)
        try #require(faces.count == 4)
        #expect(faces[0].material.roughness == 0 && faces[0].material.metalness == 255)
        let grid = try Grid(faces,size:1/64,limit:1024)
        #expect(grid.depth > 6)
        #expect(grid.cells.values.allSatisfy { $0.bytes == [0,255,0,128,128,128,191,0] })
        let (packed, report) = try PartitionedBake.data(faces,size:1/64)
        #expect(report.partitions > 1 && packed == Octree.encode(grid))
    }

    @Test func gltfFactorDefaultsAreDistinctFromUnassignedSurfaces() throws {
        let assigned = try GLTF.read(layers([["roughnessFactor":0], ["metallicFactor":0]], using:[0,1]))
        try #require(assigned.count == 4)
        #expect(assigned[0].color == V3(repeating:1))
        #expect(assigned[0].material.roughness == 0 && assigned[0].material.metalness == 255)
        #expect(assigned[1].material.roughness == 255 && assigned[1].material.metalness == 0)
        let plain = try GLTF.read(mirroredGLTF(indexType:nil))
        #expect(plain.allSatisfy { $0.material.roughness == 184 && $0.material.metalness == 0 })
        let invalid: [[String:Any]] = [["roughnessFactor":-0.05], ["metallicFactor":1.01],
                                      ["baseColorFactor":[1,1,1]], ["baseColorFactor":[0,0,2,1]]]
        for pbr in invalid {
            let data = try layers([pbr],using:[0])
            #expect(throws:StudioError.self) { try GLTF.read(data) }
        }
        let missing = try layers([[:]],using:[1])
        #expect(throws:StudioError.self) { try GLTF.read(missing) }
    }

    @Test func solidStreamsAndLocalPaintRetainImportedFinish() throws {
        let url = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Examples/Block.voxelscan/scene.gltf")
        var scene = try #require(JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? [String:Any])
        // A thin box spans multiple stream chunks, with room for interior paint.
        scene["nodes"] = [["mesh":0, "scale":[1.0,0.125,0.125]] as [String:Any]]
        let pbr = ["roughnessFactor":0.2, "metallicFactor":0.8]
        scene["materials"] = Array(repeating:["pbrMetallicRoughness":pbr],count:6)
        let source = try JSONSerialization.data(withJSONObject:scene)
        var p = try Engine.importing(source,named:"Plated.gltf",into:Project())
        p["cell"] = 1.5625
        p.solid = true
        let original = try SolidPublication(Project.read(p.encoded()))
        let center = Grid.morton(32,4,4)
        func sample(_ version: SolidPublication) throws -> [UInt8] {
            let tree = version.stream.tree
            let offset = try #require(tree.attribute(center))
            return Array(tree.bytes[offset..<(offset + 8)])
        }
        let interior: [UInt8] = [158,158,158,51,255,255,204,0]
        #expect(original.stream.depth > 6 && original.stream.materials == [interior])
        #expect(try sample(original) == interior)
        let paint = try VolumeEdit.parse("paint,0,0.0625,0,0.02,slate")
        let painted = try original.appending([paint])
        let rgb = try sample(painted)
        #expect(rgb[0] != interior[0] && rgb[3...] == interior[3...])
        let finish = try VolumeEdit.parse("roughness,0,0.0625,0,0.02,7")
        let adjusted = try painted.appending([finish])
        var expected = rgb
        expected[3] = 7
        #expect(try sample(adjusted) == expected)
        p.edits = [paint,finish]
        p.partitioned = true
        let split = try Engine.streamed(p)
        #expect(split.flattened == adjusted.stream.flattened && split.materials == [interior])
    }
}

@Test func fullResolutionRayPreviewReadsBakedFiles() throws {
    let original = try Engine.preview(Project(),mode:4,time:0)
    let bytes = try #require(original.octree)
    var project = Project()
    project.input = bytes
    project.inputName = "fixture.svo"
    let reloaded = try Engine.preview(project,mode:0,time:0)
    #expect(reloaded.octree == bytes)
    project.input = bytes.dropLast()
    #expect(throws: StudioError.self) { try Engine.preview(project,mode:0,time:0) }
}

@Test func triangleReferenceAndJSONStatistics() throws {
    let output = try Engine.run(["compare","--width","40","--json"])
    let metrics = try #require(JSONSerialization.jsonObject(with:Data(output.utf8)) as? [String:Any])
    #expect(metrics["rays"] as? Int == 1600)
    #expect((metrics["matched_hits"] as? Int ?? 0) > 0)
    #expect(metrics["missed_triangle_hits"] as? Int == 0)
    let tree = try Engine.baked(Project())
    #expect(tree.levelCounts.count == tree.depth)
    #expect(tree.levelCounts.reduce(0,+) == tree.nodes)
}

@Test func gridOptionsApplyToComparisonAndNeverOverwriteSource() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:root) }
    let obj = root.appendingPathComponent("sheet.obj")
    let svo = root.appendingPathComponent("sheet.svo")
    let bytes = Data("v 0 0 0\nv 4 0 0\nv 0 4 0\nf 1 2 3\n".utf8)
    try bytes.write(to:obj)
    let imported = try Engine.importing(bytes,named:"sheet.obj",into:Project())
    #expect(throws: StudioError.self) { try Engine.importing(Data([1,2,3]),named:"broken.svo",into:imported) }
    #expect(imported.input == bytes)
    let options = ["--cell-cm","10","--fit"]
    let report = try Engine.run(["compare",obj.path,"--width","16","--json"] + options)
    let metrics = try #require(JSONSerialization.jsonObject(with:Data(report.utf8)) as? [String:Any])
    _ = try Engine.run(["bake",obj.path,"--out",svo.path] + options)
    let tree = try Octree(data:Data(contentsOf:svo))
    let cell = try #require(metrics["cell_m"] as? Double)
    #expect(abs(cell - Double(tree.cell)) < 0.00001)
    #expect(throws:StudioError.self) { try Engine.run(["bake",obj.path,"--out",obj.path]) }
    #expect(try Data(contentsOf:obj) == bytes)
    #expect(throws:StudioError.self) { try Engine.run(["render",svo.path,"--out",svo.path]) }
    #expect(throws:StudioError.self) { try Engine.run(["compare","--cell","10"]) }
}

@Test func savedProjectCommandsRejectConflictingHistoryBeforeReplacingOutput() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }
    let source = root.appendingPathComponent("Sheet.svoproject")
    let output = root.appendingPathComponent("Sheet.svo")

    var sheet = Project()
    sheet.inputName = "Sheet.obj"
    sheet.input = Data("v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n".utf8)
    let plain = try sheet.encoded()
    #expect(try Project.read(plain) == sheet)
    var history = try HistoryTimeline(data: plain, tool: Studio.cli)
    history.enable()
    sheet["cell"] = 20
    try history.record(sheet.encoded(), op: "Change cell size")
    let enrolled = try history.encoded()
    try enrolled.write(to: source)
    _ = try Engine.run(["bake", source.path, "--out", output.path])
    let goodBake = try Data(contentsOf: output)
    #expect(try Engine.baked(sheet).bytes == goodBake)

    // Only the visible settings change. Both resolutions produce valid but different trees.
    var document = try #require(JSONSerialization.jsonObject(with: enrolled) as? [String: Any])
    sheet["cell"] = 10
    document["values"] = sheet.values
    let conflict = try JSONSerialization.data(withJSONObject: document)
    try conflict.write(to: source)
    #expect(try Engine.baked(sheet).bytes != goodBake)
    for command in ["bake", "export", "stream"] {
        #expect(throws: HistoryError.self) {
            try Engine.run([command, source.path, "--out", output.path])
        }
        #expect(try Data(contentsOf: output) == goodBake)
        #expect(try Data(contentsOf: source) == conflict)
    }
}

@Test func demoRequiresNewFilesAndExportPreservesProjectAliases() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }
    let project = root.appendingPathComponent("Sample.svoproject")
    let baked = root.appendingPathComponent("Sample.svo")
    let hard = root.appendingPathComponent("Hard.svo")
    let symbolic = root.appendingPathComponent("Symbolic.svo")
    let missing = root.appendingPathComponent("Missing.svoproject")

    _ = try Engine.run(["demo", "--out", project.path])
    #expect(try Data(contentsOf: project) == Project().encoded())
    var edited = Project()
    edited["cell"] = 10
    let source = try edited.encoded()
    try source.write(to: project)
    try files.linkItem(at: project, to: hard)
    try files.createSymbolicLink(at: symbolic, withDestinationURL: project)
    for alias in [project, hard, symbolic] {
        #expect(throws: StudioError.self) { try Engine.run(["demo", "--out", alias.path]) }
        #expect(throws: StudioError.self) { try Engine.run(["export", project.path, "--out", alias.path]) }
        #expect(try Data(contentsOf: alias) == source)
    }
    #expect(try files.destinationOfSymbolicLink(atPath: symbolic.path) == project.path)
    try files.createSymbolicLink(at: missing, withDestinationURL: baked)
    #expect(throws: StudioError.self) { try Engine.run(["demo", "--out", missing.path]) }
    #expect(!files.fileExists(atPath: baked.path))
    #expect(try files.destinationOfSymbolicLink(atPath: missing.path) == baked.path)

    _ = try Engine.run(["demo", "--out", baked.path])
    let original = try Data(contentsOf: baked)
    #expect(throws: StudioError.self) { try Engine.run(["demo", "--partitioned", "--out", baked.path]) }
    #expect(try Data(contentsOf: baked) == original)
    _ = try Engine.run(["export", project.path, "--out", baked.path])
    #expect(try Data(contentsOf: baked) == Engine.baked(edited).bytes)
    #expect(try Data(contentsOf: project) == source)
    #expect(try files.contentsOfDirectory(atPath: root.path).count == 5)
}
