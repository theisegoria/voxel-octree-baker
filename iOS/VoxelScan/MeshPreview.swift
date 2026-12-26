import CompanionFormat
import Foundation
import simd

/// A small picture of a coloured scan, drawn on the CPU: the mesh on a turntable, seen from a little above.
/// Triangles facing away from the viewer are left out, so a room shows its inside like a doll's house.
enum MeshPreview {
    static let background = SIMD3<UInt8>(28, 30, 36)

    /// Both the turntable and the saved thumbnail use the same face colours as the phone bake.
    static func render(_ scan: VoxelScan.Prepared, yaw: Float, pitch: Float = 0.6, width: Int, height: Int) -> [UInt8] {
        guard scan.mesh.triangleCount > 0 else { return [] }
        return render(scan.mesh, yaw: yaw, pitch: pitch, width: width, height: height,
                      includePartialCoverage: scan.studio.mode != .object, faceColour: scan.colour(at:))
    }

    /// A palette-only mesh, without a prepared scan.
    static func render(_ mesh: ScanMesh, palette: [SIMD3<UInt8>], assignment: [Int], yaw: Float, pitch: Float = 0.6, width: Int, height: Int) -> [UInt8] {
        guard assignment.count == mesh.triangleCount else { return [] }
        return render(mesh, yaw: yaw, pitch: pitch, width: width, height: height) { face in
            palette.indices.contains(assignment[face]) ? palette[assignment[face]] : nil
        }
    }

    /// RGBA rows, top to bottom. `yaw` turns the mesh about its vertical axis, `pitch` is how far above level the viewer sits.
    private static func render(_ mesh: ScanMesh, yaw: Float, pitch: Float, width: Int, height: Int,
                               includePartialCoverage: Bool = false, faceColour: (Int) -> SIMD3<UInt8>?) -> [UInt8] {
        guard width > 0, height > 0, width <= Int.max / 4 / height,
              yaw.isFinite, pitch.isFinite, !Task.isCancelled, ScanGeometry.fault(in: mesh) == nil else { return [] }
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for pixel in 0..<(width * height) {
            pixels[pixel * 4] = background.x
            pixels[pixel * 4 + 1] = background.y
            pixels[pixel * 4 + 2] = background.z
        }
        guard let bounds = mesh.bounds else { return pixels }
        let centre = (bounds.minimum + bounds.maximum) / 2
        let radius = max(simd_length(bounds.maximum - bounds.minimum) / 2, 1e-4)
        guard radius.isFinite, centre.x.isFinite, centre.y.isFinite, centre.z.isFinite else { return [] }
        // View axes: right, up and towards the viewer.
        let towards = SIMD3(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
        let right = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), towards))
        let up = simd_cross(towards, right)
        let scale = Float(min(width, height)) * 0.47 / radius
        let light = simd_normalize(towards + up * 0.6 + right * 0.3)
        var depth = [Float](repeating: -.infinity, count: width * height)
        // Noisy room anchors can leave subpixel gaps. Keep partial coverage
        // separately so a foreground edge never displaces a centre sample.
        var edgeDepth = [Float](repeating: -.infinity, count: includePartialCoverage ? width * height : 0)
        func screen(_ p: SIMD3<Float>) -> SIMD3<Float> {
            let local = p - centre
            return SIMD3(Float(width) / 2 + simd_dot(local, right) * scale, Float(height) / 2 - simd_dot(local, up) * scale, simd_dot(local, towards))
        }
        for triangle in 0..<mesh.triangleCount {
            if triangle.isMultiple(of: 1024) && Task.isCancelled { return [] }
            // Reject inconsistent colours even on a back face instead of saving a partial image.
            guard let rgb = faceColour(triangle) else { return [] }
            let normal = mesh.normal(triangle)
            guard simd_dot(normal, towards) > 0.02 else { continue }
            let corners = mesh.corners(triangle)
            let a = screen(corners.0), b = screen(corners.1), c = screen(corners.2)
            let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            guard abs(area) > 1e-6 else { continue }
            let shade = 0.55 + 0.45 * max(simd_dot(normal, light), 0)
            // Lighting is flat per face. Each covered pixel copies the same bytes.
            let shaded = SIMD3<Float>(rgb) * shade
            let colour = SIMD3(UInt8(min(255, shaded.x.rounded())), UInt8(min(255, shaded.y.rounded())),
                               UInt8(min(255, shaded.z.rounded())))
            let x0 = max(0, Int(min(a.x, b.x, c.x).rounded(.down))), x1 = min(width, Int(max(a.x, b.x, c.x).rounded(.up))) - 1
            let y0 = max(0, Int(min(a.y, b.y, c.y).rounded(.down))), y1 = min(height, Int(max(a.y, b.y, c.y).rounded(.up))) - 1
            guard x0 <= x1, y0 <= y1 else { continue }
            // X and Y bounds above, plus the three edge normals, give the
            // separating axes for a pixel square and the projected triangle.
            func radius(_ p: SIMD3<Float>, _ q: SIMD3<Float>) -> Float {
                0.5 * (abs(p.x - q.x) + abs(p.y - q.y)) / abs(area)
            }
            let r0 = radius(b,c), r1 = radius(c,a), r2 = radius(a,b)
            for y in y0...y1 {
                if y.isMultiple(of: 64), Task.isCancelled { return [] }
                for x in x0...x1 {
                    let px = Float(x) + 0.5, py = Float(y) + 0.5
                    let w0 = ((b.x - px) * (c.y - py) - (b.y - py) * (c.x - px)) / area
                    let w1 = ((c.x - px) * (a.y - py) - (c.y - py) * (a.x - px)) / area
                    let w2 = 1 - w0 - w1
                    let index = y * width + x
                    if w0 >= 0, w1 >= 0, w2 >= 0 {
                        let z = w0 * a.z + w1 * b.z + w2 * c.z
                        guard z > depth[index] else { continue }
                        depth[index] = z
                    } else {
                        guard includePartialCoverage, depth[index] == -.infinity,
                              w0 > -r0, w1 > -r1, w2 > -r2 else { continue }
                        // Interpolate on the face, never beyond its depth range.
                        let u = max(0, w0), v = max(0, w1), w = max(0, w2)
                        let z = (u * a.z + v * b.z + w * c.z) / (u + v + w)
                        guard z > edgeDepth[index] else { continue }
                        edgeDepth[index] = z
                    }
                    let at = index * 4
                    pixels[at] = colour.x
                    pixels[at + 1] = colour.y
                    pixels[at + 2] = colour.z
                }
            }
        }
        return pixels
    }
}

/// The footprint of the projected triangles. Keep 10 cm resolution for rooms and
/// scale both axes together when a larger floor would overflow the display grid.
struct CoverageMap: Equatable, Sendable {
    struct Span: Equatable, Sendable {
        let row: Int
        let columns: Range<Int>
    }

    static let maximumSide = 256
    private(set) var cellM: Float = 0.1
    private(set) var columns = 0
    private(set) var rows = 0
    private(set) var origin = SIMD2<Float>.zero
    private(set) var spans = [Span]()
    private(set) var coveredCells = 0
    var coveredAreaM2: Float { Float(coveredCells) * cellM * cellM }

    func cell(x: Float, z: Float) -> (column: Int, row: Int)? {
        let offset = (SIMD2(x, z) - origin) / cellM
        guard offset.x >= 0, offset.y >= 0, offset.x < Float(columns), offset.y < Float(rows) else { return nil }
        return (Int(offset.x), Int(offset.y))
    }

    init() {}

    init(positions: [SIMD3<Float>], indices: [UInt32]) {
        guard !indices.isEmpty, indices.count.isMultiple(of: 3), !positions.isEmpty else { return }
        var low = SIMD2<Float>(repeating: .infinity), high = -low
        // ARKit anchors can retain vertices with no surviving faces. Those
        // must not move the origin or change the whole room's resolution.
        for index in indices {
            guard Int(index) < positions.count else { return }
            let position = positions[Int(index)]
            guard position.x.isFinite, position.z.isFinite else { return }
            let point = SIMD2(position.x, position.z)
            low = simd_min(low, point)
            high = simd_max(high, point)
        }
        let extent = high - low
        guard extent.x.isFinite, extent.y.isFinite else { return }
        origin = low
        cellM = max(cellM, max(extent.x, extent.y) / Float(Self.maximumSide))
        // A translated 10 cm edge can land one Float ULP past its grid line.
        func snap(_ x: Float) -> Float {
            let nearest = x.rounded(.toNearestOrEven)
            return abs(x - nearest) <= 4 * Float.ulpOfOne * max(x, 1) ? nearest : x
        }
        columns = min(Self.maximumSide, max(1, Int(ceil(snap(extent.x / cellM)))))
        rows = min(Self.maximumSide, max(1, Int(ceil(snap(extent.y / cellM)))))

        // Each horizontal strip cuts a convex triangle in a single span. Mark
        // its endpoints so overlapping anchors cost two writes per row.
        let stride = columns + 1
        var changes = [Int](repeating: 0, count: rows * stride)
        let spacing = cellM
        let projected = positions.map { position in
            let p = (SIMD2(position.x, position.z) - low) / spacing
            return SIMD2(snap(p.x), snap(p.y))
        }
        for face in 0..<(indices.count / 3) {
            if face.isMultiple(of: 1024), Task.isCancelled { self = Self(); return }
            let i = Int(indices[3 * face]), j = Int(indices[3 * face + 1]), k = Int(indices[3 * face + 2])
            let a = projected[i], b = projected[j], c = projected[k]
            let bottom = min(a.y, b.y, c.y), top = max(a.y, b.y, c.y)
            let first = min(rows - 1, Int(bottom))
            let last = min(rows - 1, max(first, Int(ceil(top)) - 1))
            for row in first...last {
                let start = Float(row), end = start + 1
                var left = min(a.x, b.x, c.x), right = max(a.x, b.x, c.x)
                if first != last {
                    left = .infinity
                    right = -.infinity
                    func include(_ x: Float) {
                        left = min(left, x)
                        right = max(right, x)
                    }
                    func edge(_ p: SIMD2<Float>, _ q: SIMD2<Float>) {
                        if p.y >= start, p.y <= end { include(p.x) }
                        let (lo, hi) = p.y < q.y ? (p, q) : (q, p)
                        // Use the same direction for shared edges. Divide last so a
                        // grid-aligned diagonal crosses an exact corner in either winding.
                        func crossing(_ y: Float) -> Float {
                            if lo.x == hi.x { return lo.x }
                            return (lo.x * (hi.y - y) + hi.x * (y - lo.y)) / (hi.y - lo.y)
                        }
                        if lo.y < start, start < hi.y { include(crossing(start)) }
                        if lo.y < end, end < hi.y { include(crossing(end)) }
                    }
                    edge(a, b)
                    edge(b, c)
                    edge(c, a)
                }
                // The upper boundary is exclusive. A wall seen edge-on
                // still occupies one cell, including at the outer boundary.
                let lo = min(columns - 1, Int(left))
                let hi = min(columns, max(lo + 1, Int(ceil(right))))
                changes[row * stride + lo] += 1
                changes[row * stride + hi] -= 1
            }
        }
        for row in 0..<rows {
            var layers = 0, start = 0
            for column in 0...columns {
                let delta = changes[row * stride + column]
                if delta == 0 { continue }
                if layers == 0 { start = column }
                layers += delta
                if layers == 0 {
                    spans.append(Span(row: row, columns: start..<column))
                    coveredCells += column - start
                }
            }
        }
    }
}
