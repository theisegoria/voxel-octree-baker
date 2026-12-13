import Foundation
import simd

/// What this device's sensors can do for a scan, checked at run time.
public struct ScanCapability: Sendable, Equatable {
    public var worldTracking: Bool
    /// LiDAR depth per frame (`sceneDepth`).
    public var sceneDepth: Bool
    /// A reconstructed mesh of the surroundings.
    public var sceneReconstruction: Bool
    /// A class per mesh face.
    public var meshClassification: Bool

    public init(worldTracking: Bool, sceneDepth: Bool, sceneReconstruction: Bool, meshClassification: Bool) {
        self.worldTracking = worldTracking
        self.sceneDepth = sceneDepth
        self.sceneReconstruction = sceneReconstruction
        self.meshClassification = meshClassification
    }

    public static let none = ScanCapability(worldTracking: false, sceneDepth: false, sceneReconstruction: false, meshClassification: false)

    /// A room scan needs depth and a mesh, which only LiDAR phones have.
    public var canScanRooms: Bool { worldTracking && sceneDepth && sceneReconstruction }

    /// Capability names for a capture manifest.
    public var names: [String] {
        (sceneDepth ? ["lidar"] : []) + (sceneReconstruction ? ["mesh"] : []) + (meshClassification ? ["mesh-classification"] : [])
    }
}

public enum TrackingQuality: Sendable, Equatable {
    case normal
    case limited(String)
    case unavailable
}

public enum ScanEvent: Sendable {
    case tracking(TrackingQuality)
    /// The camera pose, a few times a second, for a coverage display.
    case camera(simd_float4x4)
    /// A mesh anchor was added or changed.
    case mesh(MeshAnchorSnapshot)
    case meshRemoved(UUID)
    /// A frame far enough from the last one to be worth keeping.
    case frame(Keyframe)
    /// A replay reached its end.
    case finished
    case failed(String)
}

/// Where a scan's frames and mesh come from: the phone's LiDAR session, or a recording.
/// Both feed the same pipeline, so tests on the replay exercise the real one.
@MainActor
public protocol FrameSource: AnyObject {
    var events: AsyncStream<ScanEvent> { get }
    var isReplay: Bool { get }
    var capability: ScanCapability { get }
    func start()
    /// Stop delivering events and keep what the session knows.
    func pause()
    func resume()
    /// End the session. The event stream finishes.
    func stop()
}
