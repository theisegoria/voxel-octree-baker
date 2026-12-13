import Foundation
import ScanCore
import ScanFixtures
import Testing
import simd

@Suite struct ScanRecordingTests {
    static let room = SyntheticRoom.build()

    @Test func theRoomFixtureIsWhatTheGeneratorMakes() throws {
        let bytes = Self.room.recording.encoded()
        #expect(bytes.count < 2 * 1_024 * 1_024)
        let url = SyntheticRoom.fixtureURL()
        if ProcessInfo.processInfo.environment["VOXEL_WRITE_FIXTURES"] == "1" {
            try bytes.write(to: url, options: .atomic)
        }
        let stored = try Data(contentsOf: url)
        #expect(stored == bytes)
    }

    @Test func theRoomHasThirtyKeyframesAndOverlappingAnchors() throws {
        let recording = Self.room.recording
        #expect(recording.keyframes.count == SyntheticRoom.keyframeCount)
        let consistent = recording.keyframes.allSatisfy { $0.isConsistent }
        #expect(consistent)
        #expect(recording.anchors.count == 8)
        #expect(Set(recording.anchors.map(\.snapshot.id)).count == 4)
        var store = MeshAnchorStore()
        for event in recording.anchors { store.update(event.snapshot) }
        // 1,984 triangles tile the room once. The anchors repeat the ones near their shared edges.
        #expect(store.triangleCount > 1_984)
        let bounds = try #require(store.bounds)
        #expect(simd_reduce_max(simd_abs(bounds.minimum - SIMD3(0, 0, 0))) <= SyntheticRoom.noiseM + 1e-4)
        #expect(simd_reduce_max(simd_abs(bounds.maximum - SyntheticRoom.size)) <= SyntheticRoom.noiseM + 1e-4)
    }

    @Test func meshNoiseStaysWithinOneCentimetre() {
        var store = MeshAnchorStore()
        for event in Self.room.recording.anchors { store.update(event.snapshot) }
        let mesh = store.worldMesh()
        var worst: Float = 0, moved = 0
        for position in mesh.positions {
            let nearest = (position / SyntheticRoom.step).rounded(.toNearestOrAwayFromZero) * SyntheticRoom.step
            let error = simd_distance(position, nearest)
            worst = max(worst, error)
            if error > 1e-4 { moved += 1 }
        }
        #expect(worst <= SyntheticRoom.noiseM + 1e-4)
        #expect(moved > mesh.positions.count * 9 / 10)
        #expect(mesh.classes.count == mesh.indices.count / 3)
    }

    @Test func recordingsRoundTripExactly() throws {
        let bytes = Self.room.recording.encoded()
        let decoded = try ScanRecording(bytes)
        #expect(decoded == Self.room.recording)
        #expect(decoded.encoded() == bytes)
        #expect(SyntheticRoom.build().recording.encoded() == bytes)
        #expect(decoded.duration == 15.25)
    }

    @Test func damagedRecordingsAreRefused() throws {
        let bytes = Self.room.recording.encoded()
        #expect(throws: ScanRecordingError("This file is not a scan recording.")) { try ScanRecording(Data("not a recording, just text".utf8)) }
        #expect(throws: ScanRecordingError.self) { try ScanRecording(bytes.prefix(bytes.count - 1)) }
        #expect(throws: ScanRecordingError.self) { try ScanRecording(bytes + Data([0, 0, 0, 0])) }
        #expect(throws: ScanRecordingError.self) { try ScanRecording(bytes.prefix(5_000)) }
        var version = bytes
        version[4] = 2
        #expect(throws: ScanRecordingError("Scan recording version 2 is not supported. This build reads version 1.")) { try ScanRecording(version) }
        // A face index past the anchor's vertices.
        var small = ScanRecording()
        small.anchors = [.init(timestamp: 0, snapshot: MeshAnchorSnapshot(id: UUID(), transform: matrix_identity_float4x4,
                                                                           vertices: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)], faces: [0, 1, 2], classifications: [2]))]
        var broken = small.encoded()
        #expect(try ScanRecording(broken) == small)
        broken[broken.count - 8] = 9
        #expect(throws: ScanRecordingError.self) { try ScanRecording(broken) }
    }
}

@Suite struct ReplayTests {
    @MainActor @Test func replayPlaysTheFixtureInTimeOrderAndFinishes() async throws {
        let source = try ReplayFrameSource(contentsOf: SyntheticRoom.fixtureURL(), speed: 0)
        #expect(source.isReplay)
        #expect(source.capability.canScanRooms)
        source.start()
        var frames = [Double](), meshes = 0, poses = 0, finished = false, tracking = [TrackingQuality]()
        var store = MeshAnchorStore(), frameAfterLastMesh = false
        for await event in source.events {
            switch event {
            case .frame(let frame):
                frames.append(frame.timestamp)
                frameAfterLastMesh = true
            case .mesh(let snapshot):
                meshes += 1
                store.update(snapshot)
                frameAfterLastMesh = false
            case .camera: poses += 1
            case .tracking(let quality): tracking.append(quality)
            case .finished:
                finished = true
                source.stop()
            case .meshRemoved, .failed: Issue.record("A replay sent an event the recording does not hold.")
            }
        }
        #expect(finished)
        #expect(tracking == [.normal])
        #expect(frames.count == 30 && poses == 30 && meshes == 8)
        #expect(frames == frames.sorted())
        #expect(store.anchors.count == 4)
        #expect(frameAfterLastMesh)
        // The store holds the final version of each anchor, not the early one.
        let final = Dictionary(source.recording.anchors.map { ($0.snapshot.id, $0.snapshot) }, uniquingKeysWith: { _, last in last })
        #expect(store.anchors == final)
    }

    @MainActor @Test func aPausedReplaySendsNothingUntilResumed() async throws {
        let source = ReplayFrameSource(recording: ScanRecordingTests.room.recording, speed: 0)
        source.start()
        source.pause()
        var seen = 0
        let counter = Task { @MainActor in
            for await event in source.events { if case .frame = event { seen += 1 } }
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        let whilePaused = seen
        #expect(whilePaused < 30)
        source.resume()
        for _ in 0..<200 where seen < 30 { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(seen == 30)
        source.stop()
        await counter.value
    }
}

@Suite struct KeyframeAndProjectionTests {
    static func frame(at position: SIMD3<Float>, yaw: Float = 0, time: Double = 0) -> Keyframe {
        let k = CameraIntrinsics(fx: 4, fy: 4, cx: 2, cy: 2, width: 4, height: 4)
        let transform = simd_float4x4(SIMD4(cos(yaw), 0, -sin(yaw), 0), SIMD4(0, 1, 0, 0), SIMD4(sin(yaw), 0, cos(yaw), 0), SIMD4(position, 1))
        return Keyframe(timestamp: time, worldFromCamera: transform, colourIntrinsics: k, rgb: [UInt8](repeating: 9, count: 48),
                        depthIntrinsics: k, depthM: [Float](repeating: 1, count: 16), confidence: [UInt8](repeating: 2, count: 16))
    }

    @Test func theStoreKeepsFramesThatMovedOrTurnedEnough() {
        var store = KeyframeStore(policy: .init(minimumTranslation: 0.25, minimumRotation: 0.26, maximumCount: 4))
        var bad = Self.frame(at: SIMD3(5, 0, 0))
        bad.depthM.removeLast()
        let offers = [Self.frame(at: SIMD3(0, 0, 0)), Self.frame(at: SIMD3(0.1, 0, 0)), Self.frame(at: SIMD3(0, 0, 0), yaw: 0.2),
                      Self.frame(at: SIMD3(0, 0, 0), yaw: 0.3), Self.frame(at: SIMD3(0.3, 0, 0), yaw: 0.3), bad, Self.frame(at: SIMD3(5, 0, 0)),
                      Self.frame(at: SIMD3(9, 0, 0))]
        var kept = [Bool]()
        for frame in offers { kept.append(store.offer(frame)) }
        #expect(kept == [true, false, false, true, true, false, true, false])
        #expect(store.isFull)
        #expect(store.keyframes.count == 4 && store.skipped == 4)
        store.removeAll()
        #expect(store.keyframes.isEmpty && store.skipped == 0)
    }

    @Test func intrinsicsScaleWithTheImage() {
        let k = CameraIntrinsics(fx: 1_400, fy: 1_400, cx: 960, cy: 720, width: 1_920, height: 1_440)
        let small = k.scaled(toWidth: 256, height: 192)
        #expect(abs(small.fx - 186.6667) < 1e-3 && abs(small.fy - 186.6667) < 1e-3 && abs(small.cx - 128) < 1e-3 && abs(small.cy - 96) < 1e-3)
        #expect(small.width == 256 && small.height == 192 && small.vector == SIMD4(small.fx, small.fy, small.cx, small.cy))
    }

    @Test func pixelsUnprojectToThePointsThatProjectBack() throws {
        let room = ScanRecordingTests.room.recording
        for frame in room.keyframes {
            let k = frame.depthIntrinsics
            for (x, y) in [(3, 5), (32, 24), (60, 40), (10, 44)] {
                let depth = frame.depthM[y * k.width + x]
                #expect(depth > 0)
                let world = ColourProjection.unproject(x: x, y: y, depth: depth, worldFromCamera: frame.worldFromCamera, intrinsics: k)
                // The point is on a surface of the room.
                #expect(SyntheticRoom.colour(at: world, tolerance: 0.002) != nil)
                let back = try #require(ColourProjection.project(world, worldFromCamera: frame.worldFromCamera, intrinsics: k))
                #expect(abs(back.pixel.x - (Float(x) + 0.5)) < 0.01 && abs(back.pixel.y - (Float(y) + 0.5)) < 0.01)
                #expect(abs(back.depth - depth) < 1e-3)
            }
        }
    }

    @Test func aHiddenPointHasNoColour() throws {
        // Keyframe 16 looks straight down at the floor from (1, 2.3, 0.75).
        let frame = ScanRecordingTests.room.recording.keyframes[16]
        #expect(ColourProjection.colour(of: SIMD3(1, 0, 0.75), in: frame) == SIMD3(150, 120, 90))
        #expect(ColourProjection.isVisible(SIMD3(1.1, 0, 0.9), in: frame))
        // Half a metre under the floor, and behind the camera.
        #expect(ColourProjection.colour(of: SIMD3(1, -0.5, 0.75), in: frame) == nil)
        #expect(ColourProjection.colour(of: SIMD3(1, 2.45, 0.75), in: frame) == nil)
        // On the floor, outside the picture.
        #expect(ColourProjection.colour(of: SIMD3(3.9, 0, 2.9), in: frame) == nil)
    }

    @Test func cameraSamplesConvertToSRGB() {
        #expect(ColourProjection.srgb(luma: 128, cb: 128, cr: 128) == SIMD3(128, 128, 128))
        #expect(ColourProjection.srgb(luma: 255, cb: 128, cr: 128) == SIMD3(255, 255, 255))
        #expect(ColourProjection.srgb(luma: 76, cb: 85, cr: 255) == SIMD3(254, 0, 0))
        #expect(ColourProjection.srgb(luma: 0, cb: 0, cr: 0) == SIMD3(0, 135, 0))
    }
}

@Suite struct AnchorAndDeviceTests {
    @Test func theStoreKeepsTheNewestVersionAndIgnoresBadOnes() {
        let id = UUID()
        var transform = matrix_identity_float4x4
        transform.columns.3 = SIMD4(10, 0, 0, 1)
        let first = MeshAnchorSnapshot(id: id, transform: transform, vertices: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)], faces: [0, 1, 2], classifications: [1])
        let second = MeshAnchorSnapshot(id: id, transform: transform, vertices: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(1, 1, 0)],
                                        faces: [0, 1, 2, 1, 3, 2], classifications: [1, 2])
        var store = MeshAnchorStore()
        store.update(first)
        store.update(second)
        store.update(MeshAnchorSnapshot(id: id, transform: transform, vertices: [], faces: [0, 1, 2]))
        #expect(store.anchors.count == 1 && store.triangleCount == 2)
        let world = store.worldMesh()
        #expect(world.positions == [SIMD3(10, 0, 0), SIMD3(11, 0, 0), SIMD3(10, 1, 0), SIMD3(11, 1, 0)])
        #expect(world.indices == [0, 1, 2, 1, 3, 2] && world.classes == [1, 2])
        // An anchor without classes means the union has none.
        store.update(MeshAnchorSnapshot(id: UUID(), transform: matrix_identity_float4x4, vertices: first.vertices, faces: [0, 1, 2]))
        #expect(store.worldMesh().classes.isEmpty && store.triangleCount == 3)
        store.remove(id)
        #expect(store.triangleCount == 1)
        store.removeAll()
        #expect(store.bounds == nil)
    }

    @Test func capabilitiesSayWhatAScanNeeds() {
        #expect(!ScanCapability.none.canScanRooms && ScanCapability.none.names.isEmpty)
        let lidar = ScanCapability(worldTracking: true, sceneDepth: true, sceneReconstruction: true, meshClassification: true)
        #expect(lidar.canScanRooms && lidar.names == ["lidar", "mesh", "mesh-classification"])
        #expect(!ScanCapability(worldTracking: true, sceneDepth: false, sceneReconstruction: false, meshClassification: false).canScanRooms)
    }

    @Test func heatAndBatteryWarnInWords() {
        #expect(DeviceConditions(thermal: .nominal, batteryLevel: 0.8, isCharging: false).warning == nil)
        #expect(DeviceConditions(thermal: .fair, batteryLevel: nil, isCharging: false).warning == nil)
        #expect(DeviceConditions(thermal: .serious, batteryLevel: 0.8, isCharging: false).warning == "The phone is getting hot. Tracking may slow down.")
        let critical = DeviceConditions(thermalState: .critical, batteryLevel: 0.05, isCharging: false)
        #expect(critical.shouldStop && critical.warning == "The phone is too hot. Finish the scan now.")
        #expect(DeviceConditions(thermal: .nominal, batteryLevel: 0.08, isCharging: false).warning == "The battery is at 8 percent. Finish soon.")
        #expect(DeviceConditions(thermal: .nominal, batteryLevel: 0.08, isCharging: true).warning == nil)
        #expect(DeviceConditions.Thermal.fair < .serious)
    }
}
