import Foundation
import Testing
@testable import StudioKit

@Suite struct TerrainExcavationTests {
    private let crater = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Crater.terrain")

    @Test func bowlSkipsProtectedAndEmptyGroundAndClipsAtMapEdges() throws {
        var p = try Engine.importing(crater, into: Project())
        p["cell"] = 25
        let plan = try TerrainExcavationPlan(p)
        let brush = TerrainExcavation(x: 1, z: 1, radius: 2, depthCM: 100, profile: .bowl)
        let preview = try plan.preview(brush)
        #expect(preview.protected == 1 && preview.outside == 2 && preview.empty == 1)
        #expect(preview.totals.drainedL == nil)
        #expect(preview.digs.map(\.depthCM) == [80,60,80,100,80,20,60,80,20])
        #expect(preview.digs.map { $0.z * 5 + $0.x } == [1,2,5,6,7,8,10,11,16])
        #expect(preview.totals.sedimentL == 1_800 && preview.totals.soilL == 2_100)
        #expect(preview.totals.bedrockL == 1_900 && preview.totals.groundL == 5_800)
        #expect(preview.totals.removedVoxels == 352 && plan.occupied == 1_536)
        #expect(try plan.overviewRGBA().prefix(4).elementsEqual([155,99,173,255]))
        p.terrainDigs = preview.digs
        #expect(try TerrainColumns(p).ledger.totals == preview.totals)
        #expect(try Engine.baked(p).leaves == 1_184)
        #expect(try plan.preview(brush).digs == preview.digs)
        #expect(try TerrainExcavationPlan(p).remaining == 503)
        #expect(p.terrainHeightCM(x: 0, z: 0) == 100 && p.terrainHeightCM(x: 1, z: 1) == 0)
        #expect(!p.canDig(.init(x: 1, z: 1, depthCM: 1)))
    }

    @Test func waterDrainsOnceOnTheFirstPositiveCutAndSurvivesUndo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".terrain")
        try FileManager.default.copyItem(at: crater, to: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = root.appendingPathComponent("manifest.json")
        var info = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        let water = (0..<25).map { UInt16(10 * $0).littleEndian }.withUnsafeBytes { Data($0) }
        info.merge(["versionMinor": 1, "water_bytes": water.count, "water_crc32": EditLog.checksum(water),
                    "water_ticks": 4, "water_step_s": 0.05, "water_unit_m": 0.001]) { _, v in v }
        try JSONSerialization.data(withJSONObject: info).write(to: manifest)
        try water.write(to: root.appendingPathComponent("water_depth.u16"))
        var p = try Engine.importing(root, into: Project(), region: .init(x: 2, z: 1, width: 3))
        #expect(try Engine.run(["digs", root.path, "--dig", "3,2,13"]) == "--dig 4,3,2,13")
        #expect(try Engine.run(["digs", root.path, "--dig", "3,2,13", "--tick", "0"]) == "--dig 0,3,2,13")
        #expect(p.terrainSnapshotTick == 4)
        p["cell"] = 10
        let empty = TerrainDig(x: 2, z: 2, depthCM: 500)
        let centre = TerrainDig(x: 3, z: 2, depthCM: 13)
        p.terrainDigs = [empty, centre, centre]
        let brush = TerrainExcavation(x: 3, z: 2, radius: 1, depthCM: 65_535, profile: .flat)
        let draft = try TerrainExcavationPlan(p).preview(brush)
        #expect(draft.digs.count == 4 && draft.empty == 1)
        #expect(draft.totals.drainedL == 400)
        #expect(draft.totals.groundL == 3_740)
        #expect(draft.totals.bedrockL == 2_000 && draft.totals.sedimentL == 600)
        #expect(draft.totals.soilL == 1_140)
        #expect(p.terrainWaterMM(x: 3, z: 2) == 130 && p.terrainRemainingWaterMM(x: 3, z: 2) == 0)
        #expect(p.terrainRemainingWaterMM(x: 2, z: 2) == 120)
        p.terrainDigs?.append(contentsOf: draft.digs)
        let restored = try Project.read(p.encoded())
        let baked = try TerrainColumns(restored)
        let report = try baked.comparison()
        #expect(baked.ledger.effects.compactMap(\.drained) == [0,130,0,80,0,140,180])
        #expect(report["initial_water_litres"] as? Int == 1_170)
        #expect(report["drained_water_litres"] as? Int == 530)
        #expect(report["remaining_water_litres"] as? Int == 640)
        #expect(report["changed_columns"] as? Int == 4)
        #expect(report["removed_ground_litres"] as? Int == 4_000)
        #expect(report["removed_cells"] as? Int == 4_000)
        p.terrainDigs = [empty]
        #expect(p.terrainRemainingWaterMM(x: 3, z: 2) == 130)
        #expect(try TerrainColumns(p).ledger.totals.drainedL == 0)
        #expect(try TerrainColumns(p).ledger.lowered.isEmpty)
    }

    @Test func cliPreservesOperationOrderAndExportsOriginalCoordinatesForTerrain() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("Ground.svoproject")
        let flags = [crater.path, "--region","2,1,3", "--cell-cm","5", "--dig","3,1,100",
                     "--excavate","3,2,1,40,flat", "--dig","3,2,60", "--excavate","3,2,1,5,bowl"]
        _ = try Engine.run(["recipe"] + flags + ["--out", source.path])
        let expected = [
            "--dig 7,3,1,100", "--dig 7,3,2,40", "--dig 7,4,2,40", "--dig 7,3,3,40",
            "--dig 7,3,2,60", "--dig 7,4,2,3", "--dig 7,3,3,3"
        ]
        let replay = try Engine.run(["digs", source.path, "--tick", "7"])
        #expect(replay == expected.joined(separator: "\n"))
        #expect(try Engine.run(["digs"] + flags + ["--tick","7"]) == replay)
        let p = try Project.read(Data(contentsOf: source))
        #expect(try p.terrainDigArguments(tick: 7) == expected)
        let text = try Engine.run(["digs", source.path, "--tick", "7", "--json"])
        let report = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(report["manifest_sha256"] as? String == p.terrainManifestHash)
        #expect(report["source_width"] as? Int == 5 && report["region_x"] as? Int == 2)
        #expect(report["terrain_tick"] as? Int == 7 && report["dig_count"] as? Int == 7)
        #expect(report["changed_columns"] as? Int == 4 && report["removed_ground_litres"] as? Int == 2860)
        #expect(report["drained_water_litres"] == nil)
        let rows = try #require(report["digs"] as? [[String: Int]])
        #expect(rows.map { $0["after_cm"] } == [0,60,60,60,0,57,57])
        let plain = folder.appendingPathComponent("Plain.svo")
        let split = folder.appendingPathComponent("Split.svo")
        let stream = folder.appendingPathComponent("Stream.svo")
        _ = try Engine.run(["bake"] + flags + ["--out", plain.path])
        _ = try Engine.run(["bake", source.path, "--partitioned", "--out", split.path])
        _ = try Engine.run(["stream"] + flags + ["--out", stream.path])
        let direct = try Data(contentsOf: plain)
        #expect(try Data(contentsOf: split) == direct)
        #expect(try StreamedOctree(data: Data(contentsOf: stream)).flattened == direct)
        let result = try Engine.run(["compare"] + flags + ["--json"])
        let comparison = try #require(JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any])
        for key in ["removed_ground_litres","removed_cells","changed_columns","removed_sediment_litres",
                    "removed_soil_litres","removed_bedrock_litres"] {
            #expect(comparison[key] as? Int == report[key] as? Int)
        }
    }

    @Test func invalidAndOversizedBrushesNeverPublishPartialResults() throws {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".svoproject")
        defer { try? FileManager.default.removeItem(at: target) }
        let args = ["recipe", crater.path, "--out", target.path]
        let invalid = ["0,0,1,30", "1,1,2,3,unknown", "0,0,0,1,bowl", "0,0,13,1,bowl", "0,0,5,0,bowl",
                       "0,0,5,65536,bowl", "-1,0,1,1,flat", "5,0,1,1,flat", "0,1,,2,bowl", "0,0,2,2,flat,",
                       "\(Int.max),\(Int.min),2,1,flat", "0,0,\(Int.max),1,flat", "0,0,1,\(Int.max),flat"]
        for bad in invalid {
            #expect(throws: StudioError.self) { try Engine.run(args + ["--excavate", bad]) }
        }
        for tick in ["-1","121","1.5","bad"] {
            #expect(throws: StudioError.self) { try Engine.run(["digs", crater.path, "--tick", tick]) }
        }
        let hollow = crater.deletingLastPathComponent().appendingPathComponent("Hollow.terrain")
        let sample = crater.deletingLastPathComponent().appendingPathComponent("Sample.svoproject")
        let option = ["--excavate","1,1,1,10,bowl"]
        #expect(throws: StudioError.self) { try Engine.run(["compare",hollow.path,"--sdf"] + option) }
        #expect(throws: StudioError.self) { try Engine.run(["compare",sample.path] + option) }
        #expect(throws: StudioError.self) { try Engine.run(["digs", sample.path]) }
        #expect(throws: StudioError.self) { try Engine.run(args + ["--region","0,0,1","--excavate","0,0,1,10,flat"]) }
        #expect(throws: StudioError.self) { try Engine.run(args + ["--region","3,3,1","--excavate","3,3,1,100,flat"]) }
        let nearlyFull = Array(repeating: ["--dig","2,2,10"], count: 510).flatMap { $0 }
        #expect(throws: StudioError.self) { try Engine.run(args + nearlyFull + option) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func aDeepBrushCannotOverflowTheRemovalCounterInTheSVOBHeader() throws {
        var project = try Engine.importing(crater, into: Project())
        let original = try #require(project.terrain)
        var heights = [UInt16](repeating: .max, count: 25)
        heights[0] = 50
        let raster = heights.map(\.littleEndian).withUnsafeBytes { Data($0) }
        project.terrain = TerrainSource(width: 5, minor: 0, digest: original.digest, height: raster,
                                        bedrock: raster, soil: Data(count: 50), sediment: Data(count: 50),
                                        protected: original.protected)
        project["cell"] = 1
        let ledger = try TerrainDigLedger(source: #require(project.terrain), edge: 1, digs: [])
        let preview = try ledger.preview(TerrainExcavation(x: 2, z: 2, radius: 4, depthCM: 65535, profile: .flat))
        #expect(preview.totals.removedVoxels > Int(UInt32.max))
        project.terrainDigs = preview.digs
        #expect(throws: StudioError.self) { try TerrainColumns(project, leafLimit: .max) }
        project["cell"] = 2
        #expect(try TerrainColumns(project).leafCount == 62_500)
    }

    @Test func exactLayerAndWaterAccountingAgainstIndependentSequentialSubtraction() throws {
        let source = try Engine.importing(crater, into: Project())
        var terrain = try #require(source.terrain)
        terrain.water = (0..<25).map { UInt16($0 * 70).littleEndian }.withUnsafeBytes { Data($0) }
        for edge in TerrainColumns.cellSizes {
            var state = try TerrainDigLedger(source: terrain, edge: edge, digs: [])
            var layers = Array(repeating: [20,30,50], count: 25)
            layers[12] = [0,0,0]
            var depths = (0..<25).map { 70 * $0 }
            var seed: UInt32 = 0xCAFE
            func next() -> Int {
                seed = 1664525 &* seed &+ 1013904223
                return Int(seed >> 12)
            }
            for _ in 0..<512 {
                let i = 1 + next() % 24, cm = 1 + next() % 26
                let before = layers[i].reduce(0,+)
                let step = try state.record(TerrainDig(x: i % 5, z: i / 5, depthCM: cm))
                var requested = cm, volumes = [Int]()
                for j in 0..<3 {
                    let cut = min(requested, layers[i][j])
                    requested -= cut
                    layers[i][j] -= cut
                    volumes.append(cut)
                }
                let after = layers[i].reduce(0,+)
                #expect([step.sediment,step.soil,step.bedrock] == volumes)
                #expect(step.before == before && step.after == after)
                #expect(step.drained == (before > after ? depths[i] : 0))
                if before > after { depths[i] = 0 }
                let crossings = (0..<100/edge).count { y in
                    let centre = (2 * y + 1) * edge
                    return 2 * after < centre && centre <= 2 * before
                }
                #expect(step.removedVoxels == crossings * (100 / edge) * (100 / edge))
            }
            #expect(throws: StudioError.self) { try state.record(TerrainDig(x: 1, z: 1, depthCM: 1)) }
            #expect(state.totals.groundL == 23_000)
            #expect(state.totals.drainedL == (300 - 12) * 70)
        }
    }
}
