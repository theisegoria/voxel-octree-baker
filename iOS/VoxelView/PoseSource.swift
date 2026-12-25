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
    func hold(at pose: PoseFrame?)
    func requestRedraw()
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
    private var held: PoseFrame?

    init(path: CameraPath, speed: Double = 1, loops: Int? = nil) {
        self.path = path
        self.speed = speed.isFinite ? max(speed, 0.01) : 1
        self.loops = loops
        (frames, continuation) = AsyncStream.makeStream(of: PoseFrame.self, bufferingPolicy: .bufferingNewest(1))
    }

    func start() {
        guard task == nil, held == nil, path.isValid else { return }
        play(from: 0)
    }

    /// Stop the camera clock between frames. The stream stays open so a
    /// placement, scale or depth edit can still redraw the held image.
    func hold(at pose: PoseFrame?) {
        if let pose {
            held = pose
            task?.cancel()
            task = nil
        } else if let held {
            self.held = nil
            play(from: held.index + 1)
        }
    }

    func requestRedraw() {
        if let held { continuation.yield(held) }
    }

    private func play(from first: Int) {
        let initialLoop = first / path.poses.count
        if let loops, initialLoop >= loops { continuation.finish(); return }
        task = Task { [weak self] in
            var index = first, loop = initialLoop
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
            if !Task.isCancelled { self?.continuation.finish() }
        }
    }

    func stop() {
        held = nil
        task?.cancel()
        task = nil
        continuation.finish()
    }
}
