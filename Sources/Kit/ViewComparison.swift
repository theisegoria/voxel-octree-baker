import Foundation
import simd

/// A camera for the triangle comparison. Positions are in scaled world metres.
enum ComparisonView: Equatable, Sendable {
    /// Orthographic view along a grid axis: 0 is X, 1 is Y, 2 is Z.
    case axis(Int, positive: Bool)
    /// Orthographic view along any nonzero direction.
    case orthographic(SIMD3<Double>)
    /// Pinhole camera with a vertical field of view in degrees.
    case perspective(eye: SIMD3<Double>, target: SIMD3<Double>, fieldOfView: Double)

    static let axes: [ComparisonView] = (0..<3).flatMap { [ComparisonView.axis($0,positive:true),.axis($0,positive:false)] }

    var name: String {
        // The viewer's exported camera can be passed back to --view exactly.
        func list(_ values: [Double]) -> String {
            values.map { value in
                let token = String(value)
                return token.hasSuffix(".0") ? String(token.dropLast(2)) : token
            }.joined(separator:",")
        }
        switch self {
        case .axis(let k, let positive): return (positive ? "+" : "-") + ["X","Y","Z"][k]
        case .orthographic(let d): return "ortho:" + list([d.x,d.y,d.z])
        case .perspective(let eye, let target, let fov):
            return "persp:" + list([eye.x,eye.y,eye.z,target.x,target.y,target.z,fov])
        }
    }

    /// `+x` to `-z`, `axes` for all six, `ortho:dx,dy,dz` or `persp:ex,ey,ez,tx,ty,tz,fov`.
    static func parse(_ text: String) throws -> [ComparisonView] {
        let usage = StudioError("Use --view +x, -x, +y, -y, +z, -z, axes, ortho:dx,dy,dz or persp:ex,ey,ez,tx,ty,tz,fov.")
        let lower = text.lowercased()
        if lower == "axes" { return axes }
        if lower.count == 2, let sign = lower.first, sign == "+" || sign == "-",
           let k = ["x","y","z"].firstIndex(of:String(lower.dropFirst())) {
            return [.axis(k,positive:sign == "+")]
        }
        let parts = lower.split(separator:":",maxSplits:1,omittingEmptySubsequences:false)
        guard parts.count == 2 else { throw usage }
        let numbers = parts[1].split(separator:",",omittingEmptySubsequences:false).map { Double($0) }
        guard numbers.allSatisfy({ $0?.isFinite == true }) else { throw usage }
        let v = numbers.map { $0! }
        switch parts[0] {
        case "ortho":
            guard v.count == 3, SIMD3(v[0],v[1],v[2]) != .zero else { throw usage }
            return [.orthographic(SIMD3(v[0],v[1],v[2]))]
        case "persp":
            guard v.count == 7, SIMD3(v[0],v[1],v[2]) != SIMD3(v[3],v[4],v[5]), v[6] >= 1, v[6] <= 170 else { throw usage }
            return [.perspective(eye:SIMD3(v[0],v[1],v[2]),target:SIMD3(v[3],v[4],v[5]),fieldOfView:v[6])]
        default: throw usage
        }
    }
}

/// Rays for one view in grid units. Pixel (x, y) samples its centre.
struct ComparisonCamera {
    typealias D3 = SIMD3<Double>
    let width: Int
    let perspective: Bool
    let forward: D3, right: D3, up: D3
    /// Orthographic: the ray origin of pixel (-0.5, -0.5). Perspective: the eye.
    let origin: D3
    /// Orthographic: grid units per pixel. Perspective: the tangent of half the field of view.
    let step: Double

    init(_ view: ComparisonView, side: Double, gridOrigin: SIMD3<Float>, cell: Float, width: Int) throws {
        self.width = width
        func grid(_ p: D3) -> D3 { (p - D3(gridOrigin)) / Double(cell) }
        var direction: D3
        switch view {
        case .axis(let k, let positive):
            direction = .zero
            direction[k] = positive ? 1 : -1
        case .orthographic(let d): direction = d
        case .perspective(let eye, let target, _): direction = grid(target) - grid(eye)
        }
        guard simd_length(direction) > 0, simd_length(direction).isFinite else {
            throw StudioError("The comparison camera needs distinct eye and target positions.")
        }
        let f = simd_normalize(direction)
        // Preserve camera roll near the poles. The Mac flight/orbit controls
        // still have a well-defined horizontal direction at ±1.55 radians.
        let hint: D3 = hypot(f.x, f.z) < 1e-12 ? D3(0,0,1) : D3(0,1,0)
        let r = simd_normalize(simd_cross(hint,f))
        (forward, right, up) = (f, r, simd_cross(f,r))
        if case .perspective(let eye, _, let fov) = view {
            perspective = true
            origin = grid(eye)
            // The runtime casts in Float. Reject cameras too far away to resolve a
            // single cell instead of quantizing the origin to a different voxel.
            guard simd_reduce_max(abs(origin)) < 16_777_216 else {
                throw StudioError("Move the perspective eye closer to the grid to resolve individual cells.")
            }
            step = tan(fov * .pi / 360)
        } else {
            perspective = false
            var low = D3(repeating:.infinity), high = -low
            for corner in 0..<8 {
                let p = D3(corner & 1 == 0 ? 0 : side, corner & 2 == 0 ? 0 : side, corner & 4 == 0 ? 0 : side)
                let q = D3(simd_dot(p,r),simd_dot(p,up),simd_dot(p,f))
                low = simd_min(low,q)
                high = simd_max(high,q)
            }
            let extent = max(high.x - low.x, high.y - low.y)
            let centre = (low + high) / 2
            step = extent / Double(width)
            // One cell in front of the grid, as in the original +Z comparison.
            origin = r * (centre.x - extent / 2) + up * (centre.y - extent / 2) + f * (low.z - 1)
        }
    }

    func ray(_ x: Int, _ y: Int) -> (origin: D3, direction: D3) {
        let u = Double(x) + 0.5, v = Double(y) + 0.5
        if perspective {
            let w = Double(width)
            let d = forward + right * ((u / w * 2 - 1) * step) + up * ((v / w * 2 - 1) * step)
            return (origin, simd_normalize(d))
        }
        return (origin + right * (u * step) + up * (v * step), forward)
    }

    /// Pixels whose rays may cross the triangle, or nil if none can.
    func footprint(_ a: D3, _ b: D3, _ c: D3) -> (x: ClosedRange<Int>, y: ClosedRange<Int>)? {
        let p = a - origin, q = b - origin, r = c - origin
        func project(_ axis: D3) -> D3 {
            D3(simd_dot(p,axis),simd_dot(q,axis),simd_dot(r,axis))
        }
        let xs, ys: D3
        if perspective {
            let z = project(forward)
            if simd_reduce_max(z) <= 0 { return nil }
            let x = project(right), y = project(up)
            if simd_reduce_min(z) <= 1e-6 {
                // Projection is unbounded at the eye plane. Before falling back
                // to all pixels, reject triangles wholly beyond one side plane.
                // The signed plane distances are linear even behind the eye.
                let extent = z * step
                let scale = simd_reduce_max(simd_max(simd_abs(x),simd_max(simd_abs(y),simd_abs(extent))))
                // Leave a larger margin than the ray test's barycentric tolerance.
                let margin = max(1,scale) * 1e-7
                func outside(_ u: D3) -> Bool {
                    simd_reduce_min(u - extent) > margin || simd_reduce_max(u + extent) < -margin
                }
                if outside(x) || outside(y) { return nil }
                return (0...width-1, 0...width-1)
            }
            let half = Double(width) / 2
            xs = (x / z / step + 1) * half - 0.5
            ys = (y / z / step + 1) * half - 0.5
        } else {
            xs = project(right) / step - 0.5
            ys = project(up) / step - 0.5
        }
        // One pixel of margin; the exact ray test decides.
        func bounds(_ projected: D3) -> ClosedRange<Int>? {
            let low = max(0, floor(simd_reduce_min(projected)) - 1)
            let high = min(Double(width - 1), ceil(simd_reduce_max(projected)) + 1)
            guard low <= high else { return nil }
            return Int(low)...Int(high)
        }
        guard let x = bounds(xs), let y = bounds(ys) else { return nil }
        return (x, y)
    }
}

/// The triangle comparison for any orthographic or perspective view. The reference is the
/// nearest crossing of each pixel ray with any source triangle, from either side.
enum ViewComparison {
    typealias D3 = SIMD3<Double>

    /// Nearest positive crossing, two-sided, edges included.
    static func intersect(_ o: D3, _ d: D3, _ a: D3, _ e1: D3, _ e2: D3) -> Double? {
        let p = simd_cross(d,e2)
        let det = simd_dot(e1,p)
        guard abs(det) > 1e-12 * simd_length(e1) * simd_length(e2) else { return nil }
        let inverse = 1 / det
        let s = o - a
        let u = simd_dot(s,p) * inverse
        guard u >= -1e-9, u <= 1 + 1e-9 else { return nil }
        let q = simd_cross(s,e1)
        let v = simd_dot(d,q) * inverse
        guard v >= -1e-9, u + v <= 1 + 1e-9 else { return nil }
        let t = simd_dot(e2,q) * inverse
        return t > 0 ? t : nil
    }

    static func p95(_ sorted: [Double]) -> Double { sorted[Int(Double(sorted.count - 1) * 0.95)] }

    static func run(tree: Octree, source: [Triangle], scale: Float, width: Int, views: [ComparisonView],
                    precise: RefinedScene?, onMap: ((ViewerComparison.DepthMap) -> Void)? = nil) throws -> [String:Any] {
        // Grid coordinates use the same Float arithmetic as the original comparison.
        let faces = source.map { face -> (D3, D3, D3) in
            func grid(_ p: V3) -> D3 { GridFrame.point(p,scale:scale,origin:tree.origin,cell:tree.cell) }
            let a = grid(face.a)
            return (a, grid(face.b) - a, grid(face.c) - a)
        }
        var totals = [String:Int]()
        var rows = [[String:Any]]()
        for view in views {
            let camera = try ComparisonCamera(view,side:Double(1 << tree.depth),gridOrigin:tree.origin,cell:tree.cell,width:width)
            var reference = [Double](repeating:.infinity,count:width * width)
            var triangle = [Int](repeating: -1, count: reference.count)
            for (index,face) in faces.enumerated() {
                let (a,e1,e2) = face
                try Task.checkCancellation()
                guard let area = camera.footprint(a,a+e1,a+e2) else { continue }
                for y in area.y {
                    for x in area.x {
                        let (o,d) = camera.ray(x,y)
                        if let t = intersect(o,d,a,e1,e2) {
                            let i = y * width + x
                            if t < reference[i] {
                                reference[i] = t
                                triangle[i] = index
                            }
                        }
                    }
                }
            }
            var counts = ["matched_hits":0,"missed_triangle_hits":0,"extra_voxel_hits":0,
                          "depth_errors_over_two_cells":0]
            var refined = ["refined_matched_hits":0,"refined_missed_triangle_hits":0,"refined_extra_hits":0]
            var errors = [Double](), surfaceErrors = [Double]()
            // Only the viewer requests pixels. Capture the exact comparison rays
            // in this pass, without tracing the scene again or enlarging CLI JSON.
            var samples = [ViewerComparison.Sample]()
            if onMap != nil { samples.reserveCapacity(reference.count) }
            // Keep the first maximum in raster order. Both representations
            // may hit a surface without hitting the same surface.
            var worst: (x: Int, y: Int, offset: Int, voxel: Double, delta: Double, refined: RefinedScene.Hit?)?
            for y in 0..<width {
                try Task.checkCancellation()
                for x in 0..<width {
                    let (o,d) = camera.ray(x,y)
                    let depth = reference[y * width + x]
                    let preciseHit = precise?.trace(o,d)
                    let voxelHit = tree.cast(from:V3(o),direction:V3(d))
                    if onMap != nil {
                        samples.append(.init(triangle:triangle[y * width + x], depth:depth,
                                             voxel:voxelHit?.distance, refined:preciseHit?.distanceMeters,
                                             cell:Double(tree.cell)))
                    }
                    if let hit = voxelHit {
                        if depth.isFinite {
                            counts["matched_hits"]! += 1
                            let delta = Double(hit.distance) - depth
                            errors.append(abs(delta) * Double(tree.cell))
                            if abs(delta) > 2 { counts["depth_errors_over_two_cells"]! += 1 }
                            if abs(delta) > (worst.map { abs($0.delta) } ?? -1) {
                                worst = (x, y, hit.offset, Double(hit.distance), delta, preciseHit)
                            }
                        } else { counts["extra_voxel_hits"]! += 1 }
                    } else if depth.isFinite { counts["missed_triangle_hits"]! += 1 }
                    if precise != nil {
                        if let hit = preciseHit {
                            if depth.isFinite {
                                refined["refined_matched_hits"]! += 1
                                surfaceErrors.append(abs(hit.distanceMeters - depth * Double(tree.cell)))
                            } else { refined["refined_extra_hits"]! += 1 }
                        } else if depth.isFinite { refined["refined_missed_triangle_hits"]! += 1 }
                    }
                }
            }
            var row: [String:Any] = ["view":view.name,"projection":camera.perspective ? "perspective" : "orthographic",
                                     "rays":width * width]
            if precise == nil { refined = [:] }
            for (key,value) in counts.merging(refined,uniquingKeysWith:{ a,_ in a }) {
                row[key] = value
                totals[key, default:0] += value
            }
            totals["rays", default:0] += width * width
            if let worst {
                let pixel = worst.y * width + worst.x
                let cell = Double(tree.cell)
                var ray: [String:Any] = [
                    "pixel_x":worst.x, "pixel_y":worst.y, "triangle_index":triangle[pixel],
                    "voxel_attribute_offset":worst.offset, "triangle_m":reference[pixel] * cell,
                    "voxel_m":worst.voxel * cell, "signed_error_m":worst.delta * cell
                ]
                if precise != nil {
                    ray["refined_hit"] = worst.refined != nil
                    if let hit = worst.refined {
                        ray["refined_m"] = hit.distanceMeters
                        ray["refined_triangle_index"] = hit.triangle
                    }
                }
                row["worst_depth_ray"] = ray
            }
            if !errors.isEmpty {
                errors.sort()
                row["mean_absolute_depth_m"] = errors.reduce(0,+) / Double(errors.count)
                row["p95_absolute_depth_m"] = p95(errors)
                row["max_absolute_depth_m"] = errors.last
            }
            if !surfaceErrors.isEmpty {
                surfaceErrors.sort()
                row["refined_mean_absolute_depth_m"] = surfaceErrors.reduce(0,+) / Double(surfaceErrors.count)
                row["refined_p95_absolute_depth_m"] = p95(surfaceErrors)
                row["refined_max_absolute_depth_m"] = surfaceErrors.last
            }
            onMap?(.init(width:width, samples:samples, precise:precise != nil, camera:view.name.contains(":"),
                         worst:worst.map { $0.y * width + $0.x }))
            rows.append(row)
        }
        var result: [String:Any] = totals
        result["views"] = rows
        return result
    }
}
