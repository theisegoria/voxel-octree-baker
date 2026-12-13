import Foundation
import simd

/// Pinhole intrinsics in pixels of an image `width` by `height`, with the origin at the top left.
public struct CameraIntrinsics: Sendable, Equatable {
    public var fx: Float
    public var fy: Float
    public var cx: Float
    public var cy: Float
    public var width: Int
    public var height: Int

    public init(fx: Float, fy: Float, cx: Float, cy: Float, width: Int, height: Int) {
        self.fx = fx
        self.fy = fy
        self.cx = cx
        self.cy = cy
        self.width = width
        self.height = height
    }

    /// The same camera described for a resized image.
    public func scaled(toWidth newWidth: Int, height newHeight: Int) -> CameraIntrinsics {
        let sx = Float(newWidth) / Float(max(width, 1)), sy = Float(newHeight) / Float(max(height, 1))
        return CameraIntrinsics(fx: fx * sx, fy: fy * sy, cx: cx * sx, cy: cy * sy, width: newWidth, height: newHeight)
    }

    public var vector: SIMD4<Float> { SIMD4(fx, fy, cx, cy) }
}

/// One stored camera frame: pose, intrinsics, colour image, depth, confidence and time.
///
/// The camera looks along −Z with +Y up, as `ARCamera.transform` does, and the images are in sensor orientation.
public struct Keyframe: Sendable, Equatable {
    /// Seconds on the capture clock (`ARFrame.timestamp` for a live scan).
    public var timestamp: Double
    public var worldFromCamera: simd_float4x4
    public var colourIntrinsics: CameraIntrinsics
    /// sRGB, three bytes per pixel, rows top to bottom.
    public var rgb: [UInt8]
    public var depthIntrinsics: CameraIntrinsics
    /// Distance along the camera axis in metres. Zero means no measurement.
    public var depthM: [Float]
    /// 0 low, 1 medium, 2 high, one per depth pixel.
    public var confidence: [UInt8]

    public init(timestamp: Double, worldFromCamera: simd_float4x4, colourIntrinsics: CameraIntrinsics, rgb: [UInt8],
                depthIntrinsics: CameraIntrinsics, depthM: [Float], confidence: [UInt8]) {
        self.timestamp = timestamp
        self.worldFromCamera = worldFromCamera
        self.colourIntrinsics = colourIntrinsics
        self.rgb = rgb
        self.depthIntrinsics = depthIntrinsics
        self.depthM = depthM
        self.confidence = confidence
    }

    public var position: SIMD3<Float> { SIMD3(worldFromCamera.columns.3.x, worldFromCamera.columns.3.y, worldFromCamera.columns.3.z) }
    /// Unit vector the camera looks along.
    public var forward: SIMD3<Float> { -simd_normalize(SIMD3(worldFromCamera.columns.2.x, worldFromCamera.columns.2.y, worldFromCamera.columns.2.z)) }

    /// True when every array has the size its intrinsics give.
    public var isConsistent: Bool {
        let colour = colourIntrinsics.width * colourIntrinsics.height, depth = depthIntrinsics.width * depthIntrinsics.height
        return colour > 0 && depth > 0 && rgb.count == colour * 3 && depthM.count == depth && confidence.count == depth && timestamp.isFinite
    }
}

/// Keeps the frames worth storing: one whenever the camera has moved or turned enough since the last one kept.
public struct KeyframeStore: Sendable {
    public struct Policy: Sendable, Equatable {
        /// Metres the camera must move, or
        public var minimumTranslation: Float
        /// radians it must turn, before another frame is kept.
        public var minimumRotation: Float
        public var maximumCount: Int
        public init(minimumTranslation: Float = 0.25, minimumRotation: Float = 0.26, maximumCount: Int = 240) {
            self.minimumTranslation = minimumTranslation
            self.minimumRotation = minimumRotation
            self.maximumCount = maximumCount
        }
    }

    public let policy: Policy
    public private(set) var keyframes: [Keyframe] = []
    /// Frames offered and not kept.
    public private(set) var skipped = 0

    public init(policy: Policy = Policy()) { self.policy = policy }

    public var isFull: Bool { keyframes.count >= policy.maximumCount }

    /// Whether a frame at this pose would be kept.
    public func wants(_ worldFromCamera: simd_float4x4) -> Bool {
        guard !isFull else { return false }
        guard let last = keyframes.last else { return true }
        let moved = simd_distance(SIMD3(worldFromCamera.columns.3.x, worldFromCamera.columns.3.y, worldFromCamera.columns.3.z), last.position)
        let a = simd_normalize(SIMD3(worldFromCamera.columns.2.x, worldFromCamera.columns.2.y, worldFromCamera.columns.2.z))
        let turned = acos(min(max(simd_dot(-a, last.forward), -1), 1))
        return moved >= policy.minimumTranslation || turned >= policy.minimumRotation
    }

    /// Stores the frame when it is consistent and far enough from the last one kept.
    @discardableResult
    public mutating func offer(_ frame: Keyframe) -> Bool {
        guard frame.isConsistent, wants(frame.worldFromCamera) else {
            skipped += 1
            return false
        }
        keyframes.append(frame)
        return true
    }

    public mutating func removeAll() {
        keyframes.removeAll()
        skipped = 0
    }
}
