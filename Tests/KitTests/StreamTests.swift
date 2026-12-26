import Foundation
import Testing
@testable import StudioKit

private func cube(_ edits: [String] = [], cell: Double = 1) throws -> Project {
    var project = Project()
    project.input = try Data(contentsOf:URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Examples/Cube.obj"))
    project.inputName = "Cube.obj"
    project["cell"] = cell
    project.solid = true
    project.edits = try edits.map(VolumeEdit.parse)
    return project
}

private func payload(_ stream: StreamedOctree, _ entry: StreamedOctree.Entry) -> Data {
    stream.bytes.subdata(in:entry.offset..<(entry.offset+entry.byteCount))
}

@Test func streamRoundTripsEveryFixtureToVersionOneBytes() throws {
    var solid = Project()
    solid.solid = true
    var fine = Project()
    fine["cell"] = 0.5
    var terrain = try TerrainSource.importing(URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Examples/Crater.terrain"),into:Project())
    terrain["cell"] = 5
    for (project,chunked) in [(Project(),false),(solid,false),(fine,true),(try cube(cell:1.25),true),(terrain,true)] {
        let v1 = try Engine.baked(project).bytes
        let stream = try Engine.streamed(project)
        #expect(stream.flattened == v1)
        #expect(try Octree.reading(stream.bytes).bytes == v1)
        #expect(stream.generation == 1 && stream.entries.allSatisfy { $0.version == 1 && !$0.isEmpty })
        #expect((stream.entries.count > 1) == chunked)
        #expect(stream.solid == (project.solid == true))
        #expect(stream.materials.count == (project.solid == true ? (project.input == nil ? 26 : 1) : 0))
        // Republishing an unchanged scene returns the same bytes and generation.
        #expect(try Engine.streamed(project,previous:stream.bytes).bytes == stream.bytes)
        // Every default writer still produces version 1.
        #expect(!StreamedOctree.isStreamed(v1))
        #expect(throws:StudioError.self) { try Octree(data:stream.bytes) }
    }
}

@Test func streamPublishesTerrainMetadataEvenWhenTheCutOnlyTouchesAir() throws {
    let fixture = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Examples/Hollow.terrain")
    var terrain = try Engine.importing(fixture,into:Project(),distanceBricks:true)
    terrain["cell"] = 100
    let base = try Engine.streamed(terrain)
    terrain.edits = [VolumeEdit(operation:.cut,center:SIMD3(10,80,10),radius:1)]
    let direct = try Engine.baked(terrain)
    #expect(direct.terrainMetadata["cut_count"] as? Int == 1)
    #expect(direct.terrainMetadata["removed_cells"] as? Int == 0)
    // File offsets are relative to the stream even when the caller supplies a slice.
    let wrapped = Data([0,1,2]) + base.bytes
    let updated = try Engine.streamed(terrain,previous:wrapped.dropFirst(3))
    #expect(updated.generation == base.generation+1)
    #expect(updated.entries == base.entries)
    #expect(updated.bytes.dropFirst(160) == base.bytes.dropFirst(160))
    #expect(updated.flattened == direct.bytes)
    #expect(try Engine.streamed(terrain,previous:updated.bytes).bytes == updated.bytes)
}

@Test func thinBeamPreviewKeepsTheCanonicalTreeThroughCutUndoAndRepaint() throws {
    var project = try cube()
    // A thin one-metre beam reaches depth seven with only a few thousand cells.
    let obj = String(decoding:try #require(project.input),as:UTF8.self)
    let lines = obj.split(separator:"\n").map { line -> String in
        guard line.hasPrefix("v ") else { return String(line) }
        let fields = line.split(separator:" ")
        return "v \(fields[1]) \(fields[2] == "1" ? "0.04" : "0") \(fields[3] == "1" ? "0.04" : "0")"
    }
    project.input = Data(lines.joined(separator:"\n").utf8)
    let base = try Engine.preview(project,mode:4,time:0)
    let stream = try #require(base.publication?.stream)
    #expect(stream.depth == 7)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:folder) }
    let url = folder.appendingPathComponent("beam.svo")
    try stream.bytes.write(to:url)
    var preview = base, previous = stream
    for stroke in ["cut-box,0.48,0.02,0.02,0.07", "", "paint,0.48,0.02,0.02,0.03,chalk"] {
        project.edits = stroke.isEmpty ? [] : [try VolumeEdit.parse(stroke)]
        preview = try Engine.preview(project,mode:4,time:0,previous:preview)
        let expected = try Engine.streamed(project,previous:previous.bytes)
        let publication = try #require(preview.publication)
        #expect(preview.octree == expected.flattened)
        #expect(publication.state.tree.bytes == expected.flattened)
        #expect(try Engine.exportStream(project,to:url,publication:publication) == expected.generation)
        #expect(try Data(contentsOf:url) == expected.bytes)
        previous = expected
    }
}

@Test func streamKeepsUntouchedChunksAndMarksEmptiedOnes() throws {
    let base = try Engine.streamed(cube())
    // Paint near one corner, then a cut that removes whole blocks, then an addition that restores them.
    let nick = try Engine.streamed(cube(["paint,0.06,0.06,0.06,0.03,chalk"]),previous:base.bytes)
    #expect(nick.generation == 2)
    let before = Dictionary(uniqueKeysWithValues:base.entries.dropFirst().map { ($0.prefix,$0) })
    var kept = 0, rewritten = 0
    for entry in nick.entries.dropFirst() {
        let old = try #require(before[entry.prefix])
        if entry.version == 1 {
            kept += 1
            #expect(payload(nick,entry) == payload(base,old) && entry.crc == old.crc)
        } else {
            rewritten += 1
            #expect(entry.version == 2 && payload(nick,entry) != payload(base,old))
        }
    }
    #expect(rewritten > 0 && kept > rewritten * 20 && nick.entries.count == base.entries.count)
    #expect(nick.flattened == (try Engine.baked(cube(["paint,0.06,0.06,0.06,0.03,chalk"])).bytes))

    let hole = ["paint,0.06,0.06,0.06,0.03,chalk","cut-box,0.5,0.5,0.5,0.2"]
    let emptied = try Engine.streamed(cube(hole),previous:nick.bytes)
    let tombstones = emptied.entries.filter(\.isEmpty)
    #expect(emptied.generation == 3 && !tombstones.isEmpty)
    #expect(tombstones.allSatisfy { $0.version == 3 && $0.offset == 0 && $0.crc == 0 && before[$0.prefix] != nil })
    #expect(emptied.entries.count == base.entries.count)
    #expect(emptied.flattened == (try Engine.baked(cube(hole)).bytes))
    #expect(try Octree(data:emptied.flattened).chunks == emptied.entries.count - tombstones.count)
    // The corner chunks painted in generation two are untouched by the central cut.
    #expect(emptied.entries.contains { $0.version == 2 } && emptied.entries.contains { $0.version == 1 && $0.level == 5 })

    let restored = try Engine.streamed(cube(hole+["add-box,0.5,0.5,0.5,0.2,slate"]),previous:emptied.bytes)
    #expect(restored.generation == 4 && restored.entries.filter(\.isEmpty).isEmpty)
    for prefix in tombstones.map(\.prefix) {
        #expect(restored.entries.first { $0.prefix == prefix && $0.level == 5 }?.version == 4)
    }
    // A stale tombstone keeps the generation in which its block was emptied.
    let later = try Engine.streamed(cube(hole+["paint,0.06,0.9,0.9,0.05,chalk"]),previous:emptied.bytes)
    #expect(later.generation == 4 && later.entries.filter(\.isEmpty).allSatisfy { $0.version == 3 })
    #expect(throws:StudioError.self) { try Engine.streamed(cube(cell:2),previous:base.bytes) }
    #expect(try Engine.streamed(cube(cell:2),previous:base.bytes,restartOnNewGrid:true).generation == 1)
}

@Test func streamRejectsDamageAndInconsistentDirectories() throws {
    let stream = try Engine.streamed(cube(["cut-box,0.5,0.5,0.5,0.2"],cell:1.25),previous:Engine.streamed(cube(cell:1.25)).bytes)
    let good = stream.bytes
    #expect(!stream.entries.filter(\.isEmpty).isEmpty)
    func word(_ data: Data, _ at: Int) -> UInt32 { data.subdata(in:at..<(at+4)).withUnsafeBytes { $0.loadUnaligned(as:UInt32.self) } }
    func sealed(_ edit: (inout Data) -> Void) -> Data {
        var data = good
        edit(&data)
        // Recompute both header checksums so only the structural checks can object.
        let table = Int(word(data,52))
        var middle = EditLog.checksum(data.subdata(in:160..<table)).littleEndian
        data.replaceSubrange(148..<152,with:Data(bytes:&middle,count:4))
        var head = EditLog.checksum(data.prefix(156)).littleEndian
        data.replaceSubrange(156..<160,with:Data(bytes:&head,count:4))
        return data
    }
    #expect(try StreamedOctree(data:sealed { _ in }).bytes == good)
    for offset in [5,13,29,130,133,150,161,200,good.count-1,good.count-9] {
        var data = good
        data[offset] ^= 0x40
        #expect(throws:StudioError.self) { try StreamedOctree(data:data) }
    }
    #expect(throws:StudioError.self) { try StreamedOctree(data:good.dropLast()) }
    #expect(throws:StudioError.self) { try StreamedOctree(data:good+Data([0])) }
    let lastLive = stream.entries.indices.last { !stream.entries[$0].isEmpty && $0 > 0 }
    let firstEmpty = stream.entries.firstIndex(where:\.isEmpty)
    let live = try #require(lastLive), empty = try #require(firstEmpty)
    let cases: [(inout Data) -> Void] = [
        { $0[128] = 3 },                                   // unknown flag
        { $0[132] = 0 },                                   // generation zero
        { $0[160 + live*32 + 8] = 9 },                     // version after the generation
        { $0[160 + live*32 + 4] = 4 },                     // wrong chunk level
        { $0[160 + live*32 + 12] ^= 8 },                   // offset breaks the packing
        { $0[160 + empty*32 + 24] = 1 },                   // checksum on an empty entry
        { $0[160 + 32] = 0xff; $0[160 + 33] = 0x7f },      // prefixes out of order
        { $0[160 + live*32 + 28] = 1 },                    // reserved word
        { $0[160 + 16] ^= 1 },                             // resident node count
    ]
    for edit in cases { #expect(throws:StudioError.self) { try StreamedOctree(data:sealed(edit)) } }
    // A resident link must stay zero, and a chunk index must stay inside its chunk.
    let root = stream.entries[0], chunk = stream.entries[live]
    var patched = good
    var links = 0
    for at in stride(from:root.offset,to:root.offset+root.nodes*8,by:8) where word(good,at+4) == 0 && at > root.offset {
        patched[at+4] = 1
        links += 1
        break
    }
    #expect(links == 1)
    func resealed(_ data: Data, _ index: Int) -> Data {
        let entry = stream.entries[index]
        return sealed { out in
            out = data
            var crc = EditLog.checksum(data.subdata(in:entry.offset..<(entry.offset+entry.byteCount))).littleEndian
            out.replaceSubrange((160+index*32+24)..<(160+index*32+28),with:Data(bytes:&crc,count:4))
        }
    }
    #expect(throws:StudioError.self) { try StreamedOctree(data:resealed(patched,0)) }
    var escaped = good
    escaped[chunk.offset+6] = 0x7f
    #expect(throws:StudioError.self) { try StreamedOctree(data:resealed(escaped,live)) }
}

@Test func streamRejectsAliasesOfItsPrimaryInputButCanUpdateThePreviousStream() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at:folder,withIntermediateDirectories:false)
    defer { try? files.removeItem(at:folder) }
    let source = folder.appendingPathComponent("Original.svo")
    let original = try Engine.baked(cube(cell:20)).bytes
    try original.write(to:source)
    let hard = folder.appendingPathComponent("Hard.svo")
    let link = folder.appendingPathComponent("Link.svo")
    let alias = folder.appendingPathComponent("Alias")
    try files.linkItem(at:source,to:hard)
    try files.createSymbolicLink(at:link,withDestinationURL:source)
    try files.createSymbolicLink(at:alias,withDestinationURL:folder)
    var outputs = [source, hard, link, alias.appendingPathComponent(source.lastPathComponent)]
    let mixed = folder.appendingPathComponent("original.SVO")
    if files.fileExists(atPath:mixed.path) { outputs.append(mixed) }
    for output in outputs {
        #expect(throws:StudioError.self) { try Engine.run(["stream",source.path,"--out",output.path]) }
        #expect(try Data(contentsOf:source) == original)
        #expect(try Data(contentsOf:output) == original)
    }
    #expect(try files.destinationOfSymbolicLink(atPath:link.path) == source.path)
    let live = folder.appendingPathComponent("Live.svo")
    _ = try Engine.run(["stream",source.path,"--out",live.path])
    let versionTwo = try Data(contentsOf:live)
    #expect(try StreamedOctree(data:versionTwo).flattened == original)
    _ = try Engine.run(["stream",source.path,"--previous",live.path,"--out",live.path])
    #expect(try Data(contentsOf:live) == versionTwo)
}

@Test func streamCommandsPublishFlattenAndInspect() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stream-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:folder) }
    func path(_ name: String) -> String { folder.appendingPathComponent(name).path }
    func json(_ arguments: [String]) throws -> [String:Any] {
        try #require(JSONSerialization.jsonObject(with:Data(Engine.run(arguments+["--json"]).utf8)) as? [String:Any])
    }
    try cube().input?.write(to:URL(fileURLWithPath:path("Cube.obj")))
    let options = ["--solid","--cell-cm","1.25"]
    let first = try json(["stream",path("Cube.obj")]+options+["--out",path("live.svo")])
    #expect(first["generation"] as? Int == 1 && first["version"] as? Int == 2 && first["solid"] as? Bool == true)
    #expect(first["interior_materials"] as? Int == 1 && first["empty_entries"] as? Int == 0)
    let old = try Data(contentsOf:URL(fileURLWithPath:path("live.svo")))
    // Publish the next generation over the same path.
    let second = try json(["stream",path("Cube.obj")]+options+["--edit","cut-box,0.5,0.5,0.5,0.2",
                           "--previous",path("live.svo"),"--out",path("live.svo")])
    #expect(second["generation"] as? Int == 2)
    #expect(try #require(second["emptied_at_generation"] as? Int) > 0)
    let rewritten = try #require(second["chunks_at_generation"] as? Int), total = try #require(second["chunks"] as? Int)
    #expect(rewritten < total)
    _ = try Engine.run(["bake",path("Cube.obj")]+options+["--edit","cut-box,0.5,0.5,0.5,0.2","--out",path("direct.svo")])
    _ = try Engine.run(["flatten",path("live.svo"),"--out",path("flat.svo")])
    let direct = try Data(contentsOf:URL(fileURLWithPath:path("direct.svo")))
    #expect(try Data(contentsOf:URL(fileURLWithPath:path("flat.svo"))) == direct)
    #expect(throws:StudioError.self) { try Engine.run(["flatten",path("direct.svo"),"--out",path("again.svo")]) }
    #expect(throws:StudioError.self) { try Engine.run(["flatten",path("live.svo"),"--out",path("flat.svo")]) }
    let report = try json(["inspect",path("live.svo")]), plain = try json(["inspect",path("direct.svo")])
    #expect(report["version"] as? Int == 2 && plain["version"] as? Int == 1 && plain["generation"] == nil)
    #expect(report["voxels"] as? Int == plain["voxels"] as? Int && report["nodes"] as? Int == plain["nodes"] as? Int)
    // A stream can be re-streamed, imported and exported as the same bytes.
    let again = try json(["stream",path("live.svo"),"--out",path("copy.svo")])
    #expect(again["generation"] as? Int == 1 && again["solid"] as? Bool == true)
    let live = try Data(contentsOf:URL(fileURLWithPath:path("live.svo")))
    let imported = try Engine.importing(live,named:"live.svo",into:Project())
    try Engine.export(imported,to:URL(fileURLWithPath:path("exported.svo")))
    #expect(try Data(contentsOf:URL(fileURLWithPath:path("exported.svo"))) == live)
    #expect(try Engine.baked(imported).bytes == direct)
    // The editor export continues a stream already at the destination, or starts over on a new grid.
    let url = URL(fileURLWithPath:path("editor.svo"))
    #expect(try Engine.exportStream(cube(cell:1.25),to:url) == 1)
    #expect(try Engine.exportStream(cube(["cut-box,0.5,0.5,0.5,0.2"],cell:1.25),to:url) == 2)
    #expect(try Data(contentsOf:url) == live)
    #expect(try Engine.exportStream(cube(cell:5),to:url) == 1)
    try direct.write(to:url)
    #expect(try Engine.exportStream(cube(cell:1.25),to:url) == 1)
    #expect(try Data(contentsOf:url) == old)
}

@Test func previewSavesMatchFreshBakesAcrossPaintUndoAndImport() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:folder) }
    let url = folder.appendingPathComponent("scene.svo"), live = folder.appendingPathComponent("live.svo")
    var base = try cube(cell: 5)
    base.partitioned = true
    let preview = try Engine.preview(base, mode: 4, time: 0)
    let first = try #require(preview.engineSnapshot)
    let original = try Engine.baked(base).bytes
    #expect(first.snapshotByteCount == original.count)
    #expect(first.viewportBytes == original.dropLast(first.chunkCount * 24))
    #expect(first.tree.reader != nil)
    try Engine.export(base, to: url, snapshot: first)
    #expect(try Data(contentsOf: url) == original)
    var paint = base
    paint.edits = [try VolumeEdit.parse("paint,0.5,0.5,0.5,0.2,chalk")]
    let next = try Engine.preview(paint, mode: 4, time: 0, previous: preview)
    let second = try #require(next.engineSnapshot)
    let painted = try Engine.baked(paint).bytes
    #expect(painted != original && first.tree.bytes == original)
    #expect(second.tree.reader == nil && second.tree.bytes == painted)
    for (project, snapshot, expected) in [(paint, second, painted), (paint, first, painted), (base, second, original)] {
        try Engine.export(project, to: url, snapshot: snapshot)
        #expect(try Data(contentsOf: url) == expected)
    }
    #expect(try Engine.exportStream(base, to: live, snapshot: first) == 1)
    #expect(try Engine.exportStream(paint, to: live, snapshot: first) == 2)
    let stream = try Data(contentsOf: live)
    let imported = try Engine.importing(stream, named: "live.svo", into: Project())
    let captured = try #require(Engine.preview(imported, mode: 4, time: 0).engineSnapshot)
    #expect(captured.snapshotByteCount == stream.count)
    #expect(captured.viewportBytes == painted.dropLast(captured.chunkCount * 24))
    try Engine.export(imported, to: url, snapshot: captured)
    #expect(try Data(contentsOf: url) == stream)
    #expect(try Engine.exportStream(imported, to: live, snapshot: captured) == 2)
    #expect(try Data(contentsOf: live) == stream)
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try Engine.export(base, to: url, snapshot: first)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try Data(contentsOf: url) == stream)
}

@Test func previewStreamSaveTracksTheDestinationHistory() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:folder) }
    let url = folder.appendingPathComponent("scene.svo")
    let original = try cube(cell:1.25)
    let cut = try cube(["cut-box,0.5,0.5,0.5,0.2"],cell:1.25)
    let base = try Engine.preview(original,mode:4,time:0)
    let preview = try Engine.preview(cut,mode:4,time:0,previous:base)
    let cache = try #require(preview.publication)
    #expect(cache.generation == 2 && cache.stream.entries.contains(where:{ $0.isEmpty }))
    // A new file starts at one even if its preview has already removed chunks.
    let fresh = try Engine.streamed(cut)
    #expect(try Engine.exportStream(cut,to:url,publication:cache) == 1)
    #expect(try Data(contentsOf:url) == fresh.bytes)
    #expect(try Engine.exportStream(cut,to:url,publication:cache) == 1)
    // A stale preview must not supply the bytes for an undo.
    let restored = try Engine.streamed(original,previous:fresh.bytes)
    #expect(try Engine.exportStream(original,to:url,publication:cache) == 2)
    #expect(try Data(contentsOf:url) == restored.bytes)
    let third = try Engine.streamed(cut,previous:restored.bytes)
    #expect(try Engine.exportStream(cut,to:url,publication:cache) == 3)
    #expect(try Data(contentsOf:url) == third.bytes)
    #expect(try Engine.exportStream(cube(cell:5),to:url) == 1)
    #expect(try Engine.exportStream(cut,to:url,publication:cache) == 1)
    #expect(try Data(contentsOf:url) == fresh.bytes)
}

@Test func incrementalAndReferenceGenerationsAgreeAfterEveryStroke() throws {
    let recipe = try cube(cell:1.25)
    var current = try SolidPublication(recipe)
    let brick = try Data(contentsOf:URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Examples/Knob.i16"))
    let edits = try ["cut-box,0.5,0.5,0.5,0.2","add-box,0.5,0.5,0.5,0.2,chalk",
                     "cut,0.4,0.4,0.25,0.05","cut-capsule,0.3,0.1,0.5,0.9,0.8,0.9,0.06",
                     "paint-box,0.35,0.35,0.4,0.1,amber","roughness,0.3,0.23,0.54,0.2,0",
                     "add,1.12,1.12,1.12,0.08,slate","cut,8,8,8,0.1"].map(VolumeEdit.parse)
        + [VolumeEdit(operation:.cutBrick,center:SIMD3(repeating:0.5),radius:0.28,brick:brick),
           VolumeEdit(operation:.addBrick,center:SIMD3(repeating:0.5),radius:0.28,material:.slate,brick:brick)]
    for (step,edit) in edits.enumerated() {
        let before = current
        current = try before.appending([edit])
        let reference = try before.appending([edit],fullRebuild:true)
        #expect(current.bytes == reference.bytes)
        #expect(current.state.stats == reference.state.stats)
        let entries = Dictionary(uniqueKeysWithValues:current.stream.entries.dropFirst().map { ($0.prefix,$0) })
        for old in before.stream.entries.dropFirst() where !current.rebuiltPrefixes.contains(old.prefix) {
            guard let new = entries[old.prefix], old.version == new.version,
                  payload(before.stream,old) == payload(current.stream,new) else {
                Issue.record("Untouched prefix changed at step \(step)")
                break
            }
        }
        if step == 0 { #expect(current.stream.entries.filter(\.isEmpty).count == 512) }
        if step == 1 { #expect(current.stream.entries.filter(\.isEmpty).isEmpty) }
        if step == 7 { #expect(current.bytes == before.bytes && current.rebuiltPrefixes.isEmpty) }
    }
    let other = try cube(["cut,0.2,0.2,0.2,0.1"],cell:1.25)
    #expect(throws:StudioError.self) { try SolidPublication(other,previous:current.bytes) }
    #expect(throws:StudioError.self) { try current.appending([VolumeEdit(operation:.cut,center:.zero,radius:10)]) }
}

@Test func incrementalPublicationReplaysOrderedLogs() throws {
    let project = try cube(cell:1.25)
    let initial = try SolidPublication(project)
    let edits = try ["cut,0.5,0.5,0.5,0.15","add-box,0.5,0.5,0.5,0.03,slate"].map(VolumeEdit.parse)
    let preview = try Engine.preview(project,mode:4,time:0)
    var next = project
    next.edits = edits
    let rendered = try Engine.preview(next,mode:4,time:0,previous:preview)
    let edited = try initial.appending(edits)
    #expect(rendered.publication?.bytes == edited.bytes)
    #expect(rendered.octree == edited.stream.flattened)
    #expect(try Engine.streamed(next,previous:initial.bytes).bytes == edited.bytes)
}

@Test func solidPublicationUsesCheckedV1AndBrickLogs() throws {
    let project = try cube(cell:1.25)
    let original = try SolidPublication(project)
    let data = try Data(contentsOf:URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Examples/Knob.i16"))
    var source = project
    source.edits = [try VolumeEdit.parse("cut,0.36,0.58,0.7,0.14")]
    for version in 1...2 {
        if version == 2 {
            source.edits?.append(VolumeEdit(operation:.addBrick,center:SIMD3(repeating:0.5),
                                             radius:0.24,material:.amber,brick:data))
        }
        let decoded = try EditLog(EditLog(project:source).bytes)
        #expect(decoded.version == version)
        let checked = try decoded.checkedProject(project,expected:version)
        let updated = try original.appending(checked.edits ?? [])
        #expect(try updated.stream.flattened == Engine.baked(checked).bytes)
        #expect(try updated.bytes == Engine.streamed(checked,previous:original.bytes).bytes)
    }
}
