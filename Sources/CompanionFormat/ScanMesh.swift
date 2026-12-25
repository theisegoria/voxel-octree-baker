import Foundation
import simd

/// An indexed triangle mesh in metres, Y up, with one classification byte per triangle when the scanner supplied one.
public struct ScanMesh: Sendable, Equatable {
    public var positions: [SIMD3<Float>]
    /// Three vertex indices per triangle.
    public var indices: [UInt32]
    /// One `ARMeshClassification` raw value per triangle, or empty.
    public var classes: [UInt8]

    public init(positions: [SIMD3<Float>] = [], indices: [UInt32] = [], classes: [UInt8] = []) {
        self.positions = positions
        self.indices = indices
        self.classes = classes
    }

    public var triangleCount: Int { indices.count / 3 }

    public func corners(_ triangle: Int) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        (positions[Int(indices[triangle * 3])], positions[Int(indices[triangle * 3 + 1])], positions[Int(indices[triangle * 3 + 2])])
    }

    public func centroid(_ triangle: Int) -> SIMD3<Float> {
        let c = corners(triangle)
        return (c.0 + c.1 + c.2) / 3
    }

    /// Unit normal, or zero for a degenerate triangle.
    public func normal(_ triangle: Int) -> SIMD3<Float> {
        let c = corners(triangle)
        let n = simd_cross(c.1 - c.0, c.2 - c.0)
        let length = simd_length(n)
        return length > 0 ? n / length : .zero
    }

    /// Smallest and largest coordinate of the vertices triangles use. Nil for a mesh without triangles.
    public var bounds: (minimum: SIMD3<Float>, maximum: SIMD3<Float>)? {
        guard !indices.isEmpty else { return nil }
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for index in indices {
            low = simd_min(low, positions[Int(index)])
            high = simd_max(high, positions[Int(index)])
        }
        return (low, high)
    }
}

/// Section 4.2 steps 1, 2 and 6 of the Voxel Scan brief: clean the geometry, set its frame, and size the bake.
public enum ScanGeometry {
    /// The first reason a mesh cannot be used, or nil.
    public static func fault(in mesh: ScanMesh) -> String? {
        if mesh.indices.count % 3 != 0 { return "The mesh has an incomplete triangle." }
        if !mesh.classes.isEmpty && mesh.classes.count != mesh.triangleCount { return "The mesh does not have one class per triangle." }
        if mesh.indices.contains(where: { Int($0) >= mesh.positions.count }) { return "A triangle names a vertex the mesh does not have." }
        if mesh.positions.contains(where: { !($0.x.isFinite && $0.y.isFinite && $0.z.isFinite) }) { return "A vertex is not a finite position." }
        return nil
    }

    /// Removes triangles with a repeated corner or no area, triangles of the dropped classes, and vertices nothing uses.
    /// Triangle order is kept.
    public static func cleaned(_ mesh: ScanMesh, droppingClasses dropped: Set<UInt8> = []) -> ScanMesh {
        var result = ScanMesh()
        var remap = [UInt32](repeating: .max, count: mesh.positions.count)
        for triangle in 0..<mesh.triangleCount {
            let a = mesh.indices[triangle * 3], b = mesh.indices[triangle * 3 + 1], c = mesh.indices[triangle * 3 + 2]
            if a == b || b == c || a == c { continue }
            let p = mesh.corners(triangle)
            if simd_length_squared(simd_cross(p.1 - p.0, p.2 - p.0)) <= 1e-14 { continue }
            if !mesh.classes.isEmpty && dropped.contains(mesh.classes[triangle]) { continue }
            for index in [a, b, c] {
                if remap[Int(index)] == .max {
                    remap[Int(index)] = UInt32(result.positions.count)
                    result.positions.append(mesh.positions[Int(index)])
                }
                result.indices.append(remap[Int(index)])
            }
            if !mesh.classes.isEmpty { result.classes.append(mesh.classes[triangle]) }
        }
        return result
    }

    /// Moves the mesh so its lowest point is at Y = 0 and the centre of its X, Z bounds is at 0.
    /// `worldFromScene` takes a point of the returned mesh back to where the scanner saw it.
    public static func recentred(_ mesh: ScanMesh) -> (mesh: ScanMesh, worldFromScene: simd_float4x4) {
        guard let bounds = mesh.bounds else { return (mesh, matrix_identity_float4x4) }
        let offset = SIMD3((bounds.minimum.x + bounds.maximum.x) / 2, bounds.minimum.y, (bounds.minimum.z + bounds.maximum.z) / 2)
        var moved = mesh
        for index in moved.positions.indices { moved.positions[index] -= offset }
        var transform = matrix_identity_float4x4
        transform.columns.3 = SIMD4(offset, 1)
        return (moved, transform)
    }

    /// Every edge must join two distinct faces. Test welded indices so overlapping
    /// anchors cannot make a copy of the same triangle look like a closed shell.
    public static func isClosed(_ mesh: ScanMesh) -> Bool {
        guard mesh.triangleCount > 0 else { return false }
        // Store the opposite corner of the first face, or -1 for a paired edge.
        var opposite = [UInt64: Int]()
        opposite.reserveCapacity(mesh.indices.count)
        for triangle in 0..<mesh.triangleCount {
            for corner in 0..<3 {
                let a = mesh.indices[triangle * 3 + corner], b = mesh.indices[triangle * 3 + (corner + 1) % 3]
                guard a != b else { return false }
                let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
                let c = Int(mesh.indices[triangle * 3 + (corner + 2) % 3])
                if let first = opposite[key] {
                    guard first >= 0, first != c else { return false }
                    opposite[key] = -1
                } else { opposite[key] = c }
            }
        }
        return opposite.values.allSatisfy { $0 == -1 }
    }

    /// Vertices at the same position become one vertex. Scanner anchors overlap and repeat their seams.
    public static func welded(_ mesh: ScanMesh) -> ScanMesh {
        var result = ScanMesh(classes: mesh.classes)
        var first = [SIMD3<UInt32>: UInt32]()
        var remap = [UInt32](repeating: 0, count: mesh.positions.count)
        for (index, position) in mesh.positions.enumerated() {
            let key = SIMD3(position.x.bitPattern, position.y.bitPattern, position.z.bitPattern)
            if let kept = first[key] {
                remap[index] = kept
            } else {
                first[key] = UInt32(result.positions.count)
                remap[index] = UInt32(result.positions.count)
                result.positions.append(position)
            }
        }
        result.indices = mesh.indices.map { remap[Int($0)] }
        return result
    }

    public static let cellChoicesCm = [1, 2, 5, 10]
    public static let maximumCellsPerSide = 1_000

    /// The smallest of 1, 2, 5 or 10 cm that keeps the longest side at or under 1,000 cells, and never below `minimum`.
    public static func suggestedCellCm(longestSideM: Float, minimum: Int = 1) -> Int {
        for cell in cellChoicesCm where cell >= minimum {
            if Double(longestSideM) * 100 / Double(cell) <= Double(maximumCellsPerSide) { return cell }
        }
        return cellChoicesCm[cellChoicesCm.count - 1]
    }
}
