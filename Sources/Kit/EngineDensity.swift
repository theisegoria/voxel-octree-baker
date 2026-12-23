import Foundation
import simd

/// Exact output dimensions, including the 64-byte header. Planning needs no
/// voxel traversal and uses the same sample limits as the file reader.
public struct DensityPlan: Equatable, Sendable {
    public let side: Int
    public let bytes: Int
    public let sampleMetres: Double
    public var samples: Int { side*side*side }
    public var fitsSampleLimit: Bool { samples <= Self.limit(occupancy:occupancy) }
    public var fitsTriangleLimit: Bool { triangles == 0 || samples <= Self.triangleBudget / triangles }
    private let occupancy: Bool
    private let triangles: Int

    static let triangleBudget = 250_000_000
    static func limit(occupancy: Bool) -> Int { occupancy ? 134_217_728 : 16_777_216 }

    init(tree: Octree, factor: Int, occupancy: Bool, useMesh: Bool) throws {
        let width = 1 << tree.depth
        guard factor > 0, factor <= width, factor.nonzeroBitCount == 1 else {
            throw StudioError("Use a power-of-two factor from 1 through the grid side.")
        }
        let n = width/factor, count = n*n*n
        side = n
        sampleMetres = Double(tree.cell)*Double(factor)
        bytes = 64 + (occupancy ? (count+7)/8 : 4*count)
        self.occupancy = occupancy
        triangles = useMesh && !occupancy ? tree.bytes.svobWord(56) : 0
    }
}

extension EngineExports {
    /// The validated tree already represents every empty child. Mark the
    /// completely filled nodes with one bit each, without expanding the leaves.
    private struct OccupancyTree {
        let full: [UInt64]
        let side: Int
        let cell: Double

        init(_ source: Source) throws {
            side = source.side
            cell = source.cell
            var flags = [UInt64](repeating:0,count:(source.tree.nodes+63)/64)
            try source.tree.bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                func classify(_ node: Int) throws -> Bool {
                    if node & 4095 == 0 { try Task.checkCancellation() }
                    let offset = 128 + 8*node
                    let mask = raw[offset]
                    var filled = mask == 255
                    if raw[offset+1] == 0 {
                        let start = Self.first(raw,offset)
                        for child in start..<(start+mask.nonzeroBitCount) {
                            // Visit all descendants even after finding an empty child.
                            if try !classify(child) { filled = false }
                        }
                    }
                    if filled { flags[node >> 6] |= 1 << (node & 63) }
                    return filled
                }
                _ = try classify(0)
            }
            full = flags
        }

        private static func first(_ raw: UnsafeRawBufferPointer, _ offset: Int) -> Int {
            Int(UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:offset+4,as:UInt32.self)))
        }

        /// Coordinates in half-cells make every sample and box endpoint exact.
        /// A centre on a shared face belongs to the cell on its positive side.
        func distance(_ p: I, in raw: UnsafeRawBufferPointer) -> Double {
            let extent = side*2
            func contains() -> Bool {
                var node = 0, half = side
                while true {
                    let offset = 128 + 8*node
                    let child = (p.x & half != 0 ? 1 : 0) | (p.y & half != 0 ? 2 : 0) | (p.z & half != 0 ? 4 : 0)
                    let bit = UInt8(1) << child
                    let mask = raw[offset]
                    if mask & bit == 0 { return false }
                    if half == 2 { return true }
                    node = Self.first(raw,offset) + (mask & (bit-1)).nonzeroBitCount
                    half >>= 1
                }
            }
            let inside = contains()
            let edge = min(p.x,p.y,p.z,extent-p.x,extent-p.y,extent-p.z)
            var best = inside ? edge*edge : Int.max
            // A negative index is an absent child. At width two the index
            // addresses a leaf, so never use it to read the node bitset.
            func search(_ node: Int, _ x: Int, _ y: Int, _ z: Int, _ width: Int) {
                let occupied = node >= 0
                let uniform = !occupied || width == 2 || full[node >> 6] & (1 << (node & 63)) != 0
                if uniform && occupied == inside { return }
                let dx = max(0,x-p.x,p.x-x-width)
                let dy = max(0,y-p.y,p.y-y-width)
                let dz = max(0,z-p.z,p.z-z-width)
                let bound = dx*dx+dy*dy+dz*dz
                if bound >= best { return }
                if uniform { best = bound; return }
                let half = width/2, offset = 128 + 8*node
                let mask = raw[offset], start = Self.first(raw,offset)
                let closest = (p.x >= x+half ? 1 : 0) | (p.y >= y+half ? 2 : 0) | (p.z >= z+half ? 4 : 0)
                for order in 0..<8 {
                    if best == 0 { return }
                    let child = closest ^ order
                    let bit = UInt8(1) << child
                    let index = mask & bit == 0 ? -1 : start + (mask & (bit-1)).nonzeroBitCount
                    search(index,x+(child & 1)*half,y+((child>>1) & 1)*half,z+(child>>2)*half,half)
                }
            }
            search(0,0,0,0,extent)
            let metres = sqrt(Double(best))*0.5*cell
            return inside ? -metres : metres
        }
    }

    /// Mesh mode uses exact source coordinates. The bake's half-open XY
    /// crossing convention handles shared edges independently of winding.
    private struct Face {
        let a, b, c, normal: D
        init(_ triangle: Triangle, scale: Double) {
            let x = D(triangle.a)*scale, y = D(triangle.b)*scale, z = D(triangle.c)*scale
            a = x
            b = y
            c = z
            normal = simd_normalize(simd_cross(y-x,z-x))
        }
        func squared(_ p: D) -> Double {
            func segment(_ start: D, _ end: D) -> Double {
                let edge = end-start
                let u = min(1,max(0,simd_dot(p-start,edge)/simd_length_squared(edge)))
                return simd_length_squared(p-start-edge*u)
            }
            if simd_dot(simd_cross(b-a,p-a),normal) >= 0 &&
               simd_dot(simd_cross(c-b,p-b),normal) >= 0 &&
               simd_dot(simd_cross(a-c,p-c),normal) >= 0 {
                let d = simd_dot(p-a,normal)
                return d*d
            }
            return min(segment(a,b),segment(b,c),segment(c,a))
        }
    }

    static func density(_ source: Source, factor: Int, occupancy: Bool) throws -> Data {
        try Task.checkCancellation()
        let plan = try DensityPlan(tree:source.tree,factor:factor,occupancy:occupancy,useMesh:source.reference != nil)
        let n = plan.side, count = plan.samples
        guard plan.fitsSampleLimit else {
            throw StudioError("Too many density samples. Increase --factor.")
        }
        var payload = Data()
        if occupancy {
            guard source.reference == nil else { throw StudioError("Use --occupancy without --source.") }
            payload = Data(count:plan.bytes-64)
            try payload.withUnsafeMutableBytes { (bits: UnsafeMutableRawBufferPointer) in
                try source.tree.visitOccupied(at:n.trailingZeroBitCount) { key, i in
                    if i & 4095 == 0 { try Task.checkCancellation() }
                    let index = linear(Grid.position(key),n)
                    bits[index/8] |= 1 << (index%8)
                }
            }
        } else {
            let sample: (I, UnsafeRawBufferPointer) -> Double
            if let project = source.reference {
                let triangles = try Triangle.scene(project)
                guard plan.fitsTriangleLimit, count*triangles.count <= DensityPlan.triangleBudget else {
                    throw StudioError("Too many triangle distance tests. Increase --factor or omit --source.")
                }
                let scale = Float(project["scale"])
                let scan = Solid.Scan(scale:scale,origin:source.tree.origin,cell:source.tree.cell*Float(factor),side:n)
                guard Set(try Solid.roots(triangles,validating:scan)).count == 1 else {
                    throw StudioError("Triangle distance requires one closed shell. Omit --source for voxel distance.")
                }
                let faces = triangles.map { Face($0,scale:Double(scale)) }
                var columns = [[Double]](repeating:[],count:n*n)
                for (i,t) in triangles.enumerated() {
                    if i & 255 == 0 { try Task.checkCancellation() }
                    try scan.crossings(t) { x,y,z in columns[x+y*n].append(z) }
                }
                guard columns.allSatisfy({ $0.count.isMultiple(of:2) }) else {
                    throw StudioError("Ambiguous density sign. Check the closed mesh.")
                }
                sample = { i,_ in
                    let p = source.origin + (D(i)+D(repeating:0.5))*(source.cell*Double(factor))
                    let z = Double(i.z)+0.5
                    var inside = false
                    for hit in columns[i.x+n*i.y] where hit < z { inside.toggle() }
                    var best = Double.infinity
                    for face in faces { best = min(best,face.squared(p)) }
                    return (inside ? -1 : 1)*sqrt(best)
                }
            } else {
                let index = try OccupancyTree(source)
                sample = { i,raw in
                    index.distance((i &* 2 &+ I(repeating:1)) &* factor,in:raw)
                }
            }
            payload = Data(count:plan.bytes-64)
            try source.tree.bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                try payload.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                    var offset = 0
                    for z in 0..<n { for y in 0..<n {
                        try Task.checkCancellation()
                        for x in 0..<n {
                            let d = Float(sample(I(x,y,z),raw))
                            guard d.isFinite else { throw StudioError("Density distance exceeds Float32 range.") }
                            out.storeBytes(of:d.bitPattern.littleEndian,toByteOffset:offset,as:UInt32.self)
                            offset += 4
                        }
                    } }
                }
            }
        }
        return try envelope(source,magic:"SDEN",count:count,stride:occupancy ? 0 : 4,factor:factor,payload:payload)
    }
}
