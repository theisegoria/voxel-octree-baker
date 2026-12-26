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

extension CameraPath {
    /// The first and last poses are samples, not coincident loop endpoints.
    /// Hold the final sample for its recorded cadence before wrapping.
    var loopPeriod: Double {
        guard poses.count > 1 else { return 1.0 / 30 }
        return duration + (poses[poses.count - 1].time - poses[poses.count - 2].time)
    }

    func offset(of index: Int) -> Double {
        let (lap, frame) = index.quotientAndRemainder(dividingBy: poses.count)
        return Double(lap) * loopPeriod + (poses[frame].time - poses[0].time)
    }

    /// A late wakeup can span many laps. Look up just the most recent sample
    /// instead of running the main actor through every missed camera pose.
    func latestIndex(at offset: Double) -> Int? {
        guard !poses.isEmpty, offset >= 0, loopPeriod.isFinite, loopPeriod > 0,
              var lap = Int(exactly: (offset / loopPeriod).rounded(.down)),
              lap < Int.max / poses.count else { return nil }
        // At a wrap the quotient can round to the wrong side of the integer.
        // Use the same rounded boundary as the scheduler.
        if lap > 0, Double(lap) * loopPeriod > offset { lap -= 1 }
        if Double(lap + 1) * loopPeriod <= offset { lap += 1 }
        guard lap < Int.max / poses.count else { return nil }
        let base = lap * poses.count
        var low = 0, high = poses.count
        while high - low > 1 {
            let mid = low + (high - low) / 2
            if self.offset(of: base + mid) <= offset { low = mid } else { high = mid }
        }
        return base + low
    }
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
        guard task == nil, held == nil else { return }
        guard path.isValid, path.loopPeriod.isFinite else { continuation.finish(); return }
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
        if let loops, first / path.poses.count >= loops { continuation.finish(); return }
        let count = path.poses.count
        let anchor = path.offset(of: first)
        task = Task { [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            var index = first
            while let self, !Task.isCancelled {
                let pose = self.path.poses[index % count]
                let time = pose.time + Double(index / count) * self.path.loopPeriod
                self.continuation.yield(PoseFrame(index: index, time: time, camera: pose.camera))
                if let loops = self.loops, (index + 1) / count >= loops { break }

                // Schedule against the original clock, so rendering and timer
                // overhead do not add a little drift to each frame. Resume
                // creates a fresh anchor just after the held pose.
                let delay = (self.path.offset(of: index + 1) - anchor) / self.speed
                guard delay.isFinite, delay < Double(Int64.max) else { break }
                let deadline = max(start + .seconds(delay), clock.now + .milliseconds(1))
                do { try await clock.sleep(until: deadline) } catch { return }
                guard !Task.isCancelled else { return }
                let elapsed = start.duration(to: clock.now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                guard let latest = self.path.latestIndex(at: anchor + seconds * self.speed) else { break }
                index = max(index + 1, latest)
                if let loops = self.loops, index / count >= loops {
                    // Still deliver the final pose of a finite replay.
                    index = loops * count - 1
                }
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
