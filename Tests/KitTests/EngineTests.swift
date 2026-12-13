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
