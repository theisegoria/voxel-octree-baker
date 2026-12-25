import Foundation
import simd

/// The `.voxelscan` capture bundle of Voxel Scan: a palette glTF the baker imports unchanged, plus what describes it.
public enum VoxelScan {
    public static let format = "io.github.theisegoria.voxelscan"
    public static let formatVersion = 1
    public static let fileExtension = "voxelscan"
    public static let scenePath = "scene.gltf"
    public static let classesPath = "classes.u8"
    public static let previewPath = "preview.heic"

    public enum Mode: String, Codable, Sendable { case room, object, area }

    public struct Bounds: Codable, Sendable, Equatable {
        public var min: [Double]
        public var max: [Double]
        public init(min: [Double], max: [Double]) {
            self.min = min
            self.max = max
        }
    }

    /// The manifest's `studio` block.
    public struct Studio: Codable, Sendable, Equatable {
        public var mode: Mode
        public var triangleCount: Int
        /// Triangle count before decimation, absent when the scan was not decimated.
        public var decimatedFrom: Int?
        public var paletteSize: Int
        /// Oklab distance between a triangle's colour and its palette entry.
        public var colorErrorMean: Double
        public var colorError95: Double
        /// Bounds of `scene.gltf` in metres.
        public var boundsM: Bounds
        /// 4 by 4, column major: a point of `scene.gltf` to where the scanner saw it.
        public var worldFromScene: [Double]
        public var suggestedCellCm: Int
        /// `ARMeshClassification` raw values removed before export.
        public var droppedClasses: [Int]
        /// True when every welded edge has two distinct faces. Older captures
        /// counted duplicate triangles as neighbours, so solid fill checks again.
        public var closed: Bool
    }

    public typealias Manifest = CaptureManifest<Studio>

    public struct Options: Sendable, Equatable {
        public var mode: Mode
        public var paletteLimit: Int
        public var droppedClasses: Set<UInt8>
        public var triangleLimit: Int
        /// Room scans carry a few centimetres of detail at best, so they never suggest less than 2 cm.
        public var minimumCellCm: Int
        public init(mode: Mode = .room, paletteLimit: Int = ScanPalette.defaultLimit, droppedClasses: Set<UInt8> = [],
                    triangleLimit: Int = PaletteGLTF.maximumTriangles, minimumCellCm: Int? = nil) {
            self.mode = mode
            self.paletteLimit = paletteLimit
            self.droppedClasses = droppedClasses
            self.triangleLimit = triangleLimit
            self.minimumCellCm = minimumCellCm ?? (mode == .room ? 2 : 1)
        }
    }

    /// A scan ready to store: the scene, its per-triangle classes in scene order, and the studio block.
    public struct Prepared: Sendable, Equatable {
        public var gltf: Data
        public var classes: Data?
        public var studio: Studio
        public var palette: [SIMD3<UInt8>]
        /// The recentred mesh with triangles in scene order, and the palette entry of each.
        public var mesh: ScanMesh
        public var assignment: [Int]
        /// Triangles no keyframe saw.
        public var unseen: Int
        /// Sampled sRGB bytes in scene order, omitted when the palette is exact.
        public var faceColours: [SIMD3<UInt8>]? = nil

        public func colour(at face: Int) -> SIMD3<UInt8>? {
            guard assignment.count == mesh.triangleCount, assignment.indices.contains(face),
                  palette.indices.contains(assignment[face]) else { return nil }
            if let faceColours {
                guard faceColours.count == assignment.count else { return nil }
                return faceColours[face]
            }
            return palette[assignment[face]]
        }
    }

    /// Section 4.2 steps 1 to 6 on a world-space mesh and the keyframes that saw it.
    public static func prepare(_ world: ScanMesh, views: [ScanView], options: Options = Options()) throws -> Prepared {
        if let fault = ScanGeometry.fault(in: world) { throw CaptureError(verbatim:fault) }
        let clean = ScanGeometry.cleaned(world, droppingClasses: options.droppedClasses)
        guard clean.triangleCount > 0 else { throw CaptureError("The scan has no triangles to export.") }
        let sampled = TriangleColour.sample(clean, views: views)
        return try prepare(clean, colours: sampled.colours, unseen: sampled.unseen, options: options)
    }

    /// The same from a clean world-space mesh whose triangle colours are already known.
    public static func prepare(_ clean: ScanMesh, colours: [SIMD3<UInt8>], unseen: Int = 0, options: Options = Options()) throws -> Prepared {
        if let fault = ScanGeometry.fault(in: clean) { throw CaptureError(verbatim:fault) }
        guard clean.triangleCount > 0, colours.count == clean.triangleCount else { throw CaptureError("The scan does not have one colour per triangle.") }
        let frame = ScanGeometry.recentred(clean)
        let palette = ScanPalette.quantize(colours, limit: options.paletteLimit)
        let fitted = ScanDecimation.fit(frame.mesh, assignment: palette.assignment, limit: options.triangleLimit)
        guard fitted.mesh.triangleCount <= options.triangleLimit else {
            throw CaptureError("The scan still has \(fitted.mesh.triangleCount) triangles after decimation. The limit is \(options.triangleLimit).")
        }
        // Decimation can remove every triangle of an entry. Renumber so each entry is used.
        var renumber = [Int](repeating: -1, count: palette.colours.count), colourTable = [SIMD3<UInt8>]()
        for entry in fitted.assignment.sorted() where renumber[entry] < 0 {
            renumber[entry] = colourTable.count
            colourTable.append(palette.colours[entry])
        }
        let assignment = fitted.assignment.map { renumber[$0] }
        // Keep the sample of each surviving face even when a corner moved during
        // decimation. Compare only surviving colours, before grouping by material.
        let retained: [SIMD3<UInt8>]
        if let alive = fitted.survivingFaces {
            retained = colours.indices.compactMap { alive[$0] ? colours[$0] : nil }
        } else {
            retained = colours
        }
        let differs = assignment.indices.contains { retained[$0] != colourTable[assignment[$0]] }
        let scene = try PaletteGLTF.write(fitted.mesh, palette: colourTable, assignment: assignment,
                                          faceColours: differs ? retained : nil)
        var ordered = ScanMesh(positions: fitted.mesh.positions)
        ordered.indices.reserveCapacity(fitted.mesh.indices.count)
        for triangle in scene.order {
            ordered.indices += fitted.mesh.indices[(triangle * 3)..<(triangle * 3 + 3)]
            if !fitted.mesh.classes.isEmpty { ordered.classes.append(fitted.mesh.classes[triangle]) }
        }
        guard let bounds = ordered.bounds else { throw CaptureError("The scan has no triangles to export.") }
        let size = bounds.maximum - bounds.minimum
        let matrix = frame.worldFromScene
        let columns = [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3]
        let studio = Studio(mode: options.mode, triangleCount: ordered.triangleCount, decimatedFrom: fitted.decimatedFrom,
                            paletteSize: colourTable.count, colorErrorMean: palette.errorMean, colorError95: palette.error95,
                            boundsM: Bounds(min: (0..<3).map { Double(bounds.minimum[$0]) }, max: (0..<3).map { Double(bounds.maximum[$0]) }),
                            worldFromScene: columns.flatMap { [Double($0.x), Double($0.y), Double($0.z), Double($0.w)] },
                            suggestedCellCm: ScanGeometry.suggestedCellCm(longestSideM: max(size.x, max(size.y, size.z)), minimum: options.minimumCellCm),
                            droppedClasses: options.droppedClasses.map(Int.init).sorted(),
                            closed: ScanGeometry.isClosed(ScanGeometry.welded(ordered)))
        return Prepared(gltf: scene.gltf, classes: ordered.classes.isEmpty ? nil : Data(ordered.classes), studio: studio,
                        palette: colourTable, mesh: ordered, assignment: scene.order.map { assignment[$0] }, unseen: unseen,
                        faceColours: differs ? scene.order.map { retained[$0] } : nil)
    }

    /// The reader counts the encoded file list and manifest towards the bundle
    /// limit. SHA-256 hex is always 64 unescaped bytes, so size the final JSON
    /// without hashing the scene twice or copying its embedded buffer.
    static func checkWriteSize(_ manifest: Manifest, payloads: [CapturePayload],
                               maximumBytes: Int = CaptureBundle.maximumBytes) throws {
        if let notes = manifest.notes, notes.utf8.count > CaptureBundle.maximumManifestBytes {
            throw CaptureError("The capture manifest is too large.")
        }
        var sized = manifest
        let digest = String(repeating: "0", count: 64)
        sized.files = payloads.map {
            .init(path: $0.path, role: $0.role, bytes: $0.data.count, sha256: digest)
        }
        let bytes = try CaptureBundle.encode(sized).count
        guard bytes <= CaptureBundle.maximumManifestBytes else { throw CaptureError("The capture manifest is too large.") }
        var available = maximumBytes
        for size in [bytes] + sized.files.map(\.bytes) {
            guard size <= available else { throw CaptureError("The capture is larger than 1 GiB.") }
            available -= size
        }
    }

    /// Writes a new bundle. An existing bundle of the same name is never replaced.
    @discardableResult
    public static func write(_ scan: Prepared, preview: Data? = nil, captureId: UUID = UUID(), createdAt: Date = Date(),
                             app: Manifest.App, device: Manifest.Device, notes: String? = nil, to url: URL) throws -> Manifest {
        var payloads = [CapturePayload(path: scenePath, role: "scene", data: scan.gltf)]
        if let classes = scan.classes { payloads.append(CapturePayload(path: classesPath, role: "classification", data: classes)) }
        if let preview { payloads.append(CapturePayload(path: previewPath, role: "image", data: preview)) }
        let manifest = Manifest(format: format, formatVersion: formatVersion, captureId: captureId, createdAt: createdAt, app: app, device: device,
                                clock: .init(source: "ARFrame.timestamp", unit: "s"), notes: notes, studio: scan.studio)
        try checkWriteSize(manifest, payloads: payloads)
        return try CaptureBundle.write(manifest, payloads: payloads, to: url)
    }

    /// A bundle that passed every check.
    public struct Capture: Sendable, Equatable {
        public var manifest: Manifest
        public var scene: Data
        public var classes: Data?
    }

    /// Checks the manifest, every file's size and SHA-256, and that the studio block describes the scene.
    public static func read(_ url: URL) throws -> Capture {
        let manifest: Manifest = try CaptureBundle.open(url, format: format, maximumVersion: formatVersion)
        guard let sceneFile = manifest.file(role: "scene"), sceneFile.path == scenePath else {
            throw CaptureError("The scan has no scene.gltf.")
        }
        let scene = try Data(contentsOf: url.appendingPathComponent(sceneFile.path))
        let summary = try PaletteGLTF.summary(of: scene)
        let studio = manifest.studio
        guard summary.triangles == studio.triangleCount, summary.materials == studio.paletteSize else {
            throw CaptureError("The scan's manifest lists \(studio.triangleCount) triangles and \(studio.paletteSize) colours. Its scene has \(summary.triangles) and \(summary.materials).")
        }
        guard (1...PaletteGLTF.maximumTriangles).contains(studio.triangleCount), (1...256).contains(studio.paletteSize),
              studio.worldFromScene.count == 16, studio.worldFromScene.allSatisfy(\.isFinite),
              studio.boundsM.min.count == 3, studio.boundsM.max.count == 3, (studio.boundsM.min + studio.boundsM.max).allSatisfy(\.isFinite),
              ScanGeometry.cellChoicesCm.contains(studio.suggestedCellCm), studio.colorErrorMean >= 0, studio.colorError95 >= 0 else {
            throw CaptureError("The scan's manifest has a studio field outside its range.")
        }
        var classes: Data?
        if let file = manifest.file(role: "classification") {
            let bytes = try Data(contentsOf: url.appendingPathComponent(file.path))
            guard bytes.count == studio.triangleCount else {
                throw CaptureError("The scan has \(bytes.count) triangle classes for \(studio.triangleCount) triangles.")
            }
            classes = bytes
        }
        return Capture(manifest: manifest, scene: scene, classes: classes)
    }
}
