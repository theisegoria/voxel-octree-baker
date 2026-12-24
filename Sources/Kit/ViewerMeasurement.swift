import Foundation
import SVOReader
import simd

/// The limit is in physical pixels along the longer edge. Economy also
/// limits sampling on a small Retina window to one pixel per point.
public enum ViewerQuality: String, CaseIterable, Sendable {
    case automatic, economy, sharp

    public func textureSize(width: Double, height: Double, displayScale: Double, lowPower: Bool) -> SIMD2<Int> {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return SIMD2(repeating: 1) }
        let economical = self == .economy || (self == .automatic && lowPower)
        let backing = displayScale.isFinite && displayScale > 0 ? displayScale : 1
        let scale = min(economical ? min(1, backing) : backing, (economical ? 860 : 1920) / max(1, width, height))
        return SIMD2(max(1, Int((width * scale).rounded())), max(1, Int((height * scale).rounded())))
    }
}

/// The Mac ray viewport measures both axes in units of its shorter side.
/// Screen coordinates are fractions of the displayed view, with Y down.
public struct ViewerLens: Sendable, Equatable {
    public let yaw, pitch, zoom: Float
    public let eye: SIMD3<Float>?

    public init(yaw: Double, pitch: Double, zoom: Double, eye: SIMD3<Float>? = nil) {
        self.yaw = Float(yaw)
        self.pitch = Float(pitch)
        self.zoom = Float(zoom)
        self.eye = eye
    }

    public func uniforms(mode: Int) -> SIMD4<Float> { SIMD4(yaw, pitch, zoom, Float(mode)) }
    public var position: SIMD4<Float> { SIMD4(eye ?? .zero, eye == nil ? 0 : 1) }

    /// Original one-pixel-per-point sizing for callers without a backing scale.
    public static func textureSize(width: Double, height: Double) -> SIMD2<Int> {
        ViewerQuality.economy.textureSize(width: width, height: height, displayScale: 1, lowPower: false)
    }

    /// SwiftUI gestures arrive in points. Normalize before mapping to
    /// the drawable so fractional backing scales and pixel caps both work.
    public static func location(x: Double, y: Double, width: Double, height: Double) -> SIMD2<Double>? {
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              (0...width).contains(x), (0...height).contains(y) else { return nil }
        return SIMD2(x / width, y / height)
    }

    /// The texel actually under the pointer, including rounded drawable sizes.
    public static func texel(at point: SIMD2<Double>, size: SIMD2<Int>) -> SIMD4<UInt32>? {
        guard (0...1).contains(point.x), (0...1).contains(point.y),
              (1...16384).contains(size.x), (1...16384).contains(size.y) else { return nil }
        return SIMD4(UInt32(min(size.x - 1, Int(point.x * Double(size.x)))),
                     UInt32(min(size.y - 1, Int(point.y * Double(size.y)))), UInt32(size.x), UInt32(size.y))
    }

    public func project(_ hit: ViewerSample, size: SIMD2<Int>) -> SIMD2<Double>? {
        guard size.x > 0, size.y > 0 else { return nil }
        let p = hit.grid / Float(hit.side) - (eye ?? SIMD3(repeating: 0.5))
        let x = cos(yaw) * p.x + sin(yaw) * p.z
        let z = -sin(yaw) * p.x + cos(yaw) * p.z
        let y = cos(pitch) * p.y - sin(pitch) * z
        let depth = -(sin(pitch) * p.y + cos(pitch) * z)
        if eye != nil && depth <= 0 { return nil }
        let scale = eye == nil ? zoom / 1.5 : zoom / (1.05 * depth)
        let offset = SIMD2<Double>(Double(x), -Double(y)) * Double(scale) * Double(min(size.x, size.y))
        let point = offset / SIMD2<Double>(size) + SIMD2<Double>(repeating: 0.5)
        guard (0...1).contains(point.x), (0...1).contains(point.y) else { return nil }
        return point
    }
}

/// A measured point is on a baked cell face. The stored mesh normal is an
/// independent material attribute and need not point along that face.
public struct ViewerSample: Sendable, Encodable, Equatable {
    public enum Stratum: String, Encodable, Sendable { case bedrock, soil, sediment }
    public let cell: SIMD3<Int32>
    public let entryFaces: SIMD3<Int32>
    public let positionMetres: SIMD3<Double>
    public let edgeMetres: Double
    public let rayDistanceMetres: Double
    public let leafIndex: UInt32
    public let albedoSRGB: SIMD3<UInt8>
    public let roughness, metalness, emission: UInt8
    public let normal: SIMD3<Float>
    public let stratum: Stratum?
    public let runtimeAgrees: Bool
    fileprivate let grid: SIMD3<Float>
    fileprivate let side: Int

    enum CodingKeys: String, CodingKey {
        case cell, entryFaces, positionMetres, edgeMetres, rayDistanceMetres, leafIndex, albedoSRGB
        case roughness, metalness, emission, normal, stratum, runtimeAgrees
    }

    public var hexColour: String {
        String(format: "#%02X%02X%02X", albedoSRGB.x, albedoSRGB.y, albedoSRGB.z)
    }

    public var faces: [String] {
        ["X", "Y", "Z"].enumerated().compactMap { i, axis in
            let sign = entryFaces[i]
            return sign == 0 ? nil : (sign == 1 ? "+" : "−") + axis
        }
    }
}

/// Validated only once per measured preview revision. Never maps new files
/// or waits for the GPU on the main actor during a pick.
public struct ViewerProbe: Sendable {
    private let file: OctreeFile
    public static let rowCount = 5

    @concurrent public static func open(_ tree: Data) async throws -> Self {
        try Task.checkCancellation()
        return try Self(tree)
    }

    @concurrent public static func open(_ snapshot: EngineExportSnapshot) async throws -> Self {
        try Task.checkCancellation()
        // Attribute-only edits detach the bytes from the old reader. Never measure
        // against the pre-paint attributes even though all cell indices still match.
        let file = try snapshot.tree.reader ?? OctreeFile(sharing: snapshot.tree.bytes)
        try Task.checkCancellation()
        return Self(validated: file)
    }

    private init(validated file: OctreeFile) { self.file = file }
    init(_ tree: Data) throws { file = try OctreeFile(data: tree) }

    /// The five uint4 rows match the rayViewportProbe kernel. A miss never
    /// overwrites a valid pin. Check the exact DDA leaf against the reader.
    public func sample(_ rows: [SIMD4<UInt32>]) throws -> ViewerSample? {
        let invalid = StudioError("The selected surface no longer matches the preview.")
        guard rows.count == Self.rowCount else { throw invalid }
        let address = rows[0], index = address.x
        if index == .max { return nil }
        guard address.y < file.side, address.z < file.side, address.w < file.side,
              file.leafIndex(x: Int(address.y), y: Int(address.z), z: Int(address.w)) == index,
              let attribute = file.attribute(at: index) else { throw invalid }
        let cell = SIMD3<Int32>(Int32(address.y), Int32(address.z), Int32(address.w))
        let faces = SIMD3<Int32>(Int32(bitPattern: rows[1].x), Int32(bitPattern: rows[1].y),
                                 Int32(bitPattern: rows[1].z))
        func floats(_ row: SIMD4<UInt32>) -> SIMD3<Float> {
            SIMD3(Float(bitPattern: row.x), Float(bitPattern: row.y), Float(bitPattern: row.z))
        }
        let grid = floats(rows[2])
        let origin = SIMD3<Double>(file.origin), edge = Double(file.cellSize)
        let direction = SIMD3<Double>(floats(rows[4]))
        let rayOrigin = origin + SIMD3<Double>(floats(rows[3])) * edge
        let t = Double(Float(bitPattern: rows[1].w))
        guard t.isFinite, t >= 0, simd_length_squared(direction) > 0 else { throw invalid }
        for k in 0..<3 {
            guard (-1...1).contains(faces[k]), (Float(cell[k])...Float(cell[k]+1)).contains(grid[k]),
                  rayOrigin[k].isFinite, direction[k].isFinite else { throw invalid }
            if faces[k] != 0 {
                guard Double(faces[k]) * direction[k] < 0,
                      grid[k] == Float(cell[k] + (faces[k] > 0 ? 1 : 0)) else { throw invalid }
            }
        }
        let exact = file.castWorld(origin: rayOrigin, direction: direction, maxDistance: .greatestFiniteMagnitude)
        let metalPosition = origin + SIMD3<Double>(grid) * edge
        let metalDistance = t * simd_length(direction) * edge
        // One thousandth of a cell accommodates the Metal ray's float
        // arithmetic across a 1024-cell root without accepting a new leaf.
        let tolerance = 0.001 * edge
        let same = exact.map {
            $0.cell == cell && $0.entryFaces == faces && $0.attribute == attribute &&
            abs($0.distance - metalDistance) <= tolerance &&
            simd_distance($0.position, metalPosition) <= tolerance
        } ?? false
        // At a floating-point grazing boundary keep the visible Metal cell,
        // flag the disagreement and never substitute a different host cell.
        let world = same ? exact!.position : metalPosition
        var stratum: ViewerSample.Stratum?
        if file.source == .terrainColumns {
            let bytes = [attribute.red, attribute.green, attribute.blue, attribute.roughness,
                         attribute.normalX, attribute.normalY, attribute.metalness, attribute.emission]
            let word = bytes.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
            if let i = TerrainColumns.palette.firstIndex(of: word) {
                stratum = [ViewerSample.Stratum.bedrock, .soil, .sediment][i]
            }
        }
        return ViewerSample(cell: cell, entryFaces: faces, positionMetres: world, edgeMetres: edge,
                            rayDistanceMetres: same ? exact!.distance : metalDistance,
                            leafIndex: index, albedoSRGB: SIMD3(attribute.red, attribute.green, attribute.blue),
                            roughness: attribute.roughness, metalness: attribute.metalness, emission: attribute.emission,
                            normal: attribute.normal, stratum: stratum, runtimeAgrees: same, grid: grid, side: file.side)
    }
}

public struct ViewerRuler: Sendable, Equatable {
    public enum Pin: String, CaseIterable, Sendable { case a = "A", b = "B" }
    public var active = Pin.a
    public private(set) var a: ViewerSample?
    public private(set) var b: ViewerSample?

    public init() {}

    public mutating func place(_ sample: ViewerSample) {
        switch active {
        case .a: a = sample
        case .b: b = sample
        }
        if a == nil { active = .a }
        else if b == nil { active = .b }
    }

    public var selected: ViewerSample? { active == .a ? a ?? b : b ?? a }

    public var deltaMetres: SIMD3<Double>? {
        guard let a, let b else { return nil }
        return b.positionMetres - a.positionMetres
    }

    public var distanceMetres: Double? { deltaMetres.map { simd_length($0) } }

    public func json() throws -> String {
        struct Report: Encodable {
            let version = 1
            let a, b: ViewerSample?
            let deltaMetres: SIMD3<Double>?
            let distanceMetres: Double?
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let report = Report(a: a, b: b, deltaMetres: deltaMetres, distanceMetres: distanceMetres)
        return String(decoding: try encoder.encode(report), as: UTF8.self)
    }
}
