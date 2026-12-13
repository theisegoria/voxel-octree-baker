import Foundation
import simd

/// A pinhole camera in grid coordinates: an eye and an orthonormal frame. A replay path or an AR pose supplies one per frame.
public struct OctreeCamera: Equatable, Sendable {
    public var eye: SIMD3<Float>
    public var forward: SIMD3<Float>
    public var right: SIMD3<Float>
    public var up: SIMD3<Float>
    public var verticalFieldOfView: Float

    public init(eye: SIMD3<Float>, forward: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, verticalFieldOfView: Float = .pi / 4) {
        self.eye = eye
        self.forward = forward
        self.right = right
        self.up = up
        self.verticalFieldOfView = verticalFieldOfView
    }

    /// The ray through a point of the image. `u` and `v` run from −1 to 1, with `v` up; `aspect` is width over height.
    public func ray(u: Float, v: Float, aspect: Float) -> (origin: SIMD3<Float>, direction: SIMD3<Float>) {
        let scale = tan(verticalFieldOfView / 2)
        return (eye, simd_normalize(forward + right * (u * scale * aspect) + up * (v * scale)))
    }

    /// The same camera in the grid coordinates of an octree, where one unit is one cell. Use it to cast rays from a camera placed in metres.
    public func inGrid(of file: OctreeFile) -> OctreeCamera {
        var camera = self
        camera.eye = (eye - file.origin) / file.cellSize
        return camera
    }
}

/// An orbit camera in grid coordinates, Y up. It makes the demo and replay camera paths.
public struct OrbitCamera: Equatable, Sendable {
    /// The point the camera turns around, in cells.
    public var target: SIMD3<Float>
    /// Distance from the eye to the target, in cells.
    public var distance: Float
    /// Radians around the Y axis.
    public var yaw: Float
    /// Radians above the horizon, kept inside ±89°.
    public var pitch: Float
    public var verticalFieldOfView: Float
    public var minimumDistance: Float
    public var maximumDistance: Float

    public static let pitchLimit: Float = 89 * .pi / 180

    public init(target: SIMD3<Float>, distance: Float, yaw: Float = 0.6, pitch: Float = 0.45,
                verticalFieldOfView: Float = .pi / 4, minimumDistance: Float = 1, maximumDistance: Float = 100_000) {
        self.target = target
        self.distance = distance
        self.yaw = yaw
        self.pitch = pitch
        self.verticalFieldOfView = verticalFieldOfView
        self.minimumDistance = minimumDistance
        self.maximumDistance = maximumDistance
    }

    /// A three-quarter view that holds every occupied cell inside the vertical and horizontal field of a portrait screen.
    public static func framing(_ file: OctreeFile) -> OrbitCamera {
        let low = SIMD3<Float>(file.occupiedMinimum), high = SIMD3<Float>(file.occupiedMaximum) + 1
        let radius = max(simd_length(high - low) / 2, 1)
        let field = Float.pi / 4
        // A portrait phone is about half as wide as tall, so fit the sphere to the narrower horizontal field.
        let horizontal = 2 * atan(tan(field / 2) * 0.46)
        let distance = radius / sin(horizontal / 2) * 1.05
        return OrbitCamera(target: (low + high) / 2, distance: distance, verticalFieldOfView: field,
                           minimumDistance: max(radius * 0.02, 1), maximumDistance: distance * 8)
    }

    public var forward: SIMD3<Float> { -SIMD3(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw)) }
    public var right: SIMD3<Float> { simd_normalize(simd_cross(forward, SIMD3(0, 1, 0))) }
    public var up: SIMD3<Float> { simd_cross(right, forward) }
    public var eye: SIMD3<Float> { target - forward * distance }

    /// Magnification relative to another camera of the same scene, for a readout.
    public func zoom(relativeTo other: OrbitCamera) -> Float { other.distance / distance }

    /// Turn around the target. Angles in radians.
    public mutating func orbit(yaw deltaYaw: Float, pitch deltaPitch: Float) {
        guard deltaYaw.isFinite, deltaPitch.isFinite else { return }
        yaw = (yaw + deltaYaw).truncatingRemainder(dividingBy: 2 * .pi)
        pitch = min(max(pitch + deltaPitch, -Self.pitchLimit), Self.pitchLimit)
    }

    /// Scale above 1 moves the eye closer.
    public mutating func zoom(by scale: Float) {
        guard scale.isFinite, scale > 0 else { return }
        distance = min(max(distance / scale, minimumDistance), maximumDistance)
    }

    /// Slide the target in the view plane. One unit is the height of the view at the target.
    public mutating func pan(x: Float, y: Float) {
        guard x.isFinite, y.isFinite else { return }
        let height = 2 * distance * tan(verticalFieldOfView / 2)
        target += (right * x + up * y) * height
    }

    /// The ray through a point of the image. `u` and `v` run from −1 to 1, with `v` up; `aspect` is width over height.
    public func ray(u: Float, v: Float, aspect: Float) -> (origin: SIMD3<Float>, direction: SIMD3<Float>) {
        camera.ray(u: u, v: v, aspect: aspect)
    }

    /// The same view as a free pinhole camera.
    public var camera: OctreeCamera {
        OctreeCamera(eye: eye, forward: forward, right: right, up: up, verticalFieldOfView: verticalFieldOfView)
    }
}
