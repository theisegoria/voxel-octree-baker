import Foundation
import simd

/// Camera image to a world point, with a visibility test against depth.
public enum ColourProjection {
    /// Where a world point falls in a keyframe's image under the given intrinsics, and its distance along the camera axis.
    /// Nil behind the camera. The pixel may lie outside the image.
    public static func project(_ world: SIMD3<Float>, worldFromCamera: simd_float4x4, intrinsics: CameraIntrinsics) -> (pixel: SIMD2<Float>, depth: Float)? {
        let p = worldFromCamera.inverse * SIMD4(world, 1)
        let depth = -p.z
        guard depth > 0.05 else { return nil }
        return (SIMD2(intrinsics.fx * p.x / depth + intrinsics.cx, intrinsics.cy - intrinsics.fy * p.y / depth), depth)
    }

    /// The world point behind a depth pixel centre.
    public static func unproject(x: Int, y: Int, depth: Float, worldFromCamera: simd_float4x4, intrinsics: CameraIntrinsics) -> SIMD3<Float> {
        let camera = SIMD3((Float(x) + 0.5 - intrinsics.cx) / intrinsics.fx * depth, -(Float(y) + 0.5 - intrinsics.cy) / intrinsics.fy * depth, -depth)
        let world = worldFromCamera * SIMD4(camera, 1)
        return SIMD3(world.x, world.y, world.z)
    }

    /// Depth in metres at a pixel position, interpolated between the four nearest measurements. Nil off the map or where one is missing.
    public static func depth(of keyframe: Keyframe, at pixel: SIMD2<Float>) -> Float? {
        let width = keyframe.depthIntrinsics.width, height = keyframe.depthIntrinsics.height
        let x = pixel.x - 0.5, y = pixel.y - 0.5
        guard width > 1, height > 1, x >= 0, y >= 0, x <= Float(width - 1), y <= Float(height - 1) else { return nil }
        let x0 = min(Int(x), width - 2), y0 = min(Int(y), height - 2)
        let fx = x - Float(x0), fy = y - Float(y0)
        let a = keyframe.depthM[y0 * width + x0], b = keyframe.depthM[y0 * width + x0 + 1]
        let c = keyframe.depthM[(y0 + 1) * width + x0], d = keyframe.depthM[(y0 + 1) * width + x0 + 1]
        guard a > 0, b > 0, c > 0, d > 0 else { return nil }
        return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
    }

    /// True when the keyframe's depth map measures the point itself, not something in front of it.
    public static func isVisible(_ world: SIMD3<Float>, in keyframe: Keyframe, toleranceM: Float = 0.03) -> Bool {
        guard let seen = project(world, worldFromCamera: keyframe.worldFromCamera, intrinsics: keyframe.depthIntrinsics),
              let measured = depth(of: keyframe, at: seen.pixel) else { return false }
        return abs(measured - seen.depth) <= toleranceM
    }

    /// The camera colour of a visible world point, or nil when the keyframe does not see it.
    public static func colour(of world: SIMD3<Float>, in keyframe: Keyframe, toleranceM: Float = 0.03) -> SIMD3<UInt8>? {
        guard isVisible(world, in: keyframe, toleranceM: toleranceM),
              let seen = project(world, worldFromCamera: keyframe.worldFromCamera, intrinsics: keyframe.colourIntrinsics) else { return nil }
        let x = Int(seen.pixel.x.rounded(.down)), y = Int(seen.pixel.y.rounded(.down))
        guard x >= 0, y >= 0, x < keyframe.colourIntrinsics.width, y < keyframe.colourIntrinsics.height else { return nil }
        let at = (y * keyframe.colourIntrinsics.width + x) * 3
        return SIMD3(keyframe.rgb[at], keyframe.rgb[at + 1], keyframe.rgb[at + 2])
    }

    /// One full-range YCbCr (ITU-R BT.601) camera sample as sRGB bytes.
    public static func srgb(luma: UInt8, cb: UInt8, cr: UInt8) -> SIMD3<UInt8> {
        let y = Float(luma), b = Float(cb) - 128, r = Float(cr) - 128
        func byte(_ value: Float) -> UInt8 { UInt8(min(255, max(0, value.rounded()))) }
        return SIMD3(byte(y + 1.402 * r), byte(y - 0.344136 * b - 0.714136 * r), byte(y + 1.772 * b))
    }
}
