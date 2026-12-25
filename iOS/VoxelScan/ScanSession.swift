import CompanionFormat
import CoreGraphics
import Foundation
import ImageIO
import Observation
import ScanCore
import UIKit
import UniformTypeIdentifiers
import simd

extension ScanView {
    /// A stored keyframe as the plain values the triangle colour step takes.
    init(_ keyframe: Keyframe) {
        self.init(worldFromCamera: keyframe.worldFromCamera, colourIntrinsics: keyframe.colourIntrinsics.vector,
                  colourWidth: keyframe.colourIntrinsics.width, colourHeight: keyframe.colourIntrinsics.height, rgb: keyframe.rgb,
                  depthIntrinsics: keyframe.depthIntrinsics.vector, depthWidth: keyframe.depthIntrinsics.width,
                  depthHeight: keyframe.depthIntrinsics.height, depthM: keyframe.depthM)
    }
}

/// One room scan from the first frame to the exported bundle. The frames come from a `FrameSource`, so a replay runs the
/// same steps as the LiDAR session.
@MainActor
@Observable
final class ScanSession {
    enum Phase: Equatable {
        case ready, scanning, paused
        /// The source has nothing more to send (a replay reached its end). Finish makes the scan.
        case ended
        /// The camera cannot resume, but the mesh and keyframes can still be processed.
        case partial(String)
        case processing
        case review
        case failed(String)
    }

    private(set) var phase = Phase.ready
    private(set) var tracking = TrackingQuality.normal
    private(set) var triangleCount = 0
    private(set) var keyframeCount = 0
    private(set) var coverage = CoverageMap()
    private(set) var cameraTrail: [SIMD2<Float>] = []
    private(set) var latestFrame: CGImage?
    private(set) var warning: String?
    private(set) var prepared: VoxelScan.Prepared?
    /// Classes the scan holds, with how many triangles each has.
    private(set) var classCounts: [UInt8: Int] = [:]
    private(set) var droppedClasses: Set<UInt8> = []
    private(set) var filtering = false
    private(set) var filterError: String?
    private var exporting = false
    private(set) var savedScan: StoredScan?
    var exported: URL? { savedScan?.url }

    let isReplay: Bool
    let capability: ScanCapability
    static let triangleBudget = PaletteGLTF.maximumTriangles

    @ObservationIgnored let source: any FrameSource
    @ObservationIgnored private var anchors = MeshAnchorStore()
    @ObservationIgnored private var keyframes = KeyframeStore(policy: .init(minimumTranslation: 0, minimumRotation: 0, maximumCount: 240))
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private let conditions = DeviceConditionMonitor()
    @ObservationIgnored private var coverageTask: Task<Void, Never>?
    @ObservationIgnored private var coverageDirty = false
    @ObservationIgnored private var world = ScanMesh()
    @ObservationIgnored private var views: [ScanView] = []

    init(source: any FrameSource) {
        self.source = source
        isReplay = source.isReplay
        capability = source.capability
    }

    // Back can dismiss a live or paused room without the user choosing Finish.
    isolated deinit { stopCapture() }

    private func stopCapture() {
        guard let listener else { return }
        self.listener = nil
        listener.cancel()
        coverageTask?.cancel()
        coverageTask = nil
        coverageDirty = false
        source.stop()
    }

    var overBudget: Bool { triangleCount > Self.triangleBudget }
    var canFinish: Bool {
        switch phase {
        case .scanning, .paused, .ended, .partial: triangleCount > 0 && keyframeCount > 0
        case .ready, .processing, .review, .failed: false
        }
    }

    func start() {
        guard phase == .ready else { return }
        phase = .scanning
        listener = Task { [weak self] in
            guard let events = self?.source.events else { return }
            for await event in events {
                guard !Task.isCancelled, let self else { return }
                // A replay's final map must include its last replacement or removal.
                if case .finished = event {
                    await self.coverageTask?.value
                    guard !Task.isCancelled else { return }
                }
                self.handle(event)
            }
        }
        source.start()
    }

    func pause() {
        guard phase == .scanning else { return }
        source.pause()
        phase = .paused
    }

    func resume() {
        guard phase == .paused else { return }
        phase = .scanning
        source.resume()
    }

    private func handle(_ event: ScanEvent) {
        switch event {
        case .tracking(let quality):
            tracking = quality
        case .camera(let transform):
            let point = SIMD2(transform.columns.3.x, transform.columns.3.z)
            if cameraTrail.last.map({ simd_distance($0, point) > 0.05 }) ?? true { cameraTrail.append(point) }
        case .mesh(let snapshot):
            anchors.update(snapshot)
            triangleCount = anchors.triangleCount
            scheduleCoverage()
        case .meshRemoved(let id):
            anchors.remove(id)
            triangleCount = anchors.triangleCount
            scheduleCoverage()
        case .frame(let frame):
            if keyframes.offer(frame) {
                keyframeCount = keyframes.keyframes.count
                latestFrame = PixelImage.opaque(rgb: frame.rgb, width: frame.colourIntrinsics.width, height: frame.colourIntrinsics.height)
            }
            let now = conditions.current
            warning = now.warning
            if now.shouldStop, phase == .scanning { pause() }
        case .finished:
            if phase == .scanning || phase == .paused { phase = .ended }
        case .failed(let message):
            stopCapture()
            phase = canFinish ? .partial(message) : .failed(message)
        }
    }

    /// Keep one worker and coalesce bursts. A quiet pause or removal also
    /// publishes the last change, even when no further camera event arrives.
    private func scheduleCoverage() {
        if triangleCount == 0 {
            coverageDirty = false
            coverage = CoverageMap()
            return
        }
        coverageDirty = true
        guard coverageTask == nil else { return }
        coverageTask = Task { [weak self] in
            while self?.coverageDirty == true {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let snapshot = self?.anchors else { return }
                self?.coverageDirty = false
                let map = await Self.floorPlan(snapshot)
                guard !Task.isCancelled else { return }
                if self?.triangleCount != 0, self?.coverage != map { self?.coverage = map }
            }
            self?.coverageTask = nil
        }
    }

    @concurrent private static func floorPlan(_ anchors: MeshAnchorStore) async -> CoverageMap {
        let mesh = anchors.worldMesh()
        return CoverageMap(positions: mesh.positions, indices: mesh.indices)
    }

    @concurrent private static func assemble(_ anchors: MeshAnchorStore) async -> (ScanMesh, [UInt8: Int]) {
        let mesh = anchors.worldMesh()
        let counts = mesh.classes.reduce(into: [UInt8: Int]()) { $0[$1, default: 0] += 1 }
        return (ScanMesh(positions: mesh.positions, indices: mesh.indices, classes: mesh.classes), counts)
    }

    /// Ends the session and turns what it gathered into a coloured, baker-ready scan.
    func finish() async {
        guard canFinish else { return }
        stopCapture()
        phase = .processing
        (world, classCounts) = await Self.assemble(anchors)
        views = keyframes.keyframes.map(ScanView.init)
        await prepare(dropping: [])
    }

    /// Leave a way back into the scan even if only one class has triangles.
    func canToggleClass(_ value: UInt8) -> Bool {
        guard phase == .review, !filtering, !exporting, classCounts[value] != nil else { return false }
        return droppedClasses.contains(value) || classCounts.keys.contains { $0 != value && !droppedClasses.contains($0) }
    }

    func setClass(_ value: UInt8, kept: Bool) async {
        let isKept = !droppedClasses.contains(value)
        guard kept != isKept, canToggleClass(value) else { return }
        var proposed = droppedClasses
        if kept { proposed.remove(value) } else { proposed.insert(value) }
        filtering = true
        defer { filtering = false }
        await prepare(dropping: proposed)
    }

    /// Publish the new mesh, filter and export state together. Some classes
    /// may contain only degenerate faces, even when their raw counts are positive.
    private func prepare(dropping dropped: Set<UInt8>) async {
        filterError = nil
        let world = world, views = views
        let result = await Task.detached(priority: .userInitiated) {
            Result { try VoxelScan.prepare(world, views: views, options: .init(mode: .room, droppedClasses: dropped)) }
        }.value
        switch result {
        case .success(let scan):
            prepared = scan
            droppedClasses = dropped
            savedScan = nil
            phase = .review
        case .failure(let error):
            if prepared == nil {
                phase = .failed(error.localizedDescription)
            } else {
                filterError = String(localized:"The previous surfaces were kept. \(error.localizedDescription)")
            }
        }
    }

    /// Only a stable review can be saved. Write errors are reported through the store.
    @discardableResult
    func export(to store: CaptureStore) async -> URL? {
        guard phase == .review, !filtering, !exporting, let scan = prepared else { return nil }
        exporting = true
        defer { exporting = false }
        savedScan = await Self.export(scan, capabilities: capability.names, to: store)
        return exported
    }

    static func export(_ scan: VoxelScan.Prepared, capabilities: [String], to store: CaptureStore) async -> StoredScan? {
        let folder = store.folder, system = UIDevice.current.systemVersion
        let result = await Task.detached(priority: .userInitiated) {
            Result {
                let size = 512
                let pixels = MeshPreview.render(scan, yaw: 0.6, width: size, height: size)
                guard !pixels.isEmpty else { throw PhoneBake.Failure.invalidMesh }
                return try CaptureStore.write(scan, preview: Self.heic(rgba: pixels, width: size, height: size), capabilities: capabilities, systemVersion: system, into: folder)
            }
        }.value
        switch result {
        case .success(let stored):
            store.record(stored)
            return stored
        case .failure(let error):
            store.message = String(localized:"The scan was not saved. \(error.localizedDescription)")
            return nil
        }
    }

    /// HEIC bytes of a picture, or nil where this system has no HEIC encoder. The bundle is valid without a preview.
    nonisolated static func heic(rgba: [UInt8], width: Int, height: Int) -> Data? {
        guard let image = PixelImage.opaque(rgba: rgba, width: width, height: height) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) && data.length > 0 ? data as Data : nil
    }

    /// The LiDAR session on a phone that has one and was not asked to replay; otherwise the bundled sample room.
    static func makeSource() -> (any FrameSource)? {
        let speed = Double(AppLaunch.value(after: "--replay-speed") ?? "") ?? 4
        #if !targetEnvironment(simulator)
        if !AppLaunch.arguments.contains("--replay"), ScanCapability.current.canScanRooms { return LiveFrameSource() }
        #endif
        guard let url = AppLaunch.fixture("Room.scanrec") else { return nil }
        return try? ReplayFrameSource(contentsOf: url, speed: speed)
    }

    /// Whether this phone can scan a room itself.
    static var canScanLive: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return ScanCapability.current.canScanRooms
        #endif
    }
}

/// What ARKit calls each mesh class, for the class filter.
enum MeshClassName {
    static func name(_ value: UInt8, locale: Locale = .current) -> String {
        switch value {
        case 0: String(localized:"Unclassified",locale:locale)
        case 1: String(localized:"Walls",locale:locale)
        case 2: String(localized:"Floor",locale:locale)
        case 3: String(localized:"Ceiling",locale:locale)
        case 4: String(localized:"Tables",locale:locale)
        case 5: String(localized:"Seats",locale:locale)
        case 6: String(localized:"Windows",locale:locale)
        case 7: String(localized:"Doors",locale:locale)
        default: String(localized:"Class \(value)",locale:locale)
        }
    }
}
