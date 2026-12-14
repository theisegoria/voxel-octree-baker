import Foundation
import simd
import Testing
@testable import StudioKit

private struct Faces {
    var seed: UInt64
    mutating func random() -> Float {
        seed = 6364136223846793005 &* seed &+ 1442695040888963407
        return Float(seed >> 40) / 16777216
    }
    mutating func vertex() -> V3 { V3(random(),random(),random()) }
    /// Small faces, thin faces that cross many blocks, a coincident reversed
    /// face, a face sharing an edge with another and a degenerate face.
    mutating func generate() -> [Triangle] {
        var result = [Triangle(V3(0,0,0),V3(1,0,0.02),V3(0,1,0),vertex())]
        for _ in 0..<12 {
            let a = vertex()
            result.append(Triangle(a,a + (vertex() - V3(repeating:0.5)) * 0.2,a + (vertex() - V3(repeating:0.5)) * 0.2,vertex()))
        }
        for axis in 0..<3 {
            var corners = [vertex(),vertex(),vertex()]
            let level = random()
            for i in 0..<3 { corners[i][axis] = level + 0.03 * random() }
            result.append(Triangle(corners[0],corners[1],corners[2],vertex()))
        }
        let first = result[4]
        result.append(Triangle(first.a,first.c,first.b,vertex()))
        result.append(Triangle(first.a,first.b,first.a + (vertex() - V3(repeating:0.5)) * 0.2,vertex()))
        result.append(Triangle(first.a,first.a,first.b,vertex()))
        return result
    }
}

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("refine-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
    return url
}

private func word(_ data: Data, _ at: Int) -> Int {
    Int(data.withUnsafeBytes { UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:at,as:UInt32.self)) })
}

@Test func partitionedRefinementMatchesSinglePassBytes() throws {
    var checked = 0, deepest = 0, references = 0
    for seed in 0..<36 {
        var faces = Faces(seed:UInt64(seed) &* 0x9E3779B97F4A7C15 &+ 5)
        let triangles = faces.generate()
        // Depths five through ten, with and without Fit and a source scale.
        let size: Float = seed % 12 == 11 ? 1.0/700 : [1.0/20, 1.0/40, 1.0/90, 1.0/200, 1.0/310][seed % 5]
        let scale: Float = seed % 5 == 0 && seed % 12 != 11 ? 1.7 : 1, fit = seed % 7 == 0
        let grid = try Grid(triangles,size:size,limit:1024,scale:scale,fit:fit,retainFaces:true)
        let tree = try Octree(data:Octree.encode(grid))
        let reference = try RefinedScene.encode(tree:tree,grid:grid,faces:triangles,scale:scale)
        let builder = RefinedScene.Builder()
        let (bytes,report) = try PartitionedBake.data(triangles,size:size,scale:scale,fit:fit,faces:builder)
        #expect(bytes == tree.bytes)
        #expect(builder.encode(snapshot:bytes) == reference)
        #expect(builder.leaves == report.leaves)
        deepest = max(deepest,report.depth)
        references += word(reference,24)
        checked += 1
    }
    print("Partitioned refinement parity: \(checked) scenes, deepest tree \(deepest), \(references) references")
    #expect(checked == 36 && deepest == 10)
}

@Test func partitionedRefinedPairMatchesSinglePassFolder() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    let sheets = URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("../../Examples/Grazing.obj")
    for cell in ["25","2"] {
        let single = folder.appendingPathComponent("single"+cell), split = folder.appendingPathComponent("split"+cell)
        _ = try Engine.run(["refine",sheets.path,"--cell-cm",cell,"--out",single.path])
        _ = try Engine.run(["refine",sheets.path,"--cell-cm",cell,"--partitioned","--out",split.path])
        for name in ["Scene.svo","Scene.svorefine"] {
            #expect(try Data(contentsOf:single.appendingPathComponent(name)) == Data(contentsOf:split.appendingPathComponent(name)))
        }
        let ray = ["cast",split.path,"--ray","0.55,0.26,-1,0,0,1","--json"]
        #expect(try Engine.run(ray) == Engine.run(["cast",single.path] + ray.dropFirst(2)))
    }
    // A saved partitioned project refines through the same path.
    let saved = folder.appendingPathComponent("sheets.svoproject")
    _ = try Engine.run(["recipe",sheets.path,"--cell-cm","2","--partitioned","--out",saved.path])
    _ = try Engine.run(["refine",saved.path,"--out",folder.appendingPathComponent("saved").path])
    #expect(try Data(contentsOf:folder.appendingPathComponent("saved/Scene.svorefine"))
            == Data(contentsOf:folder.appendingPathComponent("split2/Scene.svorefine")))
    // Existing folders are preserved and no temporary files remain.
    #expect(throws:StudioError.self) {
        try Engine.run(["refine",sheets.path,"--partitioned","--out",folder.appendingPathComponent("split2").path])
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).sorted()
            == ["saved","sheets.svoproject","single2","single25","split2","split25"])
    var solid = Project()
    solid.partitioned = true
    solid.solid = true
    #expect(throws:StudioError.self) { try RefinedScene.export(solid,to:folder.appendingPathComponent("solid")) }
}

/// One tilted face whose bounds hold more cell tests than the single-pass
/// budget. Sampled cells list exactly the triangles a direct test accepts.
/// About 80 million cell tests, so it runs with SVO_REFINED_LONG=1, best in Release.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SVO_REFINED_LONG"] == "1", "Set SVO_REFINED_LONG=1"))
func partitionedRefinementExceedsTheSinglePassCandidateBudget() throws {
    var faces = Faces(seed:0xF00D)
    var triangles = [Triangle(V3(0,0,0.45),V3(1,0.08,0),V3(0.06,1,1),V3(0.8,0.4,0.2))]
    for _ in 0..<40 {
        let a = faces.vertex()
        triangles.append(Triangle(a,a + (faces.vertex() - V3(repeating:0.5)) * 0.1,a + (faces.vertex() - V3(repeating:0.5)) * 0.1,faces.vertex()))
    }
    let size: Float = 1.0/430
    #expect(throws:StudioError.self) { try Grid(triangles,size:size,limit:1024,retainFaces:true) }
    let builder = RefinedScene.Builder()
    let (bytes,report) = try PartitionedBake.data(triangles,size:size,faces:builder)
    #expect(report.candidates > 75_000_000)
    let index = builder.encode(snapshot:bytes)
    let scene = try RefinedScene(snapshot:bytes,refinement:index)
    let tree = scene.tree
    let frame = try GridFrame(triangles,size:size,limit:1024,scale:1,fit:false)
    let candidates = triangles.map { frame.candidate($0) }
    let leaves = word(index,20)
    func listed(_ leaf: Int) -> [Int] {
        (word(index,32+4*leaf)..<word(index,32+4*(leaf+1))).map { word(index,32+4*(leaves+1+$0)) }
    }
    var occupied = 0
    for sample in 0..<20_000 {
        var p = SIMD3<Int>(Int(faces.random()*431),Int(faces.random()*431),Int(faces.random()*431))
        // Half of the samples sit on the big face, so both outcomes are covered.
        if sample % 2 == 0 {
            let u = faces.random(), v = faces.random() * (1 - u), t = triangles[0]
            let q = (t.a + (t.b - t.a) * u + (t.c - t.a) * v - frame.base) / frame.cell
            p = SIMD3(Int(q.x),Int(q.y),Int(q.z))
        }
        let center = V3(Float(p.x)+0.5,Float(p.y)+0.5,Float(p.z)+0.5)
        let expected = candidates.indices.filter { i in
            guard let c = candidates[i] else { return false }
            return c.xs.contains(p.x) && c.ys.contains(p.y) && c.zs.contains(p.z) && c.test.intersects(center)
        }
        guard let offset = tree.attribute(Grid.morton(p.x,p.y,p.z)) else {
            #expect(expected.isEmpty)
            continue
        }
        occupied += 1
        #expect(listed((offset - tree.attributeStart) / 8) == expected)
    }
    // Rays straight down onto the big face hit it at the analytic depth.
    let t = triangles[0], normal = simd_normalize(simd_cross(SIMD3<Double>(t.b - t.a),SIMD3<Double>(t.c - t.a)))
    var hits = 0
    for _ in 0..<2_000 {
        let u = Double(faces.random()), v = Double(faces.random()) * (1 - u)
        let target = SIMD3<Double>(t.a) + SIMD3<Double>(t.b - t.a) * u + SIMD3<Double>(t.c - t.a) * v
        let origin = SIMD3<Double>(target.x,target.y,2)
        guard let hit = scene.cast(from:origin,direction:[0,0,-1]) else { continue }
        let depth = simd_dot(SIMD3<Double>(t.a) - origin,normal) / simd_dot([0,0,-1],normal)
        if hit.triangle == 0 {
            hits += 1
            #expect(abs(hit.distanceMeters - depth) < 1e-5)
        } else {
            #expect(hit.distanceMeters <= depth + 1e-5)
        }
    }
    print("Partitioned refinement past the budget: \(report.candidates) tests, \(report.leaves) leaves, \(occupied) occupied samples, \(hits) face hits")
    #expect(occupied > 9_000 && hits > 1_500)
}

@Test func refinementIndexKeepsTheSVOR1Limits() throws {
    let builder = RefinedScene.Builder()
    for leaf in 0..<RefinedScene.Builder.leafLimit { try builder.append(CollectionOfOne(UInt32(leaf & 7))) }
    let error = #expect(throws:StudioError.self) { try builder.append(CollectionOfOne(UInt32(0))) }
    #expect(error?.message == "Triangle refinement holds at most two million cells. Increase cell size.")
    let references = RefinedScene.Builder()
    try references.append(repeatElement(UInt32(0),count:RefinedScene.Builder.referenceLimit))
    #expect(throws:StudioError.self) { try references.append(CollectionOfOne(UInt32(1))) }
}

/// SVOR 1 holds at most two million leaves. A larger partitioned scene is
/// rejected after part of the bake and leaves nothing behind.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SVO_REFINED_LONG"] == "1", "Set SVO_REFINED_LONG=1"))
func partitionedRefinementKeepsTheIndexLimits() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    var project = Project()
    project.input = try Data(contentsOf:URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Examples/Cube.obj"))
    project.inputName = "Cube.obj"
    // 640 cells per side: about 2.46 million surface cells.
    project["cell"] = 0.625
    project["scale"] = 4
    project.partitioned = true
    let error = #expect(throws:StudioError.self) {
        try RefinedScene.export(project,to:folder.appendingPathComponent("cube"))
    }
    #expect(error?.message == "Triangle refinement holds at most two million cells. Increase cell size.")
    #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).isEmpty)
}
