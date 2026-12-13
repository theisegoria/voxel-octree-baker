import CoreGraphics
import Foundation
import Observation
import SVOReader
import simd

/// Renders one octree along a pose source and keeps the figures the stats strip shows.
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
    var renderScale: Double

    @ObservationIgnored private let source: any PoseSource
    @ObservationIgnored private var task: Task<Void, Never>?

    static let baseWidth = 144, baseHeight = 192
    static let renderScales = [0.5, 0.75, 1.0, 1.5]

    init(file: OctreeFile, name: String, source: any PoseSource, renderScale: Double = 1) {
        self.file = file
        self.name = name
        self.source = source
        self.isReplay = source.isReplay
        self.renderScale = renderScale
    }

    /// A model that replays the walk around the octree's occupied cells.
    convenience init(file: OctreeFile, name: String, speed: Double = 1, renderScale: Double = 1) {
        let path = CameraPath.walk(aroundMinimum: file.occupiedBoundsMinimum, maximum: file.occupiedBoundsMaximum)
        self.init(file: file, name: name, source: ReplayPoseSource(path: path, speed: speed), renderScale: renderScale)
    }

    var cells: Int { file.leafCount }
    var bytesResident: Int { file.byteCount }
    var generation: Int? { file.stream?.generation }

    func start() {
        guard task == nil else { return }
        source.start()
        task = Task { [weak self] in
            guard let frames = self?.source.frames else { return }
            for await frame in frames {
                guard let self, !Task.isCancelled else { return }
                let width = max(16, Int((Double(Self.baseWidth) * self.renderScale).rounded()))
                let height = max(16, Int((Double(Self.baseHeight) * self.renderScale).rounded()))
                let file = self.file
                let started = ContinuousClock.now
                let pixels = await Task.detached(priority: .userInitiated) {
                    Self.composite(file: file, camera: frame.camera, width: width, height: height)
                }.value
                let elapsed = ContinuousClock.now - started
                self.image = PixelImage.opaque(rgba: pixels, width: width, height: height)
                self.stats = Stats(frames: self.stats.frames + 1,
                                   frameMilliseconds: Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15,
                                   width: width, height: height)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        source.stop()
    }

    /// The octree drawn over the made-up room: where a ray misses the octree, the room shows.
    nonisolated static func composite(file: OctreeFile, camera: OctreeCamera, width: Int, height: Int) -> [UInt8] {
        let floor = file.occupiedBoundsMinimum.y
        let tile = max(file.cellSize * 5, 0.05)
        var pixels = SyntheticBackground.frame(camera: camera, floorY: floor, tile: tile, width: width, height: height)
        let octree = OctreeRenderer.image(of: file, camera: camera.inGrid(of: file), width: width, height: height, traversal: .skipping, clearSky: true)
        guard octree.count == pixels.count else { return pixels }
        for pixel in 0..<(width * height) where octree[pixel * 4 + 3] != 0 {
            pixels[pixel * 4] = octree[pixel * 4]
            pixels[pixel * 4 + 1] = octree[pixel * 4 + 1]
            pixels[pixel * 4 + 2] = octree[pixel * 4 + 2]
        }
        return pixels
    }
}
