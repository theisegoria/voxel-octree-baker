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
        guard width > 0, height > 0, !Task.isCancelled, ScanGeometry.fault(in: mesh) == nil else { return [] }
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for pixel in 0..<(width * height) {
            pixels[pixel * 4] = background.x
            pixels[pixel * 4 + 1] = background.y
            pixels[pixel * 4 + 2] = background.z
        }
        guard let bounds = mesh.bounds else { return pixels }
        let centre = (bounds.minimum + bounds.maximum) / 2
        let radius = max(simd_length(bounds.maximum - bounds.minimum) / 2, 1e-4)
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
            let colour = SIMD3<Float>(rgb) * shade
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
                    pixels[at] = UInt8(min(255, colour.x.rounded()))
                    pixels[at + 1] = UInt8(min(255, colour.y.rounded()))
                    pixels[at + 2] = UInt8(min(255, colour.z.rounded()))
                }
            }
        }
        return pixels
    }
}

/// A top-down map of what the scan has covered: one cell per 10 cm of floor plan, set where the mesh has a triangle.
struct CoverageMap: Equatable, Sendable {
    static let cellM: Float = 0.1
    static let maximumSide = 256

    var columns = 0
    var rows = 0
    /// World X and Z of the corner of cell (0, 0).
    var origin = SIMD2<Float>(0, 0)
    var covered: [Bool] = []

    var coveredCells: Int { covered.reduce(0) { $0 + ($1 ? 1 : 0) } }
    /// Floor-plan area the mesh covers, in square metres.
    var coveredAreaM2: Float { Float(coveredCells) * Self.cellM * Self.cellM }

    /// The cell a world point falls in, or nil outside the map.
    func cell(x: Float, z: Float) -> (column: Int, row: Int)? {
        let column = Int(((x - origin.x) / Self.cellM).rounded(.down)), row = Int(((z - origin.y) / Self.cellM).rounded(.down))
        return column >= 0 && row >= 0 && column < columns && row < rows ? (column, row) : nil
    }

    init() {}

    /// Built from triangle corners and centres, which is dense enough for scanner meshes whose triangles are under 10 cm,
    /// and from points along the edges of larger ones.
    init(positions: [SIMD3<Float>], indices: [UInt32]) {
        guard !positions.isEmpty, indices.count >= 3 else { return }
        var low = SIMD2<Float>(repeating: .infinity), high = -low
        for position in positions {
            low = simd_min(low, SIMD2(position.x, position.z))
            high = simd_max(high, SIMD2(position.x, position.z))
        }
        origin = low
        columns = min(Self.maximumSide, max(1, Int(((high.x - low.x) / Self.cellM).rounded(.up))))
        rows = min(Self.maximumSide, max(1, Int(((high.y - low.y) / Self.cellM).rounded(.up))))
        covered = [Bool](repeating: false, count: columns * rows)
        for triangle in 0..<(indices.count / 3) {
            let a = positions[Int(indices[triangle * 3])], b = positions[Int(indices[triangle * 3 + 1])], c = positions[Int(indices[triangle * 3 + 2])]
            let longest = max(simd_distance(a, b), simd_distance(b, c), simd_distance(a, c))
            let steps = min(32, max(1, Int((longest / (Self.cellM * 0.5)).rounded(.up))))
            for i in 0...steps {
                for j in 0...(steps - i) {
                    let u = Float(i) / Float(steps), v = Float(j) / Float(steps)
                    let p = a * (1 - u - v) + b * u + c * v
                    let column = min(columns - 1, max(0, Int(((p.x - low.x) / Self.cellM).rounded(.down))))
                    let row = min(rows - 1, max(0, Int(((p.z - low.y) / Self.cellM).rounded(.down))))
                    covered[row * columns + column] = true
                }
            }
        }
    }
}
