import Foundation
import SVOReader
import simd

/// A recorded walk: where the camera was and which way it looked, at known times.
/// Stored as plain numbers so a path recorded on a phone can be replayed later.
struct CameraPath: Codable, Equatable, Sendable {
    struct Pose: Codable, Equatable, Sendable {
        var time: Double
        var eye: [Float]
        var forward: [Float]
        var up: [Float]

        var camera: OctreeCamera {
            let f = simd_normalize(SIMD3(forward[0], forward[1], forward[2]))
            let right = simd_normalize(simd_cross(f, SIMD3(up[0], up[1], up[2])))
            return OctreeCamera(eye: SIMD3(eye[0], eye[1], eye[2]), forward: f, right: right, up: simd_cross(right, f), verticalFieldOfView: CameraPath.fieldOfView)
        }

        var isValid: Bool {
            eye.count == 3 && forward.count == 3 && up.count == 3 && time.isFinite && (eye + forward + up).allSatisfy(\.isFinite)
                && simd_length(SIMD3(forward[0], forward[1], forward[2])) > 1e-3
                && simd_length(simd_cross(SIMD3(forward[0], forward[1], forward[2]), SIMD3(up[0], up[1], up[2]))) > 1e-3
        }
    }

    /// A phone held upright sees about this much top to bottom.
    static let fieldOfView: Float = 60 * .pi / 180

    var poses: [Pose]

    var duration: Double { (poses.last?.time ?? 0) - (poses.first?.time ?? 0) }
    var isValid: Bool { !poses.isEmpty && poses.allSatisfy(\.isValid) && zip(poses, poses.dropFirst()).allSatisfy { $0.time < $1.time } }

    /// A walk once around a box at eye height, as a person would circle a model standing on a table:
    /// steady pace, a slight bob with each step, always looking at the middle.
    static func walk(aroundMinimum minimum: SIMD3<Float>, maximum: SIMD3<Float>, seconds: Double = 12, framesPerSecond: Double = 30) -> CameraPath {
        let centre = (minimum + maximum) / 2, size = maximum - minimum
        // Far enough that the whole box stays in a 3 by 4 picture with a 60 degree field of view.
        let radius = max(simd_length(SIMD2(size.x, size.z)) * 0.5, size.y * 0.5) * 3.4 + 0.05
        let eyeHeight = maximum.y + size.y * 0.25
        let count = max(Int(seconds * framesPerSecond), 2)
        var poses = [Pose]()
        for index in 0..<count {
            let t = Double(index) / framesPerSecond
            let turn = Float(t / seconds) * 2 * .pi + 0.6
            let bob = sin(Float(t) * 2 * .pi * 1.8) * size.y * 0.012
            let eye = SIMD3(centre.x + radius * sin(turn), eyeHeight + bob, centre.z + radius * cos(turn))
            let forward = simd_normalize(centre - eye)
            poses.append(Pose(time: t, eye: [eye.x, eye.y, eye.z], forward: [forward.x, forward.y, forward.z], up: [0, 1, 0]))
        }
        return CameraPath(poses: poses)
    }
}

/// A made-up room behind the octree, drawn from the camera pose alone: a tiled floor under the model and a plain wall colour above the horizon.
/// It stands in for the camera picture when the path is a replay.
enum SyntheticBackground {
    static let floorLight = SIMD3<Float>(0.62, 0.60, 0.56), floorDark = SIMD3<Float>(0.50, 0.48, 0.45)
    static let wallLow = SIMD3<Float>(0.78, 0.80, 0.82), wallHigh = SIMD3<Float>(0.90, 0.92, 0.94)

    /// RGBA rows, top to bottom, every pixel opaque. `tile` is the side of a floor tile in metres.
    static func frame(camera: OctreeCamera, floorY: Float, tile: Float, width: Int, height: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let aspect = Float(width) / Float(height)
        for y in 0..<height {
            for x in 0..<width {
                let ray = camera.ray(u: 2 * (Float(x) + 0.5) / Float(width) - 1, v: 1 - 2 * (Float(y) + 0.5) / Float(height), aspect: aspect)
                var colour: SIMD3<Float>
                if ray.direction.y < -1e-4 {
                    let distance = (floorY - ray.origin.y) / ray.direction.y
                    let hit = ray.origin + ray.direction * distance
                    let even = (Int((hit.x / tile).rounded(.down)) + Int((hit.z / tile).rounded(.down))) % 2 == 0
                    // Tiles fade to their average far away, where they would be smaller than a pixel.
                    let fade = min(1, distance * tan(camera.verticalFieldOfView / 2) * 2 / Float(height) / tile * 2)
                    colour = simd_mix(even ? floorLight : floorDark, (floorLight + floorDark) / 2, SIMD3(repeating: fade))
                } else {
                    colour = simd_mix(wallLow, wallHigh, SIMD3(repeating: min(1, ray.direction.y * 1.5)))
                }
                let at = (y * width + x) * 4
                pixels[at] = UInt8(min(255, max(0, colour.x * 255)).rounded())
                pixels[at + 1] = UInt8(min(255, max(0, colour.y * 255)).rounded())
                pixels[at + 2] = UInt8(min(255, max(0, colour.z * 255)).rounded())
            }
        }
        return pixels
    }
}
