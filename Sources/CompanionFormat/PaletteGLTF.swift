import Foundation
import simd

/// Section 4.2 step 5: a self-contained glTF 2.0 file the baker's importer takes unchanged.
///
/// One mesh, one primitive per palette entry in palette order, `UNSIGNED_INT` indices, one embedded base64 buffer, and
/// `baseColorFactor = pow(srgb, 2.2)` so the importer's `pow(c, 1 / 2.2)` returns the palette byte.
public enum PaletteGLTF {
    public static let maximumTriangles = 1_000_000

    public struct Scene: Sendable, Equatable {
        public var gltf: Data
        /// Input triangle index of each triangle in file order: grouped by palette entry, input order kept inside a group.
        public var order: [Int]
    }

    /// The colour factor written for one sRGB byte.
    public static func factor(_ byte: UInt8) -> Double { pow(Double(byte) / 255, 2.2) }

    public static func write(_ mesh: ScanMesh, palette: [SIMD3<UInt8>], assignment: [Int],
                             faceColours: [SIMD3<UInt8>]? = nil) throws -> Scene {
        if let fault = ScanGeometry.fault(in: mesh) { throw CaptureError(verbatim:fault) }
        guard mesh.triangleCount > 0 else { throw CaptureError("The scan has no triangles.") }
        guard mesh.triangleCount <= maximumTriangles else {
            throw CaptureError("The scan has \(mesh.triangleCount) triangles. The baker imports at most \(maximumTriangles).")
        }
        guard assignment.count == mesh.triangleCount, !palette.isEmpty, palette.count <= 256,
              assignment.allSatisfy({ palette.indices.contains($0) }) else {
            throw CaptureError("The palette does not cover every triangle.")
        }
        guard mesh.positions.count <= 3_000_000 else { throw CaptureError("The scan has more than three million vertices.") }
        if let faceColours, faceColours.count != mesh.triangleCount { throw FaceColours.invalid }
        var groups = [[Int]](repeating: [], count: palette.count)
        for (triangle, entry) in assignment.enumerated() { groups[entry].append(triangle) }
        guard groups.allSatisfy({ !$0.isEmpty }) else { throw CaptureError("A palette entry has no triangles.") }

        var buffer = Data(capacity: mesh.positions.count * 12 + mesh.indices.count * 4)
        func append<T>(_ value: T) { withUnsafeBytes(of: value) { buffer.append(contentsOf: $0) } }
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for position in mesh.positions {
            low = simd_min(low, position)
            high = simd_max(high, position)
            for axis in 0..<3 { append(position[axis].bitPattern.littleEndian) }
        }
        var order = [Int]()
        order.reserveCapacity(mesh.triangleCount)
        for group in groups {
            for triangle in group {
                order.append(triangle)
                for corner in 0..<3 { append(mesh.indices[triangle * 3 + corner].littleEndian) }
            }
        }

        // Keep each palette primitive intact for earlier readers. Store the
        // optional RGB triplets in the same order as the emitted index triples.
        if let faceColours {
            let start = buffer.count, length = order.count * 3
            buffer.count += length
            try buffer.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                for (face, original) in order.enumerated() {
                    if face.isMultiple(of:4096) { try Task.checkCancellation() }
                    let rgb = faceColours[original], at = start + 3 * face
                    bytes[at] = rgb.x
                    bytes[at+1] = rgb.y
                    bytes[at+2] = rgb.z
                }
            }
        }

        let header = prefix(vertexCount: mesh.positions.count, low: low, high: high, palette: palette,
                            counts: groups.map(\.count), hasFaceColours: faceColours != nil)
        var gltf = Data(header.utf8)
        gltf.append(buffer.base64EncodedData())
        gltf.append(suffix)
        return Scene(gltf: gltf, order: order)
    }

    private static let suffix = Data("\"}]}\n".utf8)
    private static let headerLimit = 256 * 1024
    // 3 million XYZ positions, a million index triples and one RGB triplet per face.
    public static let maximumSceneBytes = headerLimit + 68_000_000 + suffix.count

    /// The v1 writer and saved-scan reader share the same layout. Comparing only
    /// this bounded prefix also validates every offset, transform and primitive
    /// without having to encode a second copy of the large embedded buffer.
    private static func prefix(vertexCount: Int, low: SIMD3<Float>, high: SIMD3<Float>,
                               palette: [SIMD3<UInt8>], counts: [Int], hasFaceColours: Bool) -> String {
        let indexStart = vertexCount * 12
        let triangles = counts.reduce(0, +)
        let indexLength = triangles * 12
        let start = indexStart + indexLength
        let length = hasFaceColours ? triangles * 3 : 0
        let bufferLength = start + length
        var extras = "", colourView = ""
        if hasFaceColours {
            extras = ",\"extras\":{\"voxelScanFaceColours\":{\"version\":1,\"bufferView\":2,\"count\":\(triangles)}}"
            colourView = ",{\"buffer\":0,\"byteOffset\":\(start),\"byteLength\":\(length)}"
        }
        func number(_ value: Double) -> String { String(format: "%.9g", value) }
        func triple(_ v: SIMD3<Float>) -> String { "[\(number(Double(v.x))),\(number(Double(v.y))),\(number(Double(v.z)))]" }
        var accessors = ["{\"bufferView\":0,\"componentType\":5126,\"count\":\(vertexCount),\"type\":\"VEC3\",\"min\":\(triple(low)),\"max\":\(triple(high))}"]
        var primitives = [String](), materials = [String]()
        var offset = 0
        for (entry, count) in counts.enumerated() {
            accessors.append("{\"bufferView\":1,\"byteOffset\":\(offset),\"componentType\":5125,\"count\":\(count * 3),\"type\":\"SCALAR\"}")
            primitives.append("{\"attributes\":{\"POSITION\":0},\"indices\":\(entry + 1),\"material\":\(entry),\"mode\":4}")
            let c = palette[entry]
            materials.append("{\"name\":\"palette-\(entry)\",\"pbrMetallicRoughness\":{\"baseColorFactor\":[\(number(factor(c.x))),\(number(factor(c.y))),\(number(factor(c.z))),1],\"metallicFactor\":0,\"roughnessFactor\":0.72}}")
            offset += count * 12
        }
        return "{\"asset\":{\"version\":\"2.0\",\"generator\":\"Voxel Scan palette writer 1\"},\"scene\":0,\"scenes\":[{\"nodes\":[0]}],"
            + "\"nodes\":[{\"mesh\":0,\"name\":\"scan\"}],\"meshes\":[{\"name\":\"scan\",\"primitives\":[\(primitives.joined(separator: ","))]\(extras)}],"
            + "\"materials\":[\(materials.joined(separator: ","))],\"accessors\":[\(accessors.joined(separator: ","))],"
            + "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":\(indexStart),\"target\":34962},"
            + "{\"buffer\":0,\"byteOffset\":\(indexStart),\"byteLength\":\(indexLength),\"target\":34963}\(colourView)],"
            + "\"buffers\":[{\"byteLength\":\(bufferLength),\"uri\":\"data:application/octet-stream;base64,"
    }

    private struct SavedLayout: Decodable {
        struct Accessor: Decodable { let count: Int }
        struct Material: Decodable {
            struct Factors: Decodable { let baseColorFactor: [Double] }
            let pbrMetallicRoughness: Factors
        }
        struct Mesh: Decodable { let extras: MeshExtras? }
        let meshes: [Mesh]
        let materials: [Material]
        let accessors: [Accessor]
    }

    /// Restore a verified Voxel Scan v1 scene in file order. Re-quantizing or
    /// centring a second time would change surface colours and voxel boundaries.
    public static func restore(_ gltf: Data, classes: Data?, studio: VoxelScan.Studio) throws -> VoxelScan.Prepared {
        try Task.checkCancellation()
        let invalid = CaptureError("This scan cannot be reopened. Check its saved geometry and colours.")
        let marker = Data(#""uri":"data:application/octet-stream;base64,"#.utf8)
        guard (1...maximumTriangles).contains(studio.triangleCount), (1...256).contains(studio.paletteSize),
              classes == nil || classes?.count == studio.triangleCount,
              gltf.count <= maximumSceneBytes, gltf.suffix(suffix.count) == suffix,
              let body = gltf.prefix(headerLimit).range(of: marker)?.upperBound,
              body <= gltf.endIndex - suffix.count else { throw invalid }
        let header = gltf[..<body]
        guard let layout = try? JSONDecoder().decode(SavedLayout.self, from: header + suffix),
              layout.meshes.count == 1, layout.materials.count == studio.paletteSize,
              layout.accessors.count == studio.paletteSize + 1,
              let vertexCount = layout.accessors.first?.count, (1...3_000_000).contains(vertexCount) else { throw invalid }
        let counts = try layout.accessors.dropFirst().map { accessor in
            guard (3...3 * maximumTriangles).contains(accessor.count), accessor.count.isMultiple(of: 3) else { throw invalid }
            return accessor.count / 3
        }
        guard counts.reduce(0, +) == studio.triangleCount else { throw invalid }
        let palette = try layout.materials.map { material in
            let rgba = material.pbrMetallicRoughness.baseColorFactor
            guard rgba.count == 4, rgba.allSatisfy({ (0...1).contains($0) }) else { throw invalid }
            func channel(_ i: Int) -> UInt8 { UInt8((pow(rgba[i], 1 / 2.2) * 255).rounded()) }
            return SIMD3(channel(0), channel(1), channel(2))
        }
        let painted = layout.meshes[0].extras?.faceColours != nil
        let length = vertexCount * 12 + studio.triangleCount * (painted ? 15 : 12)
        let payload = gltf[body..<(gltf.endIndex - suffix.count)]
        guard payload.count == (length + 2) / 3 * 4,
              let buffer = Data(base64Encoded: payload), buffer.count == length else { throw invalid }
        try Task.checkCancellation()
        var mesh = ScanMesh(classes: classes.map { Array($0) } ?? [])
        mesh.positions.reserveCapacity(vertexCount)
        mesh.indices.reserveCapacity(studio.triangleCount * 3)
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        var colours = [SIMD3<UInt8>]()
        try buffer.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            func word(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            for i in 0..<vertexCount {
                if i.isMultiple(of: 4096) { try Task.checkCancellation() }
                let x = i * 12
                let p = SIMD3(Float(bitPattern: word(x)), Float(bitPattern: word(x+4)), Float(bitPattern: word(x+8)))
                guard p.x.isFinite, p.y.isFinite, p.z.isFinite, simd_reduce_max(simd_abs(p)) <= 1e12 else { throw invalid }
                low = simd_min(low, p)
                high = simd_max(high, p)
                mesh.positions.append(p)
            }
            let expected = prefix(vertexCount: vertexCount, low: low, high: high, palette: palette,
                                  counts: counts, hasFaceColours: painted)
            guard header.elementsEqual(expected.utf8) else { throw invalid }
            let start = vertexCount * 12
            for i in 0..<(studio.triangleCount * 3) {
                if i.isMultiple(of: 8192) { try Task.checkCancellation() }
                let index = word(start + i * 4)
                guard index < vertexCount else { throw invalid }
                mesh.indices.append(index)
            }
            if painted {
                colours.reserveCapacity(studio.triangleCount)
                for i in 0..<studio.triangleCount {
                    if i.isMultiple(of: 4096) { try Task.checkCancellation() }
                    let offset = start + studio.triangleCount * 12 + 3 * i
                    colours.append(SIMD3(raw[offset], raw[offset+1], raw[offset+2]))
                }
            }
        }
        guard let bounds = mesh.bounds, studio.boundsM.min == (0..<3).map({ Double(bounds.minimum[$0]) }),
              studio.boundsM.max == (0..<3).map({ Double(bounds.maximum[$0]) }) else { throw invalid }
        var assignment = [Int]()
        assignment.reserveCapacity(studio.triangleCount)
        for (index, count) in counts.enumerated() {
            assignment.append(contentsOf: repeatElement(index, count: count))
        }
        // The optional unseen-face counter belongs to the live keyframes only.
        return VoxelScan.Prepared(gltf: gltf, classes: classes, studio: studio, palette: palette, mesh: mesh,
                                  assignment: assignment, unseen: 0, faceColours: painted ? colours : nil)
    }

    /// glTF extras can legally be any JSON value. Only a recognised key
    /// opts into the scan payload. Never silently drop malformed captured RGB.
    public struct MeshExtras: Decodable, Sendable {
        public let faceColours: FaceColours?
        private enum Key: String, CodingKey { case voxelScanFaceColours }

        public init(from decoder: Decoder) throws {
            guard let object = try? decoder.container(keyedBy: Key.self), object.contains(.voxelScanFaceColours) else {
                faceColours = nil
                return
            }
            guard let value = try? object.decode(FaceColours.self, forKey: .voxelScanFaceColours) else {
                throw FaceColours.invalid
            }
            faceColours = value
        }
    }

    public struct BufferView: Decodable, Sendable {
        public let buffer, byteLength: Int
        public let byteOffset, byteStride: Int?
    }

    public struct FaceColours: Decodable, Sendable {
        public let version, bufferView, count: Int
        public static var invalid: CaptureError {
            CaptureError("Check the Voxel Scan triangle colours and their buffer range.")
        }

        /// One tightly packed, non-aliased trailing view in the capture's
        /// single embedded buffer. Check before any multiplication or slicing.
        public func byteRange(in views: [BufferView], bufferLength: Int) throws -> Range<Int> {
            guard version == 1, (1...maximumTriangles).contains(count), views.indices.contains(bufferView),
                  (0...CaptureBundle.maximumBytes).contains(bufferLength) else { throw Self.invalid }
            let view = views[bufferView], start = view.byteOffset ?? 0
            guard view.buffer == 0, view.byteStride == nil, view.byteLength == count * 3,
                  start >= 0, start == bufferLength - view.byteLength else { throw Self.invalid }
            for (index, other) in views.enumerated() where index != bufferView {
                let offset = other.byteOffset ?? 0
                guard other.buffer == 0, offset >= 0, offset <= start,
                      other.byteLength >= 0, other.byteLength <= start - offset else { throw Self.invalid }
            }
            return start..<bufferLength
        }
    }

    private struct Header: Decodable {
        struct Accessor: Decodable { let count: Int }
        struct Primitive: Decodable { let indices: Int }
        struct Mesh: Decodable { let primitives: [Primitive]; let extras: MeshExtras? }
        struct Material: Decodable {}
        struct Buffer: Decodable { let uri: String; let byteLength: Int }
        let accessors: [Accessor]
        let materials: [Material]
        let meshes: [Mesh]
        let buffers: [Buffer]?
        let bufferViews: [BufferView]?
    }

    /// Large files in the phone library are inspected using only their
    /// bounded JSON header after hashing the complete file on disk.
    public static func inspect(_ gltf: Data, omittedBase64Bytes: Int = 0) throws
        -> (triangles: Int, materials: Int, hasFaceColours: Bool) {
        let header: Header
        do { header = try JSONDecoder().decode(Header.self, from:gltf) }
        catch let error as CaptureError { throw error }
        catch { throw CaptureError("scene.gltf is not a palette scene.") }
        guard header.meshes.count == 1 else { throw CaptureError("scene.gltf is not a palette scene.") }
        let mesh = header.meshes[0]
        var triangles = 0
        for primitive in mesh.primitives {
            let accessor = primitive.indices
            guard header.accessors.indices.contains(accessor) else {
                throw CaptureError("scene.gltf has a primitive without triangle indices.")
            }
            let count = header.accessors[accessor].count
            guard count > 0, count.isMultiple(of:3), count / 3 <= maximumTriangles - triangles else {
                throw CaptureError("scene.gltf has a primitive without triangle indices.")
            }
            triangles += count / 3
        }
        if let ref = mesh.extras?.faceColours {
            let prefix = "data:application/octet-stream;base64,"
            guard ref.count == triangles, let views = header.bufferViews, let buffers = header.buffers,
                  buffers.count == 1, let buffer = buffers.first, buffer.uri.hasPrefix(prefix) else {
                throw FaceColours.invalid
            }
            _ = try ref.byteRange(in:views, bufferLength:buffer.byteLength)
            let encoded = (buffer.byteLength + 2) / 3 * 4
            guard (0...encoded).contains(omittedBase64Bytes),
                  buffer.uri.utf8.count - prefix.utf8.count == encoded - omittedBase64Bytes else {
                throw FaceColours.invalid
            }
        }
        return (triangles,header.materials.count,mesh.extras?.faceColours != nil)
    }

    public static func summary(of gltf: Data) throws -> (triangles: Int, materials: Int) {
        let info = try inspect(gltf)
        return (info.triangles,info.materials)
    }
}
