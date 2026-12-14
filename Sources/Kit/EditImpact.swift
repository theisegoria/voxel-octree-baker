import Foundation
import simd

/// Sums of integer grid coordinates give a stable centroid in any block order.
/// Only the owning partition contributes. Margin cells are never counted twice.
struct CellImpact: Equatable, Sendable {
    var touched = 0
    var changed = 0
    var minimum = SIMD3<Int>(repeating: .max)
    var maximum = SIMD3<Int>(repeating: .min)
    var sum = SIMD3<Int>.zero

    mutating func include(_ position: SIMD3<Int>, changed didChange: Bool = true) {
        touched += 1
        guard didChange else { return }
        changed += 1
        minimum = pointwiseMin(minimum,position)
        maximum = pointwiseMax(maximum,position)
        sum &+= position
    }
}

extension Surface {
    /// Test the stored bytes so repeating a paint stroke remains a no-op even
    /// when different source floats round to the same attribute.
    mutating func applyPaint(_ edit: VolumeEdit, accent: V3) -> Bool {
        if let value = edit.roughness {
            let different = roughness != value
            roughness = value
            return different
        }
        let was = color
        color = accent
        for axis in 0..<3 {
            let a = UInt8(clamping:Int((was[axis] * 255).rounded()))
            let b = UInt8(clamping:Int((accent[axis] * 255).rounded()))
            if a != b { return true }
        }
        return false
    }
}

/// Sidecar for one solid bake. This carries no mesh data or brush samples.
public struct EditImpactReport: Codable, Sendable, Equatable {
    public struct Step: Codable, Identifiable, Sendable, Equatable {
        public var id: Int { sequence }
        public let sequence: Int
        public let operation: VolumeEdit.Operation
        public let before, after: Int
        public let touched, changed: Int
        public let removed, added: Int
        public let volumeDeltaM3: Double
        public let minimumM, maximumM, centroidM: SIMD3<Double>?
    }

    public let version: Int
    public let cellM: Double
    public let initial, final: Int
    public let steps: [Step]

    init(_ snapshot: SolidPaint) throws {
        let stats = snapshot.stats
        let edits = snapshot.recipe.edits ?? []
        let size = Double(snapshot.tree.cell)
        let origin = SIMD3<Double>(snapshot.tree.origin)
        guard stats.impacts.count == edits.count else { throw StudioError("Incomplete edit statistics.") }
        version = 1
        cellM = size
        initial = stats.shell + stats.filled
        final = snapshot.tree.leaves
        var current = initial, rows: [Step] = []
        for (i, edit) in edits.enumerated() {
            let hit = stats.impacts[i]
            let cut = edit.operation.isCut
            let removed = cut ? hit.changed : 0
            let added = cut || edit.operation.isPaint ? 0 : hit.changed
            let delta = added - removed
            let last = current
            current += delta
            var lo, hi, center: SIMD3<Double>?
            if hit.changed > 0 {
                lo = origin + SIMD3<Double>(hit.minimum) * size
                hi = origin + (SIMD3<Double>(hit.maximum) + SIMD3(repeating:1.0)) * size
                let mean = SIMD3<Double>(hit.sum) / Double(hit.changed)
                center = origin + (mean + SIMD3(repeating:0.5)) * size
            }
            rows.append(Step(sequence:i+1, operation:edit.operation, before:last, after:current,
                             touched:hit.touched, changed:hit.changed, removed:removed, added:added,
                             volumeDeltaM3:Double(delta)*size*size*size,
                             minimumM:lo, maximumM:hi, centroidM:center))
        }
        guard current == final else { throw StudioError("Edit counts disagree with the baked octree.") }
        steps = rows
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

public extension Preview {
    /// Return a report only for the exact source project that produced this ray view.
    func editImpact(for project: Project) throws -> EditImpactReport? {
        guard let solidPaint, solidPaint.recipe == project else { return nil }
        return try EditImpactReport(solidPaint)
    }
}

public extension Engine {
    static func editImpact(_ project: Project) throws -> EditImpactReport {
        guard project.solid == true, !project.isTerrain, !project.isOctree,
              let report = try preview(project,mode:4,time:0).editImpact(for:project) else {
            throw StudioError("Select a closed source mesh and enable solid interiors.")
        }
        return report
    }
}
