import Foundation
import simd

/// Section 4.2 step 6: bring a scan under the baker's triangle limit by quadric edge collapse.
///
/// A vertex that touches more than one palette entry, or an open border, never moves, so palette boundaries and the
/// outline of the scan are preserved. Collapses move one vertex onto a neighbour, which keeps every vertex on the scan.
public enum ScanDecimation {
    public struct Result: Sendable, Equatable {
        public var mesh: ScanMesh
        public var assignment: [Int]
        /// Triangle count before decimation, or nil when nothing was removed.
        public var decimatedFrom: Int?
        /// Input faces retained in order, including those moved by an edge collapse.
        /// Reuse the collapse mask so scans under budget need no identity map.
        var survivingFaces: [Bool]? = nil
    }

    private struct Quadric {
        var m = (0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
        mutating func add(plane n: SIMD3<Double>, d: Double, weight: Double) {
            m.0 += weight * n.x * n.x; m.1 += weight * n.x * n.y; m.2 += weight * n.x * n.z; m.3 += weight * n.x * d
            m.4 += weight * n.y * n.y; m.5 += weight * n.y * n.z; m.6 += weight * n.y * d
            m.7 += weight * n.z * n.z; m.8 += weight * n.z * d; m.9 += weight * d * d
        }
        mutating func add(_ o: Quadric) {
            m.0 += o.m.0; m.1 += o.m.1; m.2 += o.m.2; m.3 += o.m.3; m.4 += o.m.4
            m.5 += o.m.5; m.6 += o.m.6; m.7 += o.m.7; m.8 += o.m.8; m.9 += o.m.9
        }
        func error(at p: SIMD3<Double>) -> Double {
            m.0 * p.x * p.x + 2 * m.1 * p.x * p.y + 2 * m.2 * p.x * p.z + 2 * m.3 * p.x
                + m.4 * p.y * p.y + 2 * m.5 * p.y * p.z + 2 * m.6 * p.y + m.7 * p.z * p.z + 2 * m.8 * p.z + m.9
        }
    }

    private struct Candidate: Comparable {
        let cost: Double
        let from: UInt32, onto: UInt32
        let stamp: UInt32
        static func < (a: Candidate, b: Candidate) -> Bool {
            a.cost != b.cost ? a.cost < b.cost : (a.from != b.from ? a.from < b.from : a.onto < b.onto)
        }
    }

    /// A binary min-heap.
    private struct Heap {
        var items = [Candidate]()
        mutating func push(_ item: Candidate) {
            items.append(item)
            var child = items.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                if items[child] < items[parent] { items.swapAt(child, parent); child = parent } else { break }
            }
        }
        mutating func pop() -> Candidate? {
            guard let top = items.first else { return nil }
            let last = items.removeLast()
            if !items.isEmpty {
                items[0] = last
                var parent = 0
                while true {
                    let left = parent * 2 + 1, right = left + 1
                    var least = parent
                    if left < items.count, items[left] < items[least] { least = left }
                    if right < items.count, items[right] < items[least] { least = right }
                    if least == parent { break }
                    items.swapAt(parent, least)
                    parent = least
                }
            }
            return top
        }
    }

    /// Returns the input when it already has at most `limit` triangles. The result keeps the input's triangle order.
    /// It can stay above the limit when the remaining vertices are all on palette boundaries or borders.
    public static func fit(_ input: ScanMesh, assignment: [Int], limit: Int = PaletteGLTF.maximumTriangles) -> Result {
        guard input.triangleCount > limit, assignment.count == input.triangleCount, ScanGeometry.fault(in: input) == nil else {
            return Result(mesh: input, assignment: assignment, decimatedFrom: nil)
        }
        let mesh = ScanGeometry.welded(input)
        var indices = mesh.indices
        let positions = mesh.positions.map { SIMD3<Double>($0) }
        let count = mesh.triangleCount
        var alive = [Bool](repeating: true, count: count)
        var incident = [[Int32]](repeating: [], count: positions.count)
        var quadrics = [Quadric](repeating: Quadric(), count: positions.count)
        var locked = [Bool](repeating: false, count: positions.count)
        var entryOf = [Int](repeating: -1, count: positions.count)
        var edgeFaces = [UInt64: Int]()
        func normal(_ a: UInt32, _ b: UInt32, _ c: UInt32) -> SIMD3<Double> {
            simd_cross(positions[Int(b)] - positions[Int(a)], positions[Int(c)] - positions[Int(a)])
        }
        for triangle in 0..<count {
            let v = (indices[triangle * 3], indices[triangle * 3 + 1], indices[triangle * 3 + 2])
            let scaled = normal(v.0, v.1, v.2), area = simd_length(scaled)
            let n = area > 0 ? scaled / area : SIMD3<Double>.zero
            for vertex in [v.0, v.1, v.2] {
                incident[Int(vertex)].append(Int32(triangle))
                quadrics[Int(vertex)].add(plane: n, d: -simd_dot(n, positions[Int(v.0)]), weight: area)
                if entryOf[Int(vertex)] < 0 { entryOf[Int(vertex)] = assignment[triangle] }
                else if entryOf[Int(vertex)] != assignment[triangle] { locked[Int(vertex)] = true }
            }
            for (a, b) in [(v.0, v.1), (v.1, v.2), (v.2, v.0)] { edgeFaces[UInt64(min(a, b)) << 32 | UInt64(max(a, b)), default: 0] += 1 }
        }
        for (edge, faces) in edgeFaces where faces != 2 {
            locked[Int(edge >> 32)] = true
            locked[Int(edge & 0xffff_ffff)] = true
        }
        edgeFaces.removeAll()

        var stamps = [UInt32](repeating: 0, count: positions.count)
        var heap = Heap()
        func neighbours(_ vertex: UInt32) -> [UInt32] {
            var seen = Set<UInt32>()
            for triangle in incident[Int(vertex)] where alive[Int(triangle)] {
                for corner in 0..<3 where indices[Int(triangle) * 3 + corner] != vertex { seen.insert(indices[Int(triangle) * 3 + corner]) }
            }
            return seen.sorted()
        }
        func offer(_ vertex: UInt32) {
            guard !locked[Int(vertex)] else { return }
            for other in neighbours(vertex) {
                var sum = quadrics[Int(vertex)]
                sum.add(quadrics[Int(other)])
                heap.push(Candidate(cost: max(sum.error(at: positions[Int(other)]), 0), from: vertex, onto: other, stamp: stamps[Int(vertex)] &+ stamps[Int(other)]))
            }
        }
        for vertex in positions.indices { offer(UInt32(vertex)) }

        var remaining = count
        while remaining > limit, let candidate = heap.pop() {
            let from = candidate.from, onto = candidate.onto
            guard candidate.stamp == stamps[Int(from)] &+ stamps[Int(onto)] else { continue }
            let touched = incident[Int(from)].filter { alive[Int($0)] }
            guard !touched.isEmpty else { continue }
            // Refuse a collapse that would fold a surviving triangle over or flatten it.
            var folds = false, removed = [Int32](), moved = [Int32]()
            for triangle in touched {
                let t = Int(triangle)
                let v = (indices[t * 3], indices[t * 3 + 1], indices[t * 3 + 2])
                if v.0 == onto || v.1 == onto || v.2 == onto { removed.append(triangle); continue }
                let before = normal(v.0, v.1, v.2)
                let after = normal(v.0 == from ? onto : v.0, v.1 == from ? onto : v.1, v.2 == from ? onto : v.2)
                let lengths = simd_length(before) * simd_length(after)
                if lengths <= 0 || simd_dot(before, after) / lengths < 0.3 { folds = true; break }
                moved.append(triangle)
            }
            // A manifold interior edge has exactly two faces. Anything else would change the topology.
            guard !folds, removed.count == 2 else { continue }
            for triangle in removed { alive[Int(triangle)] = false }
            remaining -= removed.count
            for triangle in moved {
                for corner in 0..<3 where indices[Int(triangle) * 3 + corner] == from { indices[Int(triangle) * 3 + corner] = onto }
                incident[Int(onto)].append(triangle)
            }
            incident[Int(from)].removeAll()
            quadrics[Int(onto)].add(quadrics[Int(from)])
            stamps[Int(from)] &+= 1
            stamps[Int(onto)] &+= 1
            incident[Int(onto)].removeAll { !alive[Int($0)] }
            let ring = neighbours(onto)
            for vertex in ring { stamps[Int(vertex)] &+= 1 }
            offer(onto)
            for vertex in ring { offer(vertex) }
        }
        guard remaining < count else { return Result(mesh: input, assignment: assignment, decimatedFrom: nil) }

        var kept = ScanMesh(), keptAssignment = [Int]()
        for triangle in 0..<count where alive[triangle] {
            kept.indices += [indices[triangle * 3], indices[triangle * 3 + 1], indices[triangle * 3 + 2]]
            if !mesh.classes.isEmpty { kept.classes.append(mesh.classes[triangle]) }
            keptAssignment.append(assignment[triangle])
        }
        kept.positions = mesh.positions
        // Drop the vertices nothing uses any more, keeping triangle order.
        var remap = [UInt32](repeating: .max, count: kept.positions.count), compact = [SIMD3<Float>]()
        for (slot, index) in kept.indices.enumerated() {
            if remap[Int(index)] == .max {
                remap[Int(index)] = UInt32(compact.count)
                compact.append(kept.positions[Int(index)])
            }
            kept.indices[slot] = remap[Int(index)]
        }
        kept.positions = compact
        return Result(mesh: kept, assignment: keptAssignment, decimatedFrom: count, survivingFaces: alive)
    }
}
