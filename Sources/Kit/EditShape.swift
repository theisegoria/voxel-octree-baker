import simd

/// Coordinates are in the grid's cell units. A capsule is a segment swept by a
/// sphere. Intersect the closed cell box itself so that thin slanted strokes
/// continue across a voxel corner even when the centre is outside the stroke.
struct EditShape {
    typealias D = SIMD3<Double>
    let start, end, axis: D
    let lengthSquared: Double
    let r: Double
    let box: Bool
    let xs,ys,zs: ClosedRange<Int>
    var candidates: Int { xs.count*ys.count*zs.count }

    init(_ edit: VolumeEdit, origin: V3, cell: Float, side: Int) {
        let a = (edit.center-D(origin))/Double(cell)
        let b = edit.end.map { ($0-D(origin))/Double(cell) } ?? a
        let radius = edit.radius/Double(cell)
        start = a
        end = b
        axis = b-a
        lengthSquared = simd_length_squared(b-a)
        r = radius
        box = edit.operation.isBox
        func clip(_ v: Double) -> Int { Int(max(0,min(Double(side-1),v.rounded(.down)))) }
        func bounds(_ i: Int) -> ClosedRange<Int> {
            clip(min(a[i],b[i])-radius-0.00001)...clip(max(a[i],b[i])+radius+0.00001)
        }
        xs = bounds(0)
        ys = bounds(1)
        zs = bounds(2)
    }

    func direction(_ p: D) -> D {
        guard lengthSquared > 0 else { return p-start }
        let u = max(0,min(1,simd_dot(p-start,axis)/lengthSquared))
        return p-(start+u*axis)
    }

    func normal(_ p: D) -> V3 {
        let v = direction(p)
        if simd_length_squared(v) < 1e-16 { return V3(0,1,0) }
        if !box { return V3(simd_normalize(v)) }
        let d = simd_abs(v)
        let k = d.x >= max(d.y,d.z) ? 0 : (d.y >= d.z ? 1 : 2)
        var n = V3.zero
        n[k] = v[k] >= 0 ? 1 : -1
        return n
    }

    func intersects(_ p: D) -> Bool {
        let half = D(repeating:0.5)
        let delta = simd_max(simd_abs(p-start)-half,D.zero)
        if box { return simd_reduce_max(delta) <= r }
        if lengthSquared == 0 { return simd_length_squared(delta) <= r*r }
        // Reject using a circumscribed sphere, accept a projected centre
        // already within the radius. Only the boundary needs exact minimisation.
        let coarse = simd_length_squared(direction(p))
        let tolerance = 16 * Double.ulpOfOne * max(1,r*r)
        if coarse <= r*r { return true }
        if coarse > (r+0.866025403784439)*(r+0.866025403784439)+tolerance { return false }
        let a = start-p
        func close(_ t: Double) -> Bool {
            let d = simd_max(simd_abs(a+t*axis)-half,D.zero)
            return simd_length_squared(d) <= r*r+tolerance
        }
        // The squared distance to an AABB is piecewise quadratic in segment
        // parameter t. Its active axes only change at the six slab planes.
        var cuts = [0.0,1.0]
        for k in 0..<3 where axis[k] != 0 {
            for plane in [-0.5,0.5] {
                let t = (plane-a[k])/axis[k]
                if t > 0 && t < 1 { cuts.append(t) }
            }
        }
        cuts.sort()
        for j in 1..<cuts.count {
            let lo = cuts[j-1], hi = cuts[j]
            let mid = a+(0.5*(lo+hi))*axis
            var slope = 0.0, curvature = 0.0
            for k in 0..<3 where abs(mid[k]) > 0.5 {
                let bound = mid[k] < 0 ? -0.5 : 0.5
                slope += axis[k]*(a[k]-bound)
                curvature += axis[k]*axis[k]
            }
            let minimum = curvature > 0 ? max(lo,min(hi,-slope/curvature)) : lo
            if close(minimum) { return true }
        }
        return false
    }

    func visit(budget: inout Int, _ body: (SIMD3<Int>,Int,D) throws -> Void) throws {
        budget -= candidates
        guard budget >= 0 else { throw StudioError("Edit bounds exceed the bake budget. Reduce the radius or edit count.") }
        for z in zs {
            try Task.checkCancellation()
            for y in ys { for x in xs {
                let p = D(Double(x)+0.5,Double(y)+0.5,Double(z)+0.5)
                if intersects(p) { try body(SIMD3(x,y,z),Grid.morton(x,y,z),p) }
            }}
        }
    }
}
