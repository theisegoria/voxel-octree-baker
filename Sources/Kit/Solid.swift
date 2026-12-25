import Foundation
import simd

public struct VolumeEdit: Codable, Equatable, Sendable {
    public enum Operation: String, Codable, CaseIterable, Sendable {
        case cut, add, paint, cutBox = "cut-box", addBox = "add-box", paintBox = "paint-box"
        case cutCapsule = "cut-capsule", addCapsule = "add-capsule", paintCapsule = "paint-capsule"
        case roughness, roughnessBox = "roughness-box", roughnessCapsule = "roughness-capsule"
        case cutBrick = "cut-brick", addBrick = "add-brick"

        /// Stamps a signed distance brick. The edit carries its 512 samples.
        public var isBrick: Bool { rawValue.hasSuffix("-brick") }
        public var isCapsule: Bool { rawValue.hasSuffix("-capsule") }
        public var isBox: Bool { rawValue.hasSuffix("-box") }
        public var isRoughness: Bool { rawValue.hasPrefix("roughness") }
        public var isCut: Bool { rawValue.hasPrefix("cut") }
        public var isPaint: Bool { isRoughness || rawValue.hasPrefix("paint") }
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
    public let end: SIMD3<Double>?
    public let roughness: UInt8?
    /// 512 little-endian signed 16-bit samples for brick operations, X fastest
    /// then Y then Z. The brick spans the centre plus and minus the radius.
    public let brick: Data?
    /// A missing material keeps the original amber default for add and paint.
    public let material: Material?
    var effectiveMaterial: Material? {
        switch operation {
        case .cut, .cutBox, .cutCapsule, .cutBrick, .roughness, .roughnessBox, .roughnessCapsule: nil
        case .add, .addBox, .addBrick, .paint, .paintBox, .addCapsule, .paintCapsule: material ?? .amber
        }
    }

    public init(operation: Operation, center: SIMD3<Double>, radius: Double, material: Material? = nil,
                end: SIMD3<Double>? = nil, roughness: UInt8? = nil, brick: Data? = nil) {
        self.brick = brick
        self.operation = operation
        self.center = center
        self.radius = radius
        self.material = material
        self.end = end
        self.roughness = roughness
    }

    static func validate(_ edits: [Self]) throws {
        for edit in edits {
            guard edit.operation.isCapsule == (edit.end != nil),
                  edit.operation.isRoughness == (edit.roughness != nil),
                  edit.end.map({ value in (0...2).allSatisfy { abs(value[$0]) <= 4e12 } }) ?? true else {
                throw StudioError("Capsules require an endpoint. Roughness edits require an integer byte from 0 to 255.")
            }
            guard edit.operation.isBrick == (edit.brick != nil) else {
                throw StudioError("Brick operations require a distance brick, and only they accept one.")
            }
            if let brick = edit.brick { _ = try BrickBrush.codes(brick) }
        }
        guard !edits.contains(where: { $0.effectiveMaterial == nil && $0.material != nil }) else {
            throw StudioError("Cut and roughness operations do not accept a material.")
        }
        guard edits.count <= 128, edits.allSatisfy({ edit in
            (0...2).allSatisfy { abs(edit.center[$0]) <= 4e12 } &&
            edit.radius.isFinite && edit.radius > 0 && edit.radius <= 4e12
        }) else { throw StudioError("Use up to 128 edits with finite coordinates and a positive radius.") }
    }

    static func parse(_ raw: String) throws -> Self { try parse(raw,brick:nil) }

    /// `brick` supplies the samples for add-brick and cut-brick. Other operations ignore it.
    static func parse(_ raw: String, brick: Data?) throws -> Self {
        let fields = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count >= 5, let op = Operation(rawValue:String(fields[0])) else {
            throw StudioError("Expected --edit operation,x,y,z,radius in metres.")
        }
        let base = op.isCapsule ? 8 : 5
        guard fields.count == base || fields.count == base+1 else {
            throw StudioError("Use three centre coordinates or six capsule endpoint coordinates, then the radius and optional material.")
        }
        let numbers = fields[1..<base].compactMap { Double($0) }
        guard numbers.count == base-1 else { throw StudioError("Expected numeric coordinates and radius.") }
        let tail = fields.count == base ? nil : String(fields[base])
        let material = tail.flatMap(Material.init(rawValue:))
        let roughness = op.isRoughness ? tail.flatMap { UInt8($0) } : nil
        guard tail == nil || material != nil || roughness != nil else {
            throw StudioError("Choose amber, slate or chalk, or provide a roughness byte from 0 to 255.")
        }
        let end = op.isCapsule ? SIMD3(numbers[3],numbers[4],numbers[5]) : nil
        guard !op.isBrick || brick != nil else {
            throw StudioError("Brick operations need --brick with a 1,024-byte distance brick.")
        }
        let edit = Self(operation:op,center:SIMD3(numbers[0],numbers[1],numbers[2]),
                        radius:numbers[base-2],material:material,end:end,roughness:roughness,
                        brick:op.isBrick ? brick : nil)
        try validate([edit])
        return edit
    }
}

struct SolidStats: Sendable, Equatable {
    var impacts: [CellImpact] = []
    var remainingBudget = 75_000_000
    var multipleShells = false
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

    /// Two faces per edge still allow two disconnected fans at one welded
    /// point. Pair the corners of adjacent faces to test each vertex link.
    /// Allocate these extra links only for an explicit even–odd request.
    private struct VertexFans {
        private var parent: [Int]
        init(count: Int) { parent = Array(0..<(count*3)) }

        private mutating func root(_ index: Int) -> Int {
            var i = index
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }

        mutating func connect(_ a: Int, _ b: Int, along edge: Edge, in source: [Triangle]) {
            func corner(_ tri: Int, _ v: V3) -> Int {
                3*tri + (source[tri].a == v ? 0 : (source[tri].b == v ? 1 : 2))
            }
            for v in [edge.a, edge.b] {
                let first = root(corner(a,v)), second = root(corner(b,v))
                parent[max(first,second)] = min(first,second)
            }
        }

        mutating func validate(_ source: [Triangle], scan: Scan) throws {
            // Use the very same transformed corners as the surface bake.
            // When distinct original vertices become one point, the requested
            // closed topology is no longer representable on this grid.
            let precision = StudioError("Even–odd fill lost mesh detail at this scale. Recenter the mesh or adjust the cell size.")
            var seen = [SIMD3<Double>:(root: Int, degree: Int)]()
            for (index, t) in source.enumerated() {
                if index % 512 == 0 { try Task.checkCancellation() }
                let a = scan.point(t.a), b = scan.point(t.b), c = scan.point(t.c)
                // Match the degeneracy threshold in GridFrame.footprint.
                guard simd_length_squared(simd_cross(b-a,c-a)) >= 1e-16 else { throw precision }
                for (offset, p) in [a,b,c].enumerated() {
                    guard simd_reduce_min(p) > 0, simd_reduce_max(p) < Double(scan.side) else { throw precision }
                    let fan = root(index*3+offset)
                    if let old = seen[p] {
                        guard old.root == fan else {
                            let other = source[old.root/3]
                            guard [other.a,other.b,other.c][old.root%3] == [t.a,t.b,t.c][offset] else { throw precision }
                            throw StudioError("Non-manifold vertex. Separate shells that meet only at a point before using even–odd fill.")
                        }
                        seen[p] = (fan, old.degree+1)
                    } else { seen[p] = (fan,1) }
                }
            }
            guard seen.values.allSatisfy({ $0.degree >= 3 }) else {
                throw StudioError("Coincident faces cannot enclose a solid. Remove duplicate faces before using even–odd fill.")
            }
        }
    }

    /// A merged even count can hide two odd counts on separate shells.
    /// Check every original component before pairing across components.
    static func validateParity<S: Sequence>(_ shells: S) throws where S.Element == Int {
        var odd = Set<Int>()
        for shell in shells {
            if !odd.insert(shell).inserted { odd.remove(shell) }
        }
        guard odd.isEmpty else { throw StudioError("Ambiguous solid crossing. Repair the mesh or use surface mode.") }
    }

    /// Weld coincident positions, then group by paired edges. Independent shells
    /// are unioned so intersecting masonry blocks cannot cancel one another.
    /// Returns the lowest triangle index of each triangle's closed shell.
    static func roots(_ source: [Triangle], validating scan: Scan? = nil) throws -> [Int] {
        var parent = Array(source.indices)
        var owner = [Edge: Int]()
        var fans = scan.map { _ in VertexFans(count:source.count) }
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
            let a = SIMD3<Double>(t.a)
            guard simd_length_squared(simd_cross(SIMD3<Double>(t.b)-a, SIMD3<Double>(t.c)-a)) > 0 else {
                throw StudioError("Solid fill requires nondegenerate triangles. Repair the mesh or use surface mode.")
            }
            // Two triangles that share two edges have the same three corners.
            // Compare face indices here, before merging their shell roots.
            var neighbour = -1
            for edge in [Edge(t.a,t.b), Edge(t.b,t.c), Edge(t.c,t.a)] {
                if let previous = owner[edge] {
                    guard previous >= 0 else { throw StudioError("Non-manifold edge. Repair the mesh or use surface mode.") }
                    guard previous != neighbour else {
                        throw StudioError("Coincident faces cannot enclose a solid. Remove duplicate faces or use surface mode.")
                    }
                    neighbour = previous
                    let a = root(i), b = root(previous)
                    parent[max(a,b)] = min(a,b)
                    fans?.connect(i,previous,along:edge,in:source)
                    owner[edge] = -1
                } else { owner[edge] = i }
            }
        }
        guard !owner.values.contains(where: { $0 >= 0 }) else {
            throw StudioError("Open mesh. Solid fill requires two faces per edge. Disable Solid interiors to bake the surface.")
        }
        if let scan {
            owner.removeAll(keepingCapacity:false)
            try fans?.validate(source,scan:scan)
        }
        return source.indices.map { root($0) }
    }

    /// Closed shells in fill order, each with its triangles in source order.
    private static func components(_ source: [Triangle]) throws -> [[Int]] {
        var groups = [Int: [Int]]()
        for (i,root) in try roots(source).enumerated() { groups[root, default: []].append(i) }
        return groups.keys.sorted().compactMap { groups[$0] }
    }

    /// Projection of source triangles onto the grid's XY columns. The single-pass
    /// and partitioned fills share this arithmetic so their spans agree bit for bit.
    struct Scan {
        typealias D = SIMD3<Double>
        let scale: Float
        let origin: V3
        let cell: Float
        let side: Int

        func point(_ p: V3) -> D { GridFrame.point(p,scale:scale,origin:origin,cell:cell) }
        func clip(_ v: Double) -> Int { Int(max(0, min(Double(side-1), floor(v)))) }
        // Orient every projected triangle counter-clockwise. Half-open edges
        // assign a shared diagonal to exactly one triangle.
        private func edge(_ a: D, _ b: D, _ x: Double, _ y: Double) -> Double {
            (b.x-a.x)*(y-a.y) - (b.y-a.y)*(x-a.x)
        }
        private func inside(_ a: D, _ b: D, _ v: Double) -> Bool {
            v > 0 || (v == 0 && (b.y > a.y || (b.y == a.y && b.x < a.x)))
        }

        /// Counter-clockwise corners and the columns their bounds touch. Nil for a face seen edge-on.
        func footprint(_ t: Triangle) -> (a: D, b: D, c: D, area: Double, xs: ClosedRange<Int>, ys: ClosedRange<Int>)? {
            let a = point(t.a)
            var b = point(t.b), c = point(t.c)
            let area = edge(a,b,c.x,c.y)
            if area == 0 { return nil }
            if area < 0 { swap(&b,&c) }
            return (a,b,c,area,clip(min(a.x,b.x,c.x))...clip(max(a.x,b.x,c.x)),clip(min(a.y,b.y,c.y))...clip(max(a.y,b.y,c.y)))
        }

        /// Reconstruct the actual point of entry in the same XY projection
        /// used by crossings, keeping the original corner order for attributes.
        func interior(_ t: Triangle, x: Int, y: Int) -> Surface {
            guard case .varying = t.material else { return t.material.interior }
            let a = point(t.a), b = point(t.b), c = point(t.c)
            let area = edge(a,b,c.x,c.y)
            guard area != 0 else { return t.material.interior }
            let u = Double(x)+0.5, v = Double(y)+0.5
            let weights = D(edge(b,c,u,v), edge(c,a,u,v), edge(a,b,u,v)) / area
            return t.material.interior(weights:weights)
        }

        /// Visit the column centres `t` covers, with the height of the crossing.
        /// A window restricts the columns without changing any crossing.
        func crossings(_ t: Triangle, xs: ClosedRange<Int>? = nil, ys: ClosedRange<Int>? = nil,
                       _ body: (Int,Int,Double) throws -> Void) throws {
            guard let f = footprint(t) else { return }
            func overlap(_ range: ClosedRange<Int>, _ window: ClosedRange<Int>?) -> ClosedRange<Int>? {
                guard let window else { return range }
                let low = max(range.lowerBound,window.lowerBound), high = min(range.upperBound,window.upperBound)
                return low <= high ? low...high : nil
            }
            guard let columns = overlap(f.xs,xs), let rows = overlap(f.ys,ys) else { return }
            for y in rows {
                try Task.checkCancellation()
                for x in columns {
                    let u = Double(x)+0.5, v = Double(y)+0.5
                    let e0 = edge(f.b,f.c,u,v), e1 = edge(f.c,f.a,u,v), e2 = edge(f.a,f.b,u,v)
                    guard inside(f.b,f.c,e0), inside(f.c,f.a,e1), inside(f.a,f.b,e2) else { continue }
                    try body(x,y,(e0*f.a.z + e1*f.b.z + e2*f.c.z)/abs(f.area))
                }
            }
        }
    }

    /// One nominal interior record per closed shell, in fill order. A span
    /// takes the finish and 62% of the colour of its own entry face, so a
    /// multi-material shell can hold cells that differ from this record.
    static func interiorMaterials(_ source: [Triangle]) throws -> [[UInt8]] {
        try components(source).compactMap { group in
            group.first.map { source[$0].material.interior.bytes }
        }
    }

    static func fill(_ source: [Triangle], scale: Float, origin: V3, cell: Float, parity: Bool = false, side: Int,
                     cells: inout [Int:Surface], edits: [VolumeEdit], collecting: RemovalCollector? = nil) throws -> SolidStats {
        collecting?.origin = origin
        collecting?.cell = cell
        try VolumeEdit.validate(edits)
        var stats = SolidStats(shell: cells.count)
        typealias D = SIMD3<Double>
        let scan = Scan(scale:scale,origin:origin,cell:cell,side:side)
        let limit = 2_000_000
        var budget = 75_000_000
        let shells = parity ? try roots(source,validating:scan) : []
        let groups = parity ? [Array(source.indices)] : try components(source)
        stats.multipleShells = parity ? shells.contains { $0 != 0 } : groups.count > 1
        for group in groups {
            var columns = [Int:[Crossing]]()
            var count = 0
            for i in group {
                try scan.crossings(source[i]) { x,y,z in
                    count += 1
                    guard count <= 4_000_000 else { throw StudioError("Solid scan exceeds the crossing budget. Increase cell size.") }
                    columns[y*side+x, default: []].append(Crossing(z:z, index:i))
                }
            }
            for key in columns.keys.sorted() {
                if key % 128 == 0 { try Task.checkCancellation() }
                let hits = columns[key]!.sorted { $0.z == $1.z ? $0.index < $1.index : $0.z < $1.z }
                guard hits.count.isMultiple(of: 2) else { throw StudioError("Ambiguous solid crossing. Repair the mesh or use surface mode.") }
                if parity { try validateParity(hits.lazy.map { shells[$0.index] }) }
                for j in stride(from: 0, to: hits.count, by: 2) {
                    let low = scan.clip(hits[j].z), high = scan.clip(hits[j+1].z)
                    budget -= high-low+1
                    guard budget >= 0 else { throw StudioError("Solid volume exceeds budget. Increase cell size.") }
                    let material = scan.interior(source[hits[j].index], x:key%side, y:key/side)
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
            var impact = CellImpact()
            let accent = (edit.effectiveMaterial ?? .amber).color
            let shape = EditShape(edit,origin:origin,cell:cell,side:side)
            try shape.visit(budget:&budget) { coordinate,key,p in
                if edit.operation.isCut {
                    guard let removed = cells.removeValue(forKey:key) else { return }
                    if let collecting, collecting.index == stats.impacts.count {
                        try collecting.include(key:key,surface:removed)
                    }
                    stats.removed += 1
                    impact.include(coordinate)
                    for axis in 0...2 { for sign in [-1,1] {
                        var q = coordinate
                        q[axis] += sign
                        guard (0..<side).contains(q[axis]) else { continue }
                        let neighbor = Grid.morton(q.x,q.y,q.z)
                        if var old = cells[neighbor] {
                            old.normal = -shape.normal(D(q)+D(repeating:0.5))
                            cells[neighbor] = old
                        }
                    } }
                } else if edit.operation.isPaint {
                    if var old = cells[key] {
                        impact.include(coordinate,changed:old.applyPaint(edit,accent:accent))
                        cells[key] = old
                        stats.painted += 1
                    }
                } else if cells[key] == nil {
                    cells[key] = Surface(color:accent,normal:shape.normal(p))
                    stats.added += 1
                    impact.include(coordinate)
                    guard cells.count <= limit else { throw StudioError("Edit exceeds two million cells.") }
                }
            }
            stats.impacts.append(impact)
        }
        stats.remainingBudget = budget
        guard !cells.isEmpty else { throw StudioError("The edits remove the entire scene. Undo the last edit or reduce its size.") }
        return stats
    }
}
