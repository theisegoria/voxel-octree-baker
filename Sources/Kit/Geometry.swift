import Foundation
import simd

typealias V3 = SIMD3<Float>

struct Triangle {
    let a: V3
    let b: V3
    let c: V3
    let color: V3

    init(_ a: V3, _ b: V3, _ c: V3, _ color: V3) {
        self.a = a
        self.b = b
        self.c = c
        self.color = color
    }

    static func scene(_ project: Project) throws -> [Triangle] {
        if let input = project.input {
            if project.inputName?.lowercased().hasSuffix(".obj") == true { return try obj(input) }
            return try GLTF.read(input)
        }
        return demo()
    }

    static func obj(_ data: Data) throws -> [Triangle] {
        guard let text = String(data: data, encoding: .utf8) else { throw StudioError("OBJ must use UTF-8 text.") }
        var vertices = [V3](), triangles = [Triangle]()
        for raw in text.split(whereSeparator: \.isNewline) {
            let parts = raw.prefix(while: { $0 != "#" }).split(whereSeparator: \.isWhitespace)
            switch parts.first {
            case "v":
                guard parts.count >= 4, let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]),
                      x.isFinite, y.isFinite, z.isFinite else { throw StudioError("Invalid OBJ vertex.") }
                vertices.append(V3(x, y, z))
            case "f":
                let points = try parts.dropFirst().map { part -> V3 in
                    guard let v = Int(part.prefix(while: { $0 != "/" })), v != 0 else { throw StudioError("Invalid OBJ face.") }
                    let i = v > 0 ? v - 1 : vertices.count + v
                    guard vertices.indices.contains(i) else { throw StudioError("OBJ index is out of range.") }
                    return vertices[i]
                }
                guard points.count >= 3, triangles.count + points.count <= 1_000_002 else { throw StudioError("Expected 3 or more vertices per face and at most one million triangles.") }
                for i in 2..<points.count {
                    triangles.append(Triangle(points[0], points[i-1], points[i], V3(0.57,0.76,0.72)))
                }
            default: break
            }
        }
        return triangles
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
    struct Interval {
        let axis: V3
        let low: Float
        let high: Float
    }
    let intervals: [Interval]
    init(_ a: V3, _ b: V3, _ c: V3) {
        var axes = [simd_cross(b-a,c-a)]
        for edge in [b-a,c-b,a-c] {
            axes += [V3(0,edge.z,-edge.y), V3(-edge.z,0,edge.x), V3(edge.y,-edge.x,0)]
        }
        intervals = axes.compactMap { axis in
            if simd_length_squared(axis) == 0 { return nil }
            let radius = (abs(axis.x) + abs(axis.y) + abs(axis.z)) * 0.50005
            let u = simd_dot(axis,a), v = simd_dot(axis,b), w = simd_dot(axis,c)
            return Interval(axis: axis, low: min(u,v,w) - radius, high: max(u,v,w) + radius)
        }
    }
    func intersects(_ center: V3) -> Bool {
        for test in intervals {
            let p = simd_dot(center, test.axis)
            if p < test.low || p > test.high { return false }
        }
        return true
    }
}

struct Surface {
    var color: V3
    var normal: V3
    var roughness: UInt8 = 184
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
        return base | byte(p.x * 0.5 + 0.5)<<32 | byte(p.y * 0.5 + 0.5)<<40
    }
}

/// Grid placement and per-triangle candidate bounds. The single-pass and
/// partitioned bakers share this arithmetic so their cells agree bit for bit.
struct GridFrame {
    struct Candidate {
        let xs: ClosedRange<Int>
        let ys: ClosedRange<Int>
        let zs: ClosedRange<Int>
        let test: BoxTest
        let sample: Surface
        var count: Int { xs.count * ys.count * zs.count }
    }
    let depth: Int
    let base: V3
    let cell: Float
    let scale: Float
    var maxCoord: Int { (1 << depth) - 1 }

    init(_ source: [Triangle], size requested: Float, limit: Int, scale: Float, fit: Bool) throws {
        guard let first = source.first else { throw StudioError("No triangle geometry in this scene.") }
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
        let cell = fit ? max(requested, extent / Float(limit - 2)) : requested
        guard extent / cell <= Float(limit - 1) else {
            throw StudioError("Scene exceeds \(limit) cells per axis. Increase the cell size, reduce the source scale or enable Fit.")
        }
        base = low * scale - V3(repeating: cell * 0.5)
        var depth = 1
        while Float(1 << depth) < extent / cell + 1 { depth += 1 }
        self.depth = depth
        self.cell = cell
        self.scale = scale
    }

    /// Nil for a degenerate triangle, which contributes no cells and no budget.
    func candidate(_ tri: Triangle) -> Candidate? {
        let maxCoord = maxCoord
        let a = (tri.a * scale - base) / cell
        let b = (tri.b * scale - base) / cell
        let c = (tri.c * scale - base) / cell
        let n = simd_cross(b-a,c-a)
        if simd_length_squared(n) < 1e-16 { return nil }
        let minCorner = simd_min(a,simd_min(b,c)) - V3(repeating: 0.00005)
        let maxCorner = simd_max(a,simd_max(b,c)) + V3(repeating: 0.00005)
        func bounds(_ k: Int) -> ClosedRange<Int> {
            let l = min(maxCoord,max(0,Int(floor(minCorner[k]))))
            return l...min(maxCoord,max(l,Int(floor(maxCorner[k]))))
        }
        return Candidate(xs: bounds(0), ys: bounds(1), zs: bounds(2), test: BoxTest(a,b,c),
                         sample: Surface(color: tri.color, normal: simd_normalize(n)))
    }
}

struct Grid {
    let depth: Int
    let origin: V3
    let voxelSize: Float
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
         solid: Bool = false, edits: [VolumeEdit] = [], metal: Bool = false,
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
                try voxelizer.append(xs, ys, zs, test: test, sample: sample, cells: &result)
                continue
            }
            for z in zs {
                try Task.checkCancellation()
                for y in ys {
                    for x in xs {
                        if test.intersects(V3(Float(x)+0.5,Float(y)+0.5,Float(z)+0.5)) {
                            let key = Self.morton(x,y,z)
                            result[key] = sample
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
        solidStats = solid ? try Solid.fill(source, scale:scale, origin:base, cell:cell,
                                             side:1 << depth, cells:&result, edits:edits, collecting:collecting) : nil
        self.depth = depth
        faceLists = retainFaces ? faces : nil
        self.origin = base
        voxelSize = cell
        cells = result
        triangles = source.count
    }
}
