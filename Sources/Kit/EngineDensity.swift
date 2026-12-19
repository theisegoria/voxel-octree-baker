import Foundation
import simd

extension EngineExports {
    /// Exact distance to the opposite phase. A uniform node is a closed box,
    /// so the nearest point is its clamped query. Mixed nodes need refinement.
    private struct OccupancyTree {
        let source: Source
        let counts: [[Int:Int]]

        init(_ source: Source) throws {
            self.source = source
            var levels = [[Int:Int]()]
            var parents = [Int:Int]()
            for id in source.occupied {
                let p = position(id,source.side)
                parents[Grid.morton(p.x,p.y,p.z)>>3,default:0] += 1
            }
            levels.append(parents)
            for _ in 1..<source.tree.depth {
                try Task.checkCancellation()
                var next = [Int:Int]()
                for (prefix,count) in parents { next[prefix>>3,default:0] += count }
                levels.append(next)
                parents = next
            }
            counts = levels
        }

        func distance(_ p: D) -> Double {
            let owner = I(Int(p.x),Int(p.y),Int(p.z)), side = source.side
            let inside = source.occupied.contains(linear(owner,side))
            let edge = min(simd_reduce_min(p),Double(side)-simd_reduce_max(p))
            var best = inside ? edge*edge : Double.infinity
            func search(_ low: I, _ width: Int, _ level: Int, _ prefix: Int) {
                let lo = D(low), high = lo+D(repeating:Double(width))
                let bound = simd_length_squared(p-simd_clamp(p,lo,high))
                if bound >= best { return }
                let n = level == 0 ? (source.occupied.contains(linear(low,side)) ? 1 : 0)
                                   : (counts[level][prefix] ?? 0)
                if n == 0 || n == width*width*width {
                    if (n > 0) != inside { best = bound }
                    return
                }
                let half = width/2, mid = low &+ I(repeating:half)
                let first = (owner.x >= mid.x ? 1 : 0) | (owner.y >= mid.y ? 2 : 0) | (owner.z >= mid.z ? 4 : 0)
                for order in 0..<8 {
                    let child = first ^ order
                    let step = I(child & 1,(child>>1) & 1,child>>2)
                    search(low &+ step &* half,half,level-1,(prefix<<3)|child)
                }
            }
            search(.zero,side,source.tree.depth,0)
            return (inside ? -1 : 1)*sqrt(best)*source.cell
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
        guard factor > 0, factor <= source.side, factor.nonzeroBitCount == 1 else {
            throw StudioError("Use a power-of-two factor from 1 through the grid side.")
        }
        let n = source.side/factor, count = n*n*n
        guard count <= (occupancy ? 134_217_728 : 16_777_216) else {
            throw StudioError("Too many density samples. Increase --factor.")
        }
        var payload = Data()
        if occupancy {
            guard source.reference == nil else { throw StudioError("Use --occupancy without --source.") }
            payload = Data(repeating:0,count:(count+7)/8)
            for key in source.occupied {
                let q = position(key,source.side) / I(repeating:factor)
                let index = linear(q,n)
                payload[index/8] |= 1 << (index%8)
            }
        } else {
            payload.reserveCapacity(4*count)
            let sample: (I) -> Double
            if let project = source.reference {
                let triangles = try Triangle.scene(project)
                guard count*triangles.count <= 250_000_000 else {
                    throw StudioError("Too many triangle distance tests. Increase --factor or omit --source.")
                }
                let scale = Float(project["scale"])
                let scan = Solid.Scan(scale:scale,origin:source.tree.origin,cell:source.tree.cell*Float(factor),side:n)
                guard Set(try Solid.roots(triangles,validating:scan)).count == 1 else {
                    throw StudioError("Triangle distance requires one closed shell. Omit --source for voxel distance.")
                }
                let faces = triangles.map { Face($0,scale:Double(scale)) }
                var columns = [[Double]](repeating:[],count:n*n)
                for t in triangles { try scan.crossings(t) { x,y,z in columns[x+y*n].append(z) } }
                guard columns.allSatisfy({ $0.count.isMultiple(of:2) }) else {
                    throw StudioError("Ambiguous density sign. Check the closed mesh.")
                }
                sample = { i in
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
                sample = { index.distance((D($0)+D(repeating:0.5))*Double(factor)) }
            }
            for z in 0..<n {
                try Task.checkCancellation()
                for y in 0..<n { for x in 0..<n {
                    let d = Float(sample(I(x,y,z)))
                    guard d.isFinite else { throw StudioError("Density distance exceeds Float32 range.") }
                    append(d.bitPattern,to:&payload)
                } }
            }
        }
        return try envelope(source,magic:"SDEN",count:count,stride:occupancy ? 0 : 4,factor:factor,payload:payload)
    }
}
