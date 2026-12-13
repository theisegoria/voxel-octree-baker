import Foundation
import simd

/// One 8 × 8 × 8 signed distance brick used as a brush. Samples use the
/// Terrain volume encoding: 8192 units per brick cell, clamped to ±3 cells,
/// zero and negative solid, index x + 8 × (y + 8 × z).
enum BrickBrush {
    static let byteCount = 1024, band = 24576

    static func codes(_ data: Data) throws -> [Int16] {
        guard data.count == byteCount else { throw StudioError("A distance brick holds 512 signed 16-bit samples, 1,024 bytes.") }
        let bytes = [UInt8](data)
        let codes = (0..<512).map { Int16(bitPattern:UInt16(bytes[2*$0]) | UInt16(bytes[2*$0+1]) << 8) }
        guard codes.allSatisfy({ abs(Int($0)) <= band }), codes.contains(where:{ $0 <= 0 }) else {
            throw StudioError("Distance brick samples must stay within ±24576 and include a solid sample.")
        }
        return codes
    }

    /// Trilinear field in brick cells × 8192 at a lattice position within 0…7.
    static func sample(_ codes: [Int16], _ q: SIMD3<Double>) -> Double {
        let x = min(6,Int(q.x)), y = min(6,Int(q.y)), z = min(6,Int(q.z))
        let t = q-SIMD3(Double(x),Double(y),Double(z))
        func row(_ y: Int, _ z: Int) -> Double {
            let i = x+8*(y+8*z)
            return Double(codes[i])*(1-t.x)+Double(codes[i+1])*t.x
        }
        let low = row(y,z)*(1-t.y)+row(y+1,z)*t.y, high = row(y,z+1)*(1-t.y)+row(y+1,z+1)*t.y
        return low*(1-t.z)+high*t.z
    }

    static func read(_ url: URL) throws -> Data {
        guard let info = try? url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]), info.isRegularFile == true,
              info.fileSize == byteCount else {
            throw StudioError("Choose a distance brick file of exactly 1,024 bytes.")
        }
        let data = try Data(contentsOf:url)
        _ = try codes(data)
        return data
    }

    /// Dense bricks of a Terrain 1.3 bundle, after the bundle's own checks.
    static func bundle(_ folder: URL) throws -> [(index: SIMD3<Int>, samples: Data)] {
        guard folder.pathExtension.lowercased() == "terrain" else { throw StudioError("Choose a Terrain 1.3 .terrain folder.") }
        let manifest = try Data(contentsOf:folder.appendingPathComponent("manifest.json"))
        guard manifest.count <= 1_048_576 else { throw StudioError("Choose a Terrain 1.3 .terrain folder.") }
        let assets = try StudioLink.VolumeAssets(folder:folder,manifest:manifest)
        let paths = StudioLink.VolumeAssets.paths
        guard let json = assets.files[paths[0]], let sdf = assets.files[paths[1]] else {
            throw StudioError("Incomplete or inconsistent Terrain 1.3 volume.")
        }
        let index = try JSONDecoder().decode(StudioLink.VolumeAssets.Index.self,from:json)
        return index.bricks.compactMap { brick in
            brick.firstSample.map { (brick.index,Data(sdf[(2*$0)..<(2*$0+byteCount)])) }
        }
    }
}

/// Coordinates are in the grid's cell units. A capsule is a segment swept by a
/// sphere. Intersect the closed cell box itself so that thin slanted strokes
/// continue across a voxel corner even when the centre is outside the stroke.
struct EditShape {
    typealias D = SIMD3<Double>
    let start, end, axis: D
    let lengthSquared: Double
    let r: Double
    let box: Bool
    /// Samples of a brick brush spanning start ± r on every axis.
    let brick: [Int16]?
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
        brick = edit.brick.flatMap { try? BrickBrush.codes($0) }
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

    /// Brick lattice coordinates, 0…7 across the brush.
    private func lattice(_ p: D) -> D { (p-start+D(repeating:r))*(3.5/r) }

    func normal(_ p: D) -> V3 {
        if let brick {
            // Outward is the direction of increasing distance.
            let q = simd_clamp(lattice(p),D.zero,D(repeating:7))
            var gradient = D.zero
            for k in 0..<3 {
                var low = q, high = q
                low[k] = max(0,q[k]-0.5)
                high[k] = min(7,q[k]+0.5)
                gradient[k] = BrickBrush.sample(brick,high)-BrickBrush.sample(brick,low)
            }
            return simd_length_squared(gradient) < 1e-16 ? V3(0,1,0) : V3(simd_normalize(gradient))
        }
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
        if let brick {
            // A brush stamps the cells whose centres it holds, by the sign of
            // its interpolated field. Shapes below test the whole cell box.
            let q = lattice(p)
            guard simd_reduce_min(q) >= 0, simd_reduce_max(q) <= 7 else { return false }
            return BrickBrush.sample(brick,q) <= 0
        }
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
