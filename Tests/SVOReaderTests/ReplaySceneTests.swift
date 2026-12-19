import Foundation
import Metal
import Testing
import simd
@testable import SVOReader

private let files = [Fixture.aqueduct, Fixture.cubeFirst, Fixture.cubeSecond, Fixture.shell]

/// Three perspective views from different sides, offset from exact grid planes.
private func cameras(_ file: OctreeFile) -> [OctreeCamera] {
    let centre = (file.occupiedBoundsMinimum + file.occupiedBoundsMaximum) * 0.5
    let offset = SIMD3<Float>(0.173, 0.389, 0.243) * file.cellSize
    let distance = simd_reduce_max(file.occupiedBoundsMaximum - file.occupiedBoundsMinimum) * 1.63
    return [SIMD3<Float>(0, 0, -1), SIMD3(-1, 0, 0), SIMD3(0, 0, 1)].map { forward in
        OctreeCamera(eye: centre + offset - distance * forward, forward: forward,
                     right: simd_cross(forward, SIMD3(0, 1, 0)), up: SIMD3(0, 1, 0), verticalFieldOfView: .pi / 3)
    }
}

@Suite struct ReplaySceneTests {
    @Test func theAnchorStaysAtTheBottomCentreDuringRotationAndScaling() throws {
        for url in files {
            let file = try OctreeFile(contentsOf: url)
            var pose = OctreePlacement(file)
            var camera = cameras(file)[0]
            #expect(pose.gridCamera(camera, file: file) == camera.inGrid(of: file))
            let sky = pose.place(camera: camera, u: 0, v: 0.4, aspect: 0.75)
            #expect(!sky)
            let floor = pose.place(camera: camera, u: 0.2, v: -0.3, aspect: 0.75)
            #expect(floor)
            #expect(pose.anchor.y == file.occupiedBoundsMinimum.y)
            camera.eye = pose.anchor
            pose.turn(by: .pi / 2)
            pose.resize(by: 2)
            let grid = pose.gridCamera(camera, file: file)
            #expect(simd_distance(grid.eye, (pose.pivot - file.origin) / file.cellSize) < 0.00001)
            #expect(simd_distance(grid.forward, SIMD3(1, 0, 0)) < 0.00001)
            pose.fitToTable()
            #expect(abs(pose.scale * pose.longestSide - 0.5) < 1e-6)
            pose.trueSize()
            #expect(pose.scale == 1)
            pose.reset()
            #expect(pose == OctreePlacement(file))
        }
    }

    @Test func projectionAndForegroundDepthUseDifferentUnits() throws {
        let file = try OctreeFile(contentsOf: Fixture.cubeFirst)
        let scene = ReplayScene(file: file, camera: cameras(file)[0], placement: OctreePlacement(file))
        let heading = simd_normalize(SIMD3<Float>(0.6, 0, -0.8))
        let z = scene.axialDepth(distance: 50, direction: heading)
        #expect(abs(z - 2) < 1e-6)
        let expected = (10_000.0 * 2 - 100) / ((10_000.0 - 0.01) * 2)
        #expect(abs(Double(ReplayScene.projectedDepth(z)) - expected) < 1e-6)
        #expect(ReplayDepth(width: 0, height: 1, metres: []) == nil)
        #expect(ReplayDepth(width: 2, height: 2, metres: [1]) == nil)
        let invalid = try #require(ReplayDepth(width: 3, height: 1, metres: [.nan, -1, .infinity]))
        #expect(invalid.metres == [0, 0, 0])
    }

    @Test func simulatedHalfWallHidesExactlyHalfOfASymmetricCube() throws {
        let file = try OctreeFile(contentsOf: Fixture.cubeFirst)
        var camera = cameras(file)[0]
        camera.eye = (file.occupiedBoundsMinimum + file.occupiedBoundsMaximum) / 2 + SIMD3(0, 0, 2)
        let scene = ReplayScene(file: file, camera: camera, placement: OctreePlacement(file), depth: .halfWall)
        var covered = 0, visible = 0
        for y in 0..<64 {
            for x in 0..<64 {
                let ray = scene.grid.ray(u: (Float(x) + 0.5) / 32 - 1, v: 1 - (Float(y) + 0.5) / 32, aspect: 1)
                guard let hit = file.cast(origin: ray.origin, direction: ray.direction) else { continue }
                let wall = ReplayDepth.halfWall.sample(x: x, y: y, width: 64, height: 64)
                if wall > 0 && wall <= scene.axialDepth(distance: hit.distance, direction: ray.direction) {
                    covered += 1
                } else { visible += 1 }
            }
        }
        #expect(covered == visible && visible > 0)
    }
}

@Suite struct ReplayMetalTests {
    /// Runs windowless. A missing Metal device is a failure when this gate is explicitly requested.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SVO_VIEW_METAL"] == "1"))
    func offscreenViewerMatchesThePortableReader() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let root = Fixture.folder.deletingLastPathComponent().deletingLastPathComponent()
        let kernel = try String(contentsOf: root.appendingPathComponent("Runtime/svo_cast.metal"), encoding: .utf8)
        let source = try String(contentsOf: root.appendingPathComponent("iOS/Shared/ViewCast.metal"), encoding: .utf8)
            .replacingOccurrences(of: "#include \"../../Runtime/svo_cast.metal\"", with: kernel)
        let options = MTLCompileOptions()
        options.mathMode = .safe
        options.mathFloatingPointFunctions = .precise
        let library = try device.makeLibrary(source: source, options: options)
        func texture(_ format: MTLPixelFormat) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: 64, height: 64, mipmapped: false)
            desc.storageMode = .shared
            desc.usage = .shaderWrite
            return try #require(device.makeTexture(descriptor: desc))
        }
        let colour = try texture(.rgba8Unorm), cells = try texture(.r32Uint)
        func read<T>(_ texture: MTLTexture, _ initial: T) -> [T] {
            var result = [T](repeating: initial, count: 4096)
            result.withUnsafeMutableBytes {
                texture.getBytes($0.baseAddress!, bytesPerRow: 256, from: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0)
            }
            return result
        }

        for url in files {
            let file = try OctreeFile(contentsOf: url)
            let renderer = try #require(ReplayMetal(device: device, library: library, file: file))
            for (index, camera) in cameras(file).enumerated() {
                let scene = ReplayScene(file: file, camera: camera, placement: OctreePlacement(file))
                let command = try #require(renderer.encode(scene, into: colour, cells: cells))
                command.commit()
                command.waitUntilCompleted()
                try #require(command.status == .completed)
                let rgb = read(colour, SIMD4<UInt8>.zero), ids = read(cells, UInt32.max)
                let projected = read(try #require(renderer.projectedDepth), Float.zero)
                var mismatches = 0, hits = 0, worst: Float = 0
                var reference = [SIMD4<UInt8>](repeating: .zero, count: 4096)
                var visible = [SIMD4<UInt8>](repeating: .zero, count: 4096)
                for pixel in 0..<4096 {
                    let ray = scene.grid.ray(u: (Float(pixel % 64) + 0.5) / 32 - 1,
                                             v: 1 - (Float(pixel / 64) + 0.5) / 32, aspect: 1)
                    if ids[pixel] != .max { visible[pixel] = rgb[pixel] }
                    guard let hit = file.cast(origin: ray.origin, direction: ray.direction),
                          let bytes = file.attribute(at: hit.attribute) else {
                        if ids[pixel] != .max || projected[pixel] != 1 { mismatches += 1 }
                        continue
                    }
                    hits += 1
                    let z = Double(hit.distance * file.cellSize * simd_dot(scene.grid.forward, ray.direction))
                    let expected = Float((10_000.0 * z - 100.0) / ((10_000.0 - 0.01) * z))
                    worst = max(worst, abs(expected - projected[pixel]))
                    reference[pixel] = SIMD4(bytes.red, bytes.green, bytes.blue, 255)
                    if ids[pixel] != hit.attribute || rgb[pixel] != reference[pixel] {
                        if mismatches < 8 {
                            print("pixel \(pixel % 64),\(pixel / 64) CPU leaf \(hit.attribute), Metal \(ids[pixel])")
                        }
                        mismatches += 1
                    }
                }
                if url == Fixture.aqueduct {
                    // Mask the procedural room on both paths. A leaked ray still
                    // differs from a hit even if the room and cell have equal RGB.
                    #expect(reference == visible)
                    if let folder = ProcessInfo.processInfo.environment["SVO_REPLAY_IMAGES"] {
                        for (name, pixels) in [("cpu", reference), ("metal", visible)] {
                            var image = Data("P6\n64 64\n255\n".utf8)
                            for p in pixels { image.append(contentsOf: [p.x, p.y, p.z]) }
                            try image.write(to: URL(fileURLWithPath: folder)
                                .appendingPathComponent("aqueduct-\(index)-\(name).ppm"), options: .withoutOverwriting)
                        }
                    }
                }
                print("\(url.lastPathComponent) camera \(index) rays 4096 hits \(hits) mismatches \(mismatches) max depth error \(worst)")
                #expect(hits > 0 && hits < 4096)
                #expect(mismatches == 0)
                #expect(worst <= 1e-6)
            }
            if url == Fixture.cubeFirst {
                var camera = cameras(file)[0]
                camera.eye = (file.occupiedBoundsMinimum + file.occupiedBoundsMaximum) / 2 + SIMD3(0, 0, 2)
                var visible = [Int]()
                for wall in [nil, ReplayDepth.halfWall] {
                    let scene = ReplayScene(file: file, camera: camera, placement: OctreePlacement(file), depth: wall)
                    let command = try #require(renderer.encode(scene, into: colour, cells: cells))
                    command.commit()
                    command.waitUntilCompleted()
                    try #require(command.status == .completed)
                    let ids = read(cells, UInt32.max)
                    visible.append(ids.filter { $0 != .max }.count)
                    if wall != nil { #expect(ids.indices.allSatisfy { $0 % 64 >= 32 || ids[$0] == .max }) }
                }
                #expect(visible[0] > 0 && visible[0] == 2 * visible[1])
            }
        }
    }
}
