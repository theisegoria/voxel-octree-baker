import Foundation
import Testing
@testable import StudioKit

private func solidRecipe() throws -> Project {
    let path = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Cube.obj")
    var p = Project()
    p.solid = true
    p.inputName = path.lastPathComponent
    p.input = try Data(contentsOf:path)
    p["cell"] = 10
    return p
}

private let operations = ["cut,0.5,0.5,0.5,0.16", "add-box,0.5,0.5,0.5,0.045,slate",
                          "cut-box,0.2,0.2,0.2,0.11", "add,0.2,0.2,0.2,0.08",
                          "paint,0.3333333333333333,0.3,0.3,0.125,chalk"]

private func makeFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
    return folder
}

@Test func editLogRecordsBindExactSolidSnapshotAndMaterials() throws {
    var recipe = try solidRecipe()
    let base = try Engine.baked(recipe).bytes
    recipe.edits = try operations.map(VolumeEdit.parse)
    let log = try EditLog(project:recipe)
    #expect(log.bytes.count == 24+5*56)
    #expect(log.bytes.prefix(8) == Data([83,86,79,69,1,0,0,0]))
    #expect(EditLog.checksum(Data("123456789".utf8)) == 0xcbf43926)
    #expect(log.targetCRC == EditLog.checksum(base))
    #expect(log.targetBytes == base.count)
    #expect(log.edits == recipe.edits)
    #expect(log.edits.last?.center.x.bitPattern == Double(1.0/3.0).bitPattern)
    #expect(try Engine.validateEditLog(log.bytes) == 5)
    #expect(try Engine.validateEditLog(log.bytes,against:base,expectedCount:5) == 5)
    #expect(throws:StudioError.self) { try Engine.validateEditLog(log.bytes,against:base,expectedCount:6) }
    var damaged = base
    damaged[damaged.count-1] ^= 1
    #expect(throws:StudioError.self) { try Engine.validateEditLog(log.bytes,against:damaged) }
    let wrapped = Data([0]) + log.bytes
    #expect(try EditLog(wrapped.dropFirst()).edits == log.edits)
    let replay = try log.checkedProject(solidRecipe())
    #expect(try Engine.baked(replay).bytes == Engine.baked(recipe).bytes)
    #expect(try log.checkedProject(recipe) == recipe)
    #expect(try EditLog(project:replay).bytes == log.bytes)
    recipe.edits = [try VolumeEdit.parse("paint,0.5,0.5,0.5,0.1,slate")]
    let slate = try Engine.grid(recipe,preview:false)
    #expect(slate.cells[Grid.morton(5,5,5)]?.color == VolumeEdit.Material.slate.color)
    recipe.edits = [try VolumeEdit.parse("paint,0.5,0.5,0.5,0.1")]
    let amber = try Engine.baked(recipe).bytes
    #expect(amber != Octree.encode(slate))
    recipe.edits = [try VolumeEdit.parse("paint,0.5,0.5,0.5,0.1,amber")]
    #expect(try Engine.baked(recipe).bytes == amber)
    #expect(throws:StudioError.self) { try VolumeEdit.parse("cut,0,0,0,1,slate") }
    #expect(throws:StudioError.self) { try VolumeEdit.parse("paint,0,0,0,1,unknown") }
}

@Test func editLogRejectsCorruptionMissingRecordsAndForgedFields() throws {
    var source = try solidRecipe()
    source.edits = try operations.map(VolumeEdit.parse)
    let bytes = try EditLog(project:source).bytes
    for i in bytes.indices {
        var bad = bytes
        bad[i] ^= 1
        #expect(throws:StudioError.self) { try EditLog(bad) }
    }
    for size in [0,4,23,24,25,79,bytes.count-1] {
        #expect(throws:StudioError.self) { try EditLog(bytes.prefix(size)) }
    }
    var missing = bytes
    missing.removeSubrange(80..<136)
    #expect(throws:StudioError.self) { try EditLog(missing) }
    let last = bytes.count-56
    for field in [0,8,10,12,16,40,48] {
        var bad = bytes
        if field == 16 || field == 40 {
            let word = field == 16 ? Double.nan.bitPattern : 0
            bad.replaceSubrange((last+field)..<(last+field+8),with:withUnsafeBytes(of:word.littleEndian) { Data($0) })
        } else { bad[last+field] = 255 }
        let checksum = EditLog.checksum(bad[last..<(last+52)])
        bad.replaceSubrange((last+52)..<(last+56),with:withUnsafeBytes(of:checksum.littleEndian) { Data($0) })
        #expect(throws:StudioError.self) { try EditLog(bad) }
    }
    let prefix = try EditLog(bytes.dropLast(56))
    #expect(throws:StudioError.self) { try prefix.checkedProject(solidRecipe(),expected:5) }
    #expect(throws:StudioError.self) { try EditLog(Data(count:EditLog.maxBytes+1)) }
}

@Test func editLogCLIAppendsWithoutRewritingAndReplaysExactly() throws {
    let folder = try makeFolder()
    defer { try? FileManager.default.removeItem(at:folder) }
    let source = folder.appendingPathComponent("base.svoproject")
    let log = folder.appendingPathComponent("moves.svoedits")
    let snapshot = folder.appendingPathComponent("replay.svo")
    let project = folder.appendingPathComponent("replay.svoproject")
    let direct = folder.appendingPathComponent("direct.svo")
    let base = try solidRecipe()
    let before = try base.encoded()
    try before.write(to:source)
    _ = try Engine.run(["edit-log",source.path,"--out",log.path,"--edit",operations[0]])
    let prefix = try Data(contentsOf:log)
    let flags = operations.dropFirst().flatMap { ["--edit",$0] }
    _ = try Engine.run(["append",source.path,log.path,"--expect-count","1"]+flags)
    let after = try Data(contentsOf:log)
    #expect(after.starts(with:prefix) && after.count == prefix.count+4*56)
    let json = try Engine.run(["inspect",log.path,"--json"])
    let fields = try #require(JSONSerialization.jsonObject(with:Data(json.utf8)) as? [String:Any])
    #expect(fields["edit_count"] as? Int == 5)
    #expect(fields["format"] as? String == "SVOE")
    _ = try Engine.run(["bake",source.path,"--edit",operations[0],"--out",direct.path]+flags)
    for out in [snapshot,project] {
        _ = try Engine.run(["replay",source.path,log.path,"--expect-count","5","--out",out.path])
    }
    let expected = try Data(contentsOf:direct)
    #expect(try Data(contentsOf:snapshot) == expected)
    #expect(try Engine.baked(Project.read(Data(contentsOf:project))).bytes == expected)
    #expect(try Engine.baked(Engine.replayEditLog(log,onto:base)).bytes == expected)
    #expect(throws:(any Error).self) { try Engine.run(["replay",source.path,log.path,"--out",source.path]) }
    #expect(throws:(any Error).self) { try Engine.run(["edit-log",source.path,"--out",log.path,"--edit",operations[1]]) }
    #expect(throws:StudioError.self) { try Engine.run(["append",source.path,log.path,"--expect-count","1"]+flags) }
    #expect(throws:StudioError.self) { try Engine.run(["append",source.path,log.path,"--edit","cut-box,0,0,0,4"]) }
    #expect(throws:StudioError.self) { try Engine.run(["replay",snapshot.path,log.path,"--out",direct.path]) }
    #expect(try Data(contentsOf:source) == before)
    #expect(try Data(contentsOf:log) == after)
    #expect(try Data(contentsOf:direct) == expected)
}

@Test func wrongEditBaseAndCorruptAppendPreserveExistingFiles() throws {
    let folder = try makeFolder()
    defer { try? FileManager.default.removeItem(at:folder) }
    let path = folder.appendingPathComponent("edits.svoedits")
    var source = try solidRecipe()
    let addition = try VolumeEdit.parse(operations[1])
    source.edits = [try VolumeEdit.parse(operations[0])]
    try Engine.exportEditLog(source,to:path)
    let original = try Data(contentsOf:path)
    var wrong = try solidRecipe()
    wrong["cell"] = 11
    #expect(throws:StudioError.self) { try Engine.replayEditLog(path,onto:wrong) }
    #expect(throws:StudioError.self) { try EditLog.append([addition],to:path,source:wrong,expected:1) }
    var conflict = try solidRecipe()
    conflict.edits = [addition]
    #expect(throws:StudioError.self) { try Engine.replayEditLog(path,onto:conflict) }
    wrong.solid = false
    #expect(throws:StudioError.self) { try Engine.replayEditLog(path,onto:wrong) }
    #expect(try Data(contentsOf:path) == original)
    let truncated = original.dropLast()
    try truncated.write(to:path)
    #expect(throws:StudioError.self) { try EditLog.append([addition],to:path,source:source,expected:1) }
    #expect(try Data(contentsOf:path) == truncated)
}

@Test func editLogSerializesRacingWritersAndRejectsOversizeBatches() async throws {
    let folder = try makeFolder()
    defer { try? FileManager.default.removeItem(at:folder) }
    let path = folder.appendingPathComponent("moves.svoedits")
    var edited = try solidRecipe()
    edited.edits = [try VolumeEdit.parse(operations[0])]
    try Engine.exportEditLog(edited,to:path)
    let recipe = try solidRecipe()
    let addition = try VolumeEdit.parse(operations[1])
    let successes = await withTaskGroup(of:Bool.self) { group in
        for _ in 0..<3 {
            group.addTask { (try? EditLog.append([addition],to:path,source:recipe,expected:1)) == 2 }
        }
        var count = 0
        for await success in group where success { count += 1 }
        return count
    }
    #expect(successes == 1)
    let after = try Data(contentsOf:path)
    #expect(try Engine.validateEditLog(after) == 2)
    let excess = [VolumeEdit](repeating:addition,count:127)
    #expect(throws:StudioError.self) { try EditLog.append(excess,to:path,source:recipe,expected:2) }
    #expect(try Data(contentsOf:path) == after)
}
