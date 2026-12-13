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
