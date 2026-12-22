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

    public static func write(_ mesh: ScanMesh, palette: [SIMD3<UInt8>], assignment: [Int]) throws -> Scene {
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
        let indexStart = buffer.count
        var order = [Int]()
        order.reserveCapacity(mesh.triangleCount)
        for group in groups {
            for triangle in group {
                order.append(triangle)
                for corner in 0..<3 { append(mesh.indices[triangle * 3 + corner].littleEndian) }
            }
        }

        func number(_ value: Double) -> String { String(format: "%.9g", value) }
        func triple(_ v: SIMD3<Float>) -> String { "[\(number(Double(v.x))),\(number(Double(v.y))),\(number(Double(v.z)))]" }
        var accessors = ["{\"bufferView\":0,\"componentType\":5126,\"count\":\(mesh.positions.count),\"type\":\"VEC3\",\"min\":\(triple(low)),\"max\":\(triple(high))}"]
        var primitives = [String](), materials = [String]()
        var offset = 0
        for (entry, group) in groups.enumerated() {
            accessors.append("{\"bufferView\":1,\"byteOffset\":\(offset),\"componentType\":5125,\"count\":\(group.count * 3),\"type\":\"SCALAR\"}")
            primitives.append("{\"attributes\":{\"POSITION\":0},\"indices\":\(entry + 1),\"material\":\(entry),\"mode\":4}")
            let c = palette[entry]
            materials.append("{\"name\":\"palette-\(entry)\",\"pbrMetallicRoughness\":{\"baseColorFactor\":[\(number(factor(c.x))),\(number(factor(c.y))),\(number(factor(c.z))),1],\"metallicFactor\":0,\"roughnessFactor\":0.72}}")
            offset += group.count * 12
        }
        let json = "{\"asset\":{\"version\":\"2.0\",\"generator\":\"Voxel Scan palette writer 1\"},\"scene\":0,\"scenes\":[{\"nodes\":[0]}],"
            + "\"nodes\":[{\"mesh\":0,\"name\":\"scan\"}],\"meshes\":[{\"name\":\"scan\",\"primitives\":[\(primitives.joined(separator: ","))]}],"
            + "\"materials\":[\(materials.joined(separator: ","))],\"accessors\":[\(accessors.joined(separator: ","))],"
            + "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":\(indexStart),\"target\":34962},"
            + "{\"buffer\":0,\"byteOffset\":\(indexStart),\"byteLength\":\(buffer.count - indexStart),\"target\":34963}],"
            + "\"buffers\":[{\"byteLength\":\(buffer.count),\"uri\":\"data:application/octet-stream;base64,\(buffer.base64EncodedString())\"}]}\n"
        return Scene(gltf: Data(json.utf8), order: order)
    }

    /// Triangle count and palette size of a file this writer made, read back from its JSON.
    public static func summary(of gltf: Data) throws -> (triangles: Int, materials: Int) {
        guard let object = try? JSONSerialization.jsonObject(with: gltf) as? [String: Any],
              let accessors = object["accessors"] as? [[String: Any]], let materials = object["materials"] as? [[String: Any]],
              let meshes = object["meshes"] as? [[String: Any]], meshes.count == 1,
              let primitives = meshes[0]["primitives"] as? [[String: Any]] else {
            throw CaptureError("scene.gltf is not a palette scene.")
        }
        var indices = 0
        for primitive in primitives {
            guard let accessor = primitive["indices"] as? Int, accessors.indices.contains(accessor),
                  let count = accessors[accessor]["count"] as? Int, count % 3 == 0 else {
                throw CaptureError("scene.gltf has a primitive without triangle indices.")
            }
            indices += count
        }
        return (indices / 3, materials.count)
    }
}
