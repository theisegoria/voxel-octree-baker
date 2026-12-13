import Foundation
import simd

/// Shading shared by the CPU renderer and the Metal viewer.
public enum OctreeShading {
    public static let light = simd_normalize(SIMD3<Float>(0.45, 0.8, 0.4))
    public static let ambient: Float = 0.42
    public static let skyTop = SIMD3<Float>(0.13, 0.17, 0.24)
    public static let skyBottom = SIMD3<Float>(0.05, 0.06, 0.09)

    /// Unit normal of the cell face a ray enters at `distance`.
    public static func faceNormal(origin: SIMD3<Float>, direction: SIMD3<Float>, distance: Float) -> SIMD3<Float> {
        let point = origin + (distance + 0.001) * direction
        let shifted = point + 0.5
        let gap = simd_abs(shifted - shifted.rounded(.down) - 0.5)
        let axis = gap.x < gap.y && gap.x < gap.z ? 0 : (gap.y < gap.z ? 1 : 2)
        var normal = SIMD3<Float>.zero
        normal[axis] = direction[axis] > 0 ? -1 : 1
        return normal
    }

    /// Display colour of a cell seen along a ray.
    public static func colour(_ albedo: SIMD3<Float>, normal: SIMD3<Float>) -> SIMD3<Float> {
        albedo * (ambient + (1 - ambient) * max(simd_dot(normal, light), 0))
    }

    /// Background behind the octree. `v` runs from −1 at the bottom to 1 at the top.
    public static func sky(v: Float) -> SIMD3<Float> { simd_mix(skyBottom, skyTop, SIMD3(repeating: min(max(v * 0.5 + 0.5, 0), 1))) }
}

/// Small CPU images of an octree, for thumbnails and tests.
public enum OctreeRenderer {
    /// One RGBA8 pixel per ray, rows top to bottom. Width and height are clamped to 1 through 1,024.
    public static func image(of file: OctreeFile, camera: OrbitCamera, width: Int, height: Int,
                             traversal: OctreeRayCaster.Traversal = .skipping) -> [UInt8] {
        image(of: file, camera: camera.camera, width: width, height: height, traversal: traversal)
    }

    /// One RGBA8 pixel per ray, rows top to bottom. A pixel that misses the octree gets alpha 0 when `clearSky` is set,
    /// so the caller can lay the image over a camera frame.
    public static func image(of file: OctreeFile, camera: OctreeCamera, width: Int, height: Int,
                             traversal: OctreeRayCaster.Traversal = .skipping, clearSky: Bool = false) -> [UInt8] {
        let width = min(max(width, 1), 1_024), height = min(max(height, 1), 1_024)
        let caster = OctreeRayCaster(file)
        let aspect = Float(width) / Float(height)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for row in 0..<height {
            let v = 1 - 2 * (Float(row) + 0.5) / Float(height)
            for column in 0..<width {
                let u = 2 * (Float(column) + 0.5) / Float(width) - 1
                let ray = camera.ray(u: u, v: v, aspect: aspect)
                var colour = OctreeShading.sky(v: v)
                let at = (row * width + column) * 4
                if let hit = caster.cast(origin: ray.origin, direction: ray.direction, traversal: traversal),
                   let attribute = file.attribute(at: hit.attribute) {
                    let normal = OctreeShading.faceNormal(origin: ray.origin, direction: ray.direction, distance: hit.distance)
                    colour = OctreeShading.colour(attribute.colour, normal: normal)
                } else if clearSky {
                    pixels[at + 3] = 0
                    colour = .zero
                }
                for channel in 0..<3 { pixels[at + channel] = UInt8(min(max(colour[channel] * 255, 0), 255).rounded()) }
            }
        }
        return pixels
    }
}
