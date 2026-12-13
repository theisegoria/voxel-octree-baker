import Foundation
import simd

public struct VolumeEdit: Codable, Equatable, Sendable {
    public enum Operation: String, Codable, CaseIterable, Sendable {
        case cut, add, paint, cutBox = "cut-box", addBox = "add-box"
    }
    public enum Material: String, Codable, CaseIterable, Sendable {
        case amber, slate, chalk

        var color: SIMD3<Float> {
            switch self {
            case .amber: SIMD3(0.88,0.43,0.17)
            case .slate: SIMD3(0.27,0.42,0.52)
            case .chalk: SIMD3(0.85,0.82,0.74)
            }
        }
    }

    public let operation: Operation
    public let center: SIMD3<Double>
    public let radius: Double
    /// A missing material keeps the original amber default for add and paint.
    public let material: Material?
    var effectiveMaterial: Material? {
        switch operation {
        case .cut, .cutBox: nil
        case .add, .addBox, .paint: material ?? .amber
        }
    }

    public init(operation: Operation, center: SIMD3<Double>, radius: Double, material: Material? = nil) {
        self.operation = operation
        self.center = center
        self.radius = radius
        self.material = material
    }

    static func validate(_ edits: [Self]) throws {
        guard !edits.contains(where: { $0.effectiveMaterial == nil && $0.material != nil }) else {
            throw StudioError("Cut operations do not accept a material.")
        }
        guard edits.count <= 128, edits.allSatisfy({ edit in
            (0...2).allSatisfy { abs(edit.center[$0]) <= 4e12 } &&
            edit.radius.isFinite && edit.radius > 0 && edit.radius <= 4e12
        }) else { throw StudioError("Use up to 128 edits with finite coordinates and a positive radius.") }
    }

    static func parse(_ raw: String) throws -> Self {
        let fields = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard (5...6).contains(fields.count), let op = Operation(rawValue: String(fields[0])),
              let x = Double(fields[1]), let y = Double(fields[2]), let z = Double(fields[3]),
              let radius = Double(fields[4]) else {
            throw StudioError("Expected --edit cut,x,y,z,radius in metres.")
        }
        let material = fields.count == 6 ? Material(rawValue:String(fields[5])) : nil
        guard fields.count == 5 || material != nil else { throw StudioError("Choose amber, slate or chalk.") }
        let edit = Self(operation: op, center: SIMD3(x,y,z), radius: radius, material:material)
        try validate([edit])
        return edit
    }
}

struct SolidStats {
    var shell = 0, filled = 0, removed = 0, added = 0, painted = 0
}

enum Solid {
    private struct Edge: Hashable {
        let a, b: V3
        init(_ p: V3, _ q: V3) {
            let before = p.x != q.x ? p.x < q.x : (p.y != q.y ? p.y < q.y : p.z < q.z)
            a = before ? p : q
            b = before ? q : p
        }
    }
    private struct Crossing {
        let z: Double
        let index: Int
    }

    /// Weld coincident positions, then group by paired edges. Independent shells
    /// are unioned so intersecting masonry blocks cannot cancel one another.
    private static func components(_ source: [Triangle]) throws -> [[Int]] {
        var parent = Array(source.indices)
        var owner = [Edge: Int]()
        func root(_ index: Int) -> Int {
            var i = index
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        for (i,t) in source.enumerated() {
            if i % 512 == 0 { try Task.checkCancellation() }
            guard simd_length_squared(simd_cross(t.b-t.a, t.c-t.a)) > 0 else {
                throw StudioError("Solid fill requires nondegenerate triangles. Repair the mesh or use surface mode.")
            }
            for edge in [Edge(t.a,t.b), Edge(t.b,t.c), Edge(t.c,t.a)] {
                if let previous = owner[edge] {
                    guard previous >= 0 else { throw StudioError("Non-manifold edge. Repair the mesh or use surface mode.") }
                    let a = root(i), b = root(previous)
                    parent[max(a,b)] = min(a,b)
                    owner[edge] = -1
                } else { owner[edge] = i }
            }
        }
        guard !owner.values.contains(where: { $0 >= 0 }) else {
            throw StudioError("Open mesh. Solid fill requires two faces per edge. Disable Solid interiors to bake the surface.")
        }
        var groups = [Int: [Int]]()
        for i in source.indices { groups[root(i), default: []].append(i) }
        return groups.keys.sorted().compactMap { groups[$0] }
    }

    static func fill(_ source: [Triangle], scale: Float, origin: V3, cell: Float, side: Int,
                     cells: inout [Int:Surface], edits: [VolumeEdit]) throws -> SolidStats {
        try VolumeEdit.validate(edits)
        var stats = SolidStats(shell: cells.count)
        typealias D = SIMD3<Double>
        func point(_ p: V3) -> D { D((p*scale-origin)/cell) }
        func clip(_ v: Double) -> Int { Int(max(0, min(Double(side-1), floor(v)))) }
        // Orient every projected triangle counter-clockwise. Half-open edges
        // assign a shared diagonal to exactly one triangle.
        func edge(_ a: D, _ b: D, _ x: Double, _ y: Double) -> Double {
            (b.x-a.x)*(y-a.y) - (b.y-a.y)*(x-a.x)
        }
        func inside(_ a: D, _ b: D, _ v: Double) -> Bool {
            v > 0 || (v == 0 && (b.y > a.y || (b.y == a.y && b.x < a.x)))
        }
        let limit = 2_000_000
        var budget = 75_000_000
        for group in try components(source) {
            var columns = [Int:[Crossing]]()
            var count = 0
            for i in group {
                let t = source[i], a = point(t.a)
                var b = point(t.b), c = point(t.c)
                let area = edge(a,b,c.x,c.y)
                if area == 0 { continue }
                if area < 0 { swap(&b,&c) }
                for y in clip(min(a.y,b.y,c.y))...clip(max(a.y,b.y,c.y)) {
                    try Task.checkCancellation()
                    for x in clip(min(a.x,b.x,c.x))...clip(max(a.x,b.x,c.x)) {
                        let u = Double(x)+0.5, v = Double(y)+0.5
                        let e0 = edge(b,c,u,v), e1 = edge(c,a,u,v), e2 = edge(a,b,u,v)
                        guard inside(b,c,e0), inside(c,a,e1), inside(a,b,e2) else { continue }
                        let z = (e0*a.z + e1*b.z + e2*c.z)/abs(area)
                        count += 1
                        guard count <= 4_000_000 else { throw StudioError("Solid scan exceeds the crossing budget. Increase cell size.") }
                        columns[y*side+x, default: []].append(Crossing(z:z, index:i))
                    }
                }
            }
            for key in columns.keys.sorted() {
                if key % 128 == 0 { try Task.checkCancellation() }
                let hits = columns[key]!.sorted { $0.z == $1.z ? $0.index < $1.index : $0.z < $1.z }
                guard hits.count.isMultiple(of: 2) else { throw StudioError("Ambiguous solid crossing. Repair the mesh or use surface mode.") }
                for j in stride(from: 0, to: hits.count, by: 2) {
                    let low = clip(hits[j].z), high = clip(hits[j+1].z)
                    budget -= high-low+1
                    guard budget >= 0 else { throw StudioError("Solid volume exceeds budget. Increase cell size.") }
                    let material = Surface(color:source[hits[j].index].color * 0.62, normal:V3(0,0,-1))
                    for z in low...high {
                        let code = Grid.morton(key%side,key/side,z)
                        if cells[code] == nil {
                            cells[code] = material
                            guard cells.count <= limit else { throw StudioError("Solid fill exceeds two million cells. Increase cell size.") }
                        }
                    }
                }
            }
        }
        stats.filled = cells.count - stats.shell
        for edit in edits {
            let accent = (edit.effectiveMaterial ?? .amber).color
            let center = (edit.center-D(origin))/Double(cell), r = edit.radius/Double(cell)
            let box = edit.operation == .cutBox || edit.operation == .addBox
            func range(_ k: Int) -> ClosedRange<Int> { clip(center[k]-r-0.00001)...clip(center[k]+r+0.00001) }
            let xs = range(0), ys = range(1), zs = range(2)
            budget -= xs.count * ys.count * zs.count
            guard budget >= 0 else { throw StudioError("Edit bounds exceed the bake budget. Reduce the radius or edit count.") }
            func normal(_ p: D) -> V3 {
                let direction = p-center
                if simd_length_squared(direction) < 1e-16 { return V3(0,1,0) }
                if !box { return V3(simd_normalize(direction)) }
                let d = simd_abs(direction)
                let axis = d.x >= max(d.y,d.z) ? 0 : (d.y >= d.z ? 1 : 2)
                var vector = V3.zero
                vector[axis] = direction[axis] >= 0 ? 1 : -1
                return vector
            }
            for z in zs {
                try Task.checkCancellation()
                for y in ys { for x in xs {
                    let p = D(Double(x)+0.5,Double(y)+0.5,Double(z)+0.5)
                    let delta = simd_max(simd_abs(p-center)-D(repeating:0.5),D.zero)
                    if box ? simd_reduce_max(delta)>r : simd_length_squared(delta)>r*r { continue }
                    let key = Grid.morton(x,y,z)
                    switch edit.operation {
                    case .cut, .cutBox:
                        guard cells.removeValue(forKey:key) != nil else { continue }
                        stats.removed += 1
                        for axis in 0...2 { for sign in [-1,1] {
                            var q = SIMD3(x,y,z)
                            q[axis] += sign
                            guard (0..<side).contains(q[axis]) else { continue }
                            let neighbor = Grid.morton(q.x,q.y,q.z)
                            if let old = cells[neighbor] {
                                cells[neighbor] = Surface(color:old.color,normal:-normal(D(q)+D(repeating:0.5)))
                            }
                        } }
                    case .add, .addBox:
                        if cells[key] == nil {
                            cells[key] = Surface(color:accent,normal:normal(p))
                            stats.added += 1
                            guard cells.count <= limit else { throw StudioError("Edit exceeds two million cells.") }
                        }
                    case .paint:
                        if let old = cells[key] {
                            cells[key] = Surface(color:accent,normal:old.normal)
                            stats.painted += 1
                        }
                    }
                } }
            }
        }
        guard !cells.isEmpty else { throw StudioError("The edits remove the entire scene. Undo the last edit or reduce its size.") }
        return stats
    }
}
