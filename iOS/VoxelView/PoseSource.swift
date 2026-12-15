import Foundation
import SVOReader

/// One moment of a viewing session: when, where the camera is, and whether the picture behind the octree is made up.
struct PoseFrame: Sendable {
    var index: Int
    var time: Double
    var camera: OctreeCamera
    var depth: ReplayDepth? = nil
}

/// Where the camera poses come from: ARKit on a phone in a room, or a recorded path.
@MainActor
protocol PoseSource: AnyObject {
    var frames: AsyncStream<PoseFrame> { get }
    var isReplay: Bool { get }
    func start()
    func stop()
}

/// Plays a camera path at its recorded pace, over and over. A viewer that falls behind gets the newest pose, not a queue.
@MainActor
final class ReplayPoseSource: PoseSource {
    let frames: AsyncStream<PoseFrame>
    let isReplay = true
    let path: CameraPath
    /// Recorded seconds per real second.
    let speed: Double
    /// Stop after this many times through the path, or never when nil.
    let loops: Int?
    private let continuation: AsyncStream<PoseFrame>.Continuation
    private var task: Task<Void, Never>?

    init(path: CameraPath, speed: Double = 1, loops: Int? = nil) {
        self.path = path
        self.speed = max(speed, 0.01)
        self.loops = loops
        (frames, continuation) = AsyncStream.makeStream(of: PoseFrame.self, bufferingPolicy: .bufferingNewest(1))
    }

    func start() {
        guard task == nil, path.isValid else { return }
        task = Task { [weak self] in
            var index = 0, loop = 0
            while let self, !Task.isCancelled {
                let pose = self.path.poses[index % self.path.poses.count]
                self.continuation.yield(PoseFrame(index: index, time: pose.time + Double(loop) * self.path.duration, camera: pose.camera))
                index += 1
                if index % self.path.poses.count == 0 {
                    loop += 1
                    if let loops = self.loops, loop >= loops { break }
                }
                let next = self.path.poses[index % self.path.poses.count]
                let wait = index % self.path.poses.count == 0 ? 1.0 / 30 : next.time - pose.time
                try? await Task.sleep(nanoseconds: UInt64(max(wait / self.speed, 0.001) * 1_000_000_000))
            }
            self?.continuation.finish()
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        continuation.finish()
    }
}
