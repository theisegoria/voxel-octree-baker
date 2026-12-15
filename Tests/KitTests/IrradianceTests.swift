import Foundation
import Testing
import simd
@testable import StudioKit

@Suite struct IrradianceTests {
    // A tiny, analytically checkable NLGT field with constant or normal-sensitive RGB.
    private func field(_ layers: Int = 2, origin: Float = -1, extent: Float = 3, directional: Bool = false) -> Data {
        let grid = 8 * (125 + 27 + 8), count = 2336 + 99 * layers
        let words: [UInt32] = [0x54474c4e, layers <= 8 ? 1 : 2, 4, UInt32(layers),
                               origin.bitPattern,origin.bitPattern,origin.bitPattern,extent.bitPattern,
                               UInt32(grid),UInt32(count),0,0,0,0,0,0]
        var data = words.withUnsafeBytes { Data($0) }
        data.append(Data(repeating: 128, count: grid))
        var weights = [Float](repeating: 0, count: count)
        if directional {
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
    }
}
