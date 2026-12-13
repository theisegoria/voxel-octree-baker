import Foundation
import Testing
@testable import StudioKit

private let crater = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Examples/Crater.terrain")
private let manifestHash = "eb61c78353fb2ae50f99dcd87b3ca42ef1eb123664507aaa5458db6c226788f1"

@Test func terrainAllColumnsMaterialsAndDigVolume() throws {
    var p = try Engine.importing(crater,into:Project())
    #expect(p.terrainManifestHash == manifestHash)
    #expect(p.terrainWidth == 5)
    #expect(!p.canDig(TerrainDig(x:0,z:0,depthCM:1)))
    p["cell"] = 10
    let original = try Engine.baked(p)
    #expect(original.leaves == 24000)
    #expect(original.origin == V3(-0.5,0,-0.5))
    p.terrainDigs = [TerrainDig(x:3,z:2,depthCM:100)]
    let tree = try Engine.baked(p)
    #expect(tree.leaves == 23000)
    #expect(tree.terrainMetadata["removed_cells"] as? Int == 1000)
    #expect(tree.terrainMetadata["manifest_sha256"] as? String == manifestHash)
    let expected: [[UInt8]] = [[93,98,106,220],[136,99,68,196],[223,179,119,181]]
    for z in 0..<50 { for x in 0..<50 { for y in 0...10 {
        let i = z/10*5+x/10
        let offset = tree.attribute(Grid.morton(x,y,z))
        if i == 12 || i == 13 || y == 10 {
            if offset != nil { Issue.record("Unexpected cell at \(x),\(y),\(z)"); return }
        } else {
            let material = y<5 ? 0 : (y<8 ? 1 : 2)
            guard let offset, tree.bytes[offset..<(offset+4)].elementsEqual(expected[material]) else {
                Issue.record("Missing cell or wrong stratum at \(x),\(y),\(z)"); return
            }
        }
    } } }
    let report = try TerrainColumns(p).comparison()
    #expect(report["removed_ground_litres"] as? Int == 1000)
    #expect(report["removed_voxel_litres"] as? Double == 1000)
    #expect(report["max_height_error_cm"] as? Int == 0)
    #expect(try Engine.preview(p,mode:0,time:0).octree == tree.bytes)
    #expect(try Project.read(p.encoded()) == p)
}

@Test func terrainRecipeAndStandaloneSnapshots() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:root) }
    let a = root.appendingPathComponent("first.svo"), b = root.appendingPathComponent("second.svo")
    let project = root.appendingPathComponent("edit.svoproject")
    let flags = ["--cell-cm","20","--dig","3,2,15","--dig","3,2,20"]
    _ = try Engine.run(["recipe",crater.path,"--out",project.path]+flags)
    _ = try Engine.run(["bake",crater.path,"--out",a.path]+flags)
    _ = try Engine.run(["bake",project.path,"--out",b.path])
    let original = try Data(contentsOf:a)
    #expect(try Data(contentsOf:b) == original)
    let copy = try Engine.importing(a,into:Project())
    #expect(copy.isOctree && !copy.isTerrain)
    #expect(try Engine.baked(copy).bytes == original)
    let read = try Engine.run(["inspect",a.path,"--json"])
    #expect(read.contains(manifestHash))
    let text = try Engine.run(["compare",project.path,"--json"])
    let report = try #require(JSONSerialization.jsonObject(with:Data(text.utf8)) as? [String:Any])
    #expect(report["removed_ground_litres"] as? Int == 350)
    #expect(report["removed_voxel_litres"] as? Double == 400)
    #expect(report["max_height_error_cm"] as? Int == 5)
    #expect(throws:StudioError.self) { try Engine.run(["bake",a.path,"--dig","3,2,1","--out",b.path]) }
    for flags in [["--dig","0,0,1"],["--dig","0,5,1"],["--dig","3,2,0"],["--gpu"],["--fit"],
                  ["--solid"],["--cell-cm","3"],["--edit","cut,0,0,0,0.1"]] {
        #expect(throws:StudioError.self) { try Engine.run(["compare",crater.path]+flags) }
    }
}

@Test func terrainManifestValidationAndEmbeddedIntegrity() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let bundle = root.appendingPathComponent("source.terrain")
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:root) }
    try FileManager.default.copyItem(at:crater,to:bundle)
    let manifest = bundle.appendingPathComponent("manifest.json")
    let original = try Data(contentsOf:manifest)
    let json = try #require(JSONSerialization.jsonObject(with:original) as? [String:Any])
    func set(_ options:[String:Any]) throws {
        try JSONSerialization.data(withJSONObject:json.merging(options){_,new in new}).write(to:manifest)
    }
    for change: [String:Any] in [["version":2],["versionMinor":3],["versionMinor":1],["width":Int.max],
                                ["spacingMeters":2],["verticalMetersPerUnit":0.1],["byteOrder":"big"],
                                ["layout":"column-major"],["volume":"unsupported"]] {
        try set(change)
        #expect(throws:StudioError.self) { try Engine.importing(bundle,into:Project()) }
    }
    try original.write(to:manifest)
    var embedded = try Engine.importing(bundle,into:Project())
    embedded.input = original + Data([10])
    #expect(throws:StudioError.self) { try Project.read(embedded.encoded()) }
    let height = bundle.appendingPathComponent("height.u16")
    var bad = try Data(contentsOf:height)
    bad[1] = 1
    try bad.write(to:height)
    #expect(throws:StudioError.self) { try Engine.importing(bundle,into:Project()) }
    try bad.dropLast().write(to:height)
    #expect(throws:StudioError.self) { try Engine.importing(bundle,into:Project()) }
    try FileManager.default.removeItem(at:height)
    try FileManager.default.createSymbolicLink(at:height,withDestinationURL:crater.appendingPathComponent("height.u16"))
    #expect(throws:StudioError.self) { try Engine.importing(bundle,into:Project()) }
}

@Test func terrainMinorVersionsAndDepthQuantisation() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let bundle = root.appendingPathComponent("sample.terrain")
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:root) }
    try FileManager.default.copyItem(at:crater,to:bundle)
    let manifest = bundle.appendingPathComponent("manifest.json")
    var metadata = try #require(JSONSerialization.jsonObject(with:Data(contentsOf:manifest)) as? [String:Any])
    // Presentation-only payloads are deliberately absent. Only the five ground rasters are needed.
    metadata["water_unit_m"] = 0.001
    metadata["water_step_s"] = 0.05
    metadata["water_bytes"] = 50
    metadata["water_crc32"] = 0
    metadata["water_ticks"] = 10
    for minor in 1...2 {
        metadata["versionMinor"] = minor
        if minor == 2 { metadata["scatter"] = [["id":"cover","count":0]] }
        try JSONSerialization.data(withJSONObject:metadata).write(to:manifest)
        var p = try Engine.importing(bundle,into:Project())
        p["cell"] = 25
        p.terrainDigs = [TerrainDig(x:1,z:1,depthCM:88)]
        let columns = try TerrainColumns(p)
        #expect(columns.maximumErrorCM == 12)
        #expect(columns.removedCM == 88)
        #expect(columns.removedVoxels == 64)
        #expect(try Engine.baked(p).terrainMetadata["terrain_minor"] as? Int == minor)
        p.terrainDigs = [TerrainDig(x:1,z:1,depthCM:65535)]
        #expect(try TerrainColumns(p).removedCM == 100)
    }
}

@Test func terrainVolumeUsesCombinedSurfaceAndRetainsNoExternalDependency() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:root) }
    let bundle = try linkVolumeFixture(root)
    let imported = try Engine.importing(bundle,into:Project())
    #expect(!imported.isTerrain && imported.inputName == "Sample.gltf" && imported["cell"] == 50)
    let recipe = root.appendingPathComponent("Copy.svoproject")
    _ = try Engine.run(["recipe",bundle.path,"--out",recipe.path])
    let restored = try Project.read(Data(contentsOf:recipe))
    #expect(imported == restored)
    let surface = bundle.appendingPathComponent("scene.gltf")
    let mesh = try Data(contentsOf:surface)
    #expect(imported.input == mesh)
    let expected = try Engine.baked(imported).bytes
    #expect(throws:StudioError.self) {
        try Engine.run(["bake",bundle.path,"--dig","0,0,1","--out",root.appendingPathComponent("Bad.svo").path])
    }
    try Data([0]).write(to:surface)
    #expect(throws:StudioError.self) { try Engine.importing(bundle,into:Project()) }
    try FileManager.default.removeItem(at:bundle)
    #expect(try Engine.baked(restored).bytes == expected)
}
