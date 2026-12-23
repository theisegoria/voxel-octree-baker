import CryptoKit
import Foundation
import simd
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

    /// A closed box of twelve faces on eight shared corners, optionally turned.
    mutating func box(_ center: V3, _ size: V3, turned: Bool) -> [Triangle] {
        var u = V3(1,0,0), v = V3(0,1,0), w = V3(0,0,1)
        if turned {
            u = simd_normalize(vertex() - V3(0.5,0.5,0.47))
            v = simd_normalize(simd_cross(u,vertex() - V3(0.52,0.5,0.5)))
            w = simd_cross(u,v)
        }
        let corners = (0..<8).map { i in
            center + (u * (i & 1 == 0 ? -size.x : size.x) + v * (i & 2 == 0 ? -size.y : size.y)
                      + w * (i & 4 == 0 ? -size.z : size.z)) * 0.5
        }
        let color = vertex()
        return [(0,2,3,1),(4,5,7,6),(0,1,5,4),(2,6,7,3),(0,4,6,2),(1,3,7,5)].flatMap { a,b,c,d in
            [Triangle(corners[a],corners[b],corners[c],color),Triangle(corners[a],corners[c],corners[d],color)]
        }
    }

    /// Closed shells: turned and axis-aligned boxes that overlap, one box
    /// nested in another and one on cell boundaries.
    mutating func solids() -> [Triangle] {
        var result = box(V3(0.5,0.5,0.5),V3(1,1,1) * (0.25 + 0.2 * random()),turned:false)
        result += box(V3(0.5,0.5,0.5),V3(repeating:0.12),turned:true)
        for i in 0..<4 {
            let size = V3(0.08,0.08,0.08) + V3(random(),random(),random()) * 0.22
            result += box(V3(repeating:0.2) + vertex() * 0.6,size,turned:i % 2 == 0)
        }
        result += box(V3(0.25,0.75,0.25),V3(0.125,0.25,0.125),turned:false)
        return result
    }

    /// Small shells far apart, for a deep tree that still fits one pass.
    mutating func sparse() -> [Triangle] {
        var result = box(V3(0.03,0.03,0.03),V3(repeating:0.06),turned:false)
        result += box(V3(0.97,0.97,0.97),V3(repeating:0.06),turned:true)
        for i in 0..<6 {
            result += box(V3(repeating:0.1) + vertex() * 0.8,V3(0.03,0.03,0.03) + vertex() * 0.07,turned:i % 2 == 0)
        }
        return result
    }
}

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("partitioned-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
    return url
}

@Test func sparseBlocksKeepSourceOrderAtAllPartitionDepths() throws {
    for depth in 7...10 {
        let cell = 1 / Float(1 << (depth-1))
        var triangles = [Triangle]()
        for k in 0..<96 {
            let a = V3(Float(k%16),Float(k/16),Float((k*7)%16))/15
            let b = a + V3(cell,0,0), c = a + V3(0,cell,cell/2)
            triangles.append(Triangle(a,b,c,V3(1,0,0)))
            triangles.append(Triangle(a,c,b,V3(0,1,0)))
        }
        let grid = try Grid(triangles,size:cell,limit:1024,retainFaces:true)
        let tree = try Octree(data:Octree.encode(grid))
        let builder = RefinedScene.Builder()
        let (bytes,report) = try PartitionedBake.data(triangles,size:cell,faces:builder)
        #expect(report.depth == depth && report.partitions >= 96)
        #expect(bytes == tree.bytes)
        #expect(try builder.encode(snapshot:bytes) == RefinedScene.encode(tree:tree,grid:grid,faces:triangles,scale:1))
        #expect(RefinedScene.Builder.referenceLimit - builder.remainingReferences == 2*report.leaves)
    }
}

@Test func refinementRejectsEditMarginsBeforeStagingFaces() throws {
    let triangle = Triangle(.zero,V3(1,0,0),V3(0,1,0),V3(repeating:1))
    let edits = [try VolumeEdit.parse("cut,0.5,0.5,0,0.1")]
    for size: Float in [0.1,0.01] {
        let faces = RefinedScene.Builder()
        #expect(throws:StudioError.self) {
            try PartitionedBake.data([triangle],size:size,edits:edits,faces:faces)
        }
        #expect(faces.leaves == 0 && faces.remainingReferences == RefinedScene.Builder.referenceLimit)
    }
}

@Test func blockMarginsAffectNormalsButNeverOwnCells() throws {
    var soup = Soup(seed:89)
    for depth in 7...10 {
        let cell = 1 / Float(1 << (depth-1))
        let beam = soup.box(V3(0.5,2*cell,2*cell),V3(1,4*cell,4*cell),turned:false)
        let centre = SIMD3<Double>(0.5,Double(cell)*2,Double(cell)*2)
        let edits = [VolumeEdit(operation:.cutBox,center:centre,radius:Double(cell)*3),
                     VolumeEdit(operation:.add,center:centre,radius:Double(cell)*1.5),
                     VolumeEdit(operation:.paint,center:centre,radius:Double(cell)*2,material:.chalk)]
        let grid = try Grid(beam,size:cell,limit:1024,solid:true,edits:edits)
        let (bytes,report) = try PartitionedBake.data(beam,size:cell,solid:true,edits:edits)
        #expect(report.depth == depth && bytes == Octree.encode(grid))
        let counts = try #require(report.solid)
        #expect(counts.impacts == grid.solidStats?.impacts)
        #expect(counts.shell == grid.solidStats?.shell && counts.filled == grid.solidStats?.filled)
        #expect(counts.removed > 0 && counts.added > 0 && counts.painted > 0)
    }
}

@Test func siblingSpansRespectShellOrderAndFallBackOnOverflow() throws {
    var soup = Soup(seed:904)
    // Sixteen Z blocks per column, with a second shell inside the first.
    let centre = V3(0.1,0.1,0.5)
    let shells = soup.box(centre,V3(0.2,0.2,1),turned:false)
        + soup.box(centre,V3(0.12,0.12,0.8),turned:false)
    let cell: Float = 1/64
    let edits = [VolumeEdit(operation:.cut,center:SIMD3(0.1,0.1,0.5),radius:0.08)]
    for parity in [false,true] {
        let grid = try Grid(shells,size:cell,limit:1024,solid:true,shellParity:parity,edits:edits)
        let (bytes,report) = try PartitionedBake.data(shells,size:cell,solid:true,shellParity:parity,edits:edits)
        #expect(bytes == Octree.encode(grid))
        // Eight spans cannot hold the full padded XY window.
        let (split,splitReport) = try PartitionedBake.data(shells,size:cell,solid:true,shellParity:parity,edits:edits,batch:8)
        #expect(split == bytes && splitReport == report)
    }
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
    // Public demo at 5 mm, from the reference CPU encoder before packed blocks.
    let hash = SHA256.hash(data:reference).map { String(format:"%02x",$0) }.joined()
    #expect(hash == "980917c09f5578ba3340f48c0bf1ee61d7b4abc95e0a8e5389ad13d69c25337e")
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
    // Metal with partitioning is checked by the GPU parity tests. These rejections
    // happen before any Metal work.
    project.metal = true
    let both = try Project.read(project.encoded())
    #expect(both.metal == true && both.partitioned == true)
    #expect(throws:StudioError.self) { try Engine.run(["compare","--partitioned","--gpu","--refine"]) }
    #expect(throws:StudioError.self) { try Engine.run(["compare","--partitioned","--solid","--refine"]) }
    #expect(throws:StudioError.self) { try Engine.run(["refine","--partitioned","--gpu","--out","unused"]) }
    #expect(throws:StudioError.self) {
        try PartitionedBake.data([Triangle(V3(0,0,0),V3(1,0,0),V3(0,1,0),V3(1,1,1))],size:0.01,
                                 faces:RefinedScene.Builder(),metal:.automatic)
    }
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

@Test func partitionedSolidMatchesSinglePassBytes() throws {
    var checked = 0, deepest = 0, interior = 0
    for seed in 0..<24 {
        var soup = Soup(seed:UInt64(seed) &* 0x9E3779B97F4A7C15 &+ 5)
        let deep = seed % 6 >= 4
        let triangles = deep ? soup.sparse() : soup.solids()
        // Depths six through ten, with and without Fit and a source scale.
        let size: Float = [1.0/40, 1.0/75, 1.0/110, 1.0/160, 1.0/300, 1.0/600][seed % 6]
        let scale: Float = seed % 5 == 0 && seed % 6 < 3 ? 1.7 : 1, fit = seed % 7 == 0
        let grid = try Grid(triangles,size:size,limit:1024,scale:scale,fit:fit,solid:true)
        let reference = Octree.encode(grid)
        // Every fourth scene sorts a few crossings at a time, so column windows are split.
        let (bytes,report) = try PartitionedBake.data(triangles,size:size,scale:scale,fit:fit,solid:true,
                                                      batch:seed % 4 == 3 ? 40 : PartitionedBake.crossingBatch)
        #expect(bytes == reference)
        let stats = try #require(report.solid), expected = try #require(grid.solidStats)
        #expect(stats.shell == expected.shell && stats.filled == expected.filled)
        #expect(report.leaves == grid.cells.count && report.candidates == grid.candidates)
        #expect(report.largestPartition <= max(32768,report.depth <= 6 ? report.leaves : 0))
        deepest = max(deepest,report.depth)
        interior += stats.filled
        checked += 1
    }
    print("Partitioned solid parity: \(checked) scenes, deepest tree \(deepest), \(interior) interior cells")
    #expect(checked == 24 && deepest == 10 && interior > 1_000_000)
    // The aqueduct: 25 intersecting shells in several colours.
    var project = Project()
    project.solid = true
    project["cell"] = 1
    let single = try Engine.baked(project).bytes
    project.partitioned = true
    #expect(try Engine.baked(project).bytes == single)
    #expect(try PartitionedBake.validate(project).bytes == single.count)
}

@Test func partitionedSolidRejectsWhatTheSinglePassRejects() throws {
    var soup = Soup(seed:77)
    var open = soup.box(V3(0.5,0.5,0.5),V3(repeating:0.6),turned:true)
    open.removeLast()
    #expect(throws:StudioError.self) { try PartitionedBake.data(open,size:1.0/200,solid:true) }
    var doubled = soup.box(V3(0.5,0.5,0.5),V3(repeating:0.6),turned:false)
    doubled += doubled
    #expect(throws:StudioError.self) { try PartitionedBake.data(doubled,size:1.0/200,solid:true) }
}

/// A solid cube 160 cells wide holds twice the single-pass limit. The streamed
/// file is checked against the cube itself, cell by cell on a sample.
@Test func partitionedSolidExceedsTheSinglePassCellLimit() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    var project = Project()
    project.input = try Data(contentsOf:URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Examples/Cube.obj"))
    project.inputName = "Cube.obj"
    project["cell"] = 100.0/160
    project.solid = true
    #expect(throws:StudioError.self) { try Engine.grid(project,preview:false) }
    project.partitioned = true
    let out = folder.appendingPathComponent("cube.svo")
    let report = try PartitionedBake.write(project,to:out)
    #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path) == ["cube.svo"])
    let tree = try Octree(data:Data(contentsOf:out,options:.alwaysMapped))
    let stats = try #require(report.solid)
    #expect(report.leaves > 4_000_000 && tree.leaves == report.leaves && tree.depth == 8)
    #expect(stats.shell + stats.filled == report.leaves && stats.filled > 3_900_000)
    #expect(report.largestPartition == 512)
    let source = try Triangle.scene(project)
    let frame = try GridFrame(source,size:Float(project["cell"])/100,limit:1024,scale:1,fit:false)
    let faces = source.compactMap { frame.candidate($0) }
    let inside = Surface(color:source[0].color * 0.62,normal:V3(0,0,-1)).bytes
    var soup = Soup(seed:0xC0BE), shell = 0, filled = 0
    for sample in 0..<40_000 {
        var p = SIMD3<Int>(Int(soup.random()*164),Int(soup.random()*164),Int(soup.random()*164))
        if sample % 2 == 0 { p[sample % 3] = [0,1,159,160,161][sample % 5] }
        var expected: [UInt8]?
        for face in faces where face.xs.contains(p.x) && face.ys.contains(p.y) && face.zs.contains(p.z)
            && face.test.intersects(V3(Float(p.x)+0.5,Float(p.y)+0.5,Float(p.z)+0.5)) {
            expected = face.sample.bytes
        }
        if expected == nil, (1...159).contains(p.x), (1...159).contains(p.y), (1...159).contains(p.z) { expected = inside }
        if expected != nil, expected != inside { shell += 1 } else if expected != nil { filled += 1 }
        let offset = tree.attribute(Grid.morton(p.x,p.y,p.z))
        #expect((offset == nil) == (expected == nil))
        if let offset, let expected { #expect(Array(tree.bytes[offset..<(offset+8)]) == expected) }
    }
    print("Partitioned solid cube: \(report.leaves) leaves, \(stats.filled) interior, \(shell) shell and \(filled) interior samples")
    #expect(shell > 5_000 && filled > 10_000)
}

private func example(_ name: String) throws -> Data {
    try Data(contentsOf:URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("../../Examples/"+name))
}

private extension Soup {
    /// A log that uses every operation, placed inside and around a unit scene of the given scale.
    mutating func edits(_ count: Int, scale: Float, reach: Float, brick: Data) throws -> [VolumeEdit] {
        let all = VolumeEdit.Operation.allCases
        return try (0..<count).map { i in
            // Start with a cut so every log needs the neighbour margin.
            let op = i == 0 ? VolumeEdit.Operation.cut : all[Int(random() * Float(all.count)) % all.count]
            let centre = SIMD3<Double>(vertex() * 1.1 - V3(repeating:0.05)) * Double(scale)
            let radius = Double(0.02 + 0.13 * random()) * Double(scale * reach)
            let end = op.isCapsule ? centre + SIMD3<Double>(vertex() - V3(repeating:0.5)) * 0.5 * Double(scale) : nil
            let material = op.isCut || op.isRoughness ? nil : VolumeEdit.Material.allCases[i % 3]
            let edit = VolumeEdit(operation:op,center:centre,radius:radius,material:material,end:end,
                                  roughness:op.isRoughness ? UInt8(i * 37 % 256) : nil,brick:op.isBrick ? brick : nil)
            try VolumeEdit.validate([edit])
            return edit
        }
    }
}

@Test func partitionedEditsMatchSinglePassBytes() throws {
    let brick = try example("Knob.i16")
    var checked = 0, deepest = 0, used = Set<VolumeEdit.Operation>()
    var removed = 0, added = 0, painted = 0
    for seed in 0..<30 {
        var soup = Soup(seed:UInt64(seed) &* 0x9E3779B97F4A7C15 &+ 23)
        let deep = seed % 6 >= 4
        let triangles = deep ? soup.sparse() : soup.solids()
        let size: Float = [1.0/40, 1.0/75, 1.0/110, 1.0/160, 1.0/300, 1.0/600][seed % 6]
        let scale: Float = seed % 5 == 0 && seed % 6 < 3 ? 1.7 : 1, fit = seed % 7 == 0
        var edits = try soup.edits(4 + seed % 9,scale:scale,reach:deep ? 0.3 : 1,brick:brick)
        if seed % 3 == 0 {
            // Remove a whole shell, add far from the mesh, then repaint and cut the addition.
            let far = SIMD3<Double>(0.9,0.1,0.9) * Double(scale), r = 0.06 * Double(scale)
            edits.append(VolumeEdit(operation:.cutBox,center:SIMD3<Double>(0.25,0.75,0.25) * Double(scale),radius:0.2 * Double(scale)))
            edits.append(VolumeEdit(operation:.addBrick,center:far,radius:r,material:.chalk,brick:brick))
            edits.append(VolumeEdit(operation:.paint,center:far,radius:r * 0.7,material:.slate))
            edits.append(VolumeEdit(operation:.cutCapsule,center:far,radius:r * 0.3,end:far + SIMD3<Double>(r,r,-r)))
        }
        edits.forEach { used.insert($0.operation) }
        if ProcessInfo.processInfo.environment["SVO_EDIT_SEQUENCES"] == "1" {
            // Keep the generated positions and stroke order. OBJ provides one
            // material for both independent paths, including turned shells.
            var obj = ""
            for triangle in triangles {
                for p in [triangle.a,triangle.b,triangle.c] { obj += "v \(p.x) \(p.y) \(p.z)\n" }
                obj += "f -3 -2 -1\n"
            }
            var project = Project()
            project.input = Data(obj.utf8)
            project.inputName = "seed.obj"
            project.solid = true
            project["cell"] = Double(size) * 100
            project["scale"] = Double(scale)
            project["fit"] = fit ? 1 : 0
            var live = try SolidPublication(project)
            for (step,edit) in edits.enumerated() {
                let next = try live.appending([edit])
                let full = try live.appending([edit],fullRebuild:true)
                try #require(next.bytes == full.bytes, "seed \(seed), step \(step)")
                #expect(next.state.stats == full.state.stats)
                live = next
            }
        }
        let grid = try Grid(triangles,size:size,limit:1024,scale:scale,fit:fit,solid:true,edits:edits)
        let reference = Octree.encode(grid)
        let (bytes,report) = try PartitionedBake.data(triangles,size:size,scale:scale,fit:fit,solid:true,edits:edits)
        #expect(bytes == reference)
        let stats = try #require(report.solid), expected = try #require(grid.solidStats)
        #expect(stats.shell == expected.shell && stats.filled == expected.filled && stats.removed == expected.removed)
        #expect(stats.added == expected.added && stats.painted == expected.painted)
        #expect(report.leaves == stats.shell + stats.filled - stats.removed + stats.added)
        deepest = max(deepest,report.depth)
        removed += stats.removed; added += stats.added; painted += stats.painted
        checked += 1
    }
    print("Partitioned edit parity: \(checked) scenes, deepest tree \(deepest), \(removed) removed, \(added) added, \(painted) painted")
    #expect(checked == 30 && deepest == 10 && used.count == VolumeEdit.Operation.allCases.count)
    #expect(removed > 100_000 && added > 100_000 && painted > 10_000)
}

@Test func partitionedEditLogsReplayToSinglePassBytes() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    let cube = URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("../../Examples/Cube.obj").path
    let knob = URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("../../Examples/Knob.i16").path
    func path(_ name: String) -> String { folder.appendingPathComponent(name).path }
    let options = ["--solid","--cell-cm","1.25","--edit","cut,0.5,0.5,0.5,0.2","--edit","add-box,0.5,0.5,0.5,0.05,slate"]
    let more = ["--edit","cut-capsule,0.1,0.1,0.1,0.9,0.9,0.9,0.07","--edit","paint,0.5,0.5,0,0.3,chalk",
                "--edit","roughness-box,0.2,0.2,1,0.15,12","--edit","add-brick,0.5,1.2,0.5,0.3","--edit","cut-brick,0.9,0.1,0.9,0.25",
                "--brick",knob]
    _ = try Engine.run(["bake",cube]+options+more+["--out",path("single.svo")])
    _ = try Engine.run(["bake",cube,"--partitioned"]+options+more+["--out",path("split.svo")])
    #expect(try Data(contentsOf:URL(fileURLWithPath:path("single.svo"))) == Data(contentsOf:URL(fileURLWithPath:path("split.svo"))))
    // A partitioned recipe, a version 2 log saved from it and the replay of that log.
    _ = try Engine.run(["recipe",cube,"--partitioned"]+options+["--out",path("cube.svoproject")])
    let recipe = try Project.read(Data(contentsOf:URL(fileURLWithPath:path("cube.svoproject"))))
    #expect(recipe.partitioned == true && recipe.solid == true && recipe.edits?.count == 2)
    _ = try Engine.run(["edit-log",path("cube.svoproject")]+more+["--out",path("cube.svoedits")])
    _ = try Engine.run(["replay",path("cube.svoproject"),path("cube.svoedits"),"--expect-count","7","--out",path("replay.svo")])
    #expect(try Data(contentsOf:URL(fileURLWithPath:path("replay.svo"))) == Data(contentsOf:URL(fileURLWithPath:path("single.svo"))))
    func report(_ flags: [String]) throws -> [String:Any] {
        let text = try Engine.run(["compare",cube,"--width","64","--json"]+options+more+flags)
        return try #require(JSONSerialization.jsonObject(with:Data(text.utf8)) as? [String:Any])
    }
    let plain = try report([]), parts = try report(["--partitioned"])
    #expect(parts["surface_path"] as? String == "cpu-partitioned")
    for key in ["matched_hits","surface_cells","interior_cells","removed_cells","added_cells","painted_cells","occupied_cells"] {
        #expect(parts[key] as? Int == plain[key] as? Int && parts[key] != nil)
    }
    // A stream of the partitioned recipe carries the same solid marker and materials.
    let single = try Engine.run(["stream",cube,"--json"]+options+["--out",path("a.svo")])
    let split = try Engine.run(["stream",cube,"--partitioned","--json"]+options+["--out",path("b.svo")])
    #expect(single == split)
    #expect(try Data(contentsOf:URL(fileURLWithPath:path("a.svo"))) == Data(contentsOf:URL(fileURLWithPath:path("b.svo"))))
    #expect(throws:StudioError.self) {
        try Engine.run(["bake",cube,"--partitioned","--solid","--cell-cm","1.25","--edit","cut-box,0.5,0.5,0.5,2","--out",path("none.svo")])
    }
    #expect(!FileManager.default.fileExists(atPath:path("none.svo")))
    #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).allSatisfy { !$0.hasPrefix(".") })
}

/// Edits on a solid twice the single-pass limit, checked against the shapes themselves.
@Test func partitionedEditsExceedTheSinglePassCellLimit() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    var project = Project()
    project.input = try example("Cube.obj")
    project.inputName = "Cube.obj"
    project["cell"] = 100.0/160
    project.solid = true
    project.partitioned = true
    let out = folder.appendingPathComponent("plain.svo")
    let plain = try PartitionedBake.write(project,to:out)
    let cut = VolumeEdit(operation:.cut,center:SIMD3(0.5,0.5,0.5),radius:0.3)
    let add = VolumeEdit(operation:.addBox,center:SIMD3(0.5,0.5,0.5),radius:0.1,material:.slate)
    let paint = VolumeEdit(operation:.paintCapsule,center:SIMD3(0.5,0.5,0.45),radius:0.05,material:.chalk,end:SIMD3(0.5,0.5,0.55))
    project.edits = [cut,add,paint]
    let report = try PartitionedBake.write(project,to:out)
    let stats = try #require(report.solid)
    #expect(report.leaves > 3_000_000 && report.leaves == plain.leaves - stats.removed + stats.added)
    #expect(stats.removed > 400_000 && stats.added > 30_000 && stats.painted > 3_000)
    let tree = try Octree(data:Data(contentsOf:out,options:.alwaysMapped))
    let shapes = [cut,add,paint].map { EditShape($0,origin:tree.origin,cell:tree.cell,side:1 << tree.depth) }
    let slate = Surface(color:VolumeEdit.Material.slate.color,normal:V3(0,1,0)).bytes
    let chalk = Surface(color:VolumeEdit.Material.chalk.color,normal:V3(0,1,0)).bytes
    var soup = Soup(seed:0xED17), cells = [0,0,0,0]
    for _ in 0..<40_000 {
        // Interior cells only, so the unedited state is known without the mesh.
        let p = SIMD3<Int>(1+Int(soup.random()*159),1+Int(soup.random()*159),1+Int(soup.random()*159))
        let centre = SIMD3<Double>(Double(p.x)+0.5,Double(p.y)+0.5,Double(p.z)+0.5)
        let inCut = shapes[0].intersects(centre), inAdd = shapes[1].intersects(centre), inPaint = shapes[2].intersects(centre)
        let offset = tree.attribute(Grid.morton(p.x,p.y,p.z))
        #expect((offset == nil) == (inCut && !inAdd))
        guard let offset else { cells[0] += 1; continue }
        let colour = Array(tree.bytes[offset..<(offset+3)])
        if inPaint { #expect(colour == Array(chalk[0..<3])); cells[1] += 1 }
        else if inCut { #expect(colour == Array(slate[0..<3])); cells[2] += 1 }
        else { cells[3] += 1 }
    }
    print("Partitioned edited cube: \(report.leaves) leaves, \(stats.removed) removed, \(stats.added) added, samples \(cells)")
    #expect(cells.allSatisfy { $0 > 20 })
}

/// A height-column terrain built in memory: half bedrock, a quarter soil and the rest sediment.
private func terrain(width: Int, _ height: (Int,Int) -> Int) throws -> Project {
    var rasters = [Data](repeating:Data(),count:4)
    for z in 0..<width { for x in 0..<width {
        let h = height(x,z)
        for (i,value) in [h,h/2,h/4,h-h/2-h/4].enumerated() { rasters[i].append(contentsOf:[UInt8(value & 255),UInt8(value >> 8)]) }
    } }
    let manifest = Data(("{\"byteOrder\":\"little\",\"format\":\"terrain\",\"height\":\(width),\"layout\":\"row-major-zx\","
        + "\"spacingMeters\":1,\"version\":1,\"verticalMetersPerUnit\":0.01,\"width\":\(width)}").utf8)
    var project = Project()
    project.name = "Hills"
    project.inputName = "Hills.terrain"
    project.input = manifest
    project["cell"] = 100
    project.terrain = TerrainSource(width:width,minor:0,digest:Data(SHA256.hash(data:manifest)),height:rasters[0],
                                    bedrock:rasters[1],soil:rasters[2],sediment:rasters[3],protected:Data(count:width*width))
    return try Project.read(project.encoded())
}

private func hills(_ x: Int, _ z: Int) -> Int {
    // A bare patch of zero height, so some columns and blocks are empty.
    if (50..<64).contains(x), (70..<90).contains(z) { return 0 }
    return 100+Int(80*sin(Double(x)*0.13)*cos(Double(z)*0.07))+(x*z)%7
}

/// Five voxels per metre puts source seams both inside and across blocks.
/// The raised column sets the depth independently of the cropped footprint.
@Test func partitionedPackedBlocksRespectCutsAndPartialEdges() throws {
    for depth in 7...10 {
        let edge = 1 << (depth-5)
        let width = edge + 5
        let height = (1 << (depth-1)) + 1
        var project = try terrain(width:width) { x,z in
            if x == width-1 && z == 0 { return 20 * height }
            return 20 * (2*edge+2+(x+3*z)%5)
        }
        project["cell"] = 20
        project.partitioned = true
        // Cut below the original bedrock just inside a filled block. Its
        // neighbours must remain filled and keep all three materials.
        project.terrainDigs = [TerrainDig(x:1,z:1,depthCM:40*edge+100)]
        let columns = try TerrainColumns(project)
        let reference = try columns.encode()
        let (bytes,report) = try PartitionedBake.data(project)
        let measured = try Octree(data:bytes)
        let dry = try PartitionedBake.validate(project)
        #expect(bytes == reference)
        #expect(report == dry)
        #expect(report.depth == depth && report.largestPartition == edge*edge*edge)
        #expect(columns.layout.bytes == report.bytes && columns.layout.chunks == report.chunks)
        #expect(columns.layout.levels == measured.levelCounts)
        #expect(columns.layout.residentNodes == measured.levelCounts.prefix(6).reduce(0,+))
        #expect(columns.columns[width+1].top < columns.columns[width+1].rock)
    }
}

@Test func partitionedTerrainPreflightIncludesNodesAndDirectory() throws {
    var project = try terrain(width:50) { _,_ in 2400 }
    project["cell"] = 5
    let columns = try TerrainColumns(project,leafLimit:.max)
    // A 1000 x 480 x 1000 slab fits if only 8-byte attributes are counted.
    let plan = columns.layout
    #expect(plan.leaves == 480_000_000)
    #expect(8 * plan.leaves < Int(UInt32.max) && plan.bytes > Int(UInt32.max))
    let expected = (1...10).reversed().map { level -> Int in
        let edge = 1 << level
        let w = (1000+edge-1)/edge, h = (480+edge-1)/edge
        return w*w*h
    }
    #expect(plan.levels == expected && plan.chunks == 1 + 32*15*32)
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    // The parent of the spool deliberately doesn't exist. A file I/O error
    // instead of the format error means we started writing too early.
    let spool = folder.appendingPathComponent("absent/tree")
    do {
        _ = try columns.partitioned(spools:spool,leafLimit:nil,dry:false) { _ in Issue.record("Unexpected output") }
        Issue.record("Oversized terrain accepted")
    } catch let error as StudioError {
        #expect(error.message == PartitionedBake.Assembler.tooLarge.message)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).isEmpty)
}

@Test func partitionedCancellationDuringReplayStopsPublication() async throws {
    var project = try terrain(width:32) { _,_ in 1800 }
    project["cell"] = 20
    let columns = try TerrainColumns(project)
    let stopped = try await Task.detached {
        var emissions = 0
        do {
            _ = try columns.partitioned(spools:nil,leafLimit:nil,dry:false) { _ in
                emissions += 1
                if emissions == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            }
            return false
        } catch is CancellationError {
            return emissions == 2
        }
    }.value
    #expect(stopped)
}

@Test func partitionedTerrainColumnsMatchSinglePassBytes() throws {
    let crater = try Engine.importing(URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Examples/Crater.terrain"),into:Project())
    var cases = [(Project,Double)]()
    for cm in [100.0,50,25,20,10,5,4,2] { cases.append((crater,cm)) }
    let wide = try terrain(width:200,hills)
    for cm in [100.0,50,20] { cases.append((wide,cm)) }
    var deepest = 0, blocks = 0, leaves = 0
    for (index,(base,cm)) in cases.enumerated() {
        var project = base
        project["cell"] = cm
        if index % 2 == 0 { project.terrainDigs = [TerrainDig(x:3,z:2,depthCM:100),TerrainDig(x:1,z:1,depthCM:37)] }
        let single = try TerrainColumns(project).encode()
        project.partitioned = true
        let (bytes,report) = try PartitionedBake.data(project)
        #expect(bytes == single)
        #expect(report.bytes == single.count && report.largestPartition <= max(32768,report.depth <= 6 ? report.leaves : 0))
        if cm == 50 { #expect(try Engine.baked(Project.read(project.encoded())).bytes == single) }
        deepest = max(deepest,report.depth)
        blocks += report.partitions
        leaves += report.leaves
    }
    print("Partitioned terrain parity: \(cases.count) bakes, deepest tree \(deepest), \(blocks) blocks, \(leaves) leaves")
    #expect(deepest == 10 && blocks > 1000)
}

/// A hundred-metre terrain at 25 cm holds more than the eight million leaves
/// of the one-pass encoder. The streamed tree is walked in full against the columns.
@Test func partitionedTerrainColumnsExceedTheSinglePassLeafLimit() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    var project = try terrain(width:100) { x,z in 1400+Int(1300*sin(Double(x)*0.09)*cos(Double(z)*0.11)) }
    project["cell"] = 25
    project.terrainDigs = [TerrainDig(x:40,z:60,depthCM:400)]
    #expect(throws:StudioError.self) { try Engine.baked(project) }
    project.partitioned = true
    let out = folder.appendingPathComponent("hills.svo")
    let report = try PartitionedBake.write(project,to:out)
    #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path) == ["hills.svo"])
    let columns = try TerrainColumns(project,leafLimit:.max)
    #expect(report.leaves == columns.leafCount && report.leaves > 8_000_000 && report.depth == 9)
    let metrics = try columns.comparison(partitioned:true)
    #expect(metrics["occupied_cells"] as? Int == report.leaves && metrics["svob_bytes"] as? Int == report.bytes)
    #expect((metrics["bedrock_cells"] as? Int ?? 0)+(metrics["soil_cells"] as? Int ?? 0)+(metrics["sediment_cells"] as? Int ?? 0) == report.leaves)
    #expect(columns.removedVoxels == 256 && metrics["removed_cells"] as? Int == 256 && metrics["dig_count"] as? Int == 1)
    let tree = try Octree(data:Data(contentsOf:out,options:.alwaysMapped))
    #expect(tree.leaves == report.leaves && tree.terrainMetadata["removed_ground_cm"] as? Int == 400)
    print("Partitioned terrain: \(report.leaves) leaves, \(report.partitions) blocks, \(report.bytes) bytes")
}
