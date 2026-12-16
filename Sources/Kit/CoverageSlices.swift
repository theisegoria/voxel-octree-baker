import SVOReader
import simd

/// Only one 32-cell Z slab of the grid is materialised. The row buffers use
/// at most 16 MiB even for a 1024³ tree. The three diagnostic projections use
/// another 6 MiB. Source triangles and the validated tree are separate.
final class CoverageSlices {
    typealias Point = SIMD3<Double>
    private typealias Row = SIMD4<UInt64>
    private let tree: OctreeFile
    private let scale, cell: Double
    private let origin: Point
    private let side, stride: Int
    private let tolerance = 0.00025
    // Slab interpolation can put a mathematical corner a few ulps on either
    // side of an integer plane. Resolve that ambiguity far below bake padding.
    private let contactRoundoff = 1e-9
    private var xView, yView, zView: [UInt16]
    private var matched = 0, missing = 0, boundary = 0, outside = 0
    private var missingExamples = [SIMD3<Int>](), outsideExamples = [SIMD3<Int>]()

    init(tree: OctreeFile, scale: Double) {
        self.tree = tree
        self.scale = scale
        side = tree.side
        cell = Double(tree.cellSize)
        origin = Point(tree.origin)
        stride = (tree.side+63)/64
        xView = [UInt16](repeating:0,count:tree.side*tree.side)
        yView = xView
        zView = xView
    }

    /// Intersect a convex polygon with two slabs. Each clipping plane adds
    /// at most one vertex. A triangle clipped by four planes needs seven slots.
    private struct Polygon {
        var vertices = InlineArray<8,Point>(repeating:.zero)
        var count = 0

        mutating func add(_ p: Point) {
            vertices[count] = p
            count += 1
        }

        func clipped(_ axis: Int, _ limit: Double, above: Bool) -> Polygon {
            var result = Polygon()
            guard count != 0 else { return result }
            var p = vertices[count-1]
            var before = above ? p[axis] >= limit : p[axis] <= limit
            for i in 0..<count {
                let q = vertices[i]
                let after = above ? q[axis] >= limit : q[axis] <= limit
                if after != before {
                    let t = (limit-p[axis])/(q[axis]-p[axis])
                    var cut = p+(q-p)*t
                    cut[axis] = limit
                    result.add(cut)
                }
                if after { result.add(q) }
                p = q
                before = after
            }
            return result
        }

        func slab(_ axis: Int, _ at: Int, _ pad: Double) -> Polygon {
            clipped(axis,Double(at)-pad,above:true).clipped(axis,Double(at+1)+pad,above:false)
        }

        /// Both cells touching an integer plane own a closed contact.
        func span(_ axis: Int, _ pad: Double, low: Int, high: Int) -> Range<Int> {
            guard count > 0 else { return 0..<0 }
            var a = vertices[0][axis], b = a
            for i in 1..<count {
                a = min(a,vertices[i][axis])
                b = max(b,vertices[i][axis])
            }
            let start = max(low,Int((a-pad).rounded(.up))-1)
            let end = min(high,Int((b+pad).rounded(.down))+1)
            return start..<max(start,end)
        }
    }

    private func projected(_ triangle: Triangle) -> Polygon {
        var p = Polygon()
        p.add((Point(triangle.a)*scale-origin)/cell)
        p.add((Point(triangle.b)*scale-origin)/cell)
        p.add((Point(triangle.c)*scale-origin)/cell)
        return p
    }

    /// Clip in Z then Y. The remaining polygon is convex, so the entire
    /// interval between its X extremes is covered. Mark up to 64 cells at once.
    private func raster(_ triangle: Polygon, _ zs: Range<Int>, _ rows: UnsafeMutableBufferPointer<Row>,
                        layer: Int, pad: Double) {
        for z in triangle.span(2,pad,low:zs.lowerBound,high:zs.upperBound) {
            let slice = triangle.slab(2,z,pad)
            for y in slice.span(1,pad,low:0,high:side) {
                let xs = slice.slab(1,y,pad).span(0,pad,low:0,high:side)
                if xs.isEmpty { continue }
                let row = ((z-zs.lowerBound)*side+y)*stride
                let first = xs.lowerBound >> 6, last = (xs.upperBound-1) >> 6
                let lo = UInt64.max << (xs.lowerBound & 63)
                let hi = UInt64.max >> (63-((xs.upperBound-1) & 63))
                if first == last {
                    rows[row+first][layer] |= lo & hi
                } else {
                    rows[row+first][layer] |= lo
                    for x in (first+1)..<last { rows[row+x][layer] = .max }
                    rows[row+last][layer] |= hi
                }
            }
        }
    }

    /// Decode masks independently of the renderer and its ray traversal.
    /// The reader validated every child range before this walk.
    private func load(_ zs: Range<Int>, _ rows: UnsafeMutableBufferPointer<Row>) throws {
        try tree.withBytes { data in
            var visited = 0
            func node(_ slot: Int, _ x: Int, _ y: Int, _ z: Int, _ edge: Int) throws {
                visited += 1
                if visited & 4095 == 0 { try Task.checkCancellation() }
                let at = 128+8*slot
                var bits = data[at]
                var child = Int(UInt32(littleEndian:data.loadUnaligned(fromByteOffset:at+4,as:UInt32.self)))
                while bits != 0 {
                    let i = bits.trailingZeroBitCount
                    let c = z+((i>>2)&1)*edge
                    if c < zs.upperBound && c+edge > zs.lowerBound {
                        let a = x+(i&1)*edge, b = y+((i>>1)&1)*edge
                        if edge == 1 {
                            let row = ((c-zs.lowerBound)*side+b)*stride
                            rows[row+(a>>6)].x |= 1 << (a&63)
                        } else {
                            try node(child,a,b,c,edge>>1)
                        }
                    }
                    bits &= bits-1
                    child += 1
                }
            }
            try node(0,0,0,0,side>>1)
        }
    }

    private func collect(_ zs: Range<Int>, _ rows: UnsafeMutableBufferPointer<Row>) throws {
        for z in zs {
            try Task.checkCancellation()
            for y in 0..<side {
                let row = ((z-zs.lowerBound)*side+y)*stride
                for w in 0..<stride {
                    let bits = rows[row+w]
                    var occupied = bits.x | bits.y
                    if occupied == 0 { continue }
                    let gaps = bits.y & ~bits.x, extras = bits.x & ~bits.y
                    let far = extras & ~bits.z
                    missing += gaps.nonzeroBitCount
                    outside += far.nonzeroBitCount
                    matched += (bits.x & bits.y).nonzeroBitCount
                    boundary += (extras & bits.z).nonzeroBitCount
                    while occupied != 0 {
                        let offset = occupied.trailingZeroBitCount
                        let flag = UInt64(1)<<offset
                        let x = w*64+offset
                        let severity: UInt16
                        if gaps & flag != 0 {
                            severity = 4
                            if missingExamples.count < 16 { missingExamples.append(SIMD3(x,y,z)) }
                        } else if far & flag != 0 {
                            severity = 3
                            if outsideExamples.count < 16 { outsideExamples.append(SIMD3(x,y,z)) }
                        } else { severity = extras & flag != 0 ? 2 : 1 }
                        let kind = severity << 10
                        let ix = (side-1-y)*side+z, iy = z*side+x, iz = (side-1-y)*side+x
                        xView[ix] = max(xView[ix],kind | UInt16(x))
                        yView[iy] = max(yView[iy],kind | UInt16(y))
                        zView[iz] = max(zView[iz],kind | UInt16(z))
                        occupied &= occupied-1
                    }
                }
            }
        }
    }

    func run(_ triangles: [Triangle], backend: String) throws -> SurfaceCoverage {
        var degenerate = 0
        var spans = [Range<Int>]()
        spans.reserveCapacity(triangles.count)
        for (i,t) in triangles.enumerated() {
            if i & 4095 == 0 { try Task.checkCancellation() }
            let p = projected(t)
            let a = p.vertices[0], b = p.vertices[1], c = p.vertices[2]
            let low = simd_min(a,simd_min(b,c)), high = simd_max(a,simd_max(b,c))
            guard simd_reduce_min(low) >= -tolerance, simd_reduce_max(high) <= Double(side)+tolerance else {
                throw StudioError("The grid cannot resolve the source at these coordinates. Move the mesh closer to the origin or increase the cell size.")
            }
            if simd_length_squared(simd_cross(b-a,c-a)) < 1e-16 {
                degenerate += 1
                spans.append(0..<0)
            } else {
                spans.append(p.span(2,tolerance,low:0,high:side))
            }
        }
        let slab = min(side,32)
        var storage = [Row](repeating:.zero,count:stride*side*slab)
        try storage.withUnsafeMutableBufferPointer { rows in
            for start in Swift.stride(from:0,to:side,by:slab) {
                try Task.checkCancellation()
                let zs = start..<(start+slab)
                rows.update(repeating:.zero)
                try load(zs,rows)
                for i in triangles.indices {
                    if i & 2047 == 0 { try Task.checkCancellation() }
                    if !spans[i].overlaps(zs) { continue }
                    let p = projected(triangles[i])
                    raster(p,zs,rows,layer:1,pad:contactRoundoff)
                    raster(p,zs,rows,layer:2,pad:tolerance)
                }
                try collect(zs,rows)
            }
        }
        guard matched + boundary + outside == tree.leafCount else {
            throw StudioError("The coverage walk did not recover every baked cell.")
        }
        let report = SurfaceCoverage.Report(triangles:triangles.count,degenerateTriangles:degenerate,
            depth:tree.depth,side:side,bakedCells:tree.leafCount,exactCells:matched+missing,matchedCells:matched,
            missingCells:missing,boundaryCells:boundary,outsideCells:outside,passed:missing == 0 && outside == 0,
            backend:backend,cellM:cell,toleranceCells:tolerance,originM:origin,
            missingExamples:missingExamples,outsideExamples:outsideExamples)
        return SurfaceCoverage(report:report,views:[xView,yView,zView])
    }
}
