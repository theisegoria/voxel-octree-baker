@testable import CompanionFormat
import Foundation
import ScanCore
import ScanFixtures
import Testing
import simd
@testable import StudioKit

/// The synthetic room prepared once for every test.
enum Fixture {
    static let room = SyntheticRoom.build()
    static let world = room.worldMesh()
    static let prepared = Result { try VoxelScan.prepare(world.mesh, views: room.views) }
    static let app = VoxelScan.Manifest.App(name: "Voxel Scan", version: "1.0", build: "1")
    static let device = VoxelScan.Manifest.Device(model: "Test", systemVersion: "27.0", capabilities: ["lidar", "mesh"])
    static let captureId = UUID(uuid: (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16))
    static let createdAt = Date(timeIntervalSince1970: 1_800_000_000)

    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voxelscan-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    static func write(_ scan: VoxelScan.Prepared, to url: URL) throws -> VoxelScan.Manifest {
        try VoxelScan.write(scan, preview: Data([1, 2, 3]), captureId: captureId, createdAt: createdAt, app: app, device: device, to: url)
    }

    static func byte(_ linear: Float) -> Int { Int((Double(linear) * 255).rounded()) }
}

@Suite struct RoomScanTests {
    @Test(arguments: [false, true])
    func overlappingAnchorsRemainSurfaces(reversed: Bool) throws {
        // Two separate patches A and B appear in both anchors. The palette
        // groups by colour, so the matching faces arrive as A, B, A, B.
        let points: [SIMD3<Float>] = [.zero, [0.5, 0, 0], [0, 0.5, 0], [1, 0, 0], [1.5, 0, 0], [1, 0.5, 0]]
        var anchors = MeshAnchorStore()
        anchors.update(.init(id: Fixture.captureId, transform: matrix_identity_float4x4, vertices: points,
                             faces: [0, 1, 2, 3, 4, 5], classifications: [1, 1]))
        var shifted = matrix_identity_float4x4
        shifted.columns.3.x = 1
        anchors.update(.init(id: UUID(), transform: shifted, vertices: points.map { $0 - SIMD3(1, 0, 0) },
                             faces: reversed ? [2, 1, 0, 5, 4, 3] : [1, 2, 0, 3, 4, 5], classifications: [4, 4]))
        let joined = anchors.worldMesh()
        let mesh = ScanMesh(positions: joined.positions, indices: joined.indices, classes: joined.classes)
        let room = try VoxelScan.prepare(mesh, views: [])
        #expect(!room.studio.closed && room.mesh.triangleCount == 4)
        let blue = SIMD3<UInt8>(15, 25, 240), red = SIMD3<UInt8>(230, 45, 35)
        var scan = try VoxelScan.prepare(mesh, colours: mesh.classes.map { $0 == 4 ? blue : red })
        #expect(!scan.studio.closed && scan.studio.triangleCount == 4)
        #expect(scan.classes == Data([4, 4, 1, 1]))
        let faces = try GLTF.read(scan.gltf)
        try #require(faces.count == 4)
        for (i, face) in faces.enumerated() {
            let colour = i < 2 ? blue : red
            for c in 0..<3 { #expect(Fixture.byte(face.color[c]) == Int(colour[c])) }
            let normal = simd_cross(face.b - face.a, face.c - face.a)
            #expect((normal.z < 0) == (i < 2 && reversed))
        }

        let root = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for legacy in [false, true] {
            // A v1 scan saved before duplicate detection can record closed=true.
            scan.studio.closed = legacy
            let stem = legacy ? "Legacy" : "New"
            let bundle = root.appendingPathComponent(stem + ".voxelscan")
            let out = root.appendingPathComponent(stem + ".svoproject")
            let manifest = try Fixture.write(scan, to: bundle)
            let capture = try VoxelScan.read(bundle)
            #expect(capture.manifest == manifest && capture.scene == scan.gltf && capture.classes == scan.classes)
            for split in [false, true] {
                for parity in [false, true] {
                    do {
                        try Engine.importScan(bundle, to: out, solid: true, partitioned: split, shellParity: parity)
                        Issue.record("A duplicate sheet was accepted as a solid.")
                    } catch let error as StudioError {
                        #expect(error.message.contains(legacy ? "Coincident faces" : "This scan has open edges"))
                        #expect(error.message.contains("surface"))
                    }
                    #expect(!FileManager.default.fileExists(atPath: out.path))
                }
            }
            try Engine.importScan(bundle, to: out)
            let project = try Project.read(Data(contentsOf: out))
            #expect(project.input == scan.gltf && project.solid != true)
            #expect(try Engine.baked(project).leaves > 0)
        }
    }

    @Test func interleavedClosedShellsKeepSharedEdges() throws {
        let first: [SIMD3<Float>] = [.zero, [1, 0, 0], [0, 1, 0], [0, 0, 1]]
        var mesh = ScanMesh(positions: first + first.map { $0 + SIMD3(2, 0, 0) })
        let sides: [[UInt32]] = [[0, 2, 1], [0, 1, 3], [0, 3, 2], [1, 2, 3]]
        for side in sides {
            mesh.indices += side
            mesh.indices += side.map { $0 + 4 }
        }
        let scan = try VoxelScan.prepare(mesh, colours: .init(repeating: SIMD3(30, 60, 90), count: 8))
        #expect(scan.studio.closed)
        let faces = try GLTF.read(scan.gltf)
        #expect(try Solid.roots(faces) == [0, 1, 0, 1, 0, 1, 0, 1])
    }

    @Test func roomImportsAtTwoCentimetresWithNoMissedTriangleSamples() throws {
        let root = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at:root) }
        let bundle = root.appendingPathComponent("Room.voxelscan")
        let out = root.appendingPathComponent("Room.svoproject")
        let scan = try Fixture.prepared.get()
        try Fixture.write(scan,to:bundle)
        #expect(throws:StudioError.self) { try Engine.importScan(bundle,to:out,solid:true) }
        _ = try Engine.run(["import-scan",bundle.path,"--out",out.path])
        let project = try Project.read(Data(contentsOf:out))
        #expect(project.input == scan.gltf && project["cell"] == 2)
        let bake = root.appendingPathComponent("Room.svo")
        _ = try Engine.run(["bake",out.path,"--out",bake.path])
        let tree = try Octree(data:Data(contentsOf:bake))
        let result = try Engine.run(["compare",out.path,"--width","128","--json"])
        let metrics = try #require(JSONSerialization.jsonObject(with:Data(result.utf8)) as? [String:Any])
        let matches = try #require(metrics["matched_hits"] as? Int)
        let misses = try #require(metrics["missed_triangle_hits"] as? Int)
        #expect(matches > 0 && misses == 0)
        print("Imported synthetic room at 2 cm. Cells \(tree.leaves), bytes \(tree.bytes.count), matched \(matches), missed \(misses).")
    }
    @Test func everyTriangleGetsItsKnownColour() throws {
        let scan = try Fixture.prepared.get()
        #expect(scan.unseen == 0)
        #expect(scan.studio.triangleCount == Fixture.world.mesh.triangleCount)
        #expect(scan.studio.paletteSize == SyntheticRoom.colours.count)
        #expect(Set(scan.palette) == Set(SyntheticRoom.colours))
        #expect(scan.studio.colorErrorMean == 0 && scan.studio.colorError95 == 0)
        let matrix = simd_float4x4((0..<4).map { c in SIMD4<Float>((0..<4).map { Float(scan.studio.worldFromScene[c * 4 + $0]) }) })
        var worst = 0
        for triangle in 0..<scan.mesh.triangleCount {
            let world = matrix * SIMD4(scan.mesh.centroid(triangle), 1)
            let known = try #require(SyntheticRoom.colour(at: SIMD3(world.x, world.y, world.z)))
            let got = scan.palette[scan.assignment[triangle]]
            for channel in 0..<3 { worst = max(worst, abs(Int(got[channel]) - Int(known[channel]))) }
        }
        #expect(worst <= 1)
    }

    @Test func theColoursAlsoMatchTheGeneratorsOwnRecord() throws {
        // The same check against the colour the generator recorded per face, with no geometry involved.
        let sampled = TriangleColour.sample(Fixture.world.mesh, views: Fixture.room.views)
        #expect(sampled.unseen == 0)
        #expect(sampled.colours.count == Fixture.world.colours.count)
        var wrong = 0
        for (got, known) in zip(sampled.colours, Fixture.world.colours) where got != known { wrong += 1 }
        #expect(wrong == 0)
    }

    @Test func theStudioBlockDescribesTheRoom() throws {
        let studio = try Fixture.prepared.get().studio
        #expect(studio.mode == .room && studio.decimatedFrom == nil && !studio.closed && studio.droppedClasses.isEmpty)
        // 4 by 2.5 by 3 m with 1 cm of noise, standing on Y = 0 and centred in X and Z.
        for (axis, size) in [(0, 4.0), (1, 2.5), (2, 3.0)] {
            #expect(abs(studio.boundsM.max[axis] - studio.boundsM.min[axis] - size) <= 0.021)
        }
        #expect(studio.boundsM.min[1] == 0)
        #expect(abs(studio.boundsM.min[0] + studio.boundsM.max[0]) < 1e-5 && abs(studio.boundsM.min[2] + studio.boundsM.max[2]) < 1e-5)
        #expect(studio.suggestedCellCm == 2)
        #expect(studio.worldFromScene.count == 16 && studio.worldFromScene[15] == 1)
        #expect(abs(studio.worldFromScene[12] - 2) < 0.011 && abs(studio.worldFromScene[13]) < 0.011 && abs(studio.worldFromScene[14] - 1.5) < 0.011)
    }

    @Test func droppingAClassRemovesItsTrianglesAndRecordsIt() throws {
        let ceiling = SyntheticRoom.Class.ceiling.rawValue
        let scan = try VoxelScan.prepare(Fixture.world.mesh, views: Fixture.room.views, options: .init(droppedClasses: [ceiling]))
        let kept = Fixture.world.mesh.classes.filter { $0 != ceiling }.count
        #expect(scan.studio.triangleCount == kept && kept < Fixture.world.mesh.triangleCount)
        #expect(scan.studio.droppedClasses == [Int(ceiling)])
        #expect(scan.classes?.contains(ceiling) == false)
        #expect(scan.studio.paletteSize == SyntheticRoom.colours.count - 1)
    }

    @Test func studioKitReadsTheSceneWithTheSameTrianglesAndColours() throws {
        let scan = try Fixture.prepared.get()
        let triangles = try GLTF.read(scan.gltf)
        #expect(triangles.count == scan.studio.triangleCount)
        var worstColour = 0, positionsDiffer = 0
        for (index, triangle) in triangles.enumerated() {
            let palette = scan.palette[scan.assignment[index]]
            for channel in 0..<3 { worstColour = max(worstColour, abs(Fixture.byte(triangle.color[channel]) - Int(palette[channel]))) }
            let corners = scan.mesh.corners(index)
            if triangle.a != corners.0 || triangle.b != corners.1 || triangle.c != corners.2 { positionsDiffer += 1 }
        }
        #expect(worstColour <= 1)
        #expect(positionsDiffer == 0)
        #expect(try PaletteGLTF.summary(of: scan.gltf) == (scan.studio.triangleCount, scan.studio.paletteSize))
        // One class per triangle, in the order the reader returns them.
        #expect(scan.classes?.count == triangles.count)
        #expect(scan.classes.map(Array.init) == scan.mesh.classes)
    }

    @Test func theSameInputWritesTheSameBytes() throws {
        let first = try Fixture.prepared.get()
        let second = try VoxelScan.prepare(SyntheticRoom.build().worldMesh().mesh, views: SyntheticRoom.build().views)
        #expect(first.gltf == second.gltf)
        #expect(first == second)
        let folder = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = folder.appendingPathComponent("a.voxelscan"), b = folder.appendingPathComponent("b.voxelscan")
        try Fixture.write(first, to: a)
        try Fixture.write(second, to: b)
        for name in ["manifest.json", VoxelScan.scenePath, VoxelScan.classesPath, VoxelScan.previewPath] {
            #expect(try Data(contentsOf: a.appendingPathComponent(name)) == Data(contentsOf: b.appendingPathComponent(name)))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: a.path).sorted() == ["classes.u8", "manifest.json", "preview.heic", "scene.gltf"])
    }
}

@Suite struct ScanFaceColourTests {
    @Test func exactPaletteStillWritesTheOriginalBlockScene() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Examples/Block.voxelscan").standardizedFileURL
        let original = try VoxelScan.read(url)
        let sides: [SIMD3<UInt8>] = [[120, 71, 25], [240, 156, 42], [33, 44, 83],
                                    [211, 233, 246], [29, 126, 155], [44, 182, 189]]
        let scan = try VoxelScan.prepare(PaletteAndGeometryTests.cube(), colours: sides.flatMap { [$0, $0] },
                                        options: .init(mode: .object))
        #expect(scan.faceColours == nil)
        #expect(scan.gltf == original.scene && scan.studio == original.manifest.studio)
        let restored = try PaletteGLTF.restore(original.scene, classes: original.classes, studio: original.manifest.studio)
        #expect(restored == scan)
        for face in scan.assignment.indices {
            #expect(scan.colour(at: face) == scan.palette[scan.assignment[face]])
        }
    }

    @Test func roomSamplesFollowClassFilteringAndPaletteGrouping() throws {
        let ceiling = SyntheticRoom.Class.ceiling.rawValue
        let world = Fixture.world
        let scan = try VoxelScan.prepare(world.mesh, views: Fixture.room.views,
                                        options: .init(paletteLimit: 2, droppedClasses: [ceiling]))
        let kept = world.mesh.classes.indices.filter { world.mesh.classes[$0] != ceiling }
        let palette = ScanPalette.quantize(kept.map { world.colours[$0] }, limit: 2)
        let order = palette.colours.indices.flatMap { entry in
            kept.indices.filter { palette.assignment[$0] == entry }.map { kept[$0] }
        }
        #expect(order != kept && scan.palette == palette.colours)
        #expect(scan.studio.colorErrorMean == palette.errorMean && scan.studio.colorError95 == palette.error95)
        #expect(scan.studio.colorErrorMean > 0)
        #expect(scan.faceColours == order.map { world.colours[$0] })
        #expect(scan.classes == Data(order.map { world.mesh.classes[$0] }))
        let restored = try PaletteGLTF.restore(scan.gltf, classes: scan.classes, studio: scan.studio)
        #expect(restored.mesh == scan.mesh && restored.studio == scan.studio)
        #expect(restored.palette == scan.palette && restored.assignment == scan.assignment)
        #expect(restored.faceColours == scan.faceColours && restored.classes == scan.classes)
    }

    @Test func savedPaletteRoundTripsEveryChannelAndMaterial() throws {
        let mesh = DecimationTests.sheet(side: 16).mesh
        let colours: [SIMD3<UInt8>] = (0..<256).map { i in
            let c = UInt8(i)
            return [c, 255-c, c &* 17]
        }
        let original = try VoxelScan.prepare(mesh, colours: colours + colours, options: .init(paletteLimit: 256))
        try #require(original.palette.count == 256)
        let restored = try PaletteGLTF.restore(original.gltf, classes: original.classes, studio: original.studio)
        #expect(restored == original)
    }

    @Test func savedGeometryRejectsInvalidOffsetsCoordinatesClassesAndBounds() throws {
        let scan = try VoxelScan.prepare(PaletteAndGeometryTests.cube(),
            colours: (0..<12).map { [UInt8($0), 50, 100] }, options: .init(paletteLimit: 1))
        let data = scan.gltf
        let begin = try #require(data.range(of: Data("base64,".utf8))).upperBound
        let end = data.endIndex - Data("\"}]}\n".utf8).count
        let bytes = try #require(Data(base64Encoded: data[begin..<end]))
        func replacing(_ offset: Int, with value: UInt32) -> Data {
            var copy = bytes
            withUnsafeBytes(of: value.littleEndian) { copy.replaceSubrange(offset..<(offset+4), with: $0) }
            return data[..<begin] + copy.base64EncodedData() + data[end...]
        }
        let json = String(decoding: data, as: UTF8.self)
        let stride = json.replacingOccurrences(of: "\"byteOffset\":0", with: "\"byteOffset\":4")
        let huge = json.replacingOccurrences(of: "\"count\":36,", with: "\"count\":9223372036854775807,")
        for damaged in [replacing(0, with: Float.nan.bitPattern),
                        replacing(scan.mesh.positions.count * 12, with: .max),
                        Data(stride.utf8), Data(huge.utf8), Data(data.dropLast())] {
            #expect(throws: CaptureError.self) {
                try PaletteGLTF.restore(damaged, classes: nil, studio: scan.studio)
            }
        }
        #expect(throws: CaptureError.self) { try PaletteGLTF.restore(data, classes: Data([1]), studio: scan.studio) }
        var wrong = scan.studio
        wrong.boundsM.max[1] += 1
        #expect(throws: CaptureError.self) { try PaletteGLTF.restore(data, classes: nil, studio: wrong) }
    }

    @Test func decimationRetainsTheOriginalSampleOfEachSurvivingFace() throws {
        var sheet = DecimationTests.sheet(side: 10)
        // Give each of the 200 faces its own marker, independent of its palette group.
        sheet.mesh.classes = sheet.assignment.indices.map { UInt8($0) }
        let colours = sheet.mesh.classes.map { id -> SIMD3<UInt8> in
            let hi = id / 10, lo = id % 10
            return sheet.assignment[Int(id)] == 0 ? [230, hi, lo] : [hi, lo, 230]
        }
        let options = VoxelScan.Options(mode: .area, paletteLimit: 2, triangleLimit: 160)
        let scan = try VoxelScan.prepare(sheet.mesh, colours: colours, options: options)
        #expect(scan.studio.decimatedFrom == 200 && scan.mesh.triangleCount <= 160)
        #expect(scan.studio.paletteSize == 2 && scan.assignment == scan.assignment.sorted())
        let expected = scan.mesh.classes.map { colours[Int($0)] }
        #expect(scan.faceColours == expected && scan.classes == Data(scan.mesh.classes))
        #expect(try VoxelScan.prepare(sheet.mesh, colours: colours, options: options) == scan)
    }

    @Test func aChangedSampleOnlyOnADiscardedFaceNeedsNoPayload() throws {
        var mesh = DecimationTests.sheet(side: 10).mesh
        mesh.classes = (0..<mesh.triangleCount).map { UInt8($0) }
        var colours = Array(repeating: SIMD3<UInt8>(repeating: 150), count: mesh.triangleCount)
        let options = VoxelScan.Options(paletteLimit: 1, triangleLimit: 160)
        let baseline = try VoxelScan.prepare(mesh, colours: colours, options: options)
        let removed = try #require(mesh.classes.first { !baseline.mesh.classes.contains($0) })
        colours[Int(removed)].x += 1
        let scan = try VoxelScan.prepare(mesh, colours: colours, options: options)
        #expect(scan.studio.colorErrorMean > 0 && scan.palette == baseline.palette)
        #expect(scan.faceColours == nil && scan.gltf == baseline.gltf)
    }

    @Test func moreThan256SamplesSurviveBundleAndMacImport() throws {
        let mesh = DecimationTests.sheet(side: 12).mesh
        let colours = (0..<mesh.triangleCount).map { SIMD3<UInt8>(UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8), 121) }
        let scan = try VoxelScan.prepare(mesh, colours: colours)
        let exact = try #require(scan.faceColours)
        #expect(scan.studio.paletteSize <= 256 && Set(exact).count == 288)
        let folder = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Samples.voxelscan")
        let manifest = try Fixture.write(scan, to: url)
        #expect(manifest.formatVersion == 1 && manifest.files.map(\.role) == ["scene", "classification", "image"])
        let capture = try VoxelScan.read(url)
        let faces = try GLTF.read(capture.scene)
        try #require(faces.count == exact.count)
        for i in faces.indices {
            #expect(scan.colour(at: i) == exact[i])
            for c in 0..<3 { #expect(Fixture.byte(faces[i].color[c]) == Int(exact[i][c])) }
        }
    }

    @Test func invalidFaceOrPaletteMetadataNeverIndexesOutsideTheScan() throws {
        let mesh = DecimationTests.sheet(side: 1).mesh
        var scan = try VoxelScan.prepare(mesh, colours: [[1, 2, 3], [254, 253, 252]], options: .init(paletteLimit: 1))
        #expect(scan.colour(at: -1) == nil && scan.colour(at: 2) == nil)
        #expect(scan.colour(at: 0) == SIMD3<UInt8>(1, 2, 3))
        scan.assignment[0] = 1
        #expect(scan.colour(at: 0) == nil)
        scan.assignment[0] = 0
        scan.faceColours?.removeLast()
        #expect(scan.colour(at: 0) == nil)
        scan.faceColours = nil
        scan.assignment.removeLast()
        #expect(scan.colour(at: 0) == nil)
    }
}

@Suite struct BundleValidationTests {
    @Test func oversizedNotesLeaveTheDestinationAvailableForAnExactLimitRetry() throws {
        let scan = try Fixture.prepared.get()
        let fm = FileManager.default, folder = try Fixture.folder()
        defer { try? fm.removeItem(at: folder) }
        func write(_ notes: String, to url: URL) throws {
            try VoxelScan.write(scan, preview: Data([1, 2, 3]), captureId: Fixture.captureId,
                                createdAt: Fixture.createdAt, app: Fixture.app, device: Fixture.device, notes: notes, to: url)
        }
        let seed = "東の部屋 / 椅子 🪑\n\"quoted\"\t\\shelf\u{001F}e\u{0301}"
        let control = folder.appendingPathComponent("Control.voxelscan")
        try write(seed, to: control)
        let original = try Data(contentsOf: control.appendingPathComponent(CaptureBundle.manifestName))
        let limit = 1 << 20
        let exact = seed + String(repeating: "x", count: limit - original.count)
        let target = folder.appendingPathComponent("Room.voxelscan")
        for tooLong in [exact + "x", String(repeating: "歩", count: 350_000),
                        String(repeating: "\u{001F}", count: limit / 6 + 1)] {
            #expect(throws: CaptureError("The capture manifest is too large.")) { try write(tooLong, to: target) }
            #expect(try fm.contentsOfDirectory(atPath: folder.path) == [control.lastPathComponent])
        }
        try write(exact, to: target)
        let published = try Data(contentsOf: target.appendingPathComponent(CaptureBundle.manifestName))
        #expect(published.count == limit)
        let saved = try VoxelScan.read(target)
        let notes = try #require(saved.manifest.notes)
        #expect(notes.utf8.elementsEqual(exact.utf8))
        #expect(saved.scene == scan.gltf && saved.classes == scan.classes)
        let out = folder.appendingPathComponent("Room.svoproject")
        try Engine.importScan(target, to: out)
        let project = try Project.read(Data(contentsOf: out))
        #expect(project.input == saved.scene)
        #expect(try Data(contentsOf: control.appendingPathComponent(CaptureBundle.manifestName)) == original)
    }

    @Test func bundleBudgetIncludesTheFinalManifestAndEveryPayload() throws {
        let folder = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("Budget.voxelscan")
        var manifest = try Fixture.write(Fixture.prepared.get(), to: target)
        let size = try Data(contentsOf: target.appendingPathComponent(CaptureBundle.manifestName)).count
        let payloads = try manifest.files.map { file in
            CapturePayload(path: file.path, role: file.role, data: try Data(contentsOf: target.appendingPathComponent(file.path)))
        }
        let total = size + payloads.reduce(0) { $0 + $1.data.count }
        manifest.files = []
        try VoxelScan.checkWriteSize(manifest, payloads: payloads, maximumBytes: total)
        #expect(throws: CaptureError("The capture is larger than 1 GiB.")) {
            try VoxelScan.checkWriteSize(manifest, payloads: payloads, maximumBytes: total - 1)
        }
    }

    @Test func aWrittenBundleReadsBack() throws {
        let scan = try Fixture.prepared.get()
        let folder = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("room.voxelscan")
        let manifest = try Fixture.write(scan, to: url)
        let capture = try VoxelScan.read(url)
        #expect(capture.manifest == manifest)
        #expect(capture.manifest.format == "io.github.theisegoria.voxelscan" && capture.manifest.formatVersion == 1)
        #expect(capture.manifest.files.map(\.role) == ["scene", "classification", "image"])
        #expect(capture.manifest.studio == scan.studio)
        #expect(capture.scene == scan.gltf && capture.classes == scan.classes)
        // A second write to the same place is refused, not merged.
        #expect(throws: CaptureError.self) { try Fixture.write(scan, to: url) }
    }

    @Test(arguments: [VoxelScan.scenePath, VoxelScan.classesPath, VoxelScan.previewPath])
    func aChangedByteFailsValidation(path: String) throws {
        let folder = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("room.voxelscan")
        try Fixture.write(try Fixture.prepared.get(), to: url)
        let file = url.appendingPathComponent(path)
        var bytes = try Data(contentsOf: file)
        bytes[bytes.count / 2] ^= 1
        try bytes.write(to: file)
        #expect(throws: CaptureError("\(path) does not match its SHA-256 in the manifest.")) { try VoxelScan.read(url) }
    }

    /// Rewrites the manifest of a fresh bundle and returns the error reading it gives.
    func message(afterEditing edit: (inout [String: Any]) -> Void, removing path: String? = nil) throws -> String {
        let folder = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("room.voxelscan")
        try Fixture.write(try Fixture.prepared.get(), to: url)
        let manifestURL = url.appendingPathComponent("manifest.json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        edit(&object)
        try JSONSerialization.data(withJSONObject: object).write(to: manifestURL)
        if let path { try FileManager.default.removeItem(at: url.appendingPathComponent(path)) }
        do {
            _ = try VoxelScan.read(url)
            return "read"
        } catch let error as CaptureError {
            return error.message
        }
    }

    @Test func aNewerVersionIsRefusedNamingBothVersions() throws {
        #expect(try message(afterEditing: { $0["formatVersion"] = 2 }) == "This capture uses format version 2. This build reads up to version 1.")
        #expect(try message(afterEditing: { $0["format"] = "io.github.theisegoria.groundscan" })
            == "This capture has format io.github.theisegoria.groundscan. Expected io.github.theisegoria.voxelscan.")
    }

    @Test func aManifestThatDisagreesWithItsFilesIsRefused() throws {
        func studio(_ edit: @escaping (inout [String: Any]) -> Void) -> (inout [String: Any]) -> Void {
            { object in
                var block = object["studio"] as? [String: Any] ?? [:]
                edit(&block)
                object["studio"] = block
            }
        }
        let scan = try Fixture.prepared.get().studio
        #expect(try message(afterEditing: studio { $0["triangleCount"] = 7 })
            == "The scan's manifest lists 7 triangles and \(scan.paletteSize) colours. Its scene has \(scan.triangleCount) and \(scan.paletteSize).")
        #expect(try message(afterEditing: studio { $0["suggestedCellCm"] = 3 }) == "The scan's manifest has a studio field outside its range.")
        #expect(try message(afterEditing: studio { $0["worldFromScene"] = [1, 0, 0] }) == "The scan's manifest has a studio field outside its range.")
        #expect(try message(afterEditing: studio { $0["mode"] = "planet" }) == "The capture manifest is missing required fields.")
        #expect(try message(afterEditing: { $0["files"] = ($0["files"] as? [[String: Any]])?.filter { $0["role"] as? String != "scene" } }) == "The scan has no scene.gltf.")
        #expect(try message(afterEditing: { _ in }, removing: VoxelScan.classesPath) == "The capture is missing classes.u8.")
        #expect(try message(afterEditing: { _ in }) == "read")
    }

    @Test func classesMustMatchTheTriangleCount() throws {
        var scan = try Fixture.prepared.get()
        scan.classes?.removeLast()
        let folder = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("room.voxelscan")
        try Fixture.write(scan, to: url)
        #expect(throws: CaptureError("The scan has \(scan.studio.triangleCount - 1) triangle classes for \(scan.studio.triangleCount) triangles.")) { try VoxelScan.read(url) }
    }

    @Test func unusableMeshesAreRefusedInWords() {
        let views = Fixture.room.views
        #expect(throws: CaptureError("The mesh has an incomplete triangle.")) {
            try VoxelScan.prepare(ScanMesh(positions: [SIMD3(0, 0, 0)], indices: [0, 0]), views: views)
        }
        #expect(throws: CaptureError("A triangle names a vertex the mesh does not have.")) {
            try VoxelScan.prepare(ScanMesh(positions: [SIMD3(0, 0, 0)], indices: [0, 1, 2]), views: views)
        }
        #expect(throws: CaptureError("The scan has no triangles to export.")) {
            try VoxelScan.prepare(ScanMesh(positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0)], indices: [0, 1, 1]), views: views)
        }
        #expect(throws: CaptureError("The scan does not have one colour per triangle.")) {
            try VoxelScan.prepare(ScanMesh(positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)], indices: [0, 1, 2]), colours: [])
        }
    }
}

@Suite struct PaletteAndGeometryTests {
    @Test func fewColoursAreKeptExactly() {
        let colours: [SIMD3<UInt8>] = [SIMD3(10, 20, 30), SIMD3(200, 0, 0), SIMD3(10, 20, 30), SIMD3(0, 0, 0), SIMD3(255, 255, 255)]
        let palette = ScanPalette.quantize(colours)
        #expect(palette.colours.count == 4 && palette.errorMean == 0 && palette.error95 == 0)
        #expect(zip(colours, palette.assignment).allSatisfy { palette.colours[$1] == $0 })
        #expect(ScanPalette.quantize(colours) == palette)
    }

    @Test func manyColoursAreReducedToTheLimit() {
        var colours = [SIMD3<UInt8>](), state: UInt32 = 7
        for _ in 0..<6_000 {
            state = state &* 1_664_525 &+ 1_013_904_223
            colours.append(SIMD3(UInt8(state >> 24), UInt8((state >> 16) & 255), UInt8((state >> 8) & 255)))
        }
        let palette = ScanPalette.quantize(colours)
        #expect(palette.colours.count == 256 && palette.assignment.count == colours.count)
        #expect(Set(palette.assignment).count == 256)
        #expect(palette.errorMean > 0 && palette.errorMean < 0.06 && palette.error95 >= palette.errorMean && palette.error95 < 0.12)
        #expect(ScanPalette.quantize(colours) == palette)
        let small = ScanPalette.quantize(colours, limit: 16)
        #expect(small.colours.count == 16 && small.errorMean > palette.errorMean)
        // Each colour sits with the nearest entry.
        for (index, colour) in colours.enumerated().prefix(300) {
            let lab = Oklab.from(colour)
            let nearest = palette.colours.map { simd_distance(Oklab.from($0), lab) }.min() ?? 0
            #expect(simd_distance(Oklab.from(palette.colours[palette.assignment[index]]), lab) <= nearest + 0.02)
        }
    }

    @Test func oklabRoundTripsEveryGreyAndPrimary() {
        for value in stride(from: 0, through: 255, by: 5) {
            let grey = SIMD3<UInt8>(repeating: UInt8(value))
            #expect(Oklab.srgb(Oklab.from(grey)) == grey)
        }
        for colour in [SIMD3<UInt8>(255, 0, 0), SIMD3(0, 255, 0), SIMD3(0, 0, 255), SIMD3(200, 60, 50), SIMD3(110, 70, 45)] {
            #expect(Oklab.srgb(Oklab.from(colour)) == colour)
        }
        #expect(abs(Oklab.from(SIMD3(255, 255, 255)).x - 1) < 1e-3)
    }

    static func cube() -> ScanMesh {
        var mesh = ScanMesh()
        for i in 0..<8 { mesh.positions.append(SIMD3(Float(i & 1), Float(i >> 1 & 1), Float(i >> 2 & 1))) }
        for (a, b, c, d) in [(0, 2, 3, 1), (4, 5, 7, 6), (0, 1, 5, 4), (2, 6, 7, 3), (0, 4, 6, 2), (1, 3, 7, 5)] {
            mesh.indices += [UInt32(a), UInt32(b), UInt32(c), UInt32(a), UInt32(c), UInt32(d)]
        }
        return mesh
    }

    @Test func aCubeIsClosedAndAnOpenBoxIsNot() throws {
        var cube = Self.cube()
        #expect(ScanGeometry.isClosed(cube))
        let scan = try VoxelScan.prepare(cube, colours: [SIMD3<UInt8>](repeating: SIMD3(9, 9, 9), count: 12), options: .init(mode: .object))
        #expect(scan.studio.closed && scan.studio.mode == .object && scan.studio.suggestedCellCm == 1 && scan.classes == nil)
        #expect(scan.studio.boundsM == .init(min: [-0.5, 0, -0.5], max: [0.5, 1, 0.5]))
        cube.indices.removeLast(6)
        #expect(!ScanGeometry.isClosed(cube))
        #expect(!ScanGeometry.isClosed(ScanMesh()))
    }

    @Test func cleaningDropsEmptyTrianglesAndUnusedVertices() {
        let mesh = ScanMesh(positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(2, 0, 0), SIMD3(9, 9, 9), SIMD3(0, 0, 1)],
                            indices: [0, 1, 2, 0, 1, 1, 0, 1, 3, 0, 2, 5], classes: [1, 1, 1, 4])
        let clean = ScanGeometry.cleaned(mesh, droppingClasses: [4])
        #expect(clean == ScanMesh(positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)], indices: [0, 1, 2], classes: [1]))
        let frame = ScanGeometry.recentred(ScanMesh(positions: [SIMD3(2, 1, 4), SIMD3(4, 1, 4), SIMD3(2, 3, 8)], indices: [0, 1, 2]))
        #expect(frame.mesh.positions == [SIMD3(-1, 0, -2), SIMD3(1, 0, -2), SIMD3(-1, 2, 2)])
        #expect(frame.worldFromScene.columns.3 == SIMD4(3, 1, 6, 1))
    }

    @Test func cellSizeKeepsTheLongSideUnderAThousandCells() {
        #expect(ScanGeometry.suggestedCellCm(longestSideM: 0.6) == 1)
        #expect(ScanGeometry.suggestedCellCm(longestSideM: 4, minimum: 2) == 2)
        #expect(ScanGeometry.suggestedCellCm(longestSideM: 10) == 1)
        #expect(ScanGeometry.suggestedCellCm(longestSideM: 12) == 2)
        #expect(ScanGeometry.suggestedCellCm(longestSideM: 30) == 5)
        #expect(ScanGeometry.suggestedCellCm(longestSideM: 80) == 10)
        #expect(ScanGeometry.suggestedCellCm(longestSideM: 400) == 10)
    }
}

@Suite struct DecimationTests {
    /// A flat sheet of `side` by `side` squares, the left half one palette entry and the right half another, with a ripple in Y.
    static func sheet(side: Int, ripple: Float = 0) -> (mesh: ScanMesh, assignment: [Int]) {
        var mesh = ScanMesh(), assignment = [Int]()
        for z in 0...side {
            for x in 0...side {
                let bump = ripple * Float((x * 7 + z * 13) % 5) / 5
                mesh.positions.append(SIMD3(Float(x), bump, Float(z)))
            }
        }
        for z in 0..<side {
            for x in 0..<side {
                let a = UInt32(z * (side + 1) + x), b = a + 1, c = a + UInt32(side + 1), d = c + 1
                mesh.indices += [a, c, b, b, c, d]
                assignment += [x < side / 2 ? 0 : 1, x < side / 2 ? 0 : 1]
                mesh.classes += [2, 2]
            }
        }
        return (mesh, assignment)
    }

    static func area(_ mesh: ScanMesh, _ assignment: [Int], entry: Int) -> Float {
        var total: Float = 0
        for triangle in 0..<mesh.triangleCount where assignment[triangle] == entry {
            let p = mesh.corners(triangle)
            total += simd_length(simd_cross(p.1 - p.0, p.2 - p.0)) / 2
        }
        return total
    }

    @Test func aMeshUnderTheLimitIsLeftAlone() {
        let sheet = Self.sheet(side: 8)
        let result = ScanDecimation.fit(sheet.mesh, assignment: sheet.assignment, limit: 128)
        #expect(result.decimatedFrom == nil && result.mesh == sheet.mesh && result.assignment == sheet.assignment)
    }

    @Test func aFlatSheetShrinksAndKeepsItsOutlineAndPaletteBoundary() {
        let sheet = Self.sheet(side: 40)
        let result = ScanDecimation.fit(sheet.mesh, assignment: sheet.assignment, limit: 800)
        #expect(result.decimatedFrom == 3_200)
        #expect(result.mesh.triangleCount <= 800 && result.mesh.triangleCount == result.assignment.count)
        #expect(result.mesh.classes.count == result.mesh.triangleCount)
        #expect(ScanGeometry.fault(in: result.mesh) == nil)
        #expect(result.mesh.bounds?.minimum == SIMD3(0, 0, 0) && result.mesh.bounds?.maximum == SIMD3(40, 0, 40))
        // Each colour still covers exactly its half, so the boundary between them did not move.
        #expect(abs(Self.area(result.mesh, result.assignment, entry: 0) - 800) < 0.01)
        #expect(abs(Self.area(result.mesh, result.assignment, entry: 1) - 800) < 0.01)
        // No triangle was folded over.
        #expect((0..<result.mesh.triangleCount).allSatisfy { result.mesh.normal($0).y < -0.99 || result.mesh.normal($0).y > 0.99 })
        #expect(Set((0..<result.mesh.triangleCount).map { result.mesh.normal($0).y > 0 }).count == 1)
        #expect(ScanDecimation.fit(sheet.mesh, assignment: sheet.assignment, limit: 800) == result)
    }

    @Test func prepareRecordsTheCountBeforeDecimation() throws {
        let sheet = Self.sheet(side: 40, ripple: 0.02)
        let colours = sheet.assignment.map { $0 == 0 ? SIMD3<UInt8>(200, 60, 50) : SIMD3<UInt8>(60, 90, 200) }
        let scan = try VoxelScan.prepare(sheet.mesh, colours: colours, options: .init(mode: .area, triangleLimit: 1_500))
        #expect(scan.studio.decimatedFrom == 3_200 && scan.studio.triangleCount <= 1_500 && scan.studio.paletteSize == 2)
        #expect(try GLTF.read(scan.gltf).count == scan.studio.triangleCount)
        // A mesh that cannot get under the limit is refused: every vertex of this one is on the border or the colour boundary.
        let tiny = Self.sheet(side: 2)
        #expect(throws: CaptureError("The scan still has 8 triangles after decimation. The limit is 4.")) {
            try VoxelScan.prepare(tiny.mesh, colours: tiny.assignment.map { SIMD3<UInt8>(repeating: UInt8($0)) }, options: .init(triangleLimit: 4))
        }
    }
}
