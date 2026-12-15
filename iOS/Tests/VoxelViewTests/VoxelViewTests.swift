import Foundation
import SVOReader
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
    static func aqueduct() throws -> OctreeFile {
        try OctreeFile(contentsOf: try #require(AppLaunch.fixture("Aqueduct.svo")))
    }

    @Test func theBundleHoldsEveryDemo() throws {
        let library = ViewerLibrary(folder: FileManager.default.temporaryDirectory.appendingPathComponent("viewer-\(UUID().uuidString)"))
        library.refresh()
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

    @Test func importingKeepsGoodFilesAndRefusesBadOnes() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("viewer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let library = ViewerLibrary(folder: scratch.appendingPathComponent("Octrees"))
        let source = try #require(AppLaunch.fixture("CubeLive.gen2.svo"))
        let first = try #require(library.importFile(from: source))
        let second = try #require(library.importFile(from: source))
        #expect(first.name == "CubeLive.gen2" && second.name == "CubeLive.gen2 2")
        #expect(library.files.count == 2 && library.message == nil)
        #expect(first.detail == "Version 2, depth 5, 8,532 cells")
        let protection = try FileManager.default.attributesOfItem(atPath: first.url.path)[.protectionKey] as? FileProtectionType
        #expect(protection == .complete || protection == nil)
        let bad = scratch.appendingPathComponent("Broken.svo")
        try Data("not an octree".utf8).write(to: bad)
        #expect(library.importFile(from: bad) == nil)
        #expect(library.message?.hasPrefix("Broken.svo was not added.") == true)
        #expect(library.files.count == 2)
        library.delete(first)
        #expect(library.files.map(\.name) == ["CubeLive.gen2 2"])
    }
}
