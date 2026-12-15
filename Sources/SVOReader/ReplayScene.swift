import Foundation
import simd

/// Maps the bottom centre of the occupied cells onto a horizontal replay plane in metres.
public struct OctreePlacement: Equatable, Sendable {
    public let pivot: SIMD3<Float>
    public let longestSide: Float
    public private(set) var anchor: SIMD3<Float>
    public private(set) var scale: Float = 1
    public private(set) var yaw: Float = 0

    public init(_ file: OctreeFile) {
        let lo = file.occupiedBoundsMinimum, hi = file.occupiedBoundsMaximum
        var centre = (lo + hi) / 2
        centre.y = lo.y
        pivot = centre
        anchor = centre
        longestSide = simd_reduce_max(hi - lo)
    }

    /// Tap coordinates use the same normalized screen convention as OctreeCamera.ray.
    @discardableResult
    public mutating func place(camera: OctreeCamera, u: Float, v: Float, aspect: Float) -> Bool {
        guard (-1...1).contains(u), (-1...1).contains(v), aspect.isFinite, aspect > 0 else { return false }
        let ray = camera.ray(u: u, v: v, aspect: aspect)
        guard ray.direction.y < -0.0001 else { return false }
        let distance = (pivot.y - ray.origin.y) / ray.direction.y
        guard distance.isFinite, distance > 0 else { return false }
        anchor = ray.origin + distance * ray.direction
        anchor.y = pivot.y
        return true
    }

    public mutating func turn(by radians: Float) {
        if radians.isFinite { yaw = (yaw + radians).truncatingRemainder(dividingBy: .pi * 2) }
    }

    public mutating func resize(by factor: Float) {
        guard factor.isFinite, factor > 0, longestSide > 0 else { return }
        scale = min(max(scale * factor, min(0.01, 0.05 / longestSide)), max(100, 1 / longestSide))
    }

    public mutating func fitToTable() {
        if longestSide > 0 { scale = 0.5 / longestSide }
    }
    public mutating func trueSize() { scale = 1 }
    public mutating func reset() { anchor = pivot; yaw = 0; scale = 1 }

    public func gridCamera(_ camera: OctreeCamera, file: OctreeFile) -> OctreeCamera {
        guard anchor != pivot || scale != 1 || yaw != 0 else { return camera.inGrid(of: file) }
        let inverse = simd_quatf(angle: -yaw, axis: SIMD3(0, 1, 0))
        return OctreeCamera(eye: (pivot - file.origin + inverse.act(camera.eye - anchor) / scale) / file.cellSize,
                            forward: inverse.act(camera.forward), right: inverse.act(camera.right), up: inverse.act(camera.up),
                            verticalFieldOfView: camera.verticalFieldOfView)
    }
}

/// Camera-axis depths in metres. Zero or an absent map means unknown depth.
public struct ReplayDepth: Equatable, Sendable {
    public let width: Int, height: Int
    public let metres: [Float]

    public init?(width: Int, height: Int, metres: [Float]) {
        guard width > 0, height > 0, metres.count / width == height, metres.count % width == 0 else { return nil }
        self.width = width
        self.height = height
        self.metres = metres.map { $0.isFinite && $0 > 0 ? $0 : 0 }
    }

    public static let halfWall = ReplayDepth(width: 2, height: 1, metres: [0.05, 0])!

    public func sample(x: Int, y: Int, width: Int, height: Int) -> Float {
        let column = (2 * x + 1) * self.width / (2 * width)
        let row = (2 * y + 1) * self.height / (2 * height)
        return metres[row * self.width + column]
    }
}

/// Perspective camera shared by CPU playback and the Metal compositor. All lengths in the
/// world frame are metres. Projected depth is clip Z/W, separate from metric occlusion.
public struct ReplayScene: Sendable {
    public let camera: OctreeCamera
    public let grid: OctreeCamera
    public let metresPerCell: Float
    public let floorY: Float, tile: Float
    public let depth: ReplayDepth?
    public static let near: Float = 0.01, far: Float = 10_000

    public init(file: OctreeFile, camera: OctreeCamera, placement: OctreePlacement, depth: ReplayDepth? = nil) {
        self.camera = camera
        grid = placement.gridCamera(camera, file: file)
        metresPerCell = file.cellSize * placement.scale
        floorY = placement.pivot.y
        tile = max(file.cellSize * 5, 0.05)
        self.depth = depth
    }

    public func axialDepth(distance: Float, direction: SIMD3<Float>) -> Float {
        distance * metresPerCell * simd_dot(grid.forward, direction)
    }

    public static func projectedDepth(_ metres: Float) -> Float {
        let a = far / (far - near)
        return (a * metres - a * near) / metres
    }

    /// Packed float4 columns consumed by ViewCast.metal. The two camera bases are the
    /// inverse rigid view transforms. The lens term is the inverse projection scale.
    public var parameters: [SIMD4<Float>] {
        let a = Self.far / (Self.far - Self.near)
        return [
            SIMD4(grid.eye, metresPerCell), SIMD4(grid.forward, tan(grid.verticalFieldOfView / 2)),
            SIMD4(grid.right, a), SIMD4(grid.up, -a * Self.near),
            SIMD4(camera.eye, floorY), SIMD4(camera.forward, tile),
            SIMD4(camera.right, 0), SIMD4(camera.up, 0)
        ]
    }
}
