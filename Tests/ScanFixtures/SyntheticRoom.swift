import CompanionFormat
import Foundation
import ScanCore
import simd

/// The synthetic room fixture of Voxel Scan: a 4 by 2.5 by 3 m box room with a table and four coloured walls, cut into
/// overlapping fake mesh anchors with 1 cm of noise, and 30 keyframes rendered from the known colours.
///
/// Everything is built from additions, multiplications, divisions and square roots, so the bytes do not depend on a
/// maths library. `iOS/Fixtures/Room.scanrec` is `SyntheticRoom.build().recording.encoded()`.
public enum SyntheticRoom {
    public static let size = SIMD3<Float>(4, 2.5, 3)
    public static let tableMinimum = SIMD3<Float>(1.5, 0, 1), tableMaximum = SIMD3<Float>(2.5, 0.75, 2)
    public static let step: Float = 0.25
    public static let noiseM: Float = 0.01
    public static let keyframeCount = 30

    /// `ARMeshClassification` raw values.
    public enum Class: UInt8, Sendable { case none = 0, wall, floor, ceiling, table }

    public struct Surface: Sendable {
        public let name: String
        public let colour: SIMD3<UInt8>
        public let kind: Class
        let origin: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>
        /// Points into the room, the side a camera sees.
        var normal: SIMD3<Float> { simd_normalize(simd_cross(u, v)) }
    }

    public static let surfaces: [Surface] = [
        Surface(name: "floor", colour: SIMD3(150, 120, 90), kind: .floor, origin: SIMD3(0, 0, 0), u: SIMD3(0, 0, 3), v: SIMD3(4, 0, 0)),
        Surface(name: "ceiling", colour: SIMD3(235, 235, 228), kind: .ceiling, origin: SIMD3(0, 2.5, 0), u: SIMD3(4, 0, 0), v: SIMD3(0, 0, 3)),
        Surface(name: "wall x=0", colour: SIMD3(200, 60, 50), kind: .wall, origin: SIMD3(0, 0, 0), u: SIMD3(0, 2.5, 0), v: SIMD3(0, 0, 3)),
        Surface(name: "wall x=4", colour: SIMD3(60, 160, 80), kind: .wall, origin: SIMD3(4, 0, 0), u: SIMD3(0, 0, 3), v: SIMD3(0, 2.5, 0)),
        Surface(name: "wall z=0", colour: SIMD3(60, 90, 200), kind: .wall, origin: SIMD3(0, 0, 0), u: SIMD3(4, 0, 0), v: SIMD3(0, 2.5, 0)),
        Surface(name: "wall z=3", colour: SIMD3(220, 190, 60), kind: .wall, origin: SIMD3(0, 0, 3), u: SIMD3(0, 2.5, 0), v: SIMD3(4, 0, 0)),
        Surface(name: "table top", colour: SIMD3(110, 70, 45), kind: .table, origin: SIMD3(1.5, 0.75, 1), u: SIMD3(0, 0, 1), v: SIMD3(1, 0, 0)),
        Surface(name: "table x-", colour: SIMD3(110, 70, 45), kind: .table, origin: SIMD3(1.5, 0, 1), u: SIMD3(0, 0, 1), v: SIMD3(0, 0.75, 0)),
        Surface(name: "table x+", colour: SIMD3(110, 70, 45), kind: .table, origin: SIMD3(2.5, 0, 1), u: SIMD3(0, 0.75, 0), v: SIMD3(0, 0, 1)),
        Surface(name: "table z-", colour: SIMD3(110, 70, 45), kind: .table, origin: SIMD3(1.5, 0, 1), u: SIMD3(0, 0.75, 0), v: SIMD3(1, 0, 0)),
        Surface(name: "table z+", colour: SIMD3(110, 70, 45), kind: .table, origin: SIMD3(1.5, 0, 2), u: SIMD3(1, 0, 0), v: SIMD3(0, 0.75, 0))
    ]

    /// The distinct colours a perfect palette holds.
    public static var colours: [SIMD3<UInt8>] {
        var seen = [SIMD3<UInt8>]()
        for surface in surfaces where !seen.contains(surface.colour) { seen.append(surface.colour) }
        return seen
    }

    public struct Room: Sendable {
        public let recording: ScanRecording
        /// The known colour of every face of the final version of each anchor.
        public let truth: [UUID: [SIMD3<UInt8>]]

        /// The final anchors as one world mesh, in the order `MeshAnchorStore.worldMesh()` gives, with each triangle's known colour.
        public func worldMesh() -> (mesh: ScanMesh, colours: [SIMD3<UInt8>]) {
            var store = MeshAnchorStore()
            for event in recording.anchors { store.update(event.snapshot) }
            let world = store.worldMesh()
            let colours = store.anchors.values.sorted { $0.id.uuidString < $1.id.uuidString }.flatMap { truth[$0.id] ?? [] }
            return (ScanMesh(positions: world.positions, indices: world.indices, classes: world.classes), colours)
        }

        public var views: [ScanView] { recording.keyframes.map(ScanView.init) }
    }

    private struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
            return z ^ (z >> 31)
        }
        /// −1 to 1.
        mutating func signed() -> Float { Float(next() >> 40) / Float(1 << 23) - 1 }
    }

    private struct Triangle {
        let corners: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
        let surface: Int
        var centre: SIMD3<Float> { (corners.0 + corners.1 + corners.2) / 3 }
    }

    private static func triangles() -> [Triangle] {
        var result = [Triangle]()
        for (index, surface) in surfaces.enumerated() {
            let columns = Int((simd_length(surface.u) / step).rounded()), rows = Int((simd_length(surface.v) / step).rounded())
            let du = surface.u / Float(columns), dv = surface.v / Float(rows)
            for row in 0..<rows {
                for column in 0..<columns {
                    let a = surface.origin + du * Float(column) + dv * Float(row)
                    let centre = a + (du + dv) / 2
                    // The table stands on the floor, so the floor under it was never seen.
                    if surface.kind == .floor, centre.x > tableMinimum.x, centre.x < tableMaximum.x, centre.z > tableMinimum.z, centre.z < tableMaximum.z { continue }
                    result.append(Triangle(corners: (a, a + du, a + du + dv), surface: index))
                    result.append(Triangle(corners: (a, a + du + dv, a + dv), surface: index))
                }
            }
        }
        return result
    }

    /// Camera to world for a camera at `eye` looking at `target`.
    static func camera(eye: SIMD3<Float>, target: SIMD3<Float>) -> simd_float4x4 {
        let forward = simd_normalize(target - eye)
        let reference = abs(forward.y) > 0.9 ? SIMD3<Float>(0, 0, -1) : SIMD3<Float>(0, 1, 0)
        let right = simd_normalize(simd_cross(forward, reference))
        let up = simd_cross(right, forward)
        return simd_float4x4(SIMD4(right, 0), SIMD4(up, 0), SIMD4(-forward, 0), SIMD4(eye, 1))
    }

    /// Where the 30 keyframes stand and look.
    static var cameraPath: [(eye: SIMD3<Float>, target: SIMD3<Float>)] {
        var path = [(eye: SIMD3<Float>, target: SIMD3<Float>)]()
        // Each wall from two places near the opposite side, low and high.
        for (eyes, wall) in [([SIMD3<Float>(3.4, 0, 0.8), SIMD3(3.4, 0, 2.2)], SIMD3<Float>(0, 0, 0)), ([SIMD3(0.6, 0, 0.8), SIMD3(0.6, 0, 2.2)], SIMD3(4, 0, 0)),
                             ([SIMD3(1.0, 0, 2.6), SIMD3(3.0, 0, 2.6)], SIMD3(0, 0, -1)), ([SIMD3(1.0, 0, 0.4), SIMD3(3.0, 0, 0.4)], SIMD3(0, 0, 4))] {
            for eye in eyes {
                for height in [Float(0.7), 1.8] {
                    let target = wall.z == 0 ? SIMD3(wall.x, height, eye.z) : SIMD3(eye.x, height, wall.z < 0 ? 0 : 3)
                    path.append((SIMD3(eye.x, 1.25, eye.z), target))
                }
            }
        }
        // The floor and the table top from above, the ceiling from below, in quadrants.
        for (x, z) in [(Float(1), Float(0.75)), (3, 0.75), (1, 2.25), (3, 2.25)] {
            path.append((SIMD3(x, 2.3, z), SIMD3(x, 0, z)))
            path.append((SIMD3(x, 0.2, z), SIMD3(x, 2.5, z)))
        }
        // The table's four sides, and two views across the room.
        for eye in [SIMD3<Float>(0.3, 0.6, 1.5), SIMD3(3.7, 0.6, 1.5), SIMD3(2, 0.6, 0.15), SIMD3(2, 0.6, 2.85)] {
            path.append((eye, SIMD3(2, 0.35, 1.5)))
        }
        path.append((SIMD3(0.4, 1.6, 0.4), SIMD3(2, 0.75, 1.5)))
        path.append((SIMD3(3.6, 1.6, 2.6), SIMD3(2, 0.75, 1.5)))
        return path
    }

    /// The surface a ray from inside the room meets first, and the distance to it.
    static func trace(origin: SIMD3<Float>, direction: SIMD3<Float>) -> (surface: Int, distance: Float)? {
        var best: (surface: Int, distance: Float)?
        for (index, surface) in surfaces.enumerated() {
            let normal = surface.normal
            let facing = simd_dot(direction, normal)
            // Surfaces are seen from the side their normal points to.
            guard facing < -1e-6 else { continue }
            let distance = simd_dot(surface.origin - origin, normal) / facing
            guard distance > 1e-4, distance < (best?.distance ?? .infinity) else { continue }
            let local = origin + direction * distance - surface.origin
            let s = simd_dot(local, surface.u) / simd_length_squared(surface.u), t = simd_dot(local, surface.v) / simd_length_squared(surface.v)
            if s >= 0, s <= 1, t >= 0, t <= 1 { best = (index, distance) }
        }
        return best
    }

    /// One keyframe: every pixel centre traced into the room.
    static func render(_ worldFromCamera: simd_float4x4, timestamp: Double) -> Keyframe {
        let depthK = CameraIntrinsics(fx: 46, fy: 46, cx: 32, cy: 24, width: 64, height: 48)
        let colourK = depthK.scaled(toWidth: 96, height: 72)
        let eye = SIMD3(worldFromCamera.columns.3.x, worldFromCamera.columns.3.y, worldFromCamera.columns.3.z)
        func ray(_ x: Int, _ y: Int, _ k: CameraIntrinsics) -> (direction: SIMD3<Float>, cosine: Float) {
            let local = SIMD3((Float(x) + 0.5 - k.cx) / k.fx, -(Float(y) + 0.5 - k.cy) / k.fy, -1)
            let world = worldFromCamera * SIMD4(local, 0)
            return (simd_normalize(SIMD3(world.x, world.y, world.z)), 1 / simd_length(local))
        }
        var rgb = [UInt8](repeating: 0, count: colourK.width * colourK.height * 3)
        for y in 0..<colourK.height {
            for x in 0..<colourK.width {
                guard let hit = trace(origin: eye, direction: ray(x, y, colourK).direction) else { continue }
                let colour = surfaces[hit.surface].colour, at = (y * colourK.width + x) * 3
                rgb[at] = colour.x
                rgb[at + 1] = colour.y
                rgb[at + 2] = colour.z
            }
        }
        var depth = [Float](repeating: 0, count: depthK.width * depthK.height)
        for y in 0..<depthK.height {
            for x in 0..<depthK.width {
                let r = ray(x, y, depthK)
                if let hit = trace(origin: eye, direction: r.direction) { depth[y * depthK.width + x] = hit.distance * r.cosine }
            }
        }
        return Keyframe(timestamp: timestamp, worldFromCamera: worldFromCamera, colourIntrinsics: colourK, rgb: rgb,
                        depthIntrinsics: depthK, depthM: depth, confidence: [UInt8](repeating: 2, count: depth.count))
    }

    public static func build() -> Room {
        let all = triangles()
        // Anchors are 2 m blocks that also take every triangle within 25 cm of their edge, as real anchors overlap.
        let block: Float = 2, overlap: Float = 0.25
        var events = [ScanRecording.AnchorEvent](), truth = [UUID: [SIMD3<UInt8>]]()
        var number: UInt8 = 0
        for bz in 0..<2 {
            for bx in 0..<2 {
                let low = SIMD3(Float(bx) * block - overlap, -1, Float(bz) * block - overlap)
                let high = SIMD3(Float(bx + 1) * block + overlap, 4, Float(bz + 1) * block + overlap)
                let members = all.filter { $0.centre.x >= low.x && $0.centre.x < high.x && $0.centre.z >= low.z && $0.centre.z < high.z }
                guard !members.isEmpty else { continue }
                number += 1
                let id = UUID(uuid: (0x56, 0x53, 0x43, 0x4E, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, number))
                // A quarter turn about Y built from exact numbers (0.8, 0.6), and the block's corner.
                let c: Float = bx == bz ? 0.8 : 0.6, s: Float = bx == bz ? 0.6 : 0.8
                let transform = simd_float4x4(SIMD4(c, 0, -s, 0), SIMD4(0, 1, 0, 0), SIMD4(s, 0, c, 0), SIMD4(Float(bx) * block, 0, Float(bz) * block, 1))
                let inverse = transform.inverse
                // The anchor arrives twice: an early version and the final one, each with its own noise.
                for version in 0..<2 {
                    var random = Random(state: UInt64(number) * 1_000 + UInt64(version))
                    var vertices = [SIMD3<Float>](), faces = [UInt32]()
                    for triangle in members {
                        for corner in [triangle.corners.0, triangle.corners.1, triangle.corners.2] {
                            let noisy = corner + SIMD3(random.signed(), random.signed(), random.signed()) * (noiseM / Float(3).squareRoot())
                            let local = inverse * SIMD4(noisy, 1)
                            faces.append(UInt32(vertices.count))
                            vertices.append(SIMD3(local.x, local.y, local.z))
                        }
                    }
                    let snapshot = MeshAnchorSnapshot(id: id, transform: transform, vertices: vertices, faces: faces,
                                                      classifications: members.map { surfaces[$0.surface].kind.rawValue })
                    events.append(.init(timestamp: version == 0 ? 0.25 * Double(number) : 9 + 0.25 * Double(number), snapshot: snapshot))
                }
                truth[id] = members.map { surfaces[$0.surface].colour }
            }
        }
        let keyframes = cameraPath.enumerated().map { index, pose in
            render(camera(eye: pose.eye, target: pose.target), timestamp: 1 + 0.5 * Double(index))
        }
        return Room(recording: ScanRecording(anchors: events, keyframes: keyframes), truth: truth)
    }
}

extension ScanView {
    /// A stored keyframe as the plain values the triangle colour step takes.
    public init(_ keyframe: Keyframe) {
        self.init(worldFromCamera: keyframe.worldFromCamera, colourIntrinsics: keyframe.colourIntrinsics.vector,
                  colourWidth: keyframe.colourIntrinsics.width, colourHeight: keyframe.colourIntrinsics.height, rgb: keyframe.rgb,
                  depthIntrinsics: keyframe.depthIntrinsics.vector, depthWidth: keyframe.depthIntrinsics.width,
                  depthHeight: keyframe.depthIntrinsics.height, depthM: keyframe.depthM)
    }
}

extension SyntheticRoom {
    /// `iOS/Fixtures/Room.scanrec` in this checkout.
    public static func fixtureURL(file: String = #filePath) -> URL {
        URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("iOS/Fixtures/Room.scanrec")
    }

    /// The known colour of the surface a world point lies on, or nil when it is more than `tolerance` from every surface.
    public static func colour(at world: SIMD3<Float>, tolerance: Float = 0.03) -> SIMD3<UInt8>? {
        var best: (distance: Float, colour: SIMD3<UInt8>)?
        for surface in surfaces {
            let local = world - surface.origin
            let distance = abs(simd_dot(local, surface.normal))
            let s = simd_dot(local, surface.u) / simd_length_squared(surface.u), t = simd_dot(local, surface.v) / simd_length_squared(surface.v)
            let padS = tolerance / simd_length(surface.u), padT = tolerance / simd_length(surface.v)
            guard distance <= tolerance, s >= -padS, s <= 1 + padS, t >= -padT, t <= 1 + padT, distance < (best?.distance ?? .infinity) else { continue }
            best = (distance, surface.colour)
        }
        return best?.colour
    }
}
