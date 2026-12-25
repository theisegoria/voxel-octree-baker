import Foundation
import simd

/// Project the dominant face plane and clip ears in boundary order. Keep the
/// original vertex positions (including collinear ones) so a solid assembled
/// from neighbouring polygons still has identical, paired boundary edges.
enum OBJPolygon {
    typealias Point = SIMD2<Double>

    /// Emit original face-corner indices so the caller can preserve attributes
    /// even when neighbouring faces use different colours at the same position.
    static func emit(_ vertices: [V3], line: Int, add: (Int, Int, Int) -> Void) throws {
        let n = vertices.count
        func invalid() -> StudioError {
            StudioError("OBJ face at line \(line) has crossing, repeated or collapsed edges. Supply a simple outline or triangulate it before import.")
        }
        // Translate before summing the signed area. Small faces can sit far
        // from the world origin. Every Float input is exact in Double.
        let origin = SIMD3<Double>(vertices[0])
        var normal = SIMD3<Double>.zero
        for i in 1..<(n-1) {
            normal += simd_cross(SIMD3<Double>(vertices[i])-origin,SIMD3<Double>(vertices[i+1])-origin)
        }
        let magnitude = simd_abs(normal)
        let axis = magnitude.x >= max(magnitude.y,magnitude.z) ? 0 : (magnitude.y >= magnitude.z ? 1 : 2)
        guard magnitude[axis] > 0 else { throw invalid() }
        let sign: Double = normal[axis] > 0 ? 1 : -1
        let x = (axis+1)%3, y = (axis+2)%3
        let points = vertices.map { Point(Double($0[x]),Double($0[y])) }
        func turn(_ a: Int, _ b: Int, _ c: Int) -> Double {
            let u = points[b]-points[a], v = points[c]-points[a]
            return (u.x*v.y-u.y*v.x)*sign
        }
        var convex = true, minima = 0
        func lower(_ a: Point, _ b: Point) -> Bool { a.y == b.y ? a.x < b.x : a.y < b.y }
        for b in 0..<n {
            let a = (b+n-1)%n, c = (b+1)%n
            guard points[a] != points[b] else { throw invalid() }
            let orientation = turn(a,b,c)
            if orientation <= 0 {
                convex = false
                if orientation == 0, simd_dot(points[a]-points[b],points[c]-points[b]) > 0 { throw invalid() }
            }
            if lower(points[b],points[a]) && lower(points[b],points[c]) { minima += 1 }
        }
        // Strictly positive turns with one full rotation exclude star
        // polygons. Retain the historical triangle order on convex faces.
        if convex && minima == 1 {
            for i in 2..<n { add(0,i-1,i) }
            return
        }

        let edges = EdgeIndex(points)
        for i in 0..<n {
            if i & 255 == 0 { try Task.checkCancellation() }
            let j = (i+1)%n
            let overlap = edges.any(in:Bounds(points[i],points[j])) { k in
                let l = (k+1)%n
                if k <= i || k == j || i == l { return false }
                func straddles(_ p: Double, _ q: Double) -> Bool { min(p,q) <= 0 && max(p,q) >= 0 }
                return straddles(turn(i,j,k),turn(i,j,l)) && straddles(turn(k,l,i),turn(k,l,j))
            }
            if overlap { throw invalid() }
        }

        var prev = (0..<n).map { ($0+n-1)%n }
        var next = (0..<n).map { ($0+1)%n }
        var b = 1, count = n, skipped = 0, iterations = 0
        while count > 3 {
            iterations += 1
            if iterations & 255 == 0 { try Task.checkCancellation() }
            let a = prev[b], c = next[b]
            // Include the diagonal in this test. An ear cannot jump over a
            // collinear point shared with another face of a closed shell.
            let bounds = Bounds(points[a],points[b]).including(points[c])
            let ear = turn(a,b,c) > 0 && !edges.any(in:bounds) { i in
                if i == a || i == b || i == c || next[i] == -1 { return false }
                return turn(a,b,i) >= 0 && turn(b,c,i) >= 0 && turn(c,a,i) >= 0
            }
            if ear {
                add(a,b,c)
                next[b] = -1
                next[a] = c
                prev[c] = a
                skipped = 0
                count -= 1
            } else {
                skipped += 1
                if skipped == count { throw invalid() }
            }
            b = c
        }
        guard turn(prev[b],b,next[b]) > 0 else { throw invalid() }
        add(prev[b],b,next[b])
    }

    private struct Bounds {
        var low = Point(repeating:Double.infinity), high = Point(repeating:-Double.infinity)
        init() {}
        init(_ a: Point, _ b: Point) {
            low = simd_min(a,b)
            high = simd_max(a,b)
        }
        func including(_ p: Point) -> Self {
            Self(simd_min(low,p),simd_max(high,p))
        }
        func overlaps(_ other: Self) -> Bool {
            high.x >= other.low.x && low.x <= other.high.x && high.y >= other.low.y && low.y <= other.high.y
        }
    }

    /// Adjacent edges usually occupy the same region. Group consecutive
    /// bounds in a binary tree, once per polygon. Its leaves also index the
    /// start vertex of each original edge throughout ear removal.
    private struct EdgeIndex {
        let bounds: [Bounds], base: Int

        init(_ points: [Point]) {
            var offset = 1
            while offset < points.count { offset *= 2 }
            var boxes = [Bounds](repeating:Bounds(),count:2*offset)
            for i in points.indices { boxes[offset+i] = Bounds(points[i],points[(i+1)%points.count]) }
            for i in (1..<offset).reversed() {
                let a = boxes[2*i], b = boxes[2*i+1]
                boxes[i].low = simd_min(a.low,b.low)
                boxes[i].high = simd_max(a.high,b.high)
            }
            base = offset
            bounds = boxes
        }

        func any(in query: Bounds, matching test: (Int) -> Bool) -> Bool {
            func visit(_ i: Int) -> Bool {
                if !bounds[i].overlaps(query) { return false }
                if i >= base { return test(i-base) }
                return visit(2*i) || visit(2*i+1)
            }
            return visit(1)
        }
    }
}
