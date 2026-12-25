import CompanionFormat
import Foundation
import SVOReader
import simd

/// Surface bake for a reviewed scan. Work in double-precision cell coordinates,
/// using the same half-cell border and conservative padding as the desktop baker.
enum PhoneBake {
    enum Failure: LocalizedError, Equatable {
        case invalidMesh, tooLarge, tooDense, tooHot

        var errorDescription: String? {
            switch self {
            case .invalidMesh: String(localized:"The model has no usable surface. Try capturing it again.")
            case .tooLarge: String(localized:"The model exceeds 1,024 cells across. Choose a larger cell size.")
            case .tooDense: String(localized:"This bake exceeds the phone’s work limit. Choose larger cells or capture a smaller area.")
            case .tooHot: String(localized:"This iPhone is too hot to bake. Let it cool down and try again.")
            }
        }
    }

    typealias Point = SIMD3<Double>
    private static let padding = 0.00005
    private static let spread: [Int] = (0..<1024).map { value in
        var bits = 0
        for i in 0..<10 { bits |= ((value >> i) & 1) << (i * 3) }
        return bits
    }

    @concurrent static func make(_ scan: VoxelScan.Prepared, millimetres: Int) async throws -> OctreeFile {
        try Task.checkCancellation()
        let mesh = scan.mesh
        guard millimetres > 0, ScanGeometry.fault(in: mesh) == nil,
              scan.assignment.count == mesh.triangleCount, let bounds = mesh.bounds else { throw Failure.invalidMesh }
        let cell = Float(millimetres) / 1000
        let extent = (bounds.maximum - bounds.minimum).max() / cell
        guard extent <= 1023 else { throw Failure.tooLarge }
        var depth = 1
        while Float(1 << depth) < extent + 1 { depth += 1 }
        let origin = bounds.minimum - cell * 0.5
        let limit = Double((1 << depth) - 1)
        func point(_ p: SIMD3<Float>) -> Point { (Point(p) - Point(origin)) / Double(cell) }

        var cells = [Int: UInt64]()
        var rowsRemaining = 6_000_000, samplesRemaining = 12_000_000
        for face in 0..<mesh.triangleCount {
            if face.isMultiple(of: 256) {
                try Task.checkCancellation()
                if ProcessInfo.processInfo.thermalState == .critical { throw Failure.tooHot }
            }
            guard let rgb = scan.colour(at: face) else { throw Failure.invalidMesh }
            let corners = mesh.corners(face)
            let a = point(corners.0), b = point(corners.1), c = point(corners.2)
            let n = simd_cross(b - a, c - a)
            guard simd_length_squared(n) >= 1e-16 else { continue }
            let sample = attribute(rgb, normal: SIMD3<Float>(simd_normalize(n)))
            let lo = simd_max(Point.zero, (simd_min(a, simd_min(b, c)) - padding).rounded(.down))
            let hi = simd_min(Point(repeating: limit), (simd_max(a, simd_max(b, c)) + padding).rounded(.down))
            guard all(lo .<= hi) else { continue }

            // Clip each row along the longest dimension to the separating-axis
            // intervals. A tilted sheet never needs a full cubic bounding-box walk.
            let span = hi - lo
            let x = span.x >= max(span.y, span.z) ? 0 : (span.y >= span.z ? 1 : 2)
            let y = (x + 1) % 3, z = (x + 2) % 3
            let ys = Int(lo[y])...Int(hi[y]), zs = Int(lo[z])...Int(hi[z])
            rowsRemaining -= ys.count * zs.count
            guard rowsRemaining >= 0 else { throw Failure.tooDense }
            let planes = intervals(a, b, c, normal: n)
            for k in zs {
                if k.isMultiple(of: 16) { try Task.checkCancellation() }
                row: for j in ys {
                    var first = lo[x], last = hi[x]
                    for plane in planes {
                        let axis = plane.axis
                        let offset = axis[y] * (Double(j) + 0.5) + axis[z] * (Double(k) + 0.5)
                        if axis[x] == 0 {
                            if offset < plane.low || offset > plane.high { continue row }
                        } else {
                            let p = (plane.low - offset) / axis[x] - 0.5
                            let q = (plane.high - offset) / axis[x] - 0.5
                            first = max(first, min(p, q))
                            last = min(last, max(p, q))
                            if first > last { continue row }
                        }
                    }
                    let start = Int(ceil(first)), end = Int(floor(last))
                    guard start <= end else { continue }
                    samplesRemaining -= end - start + 1
                    guard samplesRemaining >= 0 else { throw Failure.tooDense }
                    let base = spread[j] << y | spread[k] << z
                    for i in start...end { cells[base | spread[i] << x] = sample }
                    guard cells.count <= 750_000 else { throw Failure.tooDense }
                }
            }
        }
        guard !cells.isEmpty else { throw Failure.invalidMesh }
        try Task.checkCancellation()
        let bytes = try PhoneOctree.encode(cells, depth: depth, origin: origin, cell: cell, triangles: mesh.triangleCount)
        try Task.checkCancellation()
        return try OctreeFile(data: bytes)
    }

    private struct Interval {
        let axis: Point
        let low, high: Double
    }

    private static func intervals(_ a: Point, _ b: Point, _ c: Point, normal: Point) -> [Interval] {
        var result = [Interval]()
        result.reserveCapacity(10)
        func project(_ axis: Point) {
            let radius = simd_abs(axis).sum() * (0.5 + padding)
            let u = simd_dot(axis, a), v = simd_dot(axis, b), w = simd_dot(axis, c)
            result.append(Interval(axis: axis, low: min(u, v, w) - radius, high: max(u, v, w) + radius))
        }
        project(normal)
        for edge in [b - a, c - b, a - c] {
            project(Point(0, edge.z, -edge.y))
            project(Point(-edge.z, 0, edge.x))
            project(Point(edge.y, -edge.x, 0))
        }
        return result
    }

    /// SVOB uses RGB, roughness, a two-byte octahedral normal, metalness and emission.
    private static func attribute(_ rgb: SIMD3<UInt8>, normal: SIMD3<Float>) -> UInt64 {
        var p = normal / simd_abs(normal).sum()
        if p.z < 0 {
            p = SIMD3((1 - abs(p.y)) * (p.x < 0 ? -1 : 1), (1 - abs(p.x)) * (p.y < 0 ? -1 : 1), p.z)
        }
        func byte(_ value: Float) -> UInt64 { UInt64(UInt8(clamping: Int(((value + 1) * 127.5).rounded()))) }
        let colour = UInt64(rgb.x) | UInt64(rgb.y) << 8 | UInt64(rgb.z) << 16
        return colour | (184 << 24) | byte(p.x) << 32 | byte(p.y) << 40
    }
}
