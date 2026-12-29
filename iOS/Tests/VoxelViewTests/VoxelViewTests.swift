import Foundation
import SVOReader
import Synchronization
import Testing
import simd
@testable import VoxelView

@Suite struct CameraPathTests {
    @Test func theWalkCirclesTheModelLookingAtIt() throws {
        let path = CameraPath.walk(aroundMinimum: SIMD3(-0.5, 0, -0.25), maximum: SIMD3(0.5, 0.8, 0.25))
        #expect(path.poses.count == 360 && path.isValid)
        #expect(abs(path.duration - 359.0 / 30) < 1e-9)
        let centre = SIMD3<Float>(0, 0.4, 0)
        var angles = Set<Int>()
        for pose in path.poses {
            let camera = pose.camera
            // The middle of the model is straight ahead, and the camera is upright.
            #expect(simd_length(simd_cross(camera.forward, simd_normalize(centre - camera.eye))) < 1e-4)
            #expect(abs(simd_dot(camera.right, SIMD3(0, 1, 0))) < 1e-5 && camera.up.y > 0.5)
            #expect(camera.eye.y > 0.8)
            angles.insert(Int((atan2(camera.eye.x, camera.eye.z) * 180 / .pi).rounded(.down) / 30))
        }
        #expect(angles.count >= 12)
    }

    @Test func pathsRoundTripThroughJSON() throws {
        let path = CameraPath.walk(aroundMinimum: SIMD3(0, 0, 0), maximum: SIMD3(1, 1, 1), seconds: 1, framesPerSecond: 10)
        let decoded = try JSONDecoder().decode(CameraPath.self, from: JSONEncoder().encode(path))
        #expect(decoded == path)
        var broken = path
        broken.poses[3].forward = [0, 0, 0]
        #expect(!broken.isValid)
        broken = path
        broken.poses[3].time = 0
        #expect(!broken.isValid)
        #expect(!CameraPath(poses: []).isValid)
    }

    @Test func replayCadenceIncludesTheLastSampleAndFindsTheLatestPoseAfterAStall() {
        let walk = CameraPath.walk(aroundMinimum: .zero, maximum: SIMD3(repeating: 1))
        #expect(abs(walk.loopPeriod - 12) < 1e-12)
        #expect(abs(walk.offset(of: 360) - walk.offset(of: 359) - 1.0 / 30) < 1e-12)
        func path(_ times: [Double]) -> CameraPath {
            CameraPath(poses: times.map { .init(time: $0, eye: [0, 1, 3], forward: [0, 0, -1], up: [0, 1, 0]) })
        }
        let irregular = path([100, 100.125, 100.375])
        #expect(irregular.loopPeriod == 0.625)
        #expect(irregular.latestIndex(at: 0.36) == 1)
        #expect(irregular.latestIndex(at: 62.88) == 302)
        for p in [path([0, 0.35]), path([0, 0.05]), path([5]), irregular, walk] {
            for i in [1, 6, 34, 359, 360, 361, 1_000_000] {
                let exact = p.offset(of: i)
                #expect(p.latestIndex(at: exact) == i)
                #expect(p.latestIndex(at: exact.nextDown) == i - 1)
            }
            #expect(p.latestIndex(at: .infinity) == nil)
            #expect(p.latestIndex(at: -1) == nil)
        }
    }

    @Test func theBackgroundHasAFloorBelowTheHorizonAndAWallAbove() {
        let camera = CameraPath.Pose(time: 0, eye: [0, 1, 3], forward: [0, 0, -1], up: [0, 1, 0]).camera
        let pixels = SyntheticBackground.frame(camera: camera, floorY: 0, tile: 0.25, width: 32, height: 48)
        #expect(pixels.count == 32 * 48 * 4)
        func colour(_ x: Int, _ y: Int) -> SIMD3<Int> { SIMD3(Int(pixels[(y * 32 + x) * 4]), Int(pixels[(y * 32 + x) * 4 + 1]), Int(pixels[(y * 32 + x) * 4 + 2])) }
        #expect(colour(16, 2).x > 215)
        #expect(colour(16, 46).x < 165)
        var floorShades = Set<Int>()
        for x in 0..<32 { floorShades.insert(colour(x, 47).x) }
        #expect(floorShades.count >= 2)
        #expect((0..<(32 * 48)).allSatisfy { pixels[$0 * 4 + 3] == 255 })
    }
}

@MainActor @Suite struct ViewerTests {
    @Test func hostedViewerIsolatesPreferencesAndAllowsExplicitImports() async throws {
        let session = AppLaunch.session
        try #require(session.isolated)
        let library = ViewerLibrary()
        try #require(library.folder == session.documents.appendingPathComponent("Octrees", isDirectory: true))
        try #require(session.documents.deletingLastPathComponent().standardizedFileURL.path ==
                     FileManager.default.temporaryDirectory.standardizedFileURL.path)
        #expect(FirstRun.key != "firstRunNoteRead")
        #expect(AppLaunch.preference("renderScale") != "renderScale")
        let live = AppLaunch.Session(arguments: ["--cpu"], environment: [:])
        #expect(!live.isolated && live.documents == URL.documentsDirectory)
        #expect(live.preference("renderScale") == "renderScale")

        let source = try #require(AppLaunch.fixture("Aqueduct.svo"))
        let imported = await library.importFile(from: source)
        let item = try #require(imported)
        #expect(item.url.deletingLastPathComponent().standardizedFileURL.path == library.folder.standardizedFileURL.path)
        #expect(!item.bundled && item.readable)
        await library.delete(item)
        #expect(!FileManager.default.fileExists(atPath: item.url.path))
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    static func aqueduct() throws -> OctreeFile {
        try OctreeFile(contentsOf: try #require(AppLaunch.fixture("Aqueduct.svo")))
    }

    @Test func finiteReplayEndsOnTheCorrectTimestampAcrossWraps() async throws {
        let path = CameraPath.walk(aroundMinimum: .zero, maximum: SIMD3(repeating: 1), seconds: 1, framesPerSecond: 6)
        let replay = ReplayPoseSource(path: path, speed: 12, loops: 3)
        replay.start()
        defer { replay.stop() }
        var last: PoseFrame?
        for await frame in replay.frames {
            if let prior = last { #expect(frame.time > prior.time) }
            #expect(abs(frame.time - Double(frame.index) / 6) < 1e-10)
            last = frame
        }
        let end = try #require(last)
        #expect(end.index == 17)
        #expect(abs(end.time - 17.0 / 6) < 1e-10)
    }

    @Test func sceneSuspensionDoesNotAdvanceReplayOrOverridePause() async throws {
        let file = try Self.aqueduct()
        let path = CameraPath.walk(aroundMinimum: file.occupiedBoundsMinimum, maximum: file.occupiedBoundsMaximum)
        let model = ViewerModel(file: file, name: "Aqueduct", source: ReplayPoseSource(path: path, speed: 0.2))
        model.suspended = true
        model.start()
        defer { model.stop() }
        for _ in 0..<300 where model.pose == nil { try await Task.sleep(for: .milliseconds(10)) }
        let first = try #require(model.pose)
        #expect(model.stats.frames == 0)
        model.paused = true
        model.suspended = false
        for _ in 0..<300 where model.image == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.image != nil && model.paused)
        model.suspended = true
        model.paused = false
        try await Task.sleep(for: .milliseconds(380))
        #expect(model.pose?.index == first.index)
        model.suspended = false
        for _ in 0..<300 where model.pose?.index == first.index { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.pose?.index == first.index + 1)
    }

    @Test func drawableScaleUsesDisplayPixelsAndRejectsInvalidPreferences() throws {
        let bounds = CGSize(width: 402, height: 536)
        for scale in ViewerModel.renderScales {
            let result = MetalSurface.resolution(bounds: bounds, displayScale: 3, scale: scale)
            #expect(result == CGSize(width: (1206 * scale).rounded(), height: (1608 * scale).rounded()))
        }
        let model = ViewerModel(file: try Self.aqueduct(), name: "Aqueduct", renderScale: .nan)
        #expect(model.renderScale == 0.5)
        for invalid: Double in [0, -1, .infinity, 100] {
            model.renderScale = 1
            model.renderScale = invalid
            #expect(model.renderScale == 0.5)
        }
    }

    @Test func theBundleHoldsEveryDemo() async throws {
        let library = ViewerLibrary(folder: FileManager.default.temporaryDirectory.appendingPathComponent("viewer-\(UUID().uuidString)"))
        await library.refresh()
        #expect(library.demos.map(\.name) == ["Aqueduct", "CubeLive.gen1", "CubeLive.gen2", "CubeShell"])
        #expect(library.demos.allSatisfy { $0.readable })
        #expect(library.demos[0].detail == "Version 1, depth 5, 1,799 cells")
        #expect(library.files.isEmpty)
    }

    @Test func everyFrameOfTheWalkShowsTheAqueductOverTheRoom() throws {
        let file = try Self.aqueduct()
        let path = CameraPath.walk(aroundMinimum: file.occupiedBoundsMinimum, maximum: file.occupiedBoundsMaximum)
        var least = Int.max, most = 0
        for pose in stride(from: 0, to: path.poses.count, by: 12).map({ path.poses[$0] }) {
            let width = 72, height = 96
            let octree = OctreeRenderer.image(of: file, camera: pose.camera.inGrid(of: file), width: width, height: height, traversal: .uniform, clearSky: true)
            let hits = (0..<(width * height)).filter { octree[$0 * 4 + 3] != 0 }
            least = min(least, hits.count)
            most = max(most, hits.count)
            // The whole model is in the picture: no hit touches the edge.
            #expect(hits.allSatisfy { $0 % width != 0 && $0 % width != width - 1 && $0 / width != 0 && $0 / width != height - 1 })
            let frame = ViewerModel.composite(file: file, camera: pose.camera, width: width, height: height)
            let room = SyntheticBackground.frame(camera: pose.camera, floorY: file.occupiedBoundsMinimum.y, tile: 0.25, width: width, height: height)
            var differs = 0
            for pixel in 0..<(width * height) {
                let same = frame[pixel * 4] == room[pixel * 4] && frame[pixel * 4 + 1] == room[pixel * 4 + 1] && frame[pixel * 4 + 2] == room[pixel * 4 + 2]
                if octree[pixel * 4 + 3] == 0 { #expect(same) } else if !same { differs += 1 }
            }
            #expect(differs > hits.count * 9 / 10)
        }
        // The aqueduct fills between a fortieth and a third of every frame.
        #expect(least > 72 * 96 / 40 && most < 72 * 96 / 3, "\(least) to \(most) pixels")
    }

    @Test func theModelRendersTheReplayAndCounts() async throws {
        let file = try Self.aqueduct()
        let path = CameraPath.walk(aroundMinimum: file.occupiedBoundsMinimum, maximum: file.occupiedBoundsMaximum, seconds: 1, framesPerSecond: 6)
        let model = ViewerModel(file: file, name: "Aqueduct", source: ReplayPoseSource(path: path, speed: 4, loops: 1), renderScale: 0.5)
        #expect(model.isReplay && model.cells == 1_799 && model.bytesResident == 18_240 && model.generation == nil)
        model.start()
        for _ in 0..<400 where model.stats.frames < 3 { try await Task.sleep(nanoseconds: 25_000_000) }
        model.stop()
        #expect(model.stats.frames >= 3)
        #expect(model.stats.width == 72 && model.stats.height == 96 && model.stats.frameMilliseconds > 0)
        let image = try #require(model.image)
        #expect(image.width == 72 && image.height == 96)
    }

    @Test func pausingStopsIdleWorkButStillRedrawsEditsAndResumesInPlace() async throws {
        let file = try Self.aqueduct()
        let path = CameraPath.walk(aroundMinimum: file.occupiedBoundsMinimum, maximum: file.occupiedBoundsMaximum)
        let replay = ReplayPoseSource(path: path, speed: 0.5)
        let model = ViewerModel(file: file, name: "Aqueduct", source: replay)
        model.paused = true
        model.start()
        defer { model.stop() }
        for _ in 0..<300 where model.stats.frames == 0 { try await Task.sleep(for: .milliseconds(10)) }
        let held = try #require(model.pose)
        let first = model.stats.frames
        #expect(first == 1)
        try await Task.sleep(for: .milliseconds(350))
        #expect(model.stats.frames == first)
        model.showWall = true
        for _ in 0..<300 where model.stats.frames == first { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.stats.frames == first + 1)
        model.renderScale = 0.75
        for _ in 0..<300 where model.stats.frames < first + 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.stats.width == 108)
        model.placement.fitToTable()
        for _ in 0..<300 where model.stats.frames < first + 3 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.stats.frames == first + 3)
        #expect(model.pose?.index == held.index)
        model.paused = false
        for _ in 0..<300 where model.pose?.index == held.index { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.pose?.index == held.index + 1)
    }

    @Test func theCPUCompositorHonoursDepthWithoutChangingTheOtherHalf() throws {
        let file = try Self.aqueduct()
        let path = CameraPath.walk(aroundMinimum: file.occupiedBoundsMinimum, maximum: file.occupiedBoundsMaximum)
        let camera = try #require(path.poses.first?.camera)
        let scene = ReplayScene(file: file, camera: camera, placement: OctreePlacement(file), depth: .halfWall)
        let plain = ViewerModel.composite(file: file, camera: camera, width: 72, height: 96)
        let wall = ViewerModel.composite(file: file, scene: scene, width: 72, height: 96)
        for row in 0..<96 {
            let left = row * 72 * 4
            let right = left + 36 * 4
            #expect(wall[right..<(right + 36 * 4)] == plain[right..<(right + 36 * 4)])
            #expect(stride(from: left, to: right, by: 4).allSatisfy { wall[$0] == 82 && wall[$0 + 1] == 110 && wall[$0 + 2] == 130 })
        }
    }

    @Test func importingKeepsGoodFilesAndRefusesBadOnes() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("viewer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let library = ViewerLibrary(folder: scratch.appendingPathComponent("Octrees"))
        let source = try #require(AppLaunch.fixture("CubeLive.gen2.svo"))
        let firstImport = await library.importFile(from: source)
        let first = try #require(firstImport)
        let secondImport = await library.importFile(from: source)
        let second = try #require(secondImport)
        #expect(first.name == "CubeLive.gen2" && second.name == "CubeLive.gen2 2")
        #expect(library.files.count == 2 && library.message == nil)
        #expect(first.detail == "Version 2, depth 5, 8,532 cells")
        let protection = try FileManager.default.attributesOfItem(atPath: first.url.path)[.protectionKey] as? FileProtectionType
        #expect(protection == .complete || protection == nil)
        let bad = scratch.appendingPathComponent("Broken.svo")
        try Data("not an octree".utf8).write(to: bad)
        let damaged = await library.importFile(from: bad)
        #expect(damaged == nil && !library.adding)
        #expect(library.message?.hasPrefix("Broken.svo was not added.") == true)
        #expect(library.files.count == 2)
        await library.delete(first)
        #expect(library.files.map(\.name) == ["CubeLive.gen2 2"])
    }

    @Test func librarySkipsFoldersAndLinksAndNeverDeletesReplacements() async throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: scratch) }
        let library = ViewerLibrary(folder: scratch.appendingPathComponent("Octrees"))
        try fm.createDirectory(at: library.folder, withIntermediateDirectories: true)
        let url = library.folder.appendingPathComponent("Room.svo")
        let source = try #require(AppLaunch.fixture("Aqueduct.svo"))
        let data = try Data(contentsOf: source)
        try data.write(to: url)
        let alias = scratch.appendingPathComponent("Alias.svo")
        try fm.createSymbolicLink(at: alias, withDestinationURL: url)
        let inLibrary = library.folder.appendingPathComponent("Link.svo")
        try fm.createSymbolicLink(at: inLibrary, withDestinationURL: url)
        await library.refresh()
        #expect(library.files.count == 1)
        let original = try #require(library.files.first)
        let refused = await library.importFile(from: alias)
        #expect(refused == nil)
        var changed = data
        changed[changed.count - 1] ^= 1
        try changed.write(to: url, options: .atomic)
        await library.delete(original)
        #expect(try Data(contentsOf: url) == changed)
        #expect(throws: OctreeError.self) { try original.open() }
        let replacement = try #require(library.files.first)
        try fm.removeItem(at: url)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        let note = url.appendingPathComponent("notes.txt")
        try Data("keep me".utf8).write(to: note)
        await library.delete(replacement)
        await library.refresh()
        #expect(try String(contentsOf: note, encoding: .utf8) == "keep me")
        #expect(try fm.destinationOfSymbolicLink(atPath: inLibrary.path) == url.path)
        #expect(library.files.isEmpty)
    }

    @Test func openKeepsPrivateMappingWhenTheFileIsEditedInPlace() async throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: scratch) }
        let library = ViewerLibrary(folder: scratch.appendingPathComponent("Octrees"))
        let source = try #require(AppLaunch.fixture("Aqueduct.svo"))
        let result = await library.importFile(from: source)
        let item = try #require(result)
        let opened = try item.open()
        let original = try Data(contentsOf: source)
        let handle = try FileHandle(forWritingTo: item.url)
        try handle.write(contentsOf: Data(repeating: 0, count: original.count))
        try handle.close()
        await library.delete(item)
        #expect(fm.fileExists(atPath: item.url.path))
        #expect(opened.canonicalData == original)
        #expect(library.files.first?.readable == false)
        if let damaged = library.files.first { await library.delete(damaged) }
        #expect(library.files.isEmpty)
    }

    @Test func invalidColdOpenStillLoadsTheLibrary() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = ViewerLibrary(folder: folder)
        let item = await library.importFile(from: folder.appendingPathComponent("Missing.svo"))
        #expect(item == nil && library.message != nil)
        #expect(!library.loading && !library.adding)
        #expect(library.demos.count == ViewerLibrary.demoNames.count)
    }

    @Test func anImportDoesNotOpenAReplacementFromFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try #require(AppLaunch.fixture("CubeShell.svo"))
        let destination = folder.appendingPathComponent(source.lastPathComponent)
        let bytes = try Data(contentsOf: source)
        let library = ViewerLibrary(folder: folder) { url in
            if url.lastPathComponent == "Aqueduct.svo" {
                // Same name, size and contents. The demo is read before the directory.
                try bytes.write(to: destination, options: .atomic)
            }
            return try OctreeSummary.read(from: url)
        }
        let item = await library.importFile(from: source)
        #expect(item == nil && library.message != nil)
        #expect(library.files.count == 1 && library.files.first?.readable == true)
        #expect(try Data(contentsOf: destination) == bytes)
    }

    @Test func onlyChangedHeadersAreReadAndNoneOnTheMainThread() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let source = try #require(AppLaunch.fixture("Aqueduct.svo"))
        let bytes = try Data(contentsOf: source)
        for i in 0..<64 { try bytes.write(to: folder.appendingPathComponent("Tile \(i).svo")) }
        let reads = Mutex((count: 0, main: 0))
        let library = ViewerLibrary(folder: folder) { url in
            reads.withLock {
                $0.count += 1
                if Thread.isMainThread { $0.main += 1 }
            }
            return try OctreeSummary.read(from: url)
        }
        await library.refresh()
        let first = reads.withLock { $0.count }
        #expect(first == 68)
        try #require(library.files.count == 64)
        #expect(library.files[1].name == "Tile 1")
        await library.refresh()
        let repeated = reads.withLock { $0.count }
        #expect(repeated == first)
        let changed = folder.appendingPathComponent("Tile 22.svo")
        // Atomic same-length replacement. A name and a byte count aren't a revision.
        try Data(repeating: 0, count: bytes.count).write(to: changed, options: .atomic)
        await library.refresh()
        let final = reads.withLock { $0 }
        #expect(final.count == first + 1)
        #expect(final.main == 0)
        #expect(library.files.filter { !$0.readable }.map(\.name) == ["Tile 22"])
        #expect(!library.loading)
    }

    @Test func aSlowListingCannotBringBackARemovedRow() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let source = try #require(AppLaunch.fixture("Aqueduct.svo"))
        let old = folder.appendingPathComponent("Old.svo")
        try fm.copyItem(at: source, to: old)
        let started = Mutex(false)
        let resume = DispatchSemaphore(value: 0)
        let library = ViewerLibrary(folder: folder) { url in
            let summary = try OctreeSummary.read(from: url)
            if url.lastPathComponent == "Old.svo" {
                started.withLock { $0 = true }
                if resume.wait(timeout: .now() + 10) == .timedOut { Issue.record("New listing could not proceed") }
            }
            return summary
        }
        let first = Task { await library.refresh() }
        defer { resume.signal() }
        for _ in 0..<400 where !started.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        let entered = started.withLock { $0 }
        try #require(entered)
        try fm.moveItem(at: old, to: folder.appendingPathComponent("New.svo"))
        await library.refresh()
        resume.signal()
        await first.value
        #expect(library.files.map(\.name) == ["New"])
        #expect(!library.loading)
    }

    @Test func inFlightEditsRequestOneFinalDrawWhilePaused() {
        var draw = DrawFlight()
        let waiting = draw.deferIfBusy()
        #expect(!waiting)
        draw.begin()
        let first = draw.deferIfBusy()
        let second = draw.deferIfBusy()
        let needsRedraw = draw.complete()
        #expect(first && second && needsRedraw)
        let stillBusy = draw.deferIfBusy()
        #expect(!stillBusy)
        draw.begin()
        let idle = draw.complete()
        #expect(!idle)
    }

    @Test func cancellationLeavesNoPublishedOctree() async throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: scratch) }
        let source = try #require(AppLaunch.fixture("CubeShell.svo"))
        let folder = scratch.appendingPathComponent("Octrees")
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try ViewerCopy().install(source, in: folder)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!fm.fileExists(atPath: folder.path))
    }
}
