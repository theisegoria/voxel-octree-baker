import Foundation
import simd

/// One camera keyframe as plain values: where the camera was, its colour image and its depth map.
///
/// The camera looks along −Z with +Y up, as ARKit's `ARCamera.transform` does. Images have their origin at the top left.
/// Intrinsics are `(fx, fy, cx, cy)` in pixels of the image they describe.
public struct ScanView: Sendable, Equatable {
    public var worldFromCamera: simd_float4x4
    public var colourIntrinsics: SIMD4<Float>
    public var colourWidth: Int
    public var colourHeight: Int
    /// sRGB, three bytes per pixel, rows top to bottom.
    public var rgb: [UInt8]
    public var depthIntrinsics: SIMD4<Float>
    public var depthWidth: Int
    public var depthHeight: Int
    /// Distance along the camera axis in metres. Zero or less means no measurement.
    public var depthM: [Float]

    public init(worldFromCamera: simd_float4x4, colourIntrinsics: SIMD4<Float>, colourWidth: Int, colourHeight: Int, rgb: [UInt8],
                depthIntrinsics: SIMD4<Float>, depthWidth: Int, depthHeight: Int, depthM: [Float]) {
        self.worldFromCamera = worldFromCamera
        self.colourIntrinsics = colourIntrinsics
        self.colourWidth = colourWidth
        self.colourHeight = colourHeight
        self.rgb = rgb
        self.depthIntrinsics = depthIntrinsics
        self.depthWidth = depthWidth
        self.depthHeight = depthHeight
        self.depthM = depthM
    }

    var isConsistent: Bool {
        colourWidth > 0 && colourHeight > 0 && rgb.count == colourWidth * colourHeight * 3
            && depthWidth > 1 && depthHeight > 1 && depthM.count == depthWidth * depthHeight
    }
}

/// Section 4.2 step 3: one colour per triangle from the keyframes that see it best.
public enum TriangleColour {
    public struct Result: Sendable, Equatable {
        public var colours: [SIMD3<UInt8>]
        /// Triangles no keyframe saw. They take the fallback colour.
        public var unseen: Int
    }

    public static let depthToleranceM: Float = 0.03
    public static let viewsPerTriangle = 3
    public static let fallback = SIMD3<UInt8>(128, 128, 128)

    /// For each triangle: up to three keyframes that see its centroid within the depth tolerance, most frontal and
    /// closest first; the camera image sampled over the triangle's projected footprint; the median per channel.
    public static func sample(_ mesh: ScanMesh, views: [ScanView]) -> Result {
        let views = views.filter(\.isConsistent)
        struct Camera {
            let cameraFromWorld: simd_float4x4
            let position: SIMD3<Float>
        }
        let cameras = views.map { Camera(cameraFromWorld: $0.worldFromCamera.inverse, position: SIMD3($0.worldFromCamera.columns.3.x, $0.worldFromCamera.columns.3.y, $0.worldFromCamera.columns.3.z)) }
        /// Pixel position under the given intrinsics and distance along the camera axis.
        func project(_ world: SIMD3<Float>, _ camera: Camera, _ k: SIMD4<Float>) -> (pixel: SIMD2<Float>, depth: Float)? {
            let p = camera.cameraFromWorld * SIMD4(world, 1)
            let depth = -p.z
            guard depth > 0.05 else { return nil }
            return (SIMD2(k.x * p.x / depth + k.z, k.w - k.y * p.y / depth), depth)
        }
        func depth(_ view: ScanView, at pixel: SIMD2<Float>) -> Float? {
            let x = pixel.x - 0.5, y = pixel.y - 0.5
            guard x >= 0, y >= 0, x <= Float(view.depthWidth - 1), y <= Float(view.depthHeight - 1) else { return nil }
            let x0 = min(Int(x), view.depthWidth - 2), y0 = min(Int(y), view.depthHeight - 2)
            let fx = x - Float(x0), fy = y - Float(y0)
            let a = view.depthM[y0 * view.depthWidth + x0], b = view.depthM[y0 * view.depthWidth + x0 + 1]
            let c = view.depthM[(y0 + 1) * view.depthWidth + x0], d = view.depthM[(y0 + 1) * view.depthWidth + x0 + 1]
            guard a > 0, b > 0, c > 0, d > 0 else { return nil }
            return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
        }

        var result = Result(colours: [], unseen: 0)
        result.colours.reserveCapacity(mesh.triangleCount)
        var samples: [[UInt8]] = [[], [], []]
        for triangle in 0..<mesh.triangleCount {
            let corners = mesh.corners(triangle)
            let centroid = (corners.0 + corners.1 + corners.2) / 3, normal = mesh.normal(triangle)
            var best = [(score: Float, view: Int)]()
            for (index, view) in views.enumerated() {
                let toCamera = cameras[index].position - centroid
                let distance = simd_length(toCamera)
                guard distance > 0.05 else { continue }
                let facing = abs(simd_dot(normal, toCamera / distance))
                guard facing > 0.15, let seen = project(centroid, cameras[index], view.depthIntrinsics),
                      let measured = depth(view, at: seen.pixel), abs(measured - seen.depth) <= depthToleranceM,
                      let inImage = project(centroid, cameras[index], view.colourIntrinsics),
                      inImage.pixel.x >= 0, inImage.pixel.y >= 0, inImage.pixel.x < Float(view.colourWidth), inImage.pixel.y < Float(view.colourHeight)
                else { continue }
                best.append((facing / (1 + distance), index))
            }
            best.sort { $0.score != $1.score ? $0.score > $1.score : $0.view < $1.view }
            for channel in 0..<3 { samples[channel].removeAll(keepingCapacity: true) }
            for choice in best.prefix(viewsPerTriangle) {
                let view = views[choice.view], camera = cameras[choice.view]
                guard let a = project(corners.0, camera, view.colourIntrinsics), let b = project(corners.1, camera, view.colourIntrinsics),
                      let c = project(corners.2, camera, view.colourIntrinsics) else { continue }
                func take(_ x: Int, _ y: Int) {
                    guard x >= 0, y >= 0, x < view.colourWidth, y < view.colourHeight else { return }
                    let at = (y * view.colourWidth + x) * 3
                    for channel in 0..<3 { samples[channel].append(view.rgb[at + channel]) }
                }
                let before = samples[0].count
                let low = simd_min(a.pixel, simd_min(b.pixel, c.pixel)), high = simd_max(a.pixel, simd_max(b.pixel, c.pixel))
                let x0 = max(Int(low.x.rounded(.down)), 0), x1 = min(Int(high.x.rounded(.up)), view.colourWidth - 1)
                let y0 = max(Int(low.y.rounded(.down)), 0), y1 = min(Int(high.y.rounded(.up)), view.colourHeight - 1)
                let area = (b.pixel.x - a.pixel.x) * (c.pixel.y - a.pixel.y) - (b.pixel.y - a.pixel.y) * (c.pixel.x - a.pixel.x)
                if abs(area) > 1e-6, x1 >= x0, y1 >= y0 {
                    // Pixel centres well inside the projected triangle, thinned to at most about 256 per view.
                    let step = max(1, Int((Float((x1 - x0 + 1) * (y1 - y0 + 1)) / 256).squareRoot().rounded(.up)))
                    for y in stride(from: y0, through: y1, by: step) {
                        for x in stride(from: x0, through: x1, by: step) {
                            let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                            let w0 = ((b.pixel.x - p.x) * (c.pixel.y - p.y) - (b.pixel.y - p.y) * (c.pixel.x - p.x)) / area
                            let w1 = ((c.pixel.x - p.x) * (a.pixel.y - p.y) - (c.pixel.y - p.y) * (a.pixel.x - p.x)) / area
                            let w2 = 1 - w0 - w1
                            if w0 >= 0.12, w1 >= 0.12, w2 >= 0.12 { take(x, y) }
                        }
                    }
                }
                if samples[0].count == before, let centre = project(centroid, camera, view.colourIntrinsics) {
                    take(Int(centre.pixel.x), Int(centre.pixel.y))
                }
            }
            if samples[0].isEmpty {
                result.unseen += 1
                result.colours.append(fallback)
            } else {
                var colour = SIMD3<UInt8>.zero
                for channel in 0..<3 {
                    samples[channel].sort()
                    colour[channel] = samples[channel][samples[channel].count / 2]
                }
                result.colours.append(colour)
            }
        }
        return result
    }
}
