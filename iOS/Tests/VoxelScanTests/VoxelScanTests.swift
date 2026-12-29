import CompanionFormat
import Foundation
import ScanCore
import Testing
import simd
@testable import VoxelScan

@MainActor @Suite struct RoomReplayTests {
    @Test func hostedScanUsesTemporaryStorageAndTheRecordedRoom() throws {
        let session = AppLaunch.session
        try #require(session.isolated)
        #expect(CaptureStore().folder == session.documents.appendingPathComponent("Scans", isDirectory: true))
        #expect(session.documents.deletingLastPathComponent().standardizedFileURL.path ==
                FileManager.default.temporaryDirectory.standardizedFileURL.path)
        #expect(FirstRun.key != "firstRunNoteRead")
        #expect(!ScanSession.canScanLive)
        let source = try #require(ScanSession.makeSource())
        #expect(source.isReplay)
    }

    @Test func replayArgumentsAndHostedTestsNeverSelectLiveStorage() {
        let live = AppLaunch.Session(arguments: [], environment: [:])
        #expect(!live.isolated)
        #expect(live.documents == URL.documentsDirectory)
        let settings = ["firstRunNoteRead", "renderScale"]
        for key in settings { #expect(live.preference(key) == key) }
        for key in ["XCTestConfigurationFilePath", "XCTestBundlePath"] {
            let hosted = AppLaunch.Session(arguments: [], environment: [key: ""])
            #expect(hosted.isolated && hosted.documents != live.documents)
        }
        let id = UUID().uuidString
        let resume = ["--replay-session", id]
        let named = AppLaunch.Session(arguments: resume, environment: [:])
        let reopened = AppLaunch.Session(arguments: resume, environment: ["XCTestBundlePath": "unit"])
        #expect(named.isolated && named.documents != live.documents)
        #expect(named.documents == reopened.documents)
        for key in settings { #expect(named.preference(key) == reopened.preference(key)) }
        for arguments in [["--replay"], ["--replay-speed", "8"], ["--replay-speed=bad"], ["--replay-session"],
                          ["--replay-session", "../../Documents"], ["--replay-session=bad"],
                          resume + resume, resume + ["--reset-state"]] {
            let isolated = AppLaunch.Session(arguments: arguments, environment: [:])
            let another = AppLaunch.Session(arguments: arguments, environment: [:])
            #expect(isolated.isolated && isolated.documents != live.documents)
            #expect(isolated.documents != named.documents && isolated.documents != another.documents)
            for key in settings {
                #expect(isolated.preference(key) != key && isolated.preference(key) != named.preference(key))
            }
        }
    }

    @Test func resetUsesANewLibraryWithoutClearingAnEarlierSession() async throws {
        let fm = FileManager.default
        let first = AppLaunch.Session(arguments: ["--reset-state"], environment: [:]).documents
        let next = AppLaunch.Session(arguments: ["--reset-state"], environment: [:]).documents
        try #require(first != next && first != URL.documentsDirectory)
        try #require(first.deletingLastPathComponent().standardizedFileURL.path == fm.temporaryDirectory.standardizedFileURL.path)
        try fm.createDirectory(at: first, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: first) }
        let scans = first.appendingPathComponent("Scans", isDirectory: true)
        try fm.createDirectory(at: scans, withIntermediateDirectories: false)
        let original = scans.appendingPathComponent("Work in progress")
        try Data([1, 2, 3]).write(to: original)
        let store = CaptureStore(folder: next.appendingPathComponent("Scans", isDirectory: true))
        await store.refresh()
        #expect(store.scans.isEmpty)
        #expect(try Data(contentsOf: original) == Data([1, 2, 3]))
    }

    /// The seven colours the sample room is made of.
    static let roomColours: Set<SIMD3<UInt8>> = [SIMD3(150, 120, 90), SIMD3(235, 235, 228), SIMD3(200, 60, 50), SIMD3(60, 160, 80),
                                                 SIMD3(60, 90, 200), SIMD3(220, 190, 60), SIMD3(110, 70, 45)]

    static func replayed(_ edit: (inout ScanRecording) -> Void = { _ in }) async throws -> ScanSession {
        let url = try #require(AppLaunch.fixture("Room.scanrec"))
        var recording = try ScanRecording(Data(contentsOf: url, options: .mappedIfSafe))
        edit(&recording)
        let session = ScanSession(source: ReplayFrameSource(recording: recording, speed: 0))
        #expect(session.isReplay && session.phase == .ready && !session.canFinish)
        session.start()
        for _ in 0..<400 where session.phase != .ended { try await Task.sleep(nanoseconds: 25_000_000) }
        #expect(session.phase == .ended)
        return session
    }

    @MainActor private final class SourceProbe: FrameSource {
        let events: AsyncStream<ScanEvent>
        let output: AsyncStream<ScanEvent>.Continuation
        let isReplay = false
        let capability = ScanCapability.none
        private(set) var stopCount = 0

        init() { (events, output) = AsyncStream.makeStream(of: ScanEvent.self) }
        func start() {}
        func pause() {}
        func resume() {}
        func stop() { stopCount += 1; output.finish() }
    }

    @Test func leavingAPausedRoomStopsItsSource() async throws {
        let source = SourceProbe()
        var session: ScanSession? = ScanSession(source: source)
        session?.start()
        session?.pause()
        await Task.yield()
        session = nil
        for _ in 0..<100 where source.stopCount == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(source.stopCount == 1)
    }

    @Test func liveCoverageFollowsReplacementAndRemovalWithoutMoreFrames() async throws {
        let source = SourceProbe(), session = ScanSession(source: source)
        let floor = PreviewTests.quad().mesh
        var anchor = MeshAnchorSnapshot(id: UUID(), transform: matrix_identity_float4x4,
                                        vertices: floor.positions, faces: floor.indices)
        session.start()
        source.output.yield(.mesh(anchor))
        for _ in 0..<200 where session.coverage.coveredCells != 400 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.coverage.coveredCells == 400)
        anchor.vertices = floor.positions.map { $0 * 2 }
        source.output.yield(.mesh(anchor))
        for _ in 0..<200 where session.coverage.coveredCells != 1600 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.coverage.coveredCells == 1600)
        source.output.yield(.meshRemoved(anchor.id))
        for _ in 0..<200 where session.coverage.coveredCells != 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.triangleCount == 0 && session.coverage == CoverageMap())
        source.output.yield(.mesh(anchor))
        source.output.yield(.meshRemoved(anchor.id))
        source.output.yield(.mesh(anchor))
        source.output.yield(.finished)
        for _ in 0..<200 where session.phase != .ended { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.phase == .ended && session.coverage.coveredCells == 1600)
    }

    @Test func aCameraFailureEndsCaptureAndDiscardsQueuedEvents() async throws {
        let source = SourceProbe()
        let session = ScanSession(source: source)
        session.start()
        source.output.yield(.failed("Camera unavailable"))
        source.output.yield(.camera(matrix_identity_float4x4))
        for _ in 0..<100 where session.phase == .scanning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(session.phase == .failed("Camera unavailable"))
        #expect(source.stopCount == 1 && session.cameraTrail.isEmpty && !session.canFinish)
    }

    @Test func aCameraFailureKeepsTheCapturedRoomForReviewAndExport() async throws {
        let fixture = try #require(AppLaunch.fixture("Room.scanrec"))
        var recording = try ScanRecording(Data(contentsOf: fixture))
        recording.anchors.removeAll { $0.timestamp > 8 }
        recording.keyframes.removeAll { $0.timestamp > 8 }
        let control = try await Self.replayed { $0 = recording }
        await control.finish()
        let reference = try #require(control.prepared)

        let source = SourceProbe(), session = ScanSession(source: source)
        session.start()
        for event in recording.anchors { source.output.yield(.mesh(event.snapshot)) }
        for frame in recording.keyframes { source.output.yield(.frame(frame)) }
        source.output.yield(.failed("Camera stopped"))
        // Late callbacks must not change the recoverable snapshot.
        let anchor = try #require(recording.anchors.first)
        source.output.yield(.meshRemoved(anchor.snapshot.id))
        source.output.yield(.finished)
        for _ in 0..<400 where source.stopCount == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(session.phase == .partial("Camera stopped") && session.canFinish)
        #expect(session.triangleCount == control.triangleCount && session.keyframeCount == recording.keyframes.count)
        session.resume()
        #expect(session.phase == .partial("Camera stopped"))
        await session.finish()
        #expect(session.phase == .review && source.stopCount == 1 && !session.canFinish)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureStore(folder: folder)
        let url = try #require(await session.export(to: store))
        let saved = try VoxelScan.read(url)
        #expect(saved.scene == reference.gltf && saved.classes == reference.classes)
        #expect(saved.manifest.studio == reference.studio)
        #expect(store.scans.count == 1 && store.scans.first?.problem == nil)
    }

    @Test func theReplayFillsTheScanScreen() async throws {
        let session = try await Self.replayed()
        #expect(session.keyframeCount == 30)
        #expect(session.triangleCount > 1_984 && !session.overBudget && session.canFinish)
        #expect(session.tracking == .normal)
        #expect(session.latestFrame?.width == 96 && session.latestFrame?.height == 72)
        // The room is 4 by 3 m. Noise can add a row or a column of cells.
        #expect(session.coverage.columns >= 40 && session.coverage.columns <= 41 && session.coverage.rows >= 30 && session.coverage.rows <= 31)
        #expect(abs(session.coverage.coveredAreaM2 - 12) < 0.8)
        #expect(session.cameraTrail.count >= 10)
    }

    @Test func theFixtureExportsABundleThatPassesEveryCheck() async throws {
        let session = try await Self.replayed()
        await session.finish()
        #expect(session.phase == .review)
        let scan = try #require(session.prepared)
        #expect(scan.unseen == 0 && Set(scan.palette) == Self.roomColours)
        #expect(scan.gltf.count < 256 * 1024 && scan.faceColours == nil)
        #expect(scan.studio.triangleCount == session.triangleCount && scan.studio.suggestedCellCm == 2 && scan.studio.mode == .room)
        #expect(scan.studio.colorErrorMean == 0)
        #expect(session.classCounts.keys.sorted() == [1, 2, 3, 4])

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("scans-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureStore(folder: folder)
        let url = try #require(await session.export(to: store))
        #expect(store.message == nil && session.exported == url)
        #expect(url.pathExtension == "voxelscan" && url.lastPathComponent.hasPrefix("Room "))

        // P0-2's checks on the exported bundle: it validates, the scene has the palette's colours, and a changed byte is caught.
        let capture = try VoxelScan.read(url)
        #expect(capture.manifest.studio == scan.studio && capture.scene == scan.gltf)
        #expect(capture.manifest.app.name == "Voxel Scan" && capture.manifest.device.capabilities == ["lidar", "mesh", "mesh-classification"])
        #expect(capture.classes?.count == scan.studio.triangleCount)
        let summary = try PaletteGLTF.summary(of: capture.scene)
        #expect(summary.triangles == scan.studio.triangleCount && summary.materials == 7)
        let scene = try #require(String(data: capture.scene, encoding: .utf8))
        for colour in Self.roomColours {
            let factors = (0..<3).map { String(format: "%.9g", PaletteGLTF.factor(colour[$0])) }.joined(separator: ",")
            #expect(scene.contains("\"baseColorFactor\":[\(factors),1]"))
        }
        // Nothing but the scene, its classes, the manifest and (where the system can encode one) the preview: no camera pictures, no world map.
        let files = try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
        #expect(files == ["classes.u8", "manifest.json", "preview.heic", "scene.gltf"] || files == ["classes.u8", "manifest.json", "scene.gltf"])
        for name in files {
            let protection = try FileManager.default.attributesOfItem(atPath: url.appendingPathComponent(name).path)[.protectionKey] as? FileProtectionType
            #expect(protection == .complete || protection == nil)
        }
        #expect(store.scans.count == 1 && store.scans[0].problem == nil && store.scans[0].triangleCount == scan.studio.triangleCount)
        #expect(store.scans.first?.hasFaceColours == false)
        await store.refresh()
        #expect(store.scans.first?.hasFaceColours == false && store.scans.first?.problem == nil)

        let sceneURL = url.appendingPathComponent("scene.gltf")
        var bytes = try Data(contentsOf: sceneURL)
        bytes[bytes.count / 2] ^= 1
        try bytes.write(to: sceneURL)
        #expect(throws: CaptureError("scene.gltf does not match its SHA-256 in the manifest.")) { try VoxelScan.read(url) }
        let original = try #require(session.savedScan)
        await store.delete(original)
        #expect(store.message != nil && FileManager.default.fileExists(atPath: sceneURL.path))
        let damaged = try #require(store.scans.first)
        #expect(damaged.canDelete)
        bytes[bytes.count / 2] ^= 2
        try bytes.write(to: sceneURL)
        await store.delete(damaged)
        #expect(store.message != nil && FileManager.default.fileExists(atPath: sceneURL.path))
        #expect(store.scans[0].problem == "scene.gltf does not match its SHA-256 in the manifest.")
        await store.delete(store.scans[0])
        #expect(store.scans.isEmpty)
    }

    /// Enough unshared positions to push the inline buffer past the library's 256 KiB window.
    private static func largeMesh() -> ScanMesh {
        var mesh = ScanMesh()
        for triangle in 0..<4200 {
            let x = Float(triangle % 100), z = Float(triangle / 100)
            let base = UInt32(mesh.positions.count)
            mesh.positions += [SIMD3(x, 0, z), SIMD3(x + 1, 0, z), SIMD3(x, 0, z + 1)]
            mesh.indices += [base, base + 1, base + 2]
        }
        return mesh
    }

    @Test func largerPaletteSceneChecksCountsBeyondTheMetadataPrefix() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("scans-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureStore(folder: folder)
        let mesh = Self.largeMesh()
        let prepared = try VoxelScan.prepare(mesh, colours: Array(repeating: SIMD3(20, 30, 40), count: mesh.triangleCount))
        #expect(prepared.gltf.count > 256 * 1024)
        let saved = try CaptureStore.write(prepared, preview: nil, capabilities: [], systemVersion: "test", into: folder)
        await store.refresh()
        let reviewed = try #require(store.scans.first)
        #expect(reviewed.problem == nil && reviewed.triangleCount == mesh.triangleCount)
        #expect(!saved.hasFaceColours && !reviewed.hasFaceColours)
        let restored = try await CaptureStore.reopen(reviewed, in: folder)
        #expect(restored == prepared)
        let manifestURL = saved.url.appendingPathComponent(CaptureBundle.manifestName)
        var manifest = try JSONDecoder().decode(VoxelScan.Manifest.self, from: Data(contentsOf: manifestURL))
        manifest.studio.triangleCount -= 1
        try JSONEncoder().encode(manifest).write(to: manifestURL)
        await store.refresh()
        let changed = try #require(store.scans.first)
        #expect(changed.problem != nil && changed.canDelete)
        await #expect(throws: (any Error).self) { try await CaptureStore.prepareTransfer(changed, in: folder) }
    }

    @Test func largeScanKeepsFaceColoursThroughRefreshAndPrivateSharing() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("scans-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureStore(folder: folder)
        let mesh = Self.largeMesh()
        let colours: [SIMD3<UInt8>] = (0..<mesh.triangleCount).map { $0.isMultiple(of: 2) ? [220, 30, 5] : [4, 90, 210] }
        let prepared = try VoxelScan.prepare(mesh, colours: colours, options: .init(paletteLimit: 1))
        try #require(prepared.gltf.count > 256 * 1024 + 32)
        #expect(prepared.studio.colorErrorMean > 0 && prepared.faceColours == colours)
        let saved = try CaptureStore.write(prepared, preview: nil, capabilities: [], systemVersion: "test", into: folder)
        #expect(saved.hasFaceColours && saved.paletteSize == 1)
        await store.refresh()
        let reviewed = try #require(store.scans.first)
        #expect(reviewed.hasFaceColours && reviewed.problem == nil && reviewed.triangleCount == colours.count)
        let reopened = try await CaptureStore.reopen(reviewed, in: folder)
        #expect(reopened == prepared)
        let copy = try await CaptureStore.prepareTransfer(reviewed, in: folder)
        let staged = CaptureStore(folder: copy.url.deletingLastPathComponent())
        await staged.refresh()
        let shared = try #require(staged.scans.first)
        #expect(shared.hasFaceColours && shared.problem == nil && shared.paletteSize == 1)

        // Change a colour byte beyond the inspected prefix without breaking the JSON or base64.
        var bytes = prepared.gltf
        let tail = bytes.count - 32
        bytes[tail] = bytes[tail] == 65 ? 66 : 65
        try bytes.write(to: saved.url.appendingPathComponent(VoxelScan.scenePath))
        await #expect(throws: (any Error).self) { try await CaptureStore.reopen(reviewed, in: folder) }
        await #expect(throws: (any Error).self) { try await CaptureStore.prepareTransfer(reviewed, in: folder) }
        await store.refresh()
        let damaged = try #require(store.scans.first)
        #expect(damaged.problem == "scene.gltf does not match its SHA-256 in the manifest.")
        #expect(!damaged.hasFaceColours && damaged.canDelete)
        await #expect(throws: (any Error).self) { try await CaptureStore.prepareTransfer(damaged, in: folder) }
        #expect(try VoxelScan.read(copy.url).scene == prepared.gltf)
    }

    @Test func replacementCannotBeSentOrDeletedFromThePreviousReview() async throws {
        let session = try await Self.replayed()
        await session.finish()
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("scans-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: folder) }
        let store = CaptureStore(folder: folder)
        let url = try #require(await session.export(to: store))
        let reviewed = try #require(session.savedScan)
        let original = try VoxelScan.read(url)
        let copy = try await CaptureStore.prepareTransfer(reviewed, in: folder)
        #expect(copy.url.lastPathComponent == url.lastPathComponent && !copy.url.path.hasPrefix(folder.path))

        // A second valid scan takes the same name in Files, even with the same mesh.
        let replacement = try #require(await session.export(to: store))
        try fm.removeItem(at: url)
        try fm.moveItem(at: replacement, to: url)
        let changed = try VoxelScan.read(url)
        #expect(changed.manifest.captureId != original.manifest.captureId)
        await #expect(throws: (any Error).self) { try await CaptureStore.reopen(reviewed, in: folder) }
        await #expect(throws: (any Error).self) { try await CaptureStore.prepareTransfer(reviewed, in: folder) }
        await store.delete(reviewed)
        #expect(store.message != nil)
        #expect(try VoxelScan.read(url) == changed)

        let current = try #require(store.scans.first)
        await store.delete(current)
        #expect(store.message == nil && store.scans.isEmpty)
        #expect(try VoxelScan.read(copy.url) == original)
    }

    @Test func unrelatedFilesAndLinksAreNeitherSharedNorDeleted() async throws {
        let session = try await Self.replayed()
        await session.finish()
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("scans-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: folder) }
        let store = CaptureStore(folder: folder)
        let url = try #require(await session.export(to: store))
        let reviewed = try #require(session.savedScan)
        let note = url.appendingPathComponent(".private")
        let bytes = Data("private".utf8)
        try bytes.write(to: note)
        await #expect(throws: (any Error).self) { try await CaptureStore.prepareTransfer(reviewed, in: folder) }
        await store.delete(reviewed)
        #expect(try Data(contentsOf: note) == bytes)
        let flagged = try #require(store.scans.first)
        #expect(flagged.problem != nil && !flagged.canDelete)
        await store.delete(flagged)
        #expect(try Data(contentsOf: note) == bytes)

        try fm.removeItem(at: note)
        let scene = url.appendingPathComponent(VoxelScan.scenePath)
        let sibling = folder.appendingPathComponent("unrelated.gltf")
        try fm.moveItem(at: scene, to: sibling)
        try fm.createSymbolicLink(at: scene, withDestinationURL: sibling)
        await #expect(throws: (any Error).self) { try await CaptureStore.prepareTransfer(reviewed, in: folder) }
        await store.delete(reviewed)
        #expect(fm.fileExists(atPath: sibling.path) && fm.fileExists(atPath: scene.path))
        #expect(store.scans.first?.canDelete == false)
    }

    @Test func lastSurfaceStaysAvailableForExportAndCanBeReplaced() async throws {
        let session = try await Self.replayed()
        await session.finish()
        for value: UInt8 in [1, 2, 3] { await session.setClass(value, kept: false) }
        let table = try #require(session.prepared)
        #expect(table.studio.triangleCount == session.classCounts[4])
        #expect(!session.canToggleClass(4) && session.canToggleClass(3))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("scans-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureStore(folder: folder)
        let saved = try #require(await session.export(to: store))
        await session.setClass(4, kept: false)
        #expect(session.phase == .review && session.prepared == table)
        #expect(session.droppedClasses == [1, 2, 3] && session.exported == saved)

        await session.setClass(3, kept: true)
        #expect(session.canToggleClass(4) && session.exported == nil)
        await session.setClass(4, kept: false)
        let ceiling = try #require(session.prepared)
        #expect(ceiling.studio.triangleCount == session.classCounts[3])
        #expect(ceiling.studio.droppedClasses == [1, 2, 4])
        #expect(try VoxelScan.read(saved).manifest.studio == table.studio)
    }

    @Test func filteringDownToDegenerateFacesKeepsTheLastUsableMesh() async throws {
        let session = try await Self.replayed { recording in
            // One valid face and one repeated corner. Both classes have a positive raw count.
            let anchor = MeshAnchorSnapshot(id: UUID(), transform: matrix_identity_float4x4,
                                            vertices: [[0, 0, 0], [1, 0, 0], [0, 1, 0]],
                                            faces: [0, 1, 2, 0, 0, 1], classifications: [1, 2])
            recording.anchors = [.init(timestamp: 0, snapshot: anchor)]
        }
        await session.finish()
        let valid = try #require(session.prepared)
        #expect(valid.studio.triangleCount == 1 && session.canToggleClass(1))
        await session.setClass(1, kept: false)
        #expect(session.phase == .review && session.prepared == valid)
        #expect(session.filterError != nil && session.droppedClasses.isEmpty && !session.filtering)

        await session.setClass(2, kept: false)
        #expect(session.filterError == nil && session.droppedClasses == [2])
        #expect(session.prepared?.studio.triangleCount == 1)
    }

    @Test func droppingTheCeilingMakesTheScanAgainWithoutIt() async throws {
        let session = try await Self.replayed()
        await session.finish()
        let whole = try #require(session.prepared)
        await session.setClass(3, kept: false)
        let open = try #require(session.prepared)
        #expect(open.studio.triangleCount == whole.studio.triangleCount - (session.classCounts[3] ?? 0))
        #expect(open.studio.droppedClasses == [3] && open.studio.paletteSize == 6)
        #expect(!open.palette.contains(SIMD3(235, 235, 228)))
    }
}

@Suite struct PreviewTests {
    @MainActor @Test func turntableCoalescesAnglesAndFinishesAtFullResolution() async {
        typealias Request = TurntableFrames.Request
        let queue = TurntableFrames()
        let initial = Request(yaw: 0.6, turning: false)
        var viewer = queue.frames(startingAt: initial).makeAsyncIterator()
        let opening = await viewer.next()
        #expect(opening == initial && opening?.size == 640)

        let first = Request(yaw: 0.7, turning: true)
        queue.submit(first)
        let moving = await viewer.next()
        #expect(moving == first && moving?.size == 320)
        for tick in 1...120 {
            queue.submit(Request(yaw: Double(tick) / 30, turning: true))
        }
        // The in-flight frame can still be displayed. Intermediate angles
        // do not form a backlog while the user is turning a large scan.
        #expect(queue.accepts(first))
        let newest = await viewer.next()
        #expect(newest == Request(yaw: 4, turning: true))
        let stopped = Request(yaw: 4, turning: false)
        queue.submit(stopped)
        #expect(!queue.accepts(Request(yaw: 4, turning: true)))
        #expect(!queue.accepts(initial))
        let settled = await viewer.next()
        #expect(settled == stopped && settled?.size == 640 && queue.accepts(stopped))

        var replacement = queue.frames(startingAt: initial).makeAsyncIterator()
        let ended = await viewer.next()
        let reopened = await replacement.next()
        #expect(ended == nil && reopened == initial)
    }

    @Test func invalidCameraAndOverflowingImageSizesAreRejected() {
        let quad = Self.quad()
        let palette: [SIMD3<UInt8>] = [[200,100,50]]
        for angle: Float in [.nan, .infinity, -.infinity] {
            #expect(MeshPreview.render(quad.mesh, palette: palette, assignment: quad.assignment, yaw: angle, width: 8, height: 8).isEmpty)
            #expect(MeshPreview.render(quad.mesh, palette: palette, assignment: quad.assignment, yaw: 0, pitch: angle, width: 8, height: 8).isEmpty)
        }
        #expect(MeshPreview.render(quad.mesh, palette: palette, assignment: quad.assignment, yaw: 0, width: Int.max, height: 2).isEmpty)
    }

    static func quad(colour: Int = 0) -> (mesh: ScanMesh, assignment: [Int]) {
        // A 2 m square on the floor, facing up.
        (ScanMesh(positions: [SIMD3(-1, 0, -1), SIMD3(-1, 0, 1), SIMD3(1, 0, 1), SIMD3(1, 0, -1)], indices: [0, 1, 2, 0, 2, 3]), [colour, colour])
    }

    @Test func aFloorSeenFromAboveFillsTheMiddleInItsColour() {
        let quad = Self.quad()
        let pixels = MeshPreview.render(quad.mesh, palette: [SIMD3(200, 100, 50)], assignment: quad.assignment, yaw: 0, pitch: .pi / 2 - 0.01, width: 64, height: 64)
        #expect(pixels.count == 64 * 64 * 4)
        let middle = (32 * 64 + 32) * 4
        // Lit from above at nearly full strength, so the colour is close to the palette's.
        #expect(abs(Int(pixels[middle]) - 200) < 30 && abs(Int(pixels[middle + 1]) - 100) < 20 && abs(Int(pixels[middle + 2]) - 50) < 12)
        #expect(pixels[0] == MeshPreview.background.x && pixels[1] == MeshPreview.background.y && pixels[2] == MeshPreview.background.z)
        let filled = (0..<(64 * 64)).filter { pixels[$0 * 4] != MeshPreview.background.x }.count
        // The square's diagonal spans 94% of the picture, so it covers 0.47² × 2 of it.
        #expect(abs(Double(filled) / 4_096 - 0.4418) < 0.03)
    }

    @Test func facesTurnedAwayAreLeftOut() {
        let quad = Self.quad()
        let below = MeshPreview.render(quad.mesh, palette: [SIMD3(200, 100, 50)], assignment: quad.assignment, yaw: 0, pitch: -1, width: 32, height: 32)
        #expect((0..<(32 * 32)).allSatisfy { below[$0 * 4] == MeshPreview.background.x })
        let empty = MeshPreview.render(ScanMesh(), palette: [], assignment: [], yaw: 0, width: 8, height: 8)
        #expect(empty.count == 256 && empty[3] == 255)
    }

    @Test func theCoverageMapMarksTheCellsUnderTheMesh() {
        let quad = Self.quad()
        let map = CoverageMap(positions: quad.mesh.positions, indices: quad.mesh.indices)
        #expect(map.columns == 20 && map.rows == 20 && map.origin == SIMD2(-1, -1))
        #expect(map.coveredCells == 400 && abs(map.coveredAreaM2 - 4) < 1e-4)
        #expect(map.cell(x: -0.95, z: 0.95)?.column == 0 && map.cell(x: -0.95, z: 0.95)?.row == 19)
        #expect(map.cell(x: 1.5, z: 0) == nil)
        #expect(CoverageMap(positions: [], indices: []) == CoverageMap())
        // Half the square: the other half stays uncovered.
        let half = CoverageMap(positions: quad.mesh.positions, indices: [0, 1, 2])
        #expect(half.coveredCells > 200 && half.coveredCells < 240)
    }

    @Test func diagonalCoverageDoesNotSpillAcrossGridCornersWhenWindingChanges() {
        // Each strip below the diagonal gains exactly one cell. A rounded
        // intersection just past a grid corner used to fill a second cell.
        let triangle: [SIMD3<Float>] = [[0,0,0], [3.9,0,3.9], [0,0,3.9]]
        let map = CoverageMap(positions: triangle, indices: [0,1,2])
        #expect(map == CoverageMap(positions: triangle, indices: [2,1,0]))
        #expect(map.coveredCells == 39 * 40 / 2)
        #expect(map.spans.count == 39)
        for span in map.spans {
            #expect(span.columns == 0..<(span.row + 1))
        }

        let oblique: [SIMD3<Float>] = [[4.9,0,3.5], [2.6,0,8.6], [0,0,0]]
        let other = CoverageMap(positions: oblique, indices: [0,1,2])
        #expect(other == CoverageMap(positions: oblique, indices: [0,2,1]))
        #expect(other.spans.first { $0.row == 4 }?.columns == 1..<7)

        // Fractional heights must not push a vertical edge into the cell to its left.
        let pieces: [SIMD3<Float>] = [[0,0,0], [0.1,0,0], [0,0,0.1],
                                      [0.7,0,0], [0.7,0,0.61], [1.3,0,0]]
        let vertical = CoverageMap(positions: pieces, indices: [0,1,2, 3,4,5])
        #expect(vertical.spans.first { $0.row == 1 }?.columns.lowerBound == 7)
    }

    @Test func twoLargeTrianglesCoverTheWholeRoomIncludingTheFarEnd() {
        let mesh = Self.quad().mesh
        for side: Float in [20, 40] {
            let positions = mesh.positions.map { $0 * (side / 2) }
            let map = CoverageMap(positions: positions, indices: mesh.indices)
            let n = side == 20 ? 200 : 256
            #expect(map.columns == n && map.rows == n && map.coveredCells == n * n)
            #expect(map.spans.count == n && map.spans.allSatisfy { $0.columns == 0..<n })
            #expect(abs(map.coveredAreaM2 - side * side) < 0.001)
            #expect(map.cell(x: side / 2 - 0.01, z: 0)?.column == n - 1)
            #expect(map.cell(x: .infinity, z: 0) == nil)
            #expect(map.cell(x: 0, z: .nan) == nil)
        }
    }

    @Test func coverageIgnoresOrphanVerticesAndRoundsGridLineNoise() {
        let points: [SIMD3<Float>] = [[0.2,0,0.2], [0.2,0,0.3], [0.3,0,0.3], [0.3,0,0.2],
                                      [10000,0,-10000], [.nan,0,0]]
        let map = CoverageMap(positions: points, indices: [0,1,2, 0,2,3])
        #expect(map.origin == SIMD2<Float>(0.2,0.2))
        #expect(map.cellM == 0.1 && map.columns == 1 && map.rows == 1 && map.coveredCells == 1)
        #expect(abs(map.coveredAreaM2 - 0.01) < 1e-6)
    }

    @Test func disconnectedSlabsKeepTheirGapAndDuplicateFacesCountOnce() {
        let floor = Self.quad().mesh
        let positions = floor.positions + floor.positions.map { $0 + SIMD3<Float>(4, 0, 0) }
        let indices = floor.indices + floor.indices + floor.indices.map { $0 + 4 }
        let map = CoverageMap(positions: positions, indices: indices)
        #expect(map.coveredCells == 800 && map.spans.count == 40)
        #expect(map.spans.allSatisfy { $0.columns == 0..<20 || $0.columns == 40..<60 })
        let wall = CoverageMap(positions: [[0,0,0], [2,0,0], [0,2,0]], indices: [0,1,2])
        #expect(wall.rows == 1 && wall.coveredCells == 20)
        #expect(CoverageMap(positions: positions, indices: [0,1,.max]) == CoverageMap())
        #expect(CoverageMap(positions: [[.nan,0,0]], indices: [0,0,0]) == CoverageMap())
    }

    @Test func classNamesFollowARKit() {
        #expect((0...8).map { MeshClassName.name(UInt8($0),locale:Locale(identifier:"en")) } == ["Unclassified", "Walls", "Floor", "Ceiling", "Tables", "Seats", "Windows", "Doors", "Class 8"])
    }
}
