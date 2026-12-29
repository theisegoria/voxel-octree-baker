import Foundation
import simd

typealias V3 = SIMD3<Float>

struct Triangle {
    /// Keep the unpainted fast path inline. Varying colours share a table
    /// per primitive, so either representation fits the same 64-byte triangle.
    enum Material: Sendable {
        case constant(Float, Float, Float, UInt8, UInt8)
        case varying(MeshPaint, UInt32)

        init(_ color: V3, roughness: UInt8 = 184, metalness: UInt8 = 0) {
            self = .constant(color.x, color.y, color.z, roughness, metalness)
        }

        var color: V3 { surface(normal:.zero).color }
        var roughness: UInt8 { surface(normal:.zero).roughness }
        var metalness: UInt8 { surface(normal:.zero).metalness }

        /// A shell's nominal swatch is the centroid. The actual bake evaluates
        /// a distinct colour at each occupied cell and each interior entry.
        func surface(normal: V3, weights: SIMD3<Double> = SIMD3(repeating: 1.0 / 3)) -> Surface {
            switch self {
            case .constant(let r, let g, let b, let roughness, let metalness):
                return Surface(color:V3(r,g,b),normal:normal,roughness:roughness,metalness:metalness)
            case .varying(let paint, let offset):
                return paint.sample(Int(offset), weights:weights, normal:normal)
            }
        }

        var interior: Surface { interior(weights:SIMD3(repeating: 1.0 / 3)) }

        func interior(weights: SIMD3<Double>) -> Surface {
            var sample = surface(normal:V3(0,0,-1),weights:weights)
            sample.color *= 0.62
            return sample
        }
    }

    let a: V3
    let b: V3
    let c: V3
    let material: Material
    var color: V3 { material.color }

    init(_ a: V3, _ b: V3, _ c: V3, _ color: V3) {
        self.init(a,b,c,material:Material(color))
    }

    init(_ a: V3, _ b: V3, _ c: V3, material: Material) {
        self.a = a
        self.b = b
        self.c = c
        self.material = material
    }

    static func scene(_ project: Project) throws -> [Triangle] {
        if project.morphPose != nil, !["glb","gltf"].contains(Engine.recipeMeshExtension(project) ?? "") {
            throw StudioError("Choose a glTF or GLB mesh with a morph animation.")
        }
        if let input = project.input {
            if project.inputName?.lowercased().hasSuffix(".obj") == true { return try obj(input) }
            return try GLTF.read(input, pose:project.morphPose)
        }
        return demo()
    }

    static func obj(_ data: Data) throws -> [Triangle] {
        try OBJReader.read(data)
    }

    /// Procedural aqueduct with a vaulted passage and contrasting masonry.
    static func demo() -> [Triangle] {
        var faces = [Triangle]()
        let stone = V3(0.69,0.75,0.78), slate = V3(0.27,0.42,0.52), amber = V3(0.94,0.54,0.23)
        func block(_ center: V3, _ size: V3, _ color: V3) {
            var corners = [V3]()
            for i in 0..<8 {
                let signs = V3(i & 1 == 0 ? -1 : 1, i & 2 == 0 ? -1 : 1, i & 4 == 0 ? -1 : 1)
                corners.append(center + signs * size * 0.5)
            }
            for (a,b,c,d) in [(0,2,3,1),(4,5,7,6),(0,1,5,4),(2,6,7,3),(0,4,6,2),(1,3,7,5)] {
                faces.append(Triangle(corners[a],corners[b],corners[c],color))
                faces.append(Triangle(corners[a],corners[c],corners[d],color))
            }
        }
        for side: Float in [-1,1] {
            block(V3(side * 0.38,0.03,0), V3(0.28,0.08,0.50), slate)
            block(V3(side * 0.38,0.28,0), V3(0.20,0.46,0.36), stone)
            block(V3(side * 0.38,0.54,0), V3(0.26,0.07,0.43), amber)
            for z: Float in [-0.16,0.16] {
                block(V3(side * 0.38,0.74,z), V3(0.15,0.10,0.09), amber)
            }
        }
        for i in 0..<15 {
            let angle = Float(i) * .pi / 14
            block(V3(0.29 * cos(angle),0.31 + 0.28 * sin(angle),0), V3(0.075,0.10,0.43), slate)
        }
        block(V3(0,0.645,0), V3(1.08,0.095,0.44), stone)
        return faces
    }
}

/// The three box axes are tested by the candidate bounds. Precompute the
/// remaining separating-axis intervals once per triangle, in cell coordinates.
struct BoxTest {
    typealias D = SIMD3<Double>
    struct Interval {
        let axis: D
        let low, high: Double
    }
    let intervals: [Interval]
    init(_ a: D, _ b: D, _ c: D) {
        var planes = [Interval]()
        planes.reserveCapacity(10)
        func add(_ axis: D) {
            if simd_length_squared(axis) == 0 { return }
            let radius = (abs(axis.x) + abs(axis.y) + abs(axis.z)) * 0.50005
            let u = simd_dot(axis,a), v = simd_dot(axis,b), w = simd_dot(axis,c)
            planes.append(Interval(axis:axis,low:min(u,v,w)-radius,high:max(u,v,w)+radius))
        }
        add(simd_cross(b-a,c-a))
        for edge in [b-a,c-b,a-c] {
            add(D(0,edge.z,-edge.y))
            add(D(-edge.z,0,edge.x))
            add(D(edge.y,-edge.x,0))
        }
        intervals = planes
    }
    func intersects(_ center: V3) -> Bool {
        let point = D(center)
        for test in intervals {
            let p = simd_dot(point,test.axis)
            if p < test.low || p > test.high { return false }
        }
        return true
    }
}

struct Surface {
    var color: V3
    var normal: V3
    var roughness: UInt8 = 184
    var metalness: UInt8 = 0
    var bytes: [UInt8] {
        withUnsafeBytes(of:packed.littleEndian) { Array($0) }
    }
    var packed: UInt64 {
        func byte(_ value: Float) -> UInt64 { UInt64(UInt8(clamping: Int((value * 255).rounded()))) }
        var p = normal / (abs(normal.x) + abs(normal.y) + abs(normal.z))
        if p.z < 0 {
            p = V3((1 - abs(p.y)) * (p.x < 0 ? -1 : 1), (1 - abs(p.x)) * (p.y < 0 ? -1 : 1), p.z)
        }
        let base = byte(color.x) | byte(color.y)<<8 | byte(color.z)<<16 | UInt64(roughness)<<24
        let oct = byte(p.x * 0.5 + 0.5)<<32 | byte(p.y * 0.5 + 0.5)<<40
        return base | oct | UInt64(metalness)<<48
    }
}

/// Grid placement and per-triangle candidate bounds. The single-pass and
/// partitioned bakers share this arithmetic so their cells agree bit for bit.
struct GridFrame {
    typealias D = SIMD3<Double>
    struct Footprint {
        let xs, ys, zs: ClosedRange<Int>
        let a, b, c, normal: D
        var count: Int { xs.count * ys.count * zs.count }
    }
    struct Candidate {
        let xs: ClosedRange<Int>
        let ys: ClosedRange<Int>
        let zs: ClosedRange<Int>
        let test: BoxTest
        let sample: Surface
        let paint: CellPaint?
        var count: Int { xs.count * ys.count * zs.count }
    }
    let depth: Int
    let base: V3
    let cell: Float
    let scale: Float
    let fittedOriginGap: Bool
    var maxCoord: Int { (1 << depth) - 1 }

    init(_ source: [Triangle], size requested: Float, limit: Int, scale: Float, fit: Bool) throws {
        guard let first = source.first else { throw StudioError("No triangle geometry in this scene.") }
        guard requested.isFinite, requested > 0, scale.isFinite, scale > 0,
              (2...1024).contains(limit), !fit || limit > 2 else {
            throw StudioError("Invalid grid resolution, cell size or scale.")
        }
        var low = first.a, high = low
        for tri in source {
            for point in [tri.a,tri.b,tri.c] {
                guard simd_reduce_max(simd_abs(point)) <= 1e12, point.x.isFinite, point.y.isFinite, point.z.isFinite else {
                    throw StudioError("Scene contains invalid coordinates.")
                }
                low = simd_min(low, point)
                high = simd_max(high, point)
            }
        }
        let extent = simd_reduce_max(high - low) * scale
        var cell = fit ? max(requested, extent / Float(limit - 2)) : requested
        guard extent / cell <= Float(limit - 1) else {
            throw StudioError("Scene exceeds \(limit) cells per axis. Increase the cell size, reduce the source scale or enable Fit.")
        }
        var base = low * scale - V3(repeating: cell * 0.5)
        guard base.x.isFinite, base.y.isFinite, base.z.isFinite else {
            throw StudioError("The scaled grid origin is out of range.")
        }
        var depth = 1
        while Float(1 << depth) < extent / cell + 1 { depth += 1 }
        // At a distant placement, rounding the stored Float origin can move a
        // whole face outside the grid. Preserve every axis that already fits.
        let firstCell = Self.point(low,scale:scale,origin:base,cell:cell)
        let lastCell = Self.point(high,scale:scale,origin:base,cell:cell)
        for k in 0..<3 where firstCell[k] < 0 || lastCell[k] > Double(1 << depth) {
            // The greatest representable origin at or below the true minimum
            // leaves as much room as possible for the other end of this axis.
            let lower = Double(low[k]) * Double(scale)
            let nearest = Float(lower)
            base[k] = Double(nearest) > lower ? nearest.nextDown : nearest
        }
        var end = simd_reduce_max(Self.point(high,scale:scale,origin:base,cell:cell))
        // A flat panel can sit hundreds of cells from the closest Float
        // origin even when its own span is tiny. Fit the actual upper edge
        // only when necessary. A fixed-size bake never changes its step.
        let fitGap = fit && end > Double(limit)
        if fitGap {
            let span = simd_reduce_max(D(high) * Double(scale) - D(base))
            let step = span / (Double(limit) - 0.5)
            let rounded = Float(step)
            cell = Double(rounded) < step ? rounded.nextUp : rounded
            guard cell.isFinite, cell > 0 else { throw StudioError("The fitted cell size is out of range.") }
            end = span / Double(cell)
        }
        while end > Double(1 << depth) {
            guard (1 << depth) < limit else {
                throw StudioError("The grid cannot resolve the source at these coordinates. Move the mesh closer to the origin or increase the cell size.")
            }
            depth += 1
        }
        self.base = base
        self.depth = depth
        self.cell = cell
        self.scale = scale
        fittedOriginGap = fitGap
    }

    /// Work relative to the actual serialized grid. At the far end of a
    /// 1,024-cell grid, a Float projection error can exceed the conservative
    /// padding. Promote *before* applying scale and subtracting the origin.
    static func point(_ p: V3, scale: Float, origin: V3, cell: Float) -> D {
        (D(p)*Double(scale)-D(origin))/Double(cell)
    }

    /// The two partition binning passes need no plane arrays or materials.
    /// A degenerate triangle contributes neither cells nor candidate budget.
    func footprint(_ tri: Triangle) -> Footprint? {
        let maxCoord = maxCoord
        let a = Self.point(tri.a,scale:scale,origin:base,cell:cell)
        let b = Self.point(tri.b,scale:scale,origin:base,cell:cell)
        let c = Self.point(tri.c,scale:scale,origin:base,cell:cell)
        let n = simd_cross(b-a,c-a)
        if simd_length_squared(n) < 1e-16 { return nil }
        let minCorner = simd_min(a,simd_min(b,c)) - D(repeating:0.00005)
        let maxCorner = simd_max(a,simd_max(b,c)) + D(repeating:0.00005)
        func bounds(_ k: Int) -> ClosedRange<Int> {
            let l = min(maxCoord,max(0,Int(floor(minCorner[k]))))
            return l...min(maxCoord,max(l,Int(floor(maxCorner[k]))))
        }
        return Footprint(xs:bounds(0),ys:bounds(1),zs:bounds(2),a:a,b:b,c:c,normal:n)
    }

    func candidate(_ tri: Triangle) -> Candidate? {
        guard let f = footprint(tri) else { return nil }
        let normal = V3(simd_normalize(f.normal))
        let paint = CellPaint(tri.material, footprint:f)
        // With varying attributes only the normal is fixed. Sample colour
        // and finish only once we know a cell intersects the triangle.
        let sample = paint == nil ? tri.material.surface(normal:normal) : Surface(color:.zero, normal:normal)
        return Candidate(xs:f.xs,ys:f.ys,zs:f.zs,test:BoxTest(f.a,f.b,f.c),sample:sample,paint:paint)
    }
}

struct Grid {
    let depth: Int
    let origin: V3
    let voxelSize: Float
    let fittedOriginGap: Bool
    let cells: [Int: Surface]
    let triangles: Int
    let solidStats: SolidStats?
    let gpuRechecks: Int?
    let gpuBatches: Int
    let candidates: Int
    /// Source indices in the same order as the accepted CPU overlap tests.
    let faceLists: [Int:[UInt32]]?

    static func morton(_ x: Int, _ y: Int, _ z: Int) -> Int {
        func spread(_ v: Int) -> Int {
            var a = v & 1023
            a = (a | a << 16) & 0x030000ff
            a = (a | a << 8) & 0x0300f00f
            a = (a | a << 4) & 0x030c30c3
            return (a | a << 2) & 0x09249249
        }
        return spread(x) | spread(y) << 1 | spread(z) << 2
    }
    static func position(_ key: Int) -> SIMD3<Int> {
        func compact(_ v: Int) -> Int {
            var a = v & 0x09249249
            a = (a | a >> 2) & 0x030c30c3
            a = (a | a >> 4) & 0x0300f00f
            a = (a | a >> 8) & 0x030000ff
            return (a | a >> 16) & 1023
        }
        return SIMD3(compact(key),compact(key >> 1),compact(key >> 2))
    }

    init(_ source: [Triangle], size requested: Float, limit: Int, scale: Float = 1, fit: Bool = false,
         solid: Bool = false, shellParity: Bool = false, edits: [VolumeEdit] = [], metal: Bool = false,
         retainFaces: Bool = false, library: MetalVoxelizer.Library = .automatic,
         collecting: RemovalCollector? = nil) throws {
        guard !retainFaces || (!metal && !solid && source.count <= 1_000_000) else {
            throw StudioError("Triangle refinement requires a CPU surface bake with at most one million triangles.")
        }
        var faces = [Int:[UInt32]](), references = 0
        let frame = try GridFrame(source, size: requested, limit: limit, scale: scale, fit: fit)
        let base = frame.base, cell = frame.cell, depth = frame.depth
        var result = [Int: Surface](), budget = 75_000_000
        let voxelizer = metal ? try MetalVoxelizer(library) : nil
        for (index, tri) in source.enumerated() {
            if index % 256 == 0 { try Task.checkCancellation() }
            guard let item = frame.candidate(tri) else { continue }
            let sample = item.sample, test = item.test
            let xs = item.xs, ys = item.ys, zs = item.zs
            budget -= item.count
            guard budget >= 0 else { throw StudioError("Triangle bounds exceed the bake budget. Use larger cells or split the scene.") }
            if let voxelizer {
                try voxelizer.append(xs, ys, zs, test: test, sample: sample, paint: item.paint, cells: &result)
                continue
            }
            for z in zs {
                try Task.checkCancellation()
                for y in ys {
                    for x in xs {
                        if test.intersects(V3(Float(x)+0.5,Float(y)+0.5,Float(z)+0.5)) {
                            let key = Self.morton(x,y,z)
                            result[key] = item.paint?.sample(x, y, z, normal:sample.normal) ?? sample
                            if retainFaces {
                                references += 1
                                guard references <= 8_000_000 else {
                                    throw StudioError("Over eight million triangle references. Split the mesh or increase cell size.")
                                }
                                faces[key,default:[]].append(UInt32(index))
                            }
                            guard result.count <= 2_000_000 else { throw StudioError("Bake exceeds two million cells. Increase cell size.") }
                        }
                    }
                }
            }
        }
        try voxelizer?.flush(into: &result)
        candidates = 75_000_000 - budget
        gpuRechecks = voxelizer?.rechecks
        gpuBatches = voxelizer?.batches ?? 0
        guard !result.isEmpty else { throw StudioError("Scene contains only degenerate triangles.") }
        solidStats = solid ? try Solid.fill(source, scale:scale, origin:base, cell:cell, parity:shellParity,
                                             side:1 << depth, cells:&result, edits:edits, collecting:collecting) : nil
        self.depth = depth
        faceLists = retainFaces ? faces : nil
        self.origin = base
        voxelSize = cell
        fittedOriginGap = frame.fittedOriginGap
        cells = result
        triangles = source.count
    }
}
