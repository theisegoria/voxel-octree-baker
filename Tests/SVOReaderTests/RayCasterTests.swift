import Foundation
import simd
import Testing
@testable import SVOReader

@Suite struct RayCasterTests {
    private func files() throws -> [(String, OctreeFile)] {
        [("aqueduct", try OctreeFile(contentsOf: Fixture.aqueduct)),
         ("cube", try OctreeFile(contentsOf: Fixture.cubeSecond)),
         ("shell", try OctreeFile(contentsOf: Fixture.shell)),
         ("cloud5", try OctreeFile(data: Synthetic.encode(Synthetic.cloud(depth: 5, count: 900, seed: 41), depth: 5))),
         ("cloud8", try OctreeFile(data: Synthetic.encode(Synthetic.cloud(depth: 8, count: 3_000, seed: 43), depth: 8)))]
    }

    /// The uniform walk repeats the reader's arithmetic, so hits must be identical to the bit.
    @Test func uniformWalkEqualsThePortableReaderOnEveryRay() throws {
        for (name, file) in try files() {
            let caster = OctreeRayCaster(file)
            var hits = 0
            for ray in rays(5_000, side: file.side, seed: 7) {
                let expected = file.cast(origin: ray.origin, direction: ray.direction)
                let actual = caster.cast(origin: ray.origin, direction: ray.direction, traversal: .uniform)
                if expected != actual {
                    Issue.record("\(name): \(ray) gave \(String(describing: actual)), reader \(String(describing: expected))")
                    return
                }
                if expected != nil { hits += 1 }
            }
            #expect(hits > 250, "\(name) had only \(hits) hits")
        }
    }

    @Test func uniformWalkLeavesLargeEmptyOctantsAtTiedCorners() throws {
        // The ray moves along all three axes at a corner. A face neighbour
        // touched only at that corner must not be reported as the first cell.
        for sign: Int32 in [-1, 1] {
            let near: Int32 = sign > 0 ? 511 : 512
            let far: Int32 = 1023 - near
            let target = SIMD3<Int32>(repeating: far)
            let decoy = SIMD3(far, near, near)
            let cells = [target: [UInt8](repeating: 24, count: 8), decoy: [UInt8](repeating: 75, count: 8)]
            let file = try OctreeFile(data: Synthetic.encode(cells, depth: 10))
            let caster = OctreeRayCaster(file)
            let p = SIMD3<Float>(repeating: sign > 0 ? 0.5 : 1023.5)
            let d = SIMD3<Float>(repeating: Float(sign))
            let hit = try #require(caster.cast(origin: p, direction: d, traversal: .uniform))
            #expect(hit.distance == 511.5)
            #expect(hit.attribute == file.leafIndex(x: Int(far), y: Int(far), z: Int(far)))
            for slope in [Float(1).nextDown, Float(1), Float(1).nextUp] {
                let direction = SIMD3(d.x, d.y * slope, d.z)
                let actual = caster.cast(origin: p, direction: direction, traversal: .uniform)
                let expected = file.cast(origin: p, direction: direction)
                #expect(actual == expected)
                #expect(actual?.distance.bitPattern == expected?.distance.bitPattern)
            }
        }
    }

    /// The skipping walk computes face crossings directly, so distances differ in the last bits and a ray
    /// through a cell corner may pick a neighbour. The test bounds both.
    @Test func skippingWalkAgreesWithThePortableReader() throws {
        for (name, file) in try files() {
            let caster = OctreeRayCaster(file)
            var hits = 0, different = 0, worst: Float = 0
            let all = rays(5_000, side: file.side, seed: 11)
            for ray in all {
                let expected = file.cast(origin: ray.origin, direction: ray.direction)
                let actual = caster.cast(origin: ray.origin, direction: ray.direction, traversal: .skipping)
                switch (expected, actual) {
                case (nil, nil): break
                case (let a?, let b?) where a.attribute == b.attribute:
                    hits += 1
                    worst = max(worst, abs(a.distance - b.distance))
                default: different += 1
                }
            }
            #expect(hits > 250, "\(name) had only \(hits) hits")
            #expect(worst <= 0.01, "\(name) worst distance error \(worst) cells")
            #expect(Double(different) <= Double(all.count) * 0.001, "\(name) had \(different) differing rays")
        }
    }

    @Test func axisRaysReportTheFirstOccupiedCell() throws {
        let file = try OctreeFile(contentsOf: Fixture.cubeFirst)
        let caster = OctreeRayCaster(file)
        for x in 0..<file.side { for y in 0..<file.side {
            var first: Int?
            for z in 0..<file.side where first == nil { if file.leafIndex(x: x, y: y, z: z) != nil { first = z } }
            let origin = SIMD3(Float(x) + 0.5, Float(y) + 0.5, -1), direction = SIMD3<Float>(0, 0, 1)
            for traversal in [OctreeRayCaster.Traversal.uniform, .skipping] {
                let hit = caster.cast(origin: origin, direction: direction, traversal: traversal)
                #expect((hit != nil) == (first != nil))
                if let hit, let first {
                    #expect(hit.distance == Float(first + 1))
                    #expect(hit.attribute == file.leafIndex(x: x, y: y, z: first))
                }
            }
            #expect(file.cast(origin: origin, direction: direction)?.distance == first.map { Float($0 + 1) })
        } }
    }

    @Test func degenerateRaysMiss() throws {
        let file = try OctreeFile(contentsOf: Fixture.cubeFirst)
        let caster = OctreeRayCaster(file)
        let cases: [(SIMD3<Float>, SIMD3<Float>)] = [
            (SIMD3(10, 10, 10), .zero), (SIMD3(.nan, 0, 0), SIMD3(1, 0, 0)), (SIMD3(0, 0, 0), SIMD3(.infinity, 0, 0)),
            (SIMD3(-5, 10, 10), SIMD3(-1, 0, 0)), (SIMD3(40, 40, 40), SIMD3(0, 1, 0)), (SIMD3(10, -3, 10), SIMD3(1, 0, 0))
        ]
        for (origin, direction) in cases {
            for traversal in [OctreeRayCaster.Traversal.uniform, .skipping] {
                #expect(caster.cast(origin: origin, direction: direction, traversal: traversal) == nil)
            }
            #expect(file.cast(origin: origin, direction: direction) == nil)
        }
        // A ray that starts inside an occupied cell hits it at distance zero.
        let inside = caster.cast(origin: SIMD3(0.5, 0.5, 0.5), direction: SIMD3(0, 0, 1), traversal: .skipping)
        #expect(inside?.distance == 0)
        #expect(inside == file.cast(origin: SIMD3(0.5, 0.5, 0.5), direction: SIMD3(0, 0, 1)))
    }
}

@Suite struct RendererAndCameraTests {
    @Test func smallImageMatchesTheReaderPixelForPixel() throws {
        for url in [Fixture.aqueduct, Fixture.cubeSecond, Fixture.shell] {
            let file = try OctreeFile(contentsOf: url)
            let camera = OrbitCamera.framing(file)
            let width = 40, height = 56
            let image = OctreeRenderer.image(of: file, camera: camera, width: width, height: height, traversal: .uniform)
            #expect(image.count == width * height * 4)
            var covered = 0
            for row in 0..<height { for column in 0..<width {
                let u = 2 * (Float(column) + 0.5) / Float(width) - 1, v = 1 - 2 * (Float(row) + 0.5) / Float(height)
                let ray = camera.ray(u: u, v: v, aspect: Float(width) / Float(height))
                var colour = OctreeShading.sky(v: v)
                if let hit = file.cast(origin: ray.origin, direction: ray.direction), let attribute = file.attribute(at: hit.attribute) {
                    covered += 1
                    colour = OctreeShading.colour(attribute.colour,
                                                  normal: OctreeShading.faceNormal(origin: ray.origin, direction: ray.direction, distance: hit.distance))
                }
                let at = (row * width + column) * 4
                let expected = (0..<3).map { UInt8(min(max(colour[$0] * 255, 0), 255).rounded()) } + [255]
                #expect(Array(image[at..<(at + 4)]) == expected, "pixel \(column),\(row)")
            } }
            // The framing camera keeps the model in view with sky around it.
            #expect(covered > width * height / 12 && covered < width * height * 9 / 10, "\(url.lastPathComponent) covered \(covered)")
            let skipping = OctreeRenderer.image(of: file, camera: camera, width: width, height: height)
            let differing = stride(from: 0, to: image.count, by: 4).filter { image[$0..<($0 + 4)] != skipping[$0..<($0 + 4)] }.count
            #expect(differing <= width * height / 100, "\(differing) pixels differ between the two walks")
            // The four screen edges stay clear at the starting view.
            for column in 0..<width { #expect(Array(image[(column * 4)..<(column * 4 + 3)]) != [0, 0, 0]) }
        }
        let clamped = OctreeRenderer.image(of: try OctreeFile(contentsOf: Fixture.cubeFirst), camera: OrbitCamera(target: .zero, distance: 10), width: 0, height: -4)
        #expect(clamped.count == 4)
    }

    @Test func faceNormalsPointBackAlongTheRay() {
        let down = OctreeShading.faceNormal(origin: SIMD3(2.5, 10, 2.5), direction: SIMD3(0, -1, 0), distance: 6)
        #expect(down == SIMD3(0, 1, 0))
        let side = OctreeShading.faceNormal(origin: SIMD3(-3, 2.3, 2.6), direction: simd_normalize(SIMD3(1, 0.01, 0.02)), distance: 5 / simd_normalize(SIMD3<Float>(1, 0.01, 0.02)).x)
        #expect(side == SIMD3(-1, 0, 0))
        #expect(OctreeShading.colour(SIMD3(1, 1, 1), normal: OctreeShading.light).x > OctreeShading.colour(SIMD3(1, 1, 1), normal: -OctreeShading.light).x)
    }

    @Test func cameraOrbitsZoomsPansAndResets() throws {
        let file = try OctreeFile(contentsOf: Fixture.cubeFirst)
        let start = OrbitCamera.framing(file)
        #expect(simd_distance(start.target, SIMD3(repeating: 10.5)) < 1e-4)
        #expect(abs(simd_length(start.forward) - 1) < 1e-5 && abs(simd_dot(start.forward, start.right)) < 1e-5)
        #expect(abs(simd_dot(start.up, start.forward)) < 1e-5 && start.up.y > 0)
        #expect(simd_distance(start.eye + start.forward * start.distance, start.target) < 1e-3)
        // The centre ray reaches the cube.
        let centre = start.ray(u: 0, v: 0, aspect: 0.46)
        #expect(file.cast(origin: centre.origin, direction: centre.direction) != nil)

        var camera = start
        camera.orbit(yaw: 0.4, pitch: 10)
        #expect(camera.pitch == OrbitCamera.pitchLimit)
        #expect(abs(camera.yaw - (start.yaw + 0.4)) < 1e-5)
        #expect(simd_distance(camera.target, start.target) == 0 && camera.distance == start.distance)
        camera.orbit(yaw: 0, pitch: -10)
        #expect(camera.pitch == -OrbitCamera.pitchLimit)
        #expect(camera.up.y > 0)
        camera.orbit(yaw: .nan, pitch: 1)
        #expect(camera.pitch == -OrbitCamera.pitchLimit)

        camera = start
        camera.zoom(by: 2)
        #expect(abs(camera.distance - start.distance / 2) < 1e-3)
        #expect(abs(camera.zoom(relativeTo: start) - 2) < 1e-4)
        camera.zoom(by: 1e9)
        #expect(camera.distance == start.minimumDistance)
        camera.zoom(by: 1e-9)
        #expect(camera.distance == start.maximumDistance)
        camera.zoom(by: 0)
        camera.zoom(by: -.infinity)
        #expect(camera.distance == start.maximumDistance)

        camera = start
        camera.pan(x: 0.25, y: -0.5)
        let moved = camera.target - start.target
        #expect(abs(simd_dot(moved, start.forward)) < 1e-3)
        let height = 2 * start.distance * tan(start.verticalFieldOfView / 2)
        #expect(abs(simd_dot(moved, start.right) - 0.25 * height) < 1e-2 && abs(simd_dot(moved, start.up) + 0.5 * height) < 1e-2)
        #expect(camera.yaw == start.yaw && camera.distance == start.distance)
        camera = OrbitCamera.framing(file)
        #expect(camera == start)
    }

    @Test func aCameraInMetresLooksAtTheSameCellsInGridUnits() throws {
        let file = try OctreeFile(contentsOf: Fixture.aqueduct)
        // One metre in front of the middle of the occupied cells, looking back at it.
        let centre = (file.occupiedBoundsMinimum + file.occupiedBoundsMaximum) / 2
        let world = OctreeCamera(eye: centre + SIMD3(0, 0, 2), forward: SIMD3(0, 0, -1), right: SIMD3(1, 0, 0), up: SIMD3(0, 1, 0), verticalFieldOfView: 1)
        let grid = world.inGrid(of: file)
        #expect(grid.forward == world.forward && grid.right == world.right)
        #expect(grid.up == world.up && grid.verticalFieldOfView == 1)
        #expect(simd_distance(file.worldPosition(ofGrid: grid.eye), world.eye) < 1e-5)
        // The deck of the aqueduct runs the full width at 0.645 m, so a level ray at that height hits it about 2 m away less half its depth.
        let eye = SIMD3(centre.x, file.origin.y + 0.035 + 0.645, centre.z + 2)
        let level = OctreeCamera(eye: eye, forward: SIMD3(0, 0, -1), right: SIMD3(1, 0, 0), up: SIMD3(0, 1, 0)).inGrid(of: file)
        let hit = try #require(OctreeRayCaster(file).cast(origin: level.eye, direction: level.forward, traversal: .skipping))
        #expect(abs(hit.distance * file.cellSize - (2 - 0.22)) < 0.06)
        // In metres without the conversion the same ray starts inside the grid's corner and sees something else or nothing.
        let image = OctreeRenderer.image(of: file, camera: world.inGrid(of: file), width: 32, height: 32, clearSky: true)
        let hits = (0..<1_024).filter { image[$0 * 4 + 3] != 0 }.count
        #expect(hits > 60 && hits < 700)
    }
}

@Suite struct WorldRayTests {
    private func fixture() throws -> OctreeFile {
        try OctreeFile(data: Synthetic.encode([
            SIMD3(1, 1, 1): [84, 30, 8, 92, 127, 126, 7, 2],
            SIMD3(2, 1, 1): [99, 14, 5, 60, 12, 20, 1, 8]
        ], depth: 2))
    }

    @Test func worldHitReportsMetricPositionAndMaterialAtInclusiveLimit() throws {
        let file = try fixture()
        let eye = SIMD3<Double>(-0.625, 1.25, 2.375)
        let down = SIMD3<Double>(0, -7, 0)
        #expect(file.castWorld(origin: eye, direction: down, maxDistance: 0.75.nextDown) == nil)
        let hit = try #require(file.castWorld(origin: eye, direction: down, maxDistance: 0.75))
        #expect(hit.cell == SIMD3(1, 1, 1))
        #expect(hit.entryFaces == SIMD3(0, 1, 0))
        #expect(hit.position == SIMD3(-0.625, 0.5, 2.375))
        #expect(hit.distance == 0.75)
        #expect(hit.attribute.red == 84 && hit.attribute.roughness == 92 && hit.attribute.emission == 2)
        for scale in [Double.leastNonzeroMagnitude, 0.25, 16, Double.greatestFiniteMagnitude] {
            #expect(file.castWorld(origin: eye, direction: SIMD3(0, -scale, 0), maxDistance: 4) == hit)
        }
    }

    @Test func sharedFacesChooseTheVoxelAheadAndKeepTinyIntervals() throws {
        let file = try fixture()
        let plane = SIMD3<Double>(-0.5, 0.375, 2.375)
        let positive = SIMD3<Double>(1, 0, 0)
        let left = try #require(file.castWorld(origin: plane, direction: -positive, maxDistance: 0))
        let right = try #require(file.castWorld(origin: plane, direction: positive, maxDistance: 0))
        #expect(left.cell.x == 1 && left.entryFaces.x == 1 && left.attribute.red == 84)
        #expect(right.cell.x == 2 && right.entryFaces.x == -1 && right.attribute.red == 99)
        let parallel = try #require(file.castWorld(origin: plane, direction: SIMD3(0, 1, 0), maxDistance: 0))
        #expect(parallel.cell.x == 2 && parallel.entryFaces == .zero)
        var inside = plane
        inside.x = inside.x.nextDown
        let thin = try #require(file.castWorld(origin: inside, direction: positive, maxDistance: 1))
        #expect(thin.cell.x == 1 && thin.entryFaces == .zero && thin.position == inside && thin.distance == 0)
        let far = SIMD3<Double>(-0.625, 1.25, 2.5)
        #expect(file.castWorld(origin: far, direction: SIMD3(0, -1, 0), maxDistance: 2) == nil)
    }

    @Test func tiedCrossingsStepAllAxesAndRejectTouches() throws {
        let file = try fixture()
        let diag = SIMD3<Double>(repeating: 1)
        let entry = try #require(file.castWorld(origin: SIMD3(-1, 0, 2), direction: diag, maxDistance: 1))
        #expect(entry.cell == SIMD3(1, 1, 1) && entry.entryFaces == SIMD3(repeating: -1))
        #expect(entry.position == SIMD3(-0.75, 0.25, 2.25))
        #expect(abs(entry.distance - sqrt(3.0) / 4) < 1e-14)
        let reverse = try #require(file.castWorld(origin: SIMD3(0, 1, 3), direction: -diag, maxDistance: 2))
        #expect(reverse.cell == entry.cell && reverse.entryFaces == SIMD3(repeating: 1))
        let edge = try #require(file.castWorld(origin: SIMD3(-1, 0, 2.375), direction: SIMD3(1, 1, 0), maxDistance: 2))
        #expect(edge.entryFaces == SIMD3(-1, -1, 0))
        #expect(file.castWorld(origin: SIMD3(-1, 0.5, 2.375), direction: SIMD3(1, -1, 0), maxDistance: 2) == nil)
        #expect(file.castWorld(origin: SIMD3(-2, 1, 2), direction: SIMD3(1, -1, 0), maxDistance: 2) == nil)
    }

    @Test func invalidWorldRequestsFailBeforeReading() throws {
        let file = try fixture()
        let origin = SIMD3<Double>(-0.625, 0.375, 2.375)
        let direction = SIMD3<Double>(0, 1, 0)
        #expect(file.castWorld(origin: origin, direction: .zero, maxDistance: 3) == nil)
        #expect(file.castWorld(origin: origin, direction: direction, maxDistance: -1) == nil)
        for bad in [Double.nan, .infinity, -.infinity] {
            #expect(file.castWorld(origin: origin, direction: direction, maxDistance: bad) == nil)
            #expect(file.castWorld(origin: SIMD3(bad, 0, 0), direction: direction, maxDistance: 3) == nil)
            #expect(file.castWorld(origin: origin, direction: SIMD3(0, bad, 0), maxDistance: 3) == nil)
        }
    }

    @Test func worldHitsFollowTheSelectedStreamGeneration() throws {
        let solid = try OctreeFile(contentsOf: Fixture.cubeFirst)
        let cut = try OctreeFile(contentsOf: Fixture.cubeSecond)
        let centre = SIMD3<Double>(repeating: 0.5)
        let up = SIMD3<Double>(0, 1, 0)
        let initial = try #require(solid.castWorld(origin: centre, direction: up, maxDistance: 0))
        #expect(initial.distance == 0 && initial.entryFaces == .zero)
        #expect(cut.castWorld(origin: centre, direction: up, maxDistance: 0.1) == nil)
        let ceiling = try #require(cut.castWorld(origin: centre, direction: up, maxDistance: 1))
        #expect(ceiling.entryFaces == SIMD3(0, -1, 0))
        #expect(abs(ceiling.distance - 0.225) < 1e-6)
        let index = try #require(cut.leafIndex(x: Int(ceiling.cell.x), y: Int(ceiling.cell.y), z: Int(ceiling.cell.z)))
        #expect(cut.attribute(at: index) == ceiling.attribute)
    }
}
