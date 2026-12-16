import Foundation
import simd
import Testing
@testable import StudioKit

private func cube() throws -> Project {
    let file = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Cube.obj")
    var p = Project()
    p["cell"] = 10
    p.inputName = file.lastPathComponent
    p.input = try Data(contentsOf:file)
    return p
}

@Test func cubeFillCutReplayAndRestore() throws {
    var p = try cube()
    let center = Grid.morton(5,5,5)
    let shell = try Engine.grid(p, preview:false)
    #expect(shell.cells[center] == nil)
    p.solid = true
    let solid = try Engine.grid(p,preview:false)
    #expect(solid.cells.count == 11*11*11)
    #expect(solid.cells[center] != nil)
    #expect(solid.solidStats?.filled == 9*9*9)
    p.edits = [try VolumeEdit.parse("cut,0.5,0.5,0.5,0.16")]
    let carved = try Engine.grid(p,preview:false)
    #expect(carved.cells[center] == nil)
    #expect(carved.cells.count + (carved.solidStats?.removed ?? 0) == solid.cells.count)
    let bytes = Octree.encode(carved)
    let replay = try Project.read(p.encoded())
    #expect(try Engine.baked(replay).bytes == bytes)
    let rayPreview = try Engine.preview(replay,mode:4,time:0)
    #expect(rayPreview.octree == bytes)
    #expect(rayPreview.metrics.first(where: { $0.0 == "Removed cells" })?.1 == String(solid.cells.count-carved.cells.count))
    let tree = try Octree(data:bytes)
    #expect(tree.attribute(center) == nil)
    let hit = try #require(tree.cast(from:V3(5.5,5.5,5.5),direction:V3(0,0,1)))
    #expect(abs(hit.distance * tree.cell - 0.16) < tree.cell * 1.733)
    p.edits?.append(try VolumeEdit.parse("add,0.5,0.5,0.5,0.16"))
    let restored = try Engine.grid(p,preview:false)
    #expect(Set(restored.cells.keys) == Set(solid.cells.keys))
    p.solid = false
    #expect(try Engine.baked(p).bytes == Octree.encode(shell))
}

@Test func openNonManifoldAndInvalidEditsFailClearly() throws {
    let source = try Triangle.scene(cube())
    #expect(throws: StudioError.self) { try Grid(Array(source.dropLast()),size:0.1,limit:128,solid:true) }
    #expect(throws: StudioError.self) { try Grid(source+[source[0]],size:0.1,limit:128,solid:true) }
    #expect(throws: StudioError.self) { try VolumeEdit.parse("cut,nan,0,0,0.1") }
    #expect(throws: StudioError.self) { try VolumeEdit.parse("add,0,0,0,0") }
    let all = try VolumeEdit.parse("cut-box,0,0,0,3")
    #expect(throws: StudioError.self) { try Grid(source,size:0.1,limit:128,solid:true,edits:[all]) }
    var p = Project()
    p.input = Octree.encode(try Grid(source,size:0.1,limit:128))
    p.inputName = "original.svo"
    p.solid = true
    #expect(throws: StudioError.self) { try Engine.baked(p) }
}

@Test func savedRecipeReproducesEditedSnapshotAndComparison() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:dir) }
    let file = dir.appendingPathComponent("source.obj")
    try cube().input?.write(to:file)
    let recipe = dir.appendingPathComponent("source.svoproject")
    let first = dir.appendingPathComponent("first.svo"), second = dir.appendingPathComponent("second.svo")
    let flags = ["--solid","--cell-cm","10","--edit","cut-box,0.5,0.5,0,0.19","--edit","paint,0,0,0,0.1"]
    _ = try Engine.run(["recipe",file.path,"--out",recipe.path]+flags)
    _ = try Engine.run(["bake",file.path,"--out",first.path]+flags)
    _ = try Engine.run(["bake",recipe.path,"--out",second.path])
    let original = try Data(contentsOf:first)
    #expect(try Data(contentsOf:second) == original)
    let output = try Engine.run(["compare",recipe.path,"--json","--width","64"])
    let json = try #require(JSONSerialization.jsonObject(with:Data(output.utf8)) as? [String:Any])
    #expect((json["removed_cells"] as? Int ?? 0)>0)
    #expect((json["painted_cells"] as? Int ?? 0)>0)
    #expect(try json["occupied_cells"] as? Int == Octree(data:original).leaves)
    #expect(throws: StudioError.self) { try Engine.run(["recipe",recipe.path,"--out",recipe.path]) }
}

@Test func capsuleConservativeGeometryAndOrderedRestore() throws {
    let cut = try VolumeEdit.parse("cut-capsule,0.24,0.37,0.25,0.76,0.62,0.7,0.075")
    let reverse = try VolumeEdit.parse("cut-capsule,0.76,0.62,0.7,0.24,0.37,0.25,0.075")
    let add = try VolumeEdit.parse("add-capsule,0.24,0.37,0.25,0.76,0.62,0.7,0.075,slate")
    var p = try cube()
    p.solid = true
    p["cell"] = 5
    let base = try Engine.grid(p,preview:false)
    p.edits = [cut]
    let carved = try Engine.grid(p,preview:false)
    p.edits = [reverse]
    let backward = try Engine.grid(p,preview:false)
    #expect(Set(carved.cells.keys) == Set(backward.cells.keys))
    #expect((carved.solidStats?.removed ?? 0)>40)
    p.edits = [cut,add]
    let filled = try Engine.grid(p,preview:false)
    #expect(Set(filled.cells.keys) == Set(base.cells.keys))
    let key = Grid.morton(10,10,10)
    #expect(filled.cells[key]?.color == VolumeEdit.Material.slate.color)

    let tangent = try VolumeEdit.parse("cut-capsule,0,0,0,3,0,0,0.5")
    let shape = EditShape(tangent,origin:.zero,cell:1,side:8)
    #expect(shape.intersects([1.5,1,0]))
    #expect(!shape.intersects([1.5,1.000001,0]))
    #expect(!shape.intersects([4.1,0,0]))
    let degenerate = try VolumeEdit.parse("cut-capsule,0.5,0.5,0.5,0.5,0.5,0.5,0.16")
    p.edits = [degenerate]
    let capsule = try Engine.baked(p).bytes
    p.edits = [try VolumeEdit.parse("cut,0.5,0.5,0.5,0.16")]
    #expect(try Engine.baked(p).bytes == capsule)
}

@Test func localizedRepaintPreservesSourceCellsAndUnrelatedChunkBytes() throws {
    var p = try cube()
    p.solid = true
    p["cell"] = 1.5
    let prior = try Engine.preview(p,mode:4,time:0)
    let base = try #require(prior.solidPaint)
    let original = base.tree.bytes
    let edits = try ["paint-box,0.51,0.51,0.03,0.055,chalk",
                     "roughness-capsule,0.2,0.51,0.03,0.8,0.51,0.03,0.03,37",
                     "roughness-box,0.51,0.51,0.03,0.03,0"].map(VolumeEdit.parse)
    p.edits = edits
    let updated = try Engine.preview(p,mode:4,time:0,previous:prior)
    let cache = try #require(updated.solidPaint), jobs = try #require(cache.work)
    let next = cache.tree
    #expect(jobs.prefixes.count > 1 && jobs.prefixes.count < next.chunks)
    #expect(jobs.leafWrites > 0)
    #expect(base.tree.bytes == original && prior.octree == original)
    #expect(try Engine.baked(p).bytes == next.bytes)
    let first = next.attributeStart
    #expect(Data(original.prefix(first)) == Data(next.bytes.prefix(first)))
    let tail = first+8*next.leaves
    #expect(Data(original[tail...]) == Data(next.bytes[tail...]))
    func word(_ i: Int) -> Int { original.withUnsafeBytes { Int(UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:i,as:UInt32.self))) } }
    var changed = Set<Int>()
    for i in 1..<next.chunks {
        let dir = tail+24*i, prefix = word(dir)
        let offset = first+8*word(dir+16), end = offset+8*word(dir+20)
        if original[offset..<end] != next.bytes[offset..<end] { changed.insert(prefix) }
    }
    #expect(changed == jobs.prefixes)
    let leaf = try #require(next.attribute(Grid.morton(34,34,2)))
    #expect(next.bytes[leaf+3] == 0)
    #expect(next.bytes[leaf+4...leaf+7] == original[leaf+4...leaf+7])
    p.edits?.append(try VolumeEdit.parse("cut-box,0.25,0.25,0.25,0.05"))
    #expect(try cache.extending(to:p) == nil)
    p.edits = edits
    p["cell"] = 2
    #expect(try base.extending(to:p) == nil)
}

@Test func capsuleLogPairsCannotBeSplitOrBoundToDifferentEndpoints() throws {
    var p = try cube()
    p.solid = true
    let commands = ["cut-capsule,0.1,0.5,0.5,0.9,0.5,0.5,0.1",
                    "add-capsule,0.1,0.5,0.5,0.9,0.5,0.5,0.05,chalk",
                    "paint-capsule,0.3,0.4,0.5,0.7,0.4,0.5,0.1,slate",
                    "roughness,0.1,0.2,0.3,0.08,255",
                    "roughness-capsule,0.3,0.4,0.5,0.7,0.4,0.5,0.1,0"]
    p.edits = try commands.map(VolumeEdit.parse)
    let log = try EditLog(project:p)
    #expect(log.edits == p.edits)
    #expect(log.bytes.count == 24+9*56)
    #expect(try Engine.validateEditLog(log.bytes) == 5)
    #expect(throws:StudioError.self) { try EditLog(log.bytes.prefix(24+56)) }
    #expect(throws:StudioError.self) { try EditLog(log.bytes.dropLast(56)) }
    var bad = log.bytes
    let last = bad.count-56
    bad[last+40] ^= 1
    var crc = EditLog.checksum(bad[last..<(last+52)]).littleEndian
    bad.replaceSubrange((last+52)..<bad.count,with:withUnsafeBytes(of:&crc){Data($0)})
    #expect(throws:StudioError.self) { try EditLog(bad) }
    p.edits = [try VolumeEdit.parse("cut-capsule,0.1,0.5,0.5,0.8,0.5,0.5,0.1")]
    #expect(throws:StudioError.self) { try log.checkedProject(p) }
    for bad in ["roughness,0,0,0,0.1","roughness-box,0,0,0,0.1,256","cut-capsule,0,0,0,1",
                "cut-capsule,0,0,0,nan,1,1,0.1","paint-box,1,2,3,4,42","cut-capsule,1,2,3,4,5,6,7,chalk"] {
        #expect(throws:StudioError.self) { try VolumeEdit.parse(bad) }
    }
}

@Suite struct ShellParityTests {
    private var example: URL {
        URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Nested.svobake")
    }

    private func box(_ low: Float, _ high: Float, reversed: Bool = false) throws -> [Triangle] {
        let base = try Triangle.scene(cube())
        func point(_ p: V3) -> V3 { p * (high-low) + V3(repeating:low) }
        return base.map {
            let a = point($0.a), b = point($0.b), c = point($0.c)
            return Triangle(a,reversed ? c:b,reversed ? b:c,$0.color)
        }
    }

    private func fill(_ faces: [Triangle], _ size: Float = 0.05, scale: Float = 1, parity: Bool = true) throws -> Grid {
        try Grid(faces,size:size,limit:1024,scale:scale,solid:true,shellParity:parity)
    }

    @Test func nestedRecipeKeepsBothSurfacesAndTheInnerIsland() throws {
        let recipe = try PortableRecipe.load(example)
        #expect(recipe.version == 2 && recipe.suite.toolFormatVersion == 2 && recipe.options.shellParity == true)
        let project = try recipe.resolve(at:example)
        let scene = try Engine.grid(project,preview:false)
        // With 2 cm cells the inner faces touch two rows of boxes. The
        // surviving air gap spans rows 14 through 36, except for the insert.
        #expect(scene.cells.count == 51*51*51 - 23*23*23 + 11*11*11)
        for x in 0...50 { for y in 0...50 { for z in 0...50 {
            let cavity = (14...36).contains(x) && (14...36).contains(y) && (14...36).contains(z)
            let island = (20...30).contains(x) && (20...30).contains(y) && (20...30).contains(z)
            guard (scene.cells[Grid.morton(x,y,z)] != nil) == (!cavity || island) else {
                Issue.record("Incorrect occupancy at \(x),\(y),\(z)")
                return
            }
        } } }
        let metrics = try DepthComparison.run(project,width:16,refine:false,views:[])
        #expect(metrics["shell_parity"] as? Bool == true)
        #expect(try Engine.streamed(project,previous:nil).flattened == Octree.encode(scene))
    }

    @Test func fillIgnoresWindingAndOverlapsCancelOnlyWhenSelected() throws {
        let outer = try box(0,1)
        let inside = try fill(outer + box(0.25,0.75))
        let reversed = try fill(outer + box(0.25,0.75,reversed:true))
        #expect(Set(inside.cells.keys) == Set(reversed.cells.keys))
        #expect(inside.cells[Grid.morton(10,10,10)] == nil)
        let overlap = try outer + box(0.5,1.5)
        let union = try fill(overlap,parity:false), parity = try fill(overlap)
        #expect(union.cells[Grid.morton(15,15,15)] != nil && parity.cells[Grid.morton(15,15,15)] == nil)
        #expect(parity.cells[Grid.morton(10,15,15)] != nil)
        #expect(union.cells.count - parity.cells.count == 9*9*9)
        let apart = try outer + box(1.125,1.5)
        #expect(try Octree.encode(fill(apart)) == Octree.encode(fill(apart,parity:false)))
    }

    @Test func splitColumnsAndBrushesMatchSinglePass() throws {
        let source = try box(0,1) + box(0.25,0.75) + box(0.4,0.6)
        let edits = try ["cut,0.5,0.5,0.5,0.06","add,0.31,0.5,0.5,0.02","paint-box,0.5,0.5,1,0.2,slate"].map(VolumeEdit.parse)
        let edge: Float = 1/64
        let one = try Grid(source,size:edge,limit:1024,solid:true,shellParity:true,edits:edits)
        let (packed,report) = try PartitionedBake.data(source,size:edge,solid:true,shellParity:true,edits:edits,batch:5)
        #expect(report.depth == 7 && report.partitions > 1)
        #expect(Octree.encode(one) == packed)
        #expect(report.solid?.impacts == one.solidStats?.impacts)
        #expect(report.solid?.filled == one.solidStats?.filled)
    }

    @Test func vertexPinchesOpenEdgesAndCoincidentFacesFail() throws {
        let outer = try box(0,1)
        let pinch = try outer + box(1,1.5)
        #expect(try fill(pinch,parity:false).cells.count > 0)
        for bad in [pinch, Array(outer.dropFirst()), outer + outer, [outer[0],outer[0]]] {
            #expect(throws:StudioError.self) { try fill(bad) }
            #expect(throws:StudioError.self) {
                try PartitionedBake.data(bad,size:0.02,solid:true,shellParity:true)
            }
        }
        // Two odd shell counts cannot cancel one another in a combined column.
        #expect(throws:StudioError.self) { try Solid.validateParity([0,1,1,2]) }
    }

    @Test func hollowCurvedTubeMatchesAnalyticInteriorAwayFromItsBoundary() throws {
        // Two disjoint, independently closed skins about one circular axis.
        let major: Float = 0.56, outer: Float = 0.32, inner: Float = 0.16, edge: Float = 0.025
        let around = 48, ring = 24
        func torus(_ r: Float) -> [Triangle] {
            func point(_ i: Int, _ j: Int) -> V3 {
                let theta = 2 * Float.pi * Float(i % around) / Float(around)
                let angle = 2 * Float.pi * Float(j % ring) / Float(ring)
                let radius = major + r*cos(angle)
                return V3(radius*cos(theta),r*sin(angle),radius*sin(theta))
            }
            let colour = V3(repeating:0.6)
            var result = [Triangle]()
            for i in 0..<around { for j in 0..<ring {
                let a = point(i,j), b = point(i+1,j), c = point(i+1,j+1), d = point(i,j+1)
                result.append(Triangle(a,b,c,colour))
                result.append(Triangle(a,c,d,colour))
            } }
            return result
        }
        let source = torus(outer) + torus(inner)
        let one = try fill(source,edge)
        let (packed,report) = try PartitionedBake.data(source,size:edge,solid:true,shellParity:true,batch:32)
        #expect(report.depth == 7 && Octree.encode(one) == packed)
        var checked = 0, hollow = 0, wall = 0
        // A 3 cm band covers the voxel half diagonal and chord errors of
        // the two angular subdivisions. Within it the triangle shell wins.
        for x in 0..<72 { for y in 0..<27 { for z in 0..<72 {
            let p = one.origin + (V3(Float(x),Float(y),Float(z)) + 0.5)*edge
            let distance = hypot(hypot(p.x,p.z)-major,p.y)
            if min(abs(distance-inner),abs(distance-outer)) <= 0.03 { continue }
            let inside = distance>inner && distance<outer
            guard (one.cells[Grid.morton(x,y,z)] != nil) == inside else {
                Issue.record("Unexpected occupancy in the curved wall at \(x),\(y),\(z)")
                return
            }
            checked += 1
            if distance < inner { hollow += 1 }
            if inside { wall += 1 }
        } } }
        #expect(checked > 90_000 && hollow > 10_000 && wall > 20_000)
    }

    @Test func portableRecipeEditsAndStreamGenerationsRetainTheSelectedRule() throws {
        let base = try PortableRecipe.load(example).resolve(at:example)
        var union = base
        union.setShellParity(false)
        let first = try Engine.streamed(union)
        let second = try Engine.streamed(base,previous:first.bytes)
        #expect(second.solid && second.generation == first.generation+1 && second.materials.count == 3)
        #expect(second.flattened == (try Engine.baked(base).bytes))
        var edited = base
        edited.edits = [try VolumeEdit.parse("cut,0.5,0.5,0.5,0.07")]
        let log = try EditLog(project:edited)
        let replay = try log.checkedProject(base)
        #expect(replay.shellParity == true && replay.edits == edited.edits)
        #expect(throws:StudioError.self) { try log.checkedProject(union) }
        let data = try Data(contentsOf:example)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".svobake")
        defer { try? FileManager.default.removeItem(at:file) }
        var top = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
        let options = try #require(top["options"] as? [String:Any])
        for key in ["solid","shellParity"] {
            var bad = options
            bad[key] = key == "solid" ? false : nil
            top["options"] = bad
            try JSONSerialization.data(withJSONObject:top).write(to:file)
            #expect(throws:StudioError.self) { try PortableRecipe.load(file) }
        }
    }

    @Test func cliCanSwitchBackToUnionAndRejectConflictingRules() throws {
        let scene = example.deletingLastPathComponent().appendingPathComponent("Nested.obj").path
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".svoproject")
        defer { try? FileManager.default.removeItem(at:output) }
        let args = ["recipe",scene,"--out",output.path,"--cell-cm","5"]
        _ = try Engine.run(args+["--shell-parity"])
        let parity = try Project.read(Data(contentsOf:output))
        #expect(parity.version == 2 && parity.solid == true && parity.shellParity == true)
        #expect(throws:StudioError.self) { try Engine.run(args+["--shell-parity","--shell-union"]) }
        #expect(throws:StudioError.self) { try Engine.run(args+["--shell-parity","--shell-parity"]) }
        let stream = try Engine.baked(parity)
        #expect(stream.attribute(Grid.morton(6,10,10)) == nil)
        let union = try Engine.run(["compare",output.path,"--shell-union","--width","16","--json"])
        let fields = try #require(JSONSerialization.jsonObject(with:Data(union.utf8)) as? [String:Any])
        #expect(fields["shell_parity"] == nil)
    }

    @Test func rescaledVerticesKeepTheSameCavityAndUnrepresentablePlacementFails() throws {
        let local = try box(0,1) + box(0.25,0.75)
        let millimetres = try box(0,1_000) + box(250,750)
        let translated = try box(1_000,1_001) + box(1_000.25,1_000.75)
        let edge: Float = 1/16
        let expected = try fill(local,edge)
        #expect(try Octree.encode(fill(millimetres,edge,scale:0.001)) == Octree.encode(expected))
        #expect(try Octree.encode(fill(translated,edge)).dropFirst(128) == Octree.encode(expected).dropFirst(128))
        let distant = try box(1_000_000,1_000_001)
        #expect(throws:StudioError.self) { try fill(distant,0.02) }
    }

    @Test func versionedDocumentsAndHistoryRestoreTheChosenRule() throws {
        var project = try cube()
        project.solid = true
        let original = try project.encoded()
        var history = try HistoryTimeline(data:original,tool:Studio.cli)
        history.enable()
        project.setShellParity(true)
        let parity = try project.encoded()
        #expect(project.version == 2 && project.solid == true)
        #expect(try Project.read(parity) == project)
        try history.record(parity,op:"Shell fill")
        var saved = try HistoryTimeline(data:history.encoded(),tool:Studio.cli)
        try saved.undo()
        #expect(try Project.read(saved.current).version == 1)
        try saved.redo()
        #expect(try Project.read(saved.current) == project)
        project.setShellParity(false)
        #expect(try project.encoded() == original)
        project.setShellParity(true)
        project.solid = nil
        #expect(project.shellParity == nil && project.version == 1)
        var values = try #require(JSONSerialization.jsonObject(with:parity) as? [String:Any])
        for (key,value) in ["version":1, "solid":false, "shellParity":false] as [String:Any] {
            var invalid = values
            invalid[key] = value
            let data = try JSONSerialization.data(withJSONObject:invalid)
            #expect(throws:StudioError.self) { try Project.read(data) }
        }
        values["shellParity"] = nil
        let missing = try JSONSerialization.data(withJSONObject:values)
        #expect(throws:StudioError.self) { try Project.read(missing) }
    }
}
