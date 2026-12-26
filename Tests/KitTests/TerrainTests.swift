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

@Test func terrainOutputStaysOutsideTheSourceBundleIncludingAliasedFolders() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at:root,withIntermediateDirectories:false)
    defer { try? files.removeItem(at:root) }
    let bundle = root.appendingPathComponent("Ground.terrain")
    try files.copyItem(at:crater,to:bundle)
    let nested = bundle.appendingPathComponent("Extras")
    try files.createDirectory(at:nested,withIntermediateDirectories:false)
    let link = root.appendingPathComponent("Linked")
    try files.createSymbolicLink(at:link,withDestinationURL:nested)
    var destinations = [bundle,nested,link]
    let mixed = root.appendingPathComponent("ground.TERRAIN")
    if files.fileExists(atPath:mixed.path) { destinations.append(mixed) }
    let manifest = bundle.appendingPathComponent("manifest.json")
    let original = try Data(contentsOf:manifest)
    for command in ["bake","recipe","stream"] {
        let name = command == "recipe" ? "test.svoproject" : "test.svo"
        for directory in destinations {
            let target = directory.appendingPathComponent(name)
            #expect(throws:StudioError.self) { try Engine.run([command,bundle.path,"--out",target.path]) }
            #expect(!files.fileExists(atPath:target.path))
        }
    }
    let sibling = root.appendingPathComponent("Ground.terrain-output")
    try files.createDirectory(at:sibling,withIntermediateDirectories:false)
    let stream = sibling.appendingPathComponent("stream.svo")
    _ = try Engine.run(["stream",bundle.path,"--cell-cm","20","--out",stream.path])
    #expect(try StreamedOctree(data:Data(contentsOf:stream)).generation == 1)
    #expect(try Data(contentsOf:manifest) == original)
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

@Suite struct TerrainRegionTests {
    private let corner = TerrainRegion(x: 2, z: 1, width: 3)

    @Test func preflightMatchesTheBakerAtEveryPermittedResolution() throws {
        let map = try TerrainColumnMap(contentsOf: crater)
        for edge in corner.cellSizesCM {
            let estimate = try map.estimate(corner, cellCM: edge)
            var p = try map.importing(into:Project(),region:corner)
            p["cell"] = Double(edge)
            let columns = try TerrainColumns(p,leafLimit: .max)
            #expect(estimate.occupiedCells == columns.leafCount)
            #expect(estimate.needsPartitioning == (columns.leafCount > 8_000_000))
            #expect(estimate.canImport)
        }
        #expect(throws:StudioError.self) { try map.estimate(corner,cellCM:3) }
        #expect(TerrainRegion(x:0,z:0,width:1024).cellSizesCM == [100])
        #expect(TerrainRegion(x:0,z:0,width:513).cellSizesCM == [100])
        #expect(TerrainRegion(x:0,z:0,width:256).cellSizesCM == [100,50,25])
        #expect(TerrainRegion(x:0,z:0,width:Int.max).cellSizesCM.isEmpty)
        let empty = try map.estimate(.init(x:2,z:2,width:1),cellCM:1)
        #expect(!empty.canImport && empty.occupiedCells == 0)
    }

    @Test func originalCoordinatesAndMaterialsSurviveDigsAndStreaming() throws {
        let map = try TerrainColumnMap(contentsOf: crater)
        let estimate = try map.estimate(corner)
        #expect(estimate.occupiedCells == 8 && estimate.minimumCM == 0 && estimate.maximumCM == 100)
        #expect(estimate.initialWaterLitres == nil && !estimate.needsPartitioning)
        var p = try map.importing(into: Project(), region: corner)
        #expect(p.terrainRegion == corner && p.terrainWidth == 3 && p.terrainMapWidth == 5)
        #expect(p.terrainManifestHash == manifestHash)
        #expect(try Engine.baked(p).leaves == estimate.occupiedCells)
        #expect(!p.canDig(TerrainDig(x: 1, z: 1, depthCM: 20)))
        #expect(p.canDig(TerrainDig(x: 3, z: 2, depthCM: 20)))
        p["cell"] = 10
        p.terrainDigs = [.init(x:3,z:2,depthCM:10),.init(x:3,z:2,depthCM:20)]
        #expect(p.terrainHeightCM(x: 3,z: 2) == 70 && p.terrainHeightCM(x: 1,z: 1) == nil)
        let tree = try Engine.baked(p)
        #expect(tree.origin == V3(1.5,0,0.5) && tree.leaves == 7700)
        #expect(tree.terrainMetadata["source_width"] as? Int == 5)
        #expect(tree.terrainMetadata["region_x"] as? Float == 2)
        #expect(tree.terrainMetadata["region_z"] as? Float == 1)
        #expect(tree.attribute(Grid.morton(10,7,10)) == nil)
        let top = try #require(tree.attribute(Grid.morton(10,6,10)))
        #expect(tree.bytes[top..<(top+4)].elementsEqual([136,99,68,196]))
        let reopened = try Project.read(p.encoded())
        #expect(reopened == p)
        let stream = try Engine.streamed(reopened)
        #expect(stream.flattened == tree.bytes)
        p.partitioned = true
        #expect(try Engine.baked(p).bytes == tree.bytes)
    }

    @Test func waterSnapshotIsCroppedValidatedAndIndependentOfTheFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".terrain")
        try FileManager.default.copyItem(at:crater,to:root)
        defer { try? FileManager.default.removeItem(at:root) }
        let file = root.appendingPathComponent("water_depth.u16")
        let manifest = root.appendingPathComponent("manifest.json")
        let depths = (0..<25).map { UInt16($0*125).littleEndian }.withUnsafeBytes { Data($0) }
        try depths.write(to:file)
        var object = try #require(JSONSerialization.jsonObject(with:Data(contentsOf:manifest)) as? [String:Any])
        object["versionMinor"] = 1
        object["water_bytes"] = depths.count
        object["water_crc32"] = EditLog.checksum(depths)
        object["water_ticks"] = 4
        object["water_step_s"] = 0.05
        object["water_unit_m"] = 0.001
        try JSONSerialization.data(withJSONObject:object).write(to:manifest)
        let map = try TerrainColumnMap(contentsOf:root)
        #expect(map.hasWater)
        #expect(try map.overviewRGBA(side:32).count == 4096)
        let expected = (7+8+9+12+13+14+17+18+19)*125
        #expect(try map.estimate(corner).initialWaterLitres == expected)
        try Data(count:depths.count).write(to:file)
        #expect(throws:StudioError.self) { try TerrainColumnMap(contentsOf:root) }
        try FileManager.default.removeItem(at:root)
        var p = try map.importing(into:Project(),region:corner)
        #expect(p.terrainWaterMM(x:4,z:3) == 2375)
        #expect(p.terrainWaterMM(x:0,z:1) == nil)
        p.terrainDigs = [.init(x:3,z:2,depthCM:65)]
        let saved = try Project.read(p.encoded())
        #expect(saved.terrainWaterMM(x:3,z:2) == 1625)
        #expect(try TerrainColumns(saved).comparison()["initial_water_litres"] as? Int == expected)
        p.terrain?.water?[0] = 0
        #expect(throws:StudioError.self) { try Project.read(p.encoded()) }
    }

    @Test func oversizedSourceImportsAcrossThe1024Boundary() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".terrain")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        let size = 1025
        let manifest: [String:Any] = ["width":size,"height":size,"format":"terrain","version":1,
            "layout":"row-major-zx","byteOrder":"little","spacingMeters":1,"verticalMetersPerUnit":0.01]
        try JSONSerialization.data(withJSONObject:manifest).write(to:root.appendingPathComponent("manifest.json"))
        let blank = Data(count:size*size*2)
        var elevation = blank
        elevation[elevation.count-2] = 150
        for name in ["height","bedrock","soil","sediment"] {
            try (name == "height" || name == "bedrock" ? elevation : blank)
                .write(to:root.appendingPathComponent(name+".u16"))
        }
        var protection = Data(count:size*size)
        protection[protection.count-1] = 255
        try protection.write(to:root.appendingPathComponent("protected.u8"))
        #expect(throws:StudioError.self) { try Engine.importing(root,into:Project()) }
        let region = TerrainRegion(x:1023,z:1023,width:2)
        let project = try Engine.importing(root,into:Project(),region:region)
        #expect(project.terrainHeightCM(x:1024,z:1024) == 150)
        #expect(!project.canDig(TerrainDig(x:1024,z:1024,depthCM:50)))
        let snapshot = try Engine.baked(project)
        #expect(snapshot.origin == V3(1022.5,0,1022.5) && snapshot.leaves == 2)
        let json = try Engine.run(["compare",root.path,"--region","1023,1023,2","--json"])
        let report = try #require(JSONSerialization.jsonObject(with:Data(json.utf8)) as? [String:Any])
        #expect(report["source_width"] as? Int == 1025 && report["source_columns"] as? Int == 4)
        #expect(report["max_height_error_cm"] as? Int == 50)
    }

    @Test func wholeMapIdentityAndInvalidRegionRejection() throws {
        let p = try Engine.importing(crater,into:Project())
        let full = try Engine.importing(crater,into:Project(),region:TerrainRegion(x:0,z:0,width:5))
        #expect(full == p && full.terrainRegion == nil)
        #expect(try Engine.baked(full).bytes == Engine.baked(p).bytes)
        for text in ["1,1","0,0,6","0,0,0","1,1,5","0,-1,3","0,0,2,3","0,0,","0,0,\(Int.max)","\(Int.max),0,1"] {
            #expect(throws:StudioError.self) { try Engine.run(["compare",crater.path,"--region",text]) }
        }
        let mounted = try Engine.importing(crater,into:Project(),region:corner)
        var altered = mounted
        altered.terrain?.region = TerrainRegion(x:Int.max,z:Int.min,width:3)
        #expect(throws:StudioError.self) { try Project.read(altered.encoded()) }
        altered.terrain?.region = nil
        #expect(throws:StudioError.self) { try Project.read(altered.encoded()) }
        let hollow = crater.deletingLastPathComponent().appendingPathComponent("Hollow.terrain")
        #expect(throws:StudioError.self) { try Engine.run(["compare",hollow.path,"--region","1,1,3"]) }
        #expect(throws:StudioError.self) { try Engine.run(["compare","--region","1,1,3"]) }
        #expect(throws:StudioError.self) { try Engine.run(["compare",crater.path,"--region","1,1,3","--dig","4,2,1"]) }
    }
}
