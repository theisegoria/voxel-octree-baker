import Foundation
import Testing
import simd
@testable import StudioKit

@Suite struct IrradianceTests {
    // A tiny NLGT field with constant, spatial or normal-sensitive RGB.
    private func field(_ layers: Int = 2, origin: Float = -1, extent: Float = 3, directional: Bool = false,
                       waveOriginX: Float? = nil) -> Data {
        let grid = 8 * (125 + 27 + 8), count = 2336 + 99 * layers
        let words: [UInt32] = [0x54474c4e, layers <= 8 ? 1 : 2, 4, UInt32(layers),
                               (waveOriginX ?? origin).bitPattern,origin.bitPattern,origin.bitPattern,extent.bitPattern,
                               UInt32(grid),UInt32(count),0,0,0,0,0,0]
        var data = words.withUnsafeBytes { Data($0) }
        data.append(Data(repeating: 128, count: grid))
        var weights = [Float](repeating: 0, count: count)
        if waveOriginX != nil {
            // R = exp(1 + 0.5 sin(2πx)) - 1 in normalised field coordinates.
            weights[33] = 0.5
            weights[39] = 1
            weights[1280] = 1
            weights[2336] = 1
        } else if directional {
            // x0 = nx + 1, x1 = ny + 1, x2 = nz + 1.
            for i in 0..<3 {
                weights[40 * i + 25 + i] = 1
                weights[40 * i + 39] = 1
                weights[1280 + 33 * i + i] = 1
                weights[2336 + 33 * i + i] = 1
            }
        } else {
            for i in 0..<layers {
                weights[2336 + i * 99 + (i % 3) * 33 + 32] = log1pf(Float(i + 1))
            }
        }
        weights.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    private func fixture(_ cm: Double = 10) -> Project {
        var p = Project()
        p["cell"] = cm
        p.inputName = "Sheet.obj"
        p.input = Data("v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n".utf8)
        return p
    }

    private func sample(_ result: VoxelIrradiance, _ index: Int) -> (V3, UInt32) {
        result.bytes.withUnsafeBytes { b in
            func word(_ i: Int) -> UInt32 { b.loadUnaligned(fromByteOffset: 64 + 16 * index + i * 4, as: UInt32.self) }
            return (V3(Float(bitPattern:word(0)),Float(bitPattern:word(1)),Float(bitPattern:word(2))),word(3))
        }
    }

    @Test func regularAndPartitionedBakesPreservePhysicalLeafOrder() throws {
        var p = fixture(1)
        let field = try VoxelLightField(data: field())
        let light = try VoxelIrradiance(project: p, field: field, gains: [2,0.25])
        #expect(light.tree.chunks > 1)
        #expect(light.report.leaves == light.report.sampled)
        #expect(light.bytes.count == 64 + 16 * light.tree.leaves)
        let reference = try Engine.baked(p)
        #expect(light.report.treeCRC32 == EditLog.checksum(reference.bytes))
        var seen = Set<Int>()
        light.tree.visitLeaves { key, index in
            #expect(light.tree.attribute(key) == light.tree.attributeStart + index * 8)
            seen.insert(index)
            let (color,valid) = sample(light,index)
            #expect(valid == 1 && simd_distance(color,V3(2,0.5,0)) < 0.00001)
        }
        #expect(seen.count == light.tree.leaves)
        p.partitioned = true
        let split = try VoxelIrradiance(project: p, field: field, gains: [2,0.25])
        #expect(light.tree.bytes == split.tree.bytes)
        #expect(light.bytes == split.bytes)
        #expect(light.report == split.report)
    }

    @Test func blackIsDistinctFromUncoveredAndDoesNotClampPositions() throws {
        let field = try VoxelLightField(data: field(origin: 0, extent: 0.5))
        let light = try VoxelIrradiance(project: fixture(), field: field, gains: [0,0])
        #expect(light.report.outside > 0 && light.report.sampled > 0)
        #expect(light.report.peak == 0 && light.report.meanRGB == [0,0,0])
        light.tree.visitLeaves { key, index in
            let xyz = Grid.position(key)
            let covered = xyz.x <= 5 && xyz.y <= 5
            let (color,valid) = sample(light,index)
            #expect(color == .zero)
            #expect(valid == (covered ? 1 : 0))
        }
    }

    @Test func streamedTreePairsLightingWithItsFlattenedSnapshot() throws {
        let field = try VoxelLightField(data: field())
        let project = fixture(1)
        let stream = try Engine.streamed(project)
        var snapshot = Project()
        snapshot.input = stream.bytes
        snapshot.inputName = "Input.svo"
        let light = try VoxelIrradiance(project: snapshot, field: field)
        #expect(light.tree.bytes == stream.flattened)
        #expect(light.report.treeCRC32 == EditLog.checksum(stream.flattened))
        #expect(light.report.sampled == light.tree.leaves)
    }

    @Test func normalsUseBothHemispheresAndAllThirtyTwoLayers() throws {
        for n in [V3(0,0,1), V3(0,0,-1), V3(0,1,0), simd_normalize(V3(-0.5,0.7,-0.3))] {
            let material = Surface(color: .zero, normal: n).bytes
            #expect(simd_distance(VoxelLightField.normal(material[4],material[5]),n) < 0.02)
        }
        let source = try VoxelLightField(data: field(1, directional: true))
        let normals = try VoxelIrradiance(project: fixture(), field: source)
        #expect(normals.report.meanRGB[2] > 6.35)
        #expect(normals.report.meanRGB[0] < 1.76)
        let many = try VoxelLightField(data: field(32))
        var gains = [Float](repeating: 0, count: 32)
        gains[31] = 3
        let full = try VoxelIrradiance(project: fixture(), field: many, gains: gains)
        #expect(full.report.fieldVersion == 2)
        #expect(simd_distance(sample(full,0).0,V3(0,96,0)) < 0.0001)
    }

    @Test func openFieldKeepsAValidatedSnapshotAfterTheFileChanges() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let original = field(2)
        try original.write(to: url)
        let loaded = try VoxelLightField(contentsOf: url)
        // Simulate a later retrain at the same path while this sheet stays open.
        try field(32).write(to: url)
        #expect(loaded.layers == 2 && loaded.data == original)
        let first = try VoxelIrradiance(project: fixture(), field: loaded)
        try FileManager.default.removeItem(at: url)
        let second = try VoxelIrradiance(project: fixture(), field: loaded)
        #expect(first.bytes == second.bytes)
        let prefixed = Data([0]) + original
        #expect(try VoxelLightField(data: prefixed.dropFirst()).data == original)
    }

    @Test func previewDistinguishesUncoveredCellsFromBlackAndPreservesLinearData() throws {
        let field = try VoxelLightField(data: field(origin: 0, extent: 0.5))
        let light = try VoxelIrradiance(project: fixture(), field: field, gains: [0,0])
        let pixels = try light.preview(width: 128)
        #expect(pixels.count == 128 * 128 * 4)
        var includesBlack = false, includesStripe = false
        for i in stride(from: 0, to: pixels.count, by: 4) {
            if pixels[i] == 0 { includesBlack = true }
            if pixels[i] == 232 || pixels[i] == 77 { includesStripe = true }
            if pixels[i+3] != 255 { Issue.record("Transparent preview cell"); break }
        }
        #expect(includesBlack && includesStripe)
        #expect(try pixels == light.preview(width: 128))
        #expect(throws: StudioError.self) { try light.preview(width: 0) }
        #expect(throws: StudioError.self) { try light.preview(width: 1025) }
        #expect(light.report.samplesCRC32 == EditLog.checksum(light.bytes.dropFirst(64)))
    }

    @Test func malformedOrDisjointInputsFailBeforeWriting() throws {
        let valid = field()
        var damaged = valid
        damaged.replaceSubrange((valid.count - 4)..<valid.count, with: [0,0,0xc0,0x7f])
        for bad in [Data(), valid.prefix(63), valid.dropLast(), damaged, valid + Data([0])] {
            #expect(throws: StudioError.self) { try VoxelLightField(data: bad) }
        }
        let source = try VoxelLightField(data: valid)
        let far = try VoxelLightField(data: field(origin: 10))
        #expect(throws: StudioError.self) { try VoxelIrradiance(project: fixture(), field: far) }
        for gains: [Float] in [[],[1],[0,4],[-1,1],[.nan,0],[.infinity,0]] {
            #expect(throws: StudioError.self) { try VoxelIrradiance(project: fixture(), field: source, gains: gains) }
        }
    }

    @Test func commandPublishesExactPairsAndProtectsExistingDestinations() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let base = root.appendingPathComponent("Input.svoproject")
        let light = root.appendingPathComponent("Room.nlight")
        let output = root.appendingPathComponent("Export")
        let other = root.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try fixture().encoded().write(to: base)
        try field().write(to: light)
        let args = ["irradiance",base.path,"--field",light.path,"--gains","1,0","--json","--out",output.path]
        let report = try Engine.run(args)
        let bytes = try Data(contentsOf: output.appendingPathComponent("Lighting.json"))
        #expect(report == String(decoding: bytes, as: UTF8.self))
        let file = output.appendingPathComponent("Scene.svo")
        let original = try Data(contentsOf: file)
        #expect(throws: StudioError.self) { try Engine.run(args) }
        #expect(try Data(contentsOf: file) == original)
        #expect(try Engine.run(["irradiance",file.path,"--field",light.path,"--out",other.path,"--json","--gains","1,0"]) == report)
        let a = try Data(contentsOf: output.appendingPathComponent("Scene.svolight"))
        let b = try Data(contentsOf: other.appendingPathComponent("Scene.svolight"))
        #expect(a == b)
        let rejected = root.appendingPathComponent("Rejected")
        for flags in [["--gains","1,"],["--field",light.path],["--json","--json"],["--unrecognised"]] {
            let bad = ["irradiance",base.path,"--field",light.path,"--out",rejected.path] + flags
            #expect(throws: StudioError.self) { try Engine.run(bad) }
            #expect(!FileManager.default.fileExists(atPath: rejected.path))
        }

        var history = try HistoryTimeline(data: Data(contentsOf: base), tool: Studio.cli)
        history.enable()
        var document = try #require(JSONSerialization.jsonObject(with: history.encoded()) as? [String: Any])
        document["name"] = "Conflicting scene"
        try JSONSerialization.data(withJSONObject: document).write(to: base)
        #expect(throws: HistoryError.self) {
            try Engine.run(["irradiance",base.path,"--field",light.path,"--out",rejected.path])
        }
        #expect(!FileManager.default.fileExists(atPath: rejected.path))
    }
}

extension IrradianceTests {
    private func distantPanels() -> Project {
        var p = Project()
        p["cell"] = 1
        p["scale"] = 0.7
        p.inputName = "Panels.obj"
        p.input = Data("""
        v 500000 0 0
        v 500000 1 0
        v 500000 0 1
        v 500001 0 0
        v 500001 1 0
        v 500001 0 1
        f 1 2 3
        f 4 5 6
        """.utf8)
        return p
    }

    private func wave(_ x: Float) -> Float { expm1f(1 + 0.5 * sinf(2 * .pi * x)) }

    @Test func distantLightingChecksBothFieldFacesBeforeRoundingWorldPositions() throws {
        let p = distantPanels()
        // The first centre is 6.25 mm below 350000 and the second is
        // 5 mm above the upper face of the second field. Float world
        // addition previously rounded both back inside.
        let faces: [(Float,Float,Int)] = [(350000,1,72), (Float(350000).nextDown,0.72,2)]
        for (origin,extent,visible) in faces {
            let model = try VoxelLightField(data: field(1,origin:0,extent:extent,waveOriginX:origin))
            let lit = try VoxelIrradiance(project:p,field:model)
            #expect(lit.report.sampled == lit.report.outside && lit.report.sampled > 0)
            var wrong = 0
            lit.tree.visitLeaves { key,index in
                let x = Grid.position(key).x
                let (rgb,flag) = sample(lit,index)
                if x == visible {
                    let local = (Double(lit.tree.origin.x) - Double(origin)) + (Double(x) + 0.5) * Double(lit.tree.cell)
                    let expected = wave(Float(local / Double(extent)))
                    if flag != 1 || abs(rgb.x - expected) > 0.00001 || rgb.y != 0 || rgb.z != 0 { wrong += 1 }
                } else if flag != 0 || rgb != .zero { wrong += 1 }
            }
            #expect(wrong == 0)
        }
    }

    @Test func distantReferenceUsesOriginalRowsAndHalfOpenCells() throws {
        var p = distantPanels()
        let model = try VoxelLightField(data: field(1,origin:0,extent:1,waveOriginX:Float(350000).nextDown))
        let lit = try VoxelIrradiance(project:p,field:model)
        #expect(lit.tree.origin.x == model.origin.x && lit.report.sampled == lit.tree.leaves)
        // Both panels can round into empty neighbours through Float world
        // coordinates. The upper boundary of slab 2 must land in slab 3.
        func row(_ x: Float) -> [Float] { [x,0.1,0.1, 1,0,0, wave(x),0,0] }
        var records = Array(repeating: row(0.025),count:25)
        records[10] = row(0.725)
        let boundary = 3 * lit.tree.cell
        records[17] = row(boundary.nextDown)
        records[24] = row(boundary)
        let checked = try lit.comparing(samples:rows(records))
        let report = try #require(checked.report.comparison)
        #expect(report.heldOut == 4 && report.matched == 3 && report.emptyCells == 1 && report.outsideField == 0)
        #expect(report.field.peakRGBDistance < 0.00001)
        #expect(report.voxel.peakRGBDistance > 0.03 && report.voxel.peakRGBDistance < 0.06)
        #expect(abs(report.meanCentreDistanceMetres - 0.005 / 3) < 0.000001)
        p.partitioned = true
        let split = try VoxelIrradiance(project:p,field:model).comparing(samples:rows(records))
        #expect(split.bytes == lit.bytes && split.report == checked.report)
    }

    private func rows(_ records: [[Float]]) -> Data {
        records.flatMap { $0 }.withUnsafeBytes { Data($0) }
    }

    private func receiver(x: Float = 0.2, y: Float = 0.2, r: Float = 1) -> [Float] {
        [(x + 1)/3, (y + 1)/3, 1/3, 0,0,1, r,0,0, 0,2,0]
    }

    @Test func referenceChecksOriginalHoldoutIndicesAndUsesBothGains() throws {
        let source = try VoxelLightField(data: field())
        let lit = try VoxelIrradiance(project: fixture(), field: source, gains: [2,0.5])
        var data = Array(repeating: receiver(r: 100), count: 25)
        data[3] = receiver()
        data[10] = receiver(r: 0)
        data[17] = receiver(x: 0.9, y: 0.9)
        data[24] = receiver(x: -0.4)
        let reference = rows(data)
        let measured = try lit.comparing(samples: reference)
        let check = try #require(measured.report.comparison)
        #expect(check.rows == 25 && check.heldOut == 4 && check.matched == 2)
        #expect(check.emptyCells == 2 && check.outsideField == 0)
        #expect(check.referenceCRC32 == EditLog.checksum(reference))
        #expect(check.field == check.voxel)
        #expect(abs(try #require(check.voxel.relativeMSE) - 2.0/3) < 0.00001)
        #expect(abs(check.voxel.rmsRGBDistance - sqrt(2.0)) < 0.00001)
        #expect(abs(check.voxel.peakRGBDistance - 2) < 0.00001)
        #expect(check.meanCentreDistanceMetres < 0.000001 && check.normalDisagreements == 0)
        #expect(lit.report.comparison == nil)
        #expect(lit.bytes == measured.bytes && lit.tree.bytes == measured.tree.bytes)
    }

    @Test func referenceSeparatesCoverageFromBlackAndRejectsBadInput() throws {
        let source = try VoxelLightField(data: field(origin: 0, extent: 0.46))
        let lit = try VoxelIrradiance(project: fixture(), field: source, gains: [0,0])
        let row: [Float] = [0.5,0.5,0, 0,0,1, 1,2,3, 4,5,6]
        var records = Array(repeating: row, count: 11)
        records[10][0] = 1 // x = 0.46 falls into the cell centred at 0.5, outside the field.
        let measured = try lit.comparing(samples: rows(records))
        let check = try #require(measured.report.comparison)
        #expect(check.matched == 1 && check.outsideField == 1 && check.emptyCells == 0)
        #expect(check.voxel.relativeMSE == nil && check.voxel.rmsRGBDistance == 0)
        let valid = rows(records)
        for bad in [Data(),valid.prefix(144),valid.dropLast(),valid + Data([0])] {
            #expect(throws: StudioError.self) { try lit.comparing(samples: bad) }
        }
        for (i,value) in [(0,Float.nan),(1,1.01),(2,-0.1),(5,0),(6,-1),(9,Float.infinity)] {
            var invalid = records
            invalid[0][i] = value // Validate training rows too.
            #expect(throws: StudioError.self) { try lit.comparing(samples: rows(invalid)) }
        }
        records[3][0] = 1
        #expect(throws: StudioError.self) { try lit.comparing(samples: rows(records)) }
    }

    @Test func directReferenceUsesTheOriginalNormalWhileVoxelsUseTheExport() throws {
        let light = try VoxelLightField(data: field(1, directional: true))
        let lit = try VoxelIrradiance(project: fixture(), field: light)
        let row: [Float] = [0.4,0.4,1/3, 0,0,-1, expm1f(1),expm1f(1),0]
        let measured = try lit.comparing(samples: rows(Array(repeating: row, count: 4)))
        let check = try #require(measured.report.comparison)
        #expect(check.normalDisagreements == 1)
        #expect(check.field.peakRGBDistance < 0.00001)
        #expect(check.voxel.peakRGBDistance > 6)
    }

    @Test func referenceCLIExportsOnlyAggregatesAndFailsAtomically() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let project = folder.appendingPathComponent("Sheet.svoproject")
        let model = folder.appendingPathComponent("Sheet.nlight")
        let reference = folder.appendingPathComponent("Private.f32")
        let out = folder.appendingPathComponent("Result")
        try fixture().encoded().write(to: project)
        try field().write(to: model)
        let args = ["irradiance",project.path,"--field",model.path,"--reference",reference.path,"--json","--out",out.path]
        try Data([0]).write(to: reference)
        #expect(throws: StudioError.self) { try Engine.run(args) }
        #expect(!FileManager.default.fileExists(atPath: out.path))
        try rows(Array(repeating: receiver(), count: 4)).write(to: reference)
        #expect(throws: StudioError.self) { try Engine.run(args + ["--reference",reference.path]) }
        let text = try Engine.run(args)
        let report = try JSONDecoder().decode(VoxelIrradiance.Report.self, from: Data(text.utf8))
        #expect(report.comparison?.matched == 1)
        #expect(!text.contains("Private.f32") && !text.contains(folder.path))
        #expect(try Data(contentsOf: out.appendingPathComponent("Lighting.json")) == Data(text.utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).sorted() == ["Lighting.json","Scene.svo","Scene.svolight"])
    }
}
