import Foundation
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
