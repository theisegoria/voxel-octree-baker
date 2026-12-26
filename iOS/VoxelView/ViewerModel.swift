import CoreGraphics
import Foundation
import Metal
import Observation
import SVOReader
import simd

/// Renders the newest pose. If Metal is unavailable, the same world transforms
/// and depth samples are used by the portable CPU traversal.
@MainActor
@Observable
final class ViewerModel {
    struct Stats: Equatable {
        var frames = 0
        var frameMilliseconds = 0.0
        var width = 0
        var height = 0
    }

    let file: OctreeFile
    let name: String
    let isReplay: Bool
    private(set) var image: CGImage?
    private(set) var stats = Stats()
    private(set) var renderer: ReplayMetal?
    private(set) var pose: PoseFrame?
    var placement: OctreePlacement {
        didSet { if oldValue != placement { refreshPausedImage() } }
    }
    var showWall = false {
        didSet { if oldValue != showWall { refreshPausedImage() } }
    }
    var paused = false {
        didSet {
            if oldValue != paused, task != nil, !suspended { source.hold(at: paused ? pose : nil) }
        }
    }
    /// Backgrounding should freeze the replay clock without changing the
    /// user's pause setting or catching up to a different camera on return.
    var suspended = false {
        didSet {
            guard oldValue != suspended, task != nil else { return }
            if !paused { source.hold(at: suspended ? pose : nil) }
            if !suspended { refreshPausedImage() }
        }
    }
    private var scaleSetting: Double
    var renderScale: Double {
        get { scaleSetting }
        set {
            let scale = Self.validScale(newValue)
            guard scale != scaleSetting else { return }
            scaleSetting = scale
            refreshPausedImage()
        }
    }
    private(set) var hint: String?

    @ObservationIgnored private let source: any PoseSource
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var times: [Double] = []

    static let baseWidth = 144, baseHeight = 192
    static let renderScales = [0.5, 0.75, 1.0, 1.5]
    private static func validScale(_ scale: Double) -> Double {
        renderScales.contains(scale) ? scale : 0.5
    }

    init(file: OctreeFile, name: String, source: any PoseSource, renderScale: Double = 0.5, renderer: ReplayMetal? = nil) {
        self.file = file
        self.name = name
        self.source = source
        self.isReplay = source.isReplay
        self.scaleSetting = Self.validScale(renderScale)
        self.placement = OctreePlacement(file)
        self.renderer = renderer
    }

    convenience init(file: OctreeFile, name: String, speed: Double = 1, renderScale: Double = 0.5) {
        let path = CameraPath.walk(aroundMinimum: file.occupiedBoundsMinimum, maximum: file.occupiedBoundsMaximum)
        var renderer: ReplayMetal?
        if !AppLaunch.arguments.contains("--cpu"), let device = MTLCreateSystemDefaultDevice(), let library = device.makeDefaultLibrary() {
            renderer = ReplayMetal(device: device, library: library, file: file)
        }
        self.init(file: file, name: name, source: ReplayPoseSource(path: path, speed: speed),
                  renderScale: renderScale, renderer: renderer)
    }

    var cells: Int { file.leafCount }
    var bytesResident: Int { file.byteCount }
    var generation: Int? { file.stream?.generation }

    // Keep the CPU fallback's small reference raster. Metal uses the actual viewport.
    var scene: ReplayScene? {
        guard let pose else { return nil }
        return ReplayScene(file: file, camera: pose.camera, placement: placement, depth: showWall ? .halfWall : pose.depth)
    }

    func place(u: Float, v: Float) {
        guard let camera = pose?.camera else { return }
        hint = placement.place(camera: camera, u: u, v: v, aspect: 0.75) ? nil : "Tap the tiled floor below the horizon."
    }

    private func refreshPausedImage() {
        if paused && !suspended && task != nil && renderer == nil { source.requestRedraw() }
    }

    func start() {
        guard task == nil else { return }
        source.start()
        task = Task { [weak self] in
            guard let frames = self?.source.frames else { return }
            for await frame in frames {
                guard let self, !Task.isCancelled else { return }
                if self.paused || self.suspended, let pose = self.pose {
                    // A newer frame may already have been buffered at Pause.
                    guard frame.index == pose.index else { continue }
                } else {
                    self.pose = frame
                    if self.paused || self.suspended { self.source.hold(at: frame) }
                }
                guard !self.suspended, self.renderer == nil, let scene = self.scene else { continue }
                let width = max(16, Int((Double(Self.baseWidth) * self.renderScale).rounded()))
                let height = max(16, Int((Double(Self.baseHeight) * self.renderScale).rounded()))
                let file = self.file
                let started = ContinuousClock.now
                let pixels = await Task.detached(priority: .userInitiated) {
                    Self.composite(file: file, scene: scene, width: width, height: height)
                }.value
                guard !Task.isCancelled else { return }
                self.image = PixelImage.opaque(rgba: pixels, width: width, height: height)
                self.didRender(started: started, width: width, height: height)
            }
        }
    }

    func didRender(started: ContinuousClock.Instant, width: Int, height: Int) {
        guard task != nil else { return }
        let elapsed = (ContinuousClock.now - started).components
        let ms = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        stats = Stats(frames: stats.frames + 1, frameMilliseconds: ms, width: width, height: height)
        times.append(ms)
        if times.count > 120 { times.removeFirst() }
    }

    var timing: String {
        _ = stats.frames
        let ordered = times.sorted()
        guard !ordered.isEmpty else { return "Timing…" }
        let median = ordered[ordered.count / 2]
        let p95 = ordered[(ordered.count * 95 - 1) / 100]
        return String(format: "Median %.1f ms  ·  p95 %.1f ms", median, p95)
    }

    func fallback() {
        hint = "Metal could not render this scene. Using CPU replay."
        renderer = nil
        refreshPausedImage()
        times.removeAll()
    }

    func stop() {
        task?.cancel()
        task = nil
        source.stop()
    }

    nonisolated static func composite(file: OctreeFile, camera: OctreeCamera, width: Int, height: Int) -> [UInt8] {
        composite(file: file, scene: ReplayScene(file: file, camera: camera, placement: OctreePlacement(file)),
                  width: width, height: height)
    }

    nonisolated static func composite(file: OctreeFile, scene: ReplayScene, width: Int, height: Int) -> [UInt8] {
        var pixels = SyntheticBackground.frame(camera: scene.camera, floorY: scene.floorY, tile: scene.tile, width: width, height: height)
        let caster = OctreeRayCaster(file)
        for y in 0..<height {
            for x in 0..<width {
                let ray = scene.grid.ray(u: 2 * (Float(x) + 0.5) / Float(width) - 1,
                                         v: 1 - 2 * (Float(y) + 0.5) / Float(height), aspect: Float(width) / Float(height))
                let hit = caster.cast(origin: ray.origin, direction: ray.direction, traversal: .uniform)
                let z = hit.map { scene.axialDepth(distance: $0.distance, direction: ray.direction) } ?? .infinity
                let wall = scene.depth?.sample(x: x, y: y, width: width, height: height) ?? 0
                let at = (y * width + x) * 4
                if wall > 0 && wall <= z {
                    pixels[at] = 82
                    pixels[at + 1] = 110
                    pixels[at + 2] = 130
                } else if let hit, let colour = file.attribute(at: hit.attribute) {
                    pixels[at] = colour.red
                    pixels[at + 1] = colour.green
                    pixels[at + 2] = colour.blue
                }
            }
        }
        return pixels
    }
}
