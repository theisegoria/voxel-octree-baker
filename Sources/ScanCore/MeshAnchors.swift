import Foundation
import simd

/// One reconstructed mesh anchor at one moment: vertices in the anchor's own space, its transform, and a class per face.
public struct MeshAnchorSnapshot: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var transform: simd_float4x4
    public var vertices: [SIMD3<Float>]
    /// Three vertex indices per face.
    public var faces: [UInt32]
    /// One `ARMeshClassification` raw value per face, or empty when the session does not classify.
    public var classifications: [UInt8]

    public init(id: UUID, transform: simd_float4x4, vertices: [SIMD3<Float>], faces: [UInt32], classifications: [UInt8] = []) {
        self.id = id
        self.transform = transform
        self.vertices = vertices
        self.faces = faces
        self.classifications = classifications
    }

    public var faceCount: Int { faces.count / 3 }

    public var isConsistent: Bool {
        faces.count % 3 == 0 && (classifications.isEmpty || classifications.count == faceCount)
            && !faces.contains { Int($0) >= vertices.count }
    }

    /// Vertices in world space.
    public var worldVertices: [SIMD3<Float>] {
        vertices.map { vertex in
            let p = transform * SIMD4(vertex, 1)
            return SIMD3(p.x, p.y, p.z)
        }
    }
}

/// The latest snapshot of every mesh anchor of a session.
public struct MeshAnchorStore: Sendable {
    public private(set) var anchors: [UUID: MeshAnchorSnapshot] = [:]

    public init() {}

    /// Stores the newest version of an anchor. An inconsistent snapshot is ignored.
    public mutating func update(_ snapshot: MeshAnchorSnapshot) {
        guard snapshot.isConsistent else { return }
        anchors[snapshot.id] = snapshot
    }

    public mutating func remove(_ id: UUID) { anchors[id] = nil }
    public mutating func removeAll() { anchors.removeAll() }

    public var triangleCount: Int { anchors.values.reduce(0) { $0 + $1.faceCount } }

    /// World-space bounds of every vertex, or nil without anchors.
    public var bounds: (minimum: SIMD3<Float>, maximum: SIMD3<Float>)? {
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for anchor in anchors.values {
            for vertex in anchor.worldVertices {
                low = simd_min(low, vertex)
                high = simd_max(high, vertex)
            }
        }
        return low.x.isFinite ? (low, high) : nil
    }

    /// The union of the anchors in world space, anchors in identifier order so the result is repeatable.
    /// Classes are present only when every anchor has them.
    public func worldMesh() -> (positions: [SIMD3<Float>], indices: [UInt32], classes: [UInt8]) {
        var positions = [SIMD3<Float>](), indices = [UInt32](), classes = [UInt8]()
        let ordered = anchors.values.sorted { $0.id.uuidString < $1.id.uuidString }
        let classified = !ordered.isEmpty && ordered.allSatisfy { !$0.classifications.isEmpty || $0.faceCount == 0 }
        for anchor in ordered {
            let base = UInt32(positions.count)
            positions += anchor.worldVertices
            indices += anchor.faces.map { $0 + base }
            if classified { classes += anchor.classifications }
        }
        return (positions, indices, classes)
    }
}
