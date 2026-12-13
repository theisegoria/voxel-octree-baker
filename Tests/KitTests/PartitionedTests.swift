import Foundation
import Testing
@testable import StudioKit

private struct Soup {
    var seed: UInt64
    mutating func random() -> Float {
        seed = 6364136223846793005 &* seed &+ 1442695040888963407
        return Float(seed >> 40) / 16777216
    }
    mutating func vertex() -> V3 { V3(random(),random(),random()) }
    /// Small faces, a few faces that cross many blocks, a coincident reversed
    /// face with other attributes and one degenerate face.
    mutating func generate() -> [Triangle] {
        var result: [Triangle] = [Triangle(V3(0,0,0),V3(1,0,0.02),V3(0,1,0),vertex())]
        for _ in 0..<10 {
            let a = vertex()
            result.append(Triangle(a,a + (vertex() - V3(repeating:0.5)) * 0.2,a + (vertex() - V3(repeating:0.5)) * 0.2,vertex()))
        }
        for axis in 0..<3 {
            // Wide but thin, so the candidate bounds stay inside the single-pass budget.
            var corners = [vertex(),vertex(),vertex()]
            let level = random()
            for i in 0..<3 { corners[i][axis] = level + 0.03 * random() }
            result.append(Triangle(corners[0],corners[1],corners[2],vertex()))
        }
        let first = result[4]
        result.append(Triangle(first.a,first.c,first.b,vertex()))
        result.append(Triangle(first.a,first.a,first.b,vertex()))
        return result
    }
}

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("partitioned-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
    return url
}

@Test func partitionedBakeMatchesSinglePassBytes() throws {
    var checked = 0, deepest = 0, blocks = 0
    for seed in 0..<48 {
        var soup = Soup(seed:UInt64(seed) &* 0x9E3779B97F4A7C15 &+ 11)
        let triangles = soup.generate()
        // Depths six through nine, with and without Fit and a source scale.
        let size: Float = [1.0/40, 1.0/90, 1.0/200, 1.0/310][seed % 4]
        let scale: Float = seed % 5 == 0 ? 1.7 : 1, fit = seed % 7 == 0
        let grid = try Grid(triangles,size:size,limit:1024,scale:scale,fit:fit)
        let reference = Octree.encode(grid)
        let (bytes,report) = try PartitionedBake.data(triangles,size:size,scale:scale,fit:fit)
        #expect(bytes == reference)
        #expect(report.candidates == grid.candidates)
        #expect(report.leaves == grid.cells.count && report.bytes == reference.count)
        #expect(report.largestPartition <= max(32768,report.depth <= 6 ? report.leaves : 0))
        deepest = max(deepest,report.depth)
        blocks += report.partitions
        checked += 1
    }
    print("Partitioned parity: \(checked) scenes, deepest tree \(deepest), \(blocks) blocks")
    #expect(checked == 48 && deepest == 10 && blocks > 48)
}

@Test func partitionedFileMatchesMemoryAndLeavesNoTemporaries() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    var project = Project()
    project.partitioned = true
    project["cell"] = 0.5
    var plain = Project()
    plain["cell"] = 0.5
    let reference = try Octree.encode(Engine.grid(plain,preview:false))
    let out = folder.appendingPathComponent("aqueduct.svo")
    try Data("stale".utf8).write(to:out)
    let report = try PartitionedBake.write(project,to:out)
    #expect(try Data(contentsOf:out) == reference)
    #expect(try PartitionedBake.data(project).0 == reference)
    #expect(report.chunks > 1 && report.depth == 8)
    #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path) == ["aqueduct.svo"])
    #expect(throws:StudioError.self) { try PartitionedBake.write(project,to:out,exclusive:true) }
    #expect(try Data(contentsOf:out) == reference)
    #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path) == ["aqueduct.svo"])
    try Engine.export(project,to:folder.appendingPathComponent("engine.svo"))
    #expect(try Data(contentsOf:folder.appendingPathComponent("engine.svo")) == reference)
    #expect(try Engine.baked(project).bytes == reference)
}

@Test func partitionedProjectFlagIsOptionalAndChecked() throws {
    #expect(try !String(decoding:Project().encoded(),as:UTF8.self).contains("partitioned"))
    var project = Project()
    project.partitioned = true
    let saved = try Project.read(project.encoded())
    #expect(saved.partitioned == true && saved == project)
    project.solid = true
    #expect(throws:StudioError.self) { try PartitionedBake.data(project) }
    project.solid = nil
    project.metal = true
    #expect(throws:StudioError.self) { try PartitionedBake.data(project) }
    #expect(throws:StudioError.self) { try Engine.run(["demo","--partitioned","--gpu","--out","unused.svo"]) }
    #expect(throws:StudioError.self) { try Engine.run(["demo","--partitioned","--solid","--out","unused.svo"]) }
    #expect(throws:StudioError.self) { try Engine.run(["compare","--partitioned","--refine"]) }
}

@Test func partitionedCommandsMatchSinglePassOutput() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    let obj = folder.appendingPathComponent("sheet.obj")
    try Data("v 0 0 0\nv 1 0 0.3\nv 1 1 0\nv 0 1 0.2\nf 1 2 3 4\nf 4 3 2 1\n".utf8).write(to:obj)
    let single = folder.appendingPathComponent("single.svo"), split = folder.appendingPathComponent("split.svo")
    _ = try Engine.run(["bake",obj.path,"--cell-cm","0.8","--out",single.path])
    _ = try Engine.run(["bake",obj.path,"--cell-cm","0.8","--partitioned","--out",split.path])
    #expect(try Data(contentsOf:single) == Data(contentsOf:split))
    let saved = folder.appendingPathComponent("sheet.svoproject")
    _ = try Engine.run(["recipe",obj.path,"--cell-cm","0.8","--partitioned","--out",saved.path])
    #expect(try Project.read(Data(contentsOf:saved)).partitioned == true)
    _ = try Engine.run(["bake",saved.path,"--out",folder.appendingPathComponent("replay.svo").path])
    #expect(try Data(contentsOf:folder.appendingPathComponent("replay.svo")) == Data(contentsOf:single))
    func report(_ flags: [String]) throws -> [String:Any] {
        let text = try Engine.run(["compare",obj.path,"--cell-cm","0.8","--width","64","--json"]+flags)
        return try #require(JSONSerialization.jsonObject(with:Data(text.utf8)) as? [String:Any])
    }
    let plain = try report([]), parts = try report(["--partitioned"])
    #expect(parts["surface_path"] as? String == "cpu-partitioned" && plain["surface_path"] as? String == "cpu")
    for key in ["matched_hits","missed_triangle_hits","extra_voxel_hits","surface_candidates"] {
        #expect(parts[key] as? Int == plain[key] as? Int)
    }
    #expect(parts["mean_absolute_depth_m"] as? Double == plain["mean_absolute_depth_m"] as? Double)
    #expect(try #require(parts["partitions"] as? Int) > 1)
    #expect(try #require(parts["largest_partition_cells"] as? Int) <= 32768)
}

/// Six hundred cells per side is past the single-pass limit of two million
/// cells. Check the streamed tree against direct per-cell triangle tests.
@Test func partitionedBakeExceedsTheSinglePassCellLimit() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    var project = Project()
    project.input = try Data(contentsOf:URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Examples/Cube.obj"))
    project.inputName = "Cube.obj"
    project["cell"] = 100.0/600
    #expect(throws:StudioError.self) { try Engine.grid(project,preview:false) }
    project.partitioned = true
    let out = folder.appendingPathComponent("cube.svo")
    let report = try PartitionedBake.write(project,to:out)
    let tree = try Octree(data:Data(contentsOf:out,options:.alwaysMapped))
    #expect(report.leaves > 2_000_000 && tree.leaves == report.leaves && tree.depth == 10)
    #expect(report.largestPartition <= 32768 && report.partitions > 1000)
    let source = try Triangle.scene(project)
    let frame = try GridFrame(source,size:Float(project["cell"])/100,limit:1024,scale:1,fit:false)
    let faces = source.compactMap { frame.candidate($0) }
    var soup = Soup(seed:0x51A7E), occupied = 0
    for sample in 0..<60_000 {
        // Half of the samples hug a cube face so both outcomes are well covered.
        var p = SIMD3<Int>(Int(soup.random()*602),Int(soup.random()*602),Int(soup.random()*602))
        if sample % 2 == 0 { p[sample % 3] = [0,1,599,600,601][sample % 5] }
        var expected: Surface?
        for face in faces where face.xs.contains(p.x) && face.ys.contains(p.y) && face.zs.contains(p.z)
            && face.test.intersects(V3(Float(p.x)+0.5,Float(p.y)+0.5,Float(p.z)+0.5)) {
            expected = face.sample
        }
        let offset = tree.attribute(Grid.morton(p.x,p.y,p.z))
        #expect((offset == nil) == (expected == nil))
        if let offset, let expected {
            occupied += 1
            #expect(Array(tree.bytes[offset..<(offset+8)]) == expected.bytes)
        }
    }
    print("Partitioned cube: \(report.leaves) leaves, \(report.partitions) blocks, \(occupied) occupied samples")
    #expect(occupied > 10_000)
}
