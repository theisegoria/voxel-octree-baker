import Foundation
import simd

/// Varying attributes are expanded in triangle order once per primitive. An
/// indexed vertex can then have a different UV or colour on either side of a
/// seam. Every face shares the immutable arrays, even in partitioned bakes.
final class MeshPaint: Sendable {
    struct Map: Sendable {
        let texture: MeshTexture
        let uv: [SIMD2<Float>]

        func value(_ offset: Int, _ w: SIMD3<Double>, sRGB: Bool) -> V3 {
            // Compute in Double so even large finite repeating coordinates
            // cannot overflow while being blended.
            let a = SIMD2<Double>(uv[offset])
            let b = SIMD2<Double>(uv[offset + 1])
            let c = SIMD2<Double>(uv[offset + 2])
            let point = a + (b - a) * w.y + (c - a) * w.z
            return texture.value(point, sRGB:sRGB)
        }
    }

    let base: V3
    let colors: [V3]
    let albedo, finish: Map?
    let roughness, metalness: Double

    init(base: V3, colors: [V3], albedo: Map?, finish: Map?, roughness: Double, metalness: Double) {
        self.base = base
        self.colors = colors
        self.albedo = albedo
        self.finish = finish
        self.roughness = roughness
        self.metalness = metalness
    }

    func sample(_ offset: Int, weights w: SIMD3<Double>, normal: V3) -> Surface {
        var linear = base
        if !colors.isEmpty {
            let a = colors[offset], b = colors[offset + 1], c = colors[offset + 2]
            linear *= a + (b - a) * Float(w.y) + (c - a) * Float(w.z)
        }
        if let albedo { linear *= albedo.value(offset, w, sRGB:true) }
        // The constant factor path and the scan palette use this same
        // display encoding. Transfer only after combining all linear inputs.
        func display(_ v: Float) -> Float { pow(min(1, max(0, v)), 1 / 2.2) }
        let color = V3(display(linear.x), display(linear.y), display(linear.z))
        let factors = finish?.value(offset, w, sRGB:false) ?? V3(repeating:1)
        func byte(_ v: Double) -> UInt8 { UInt8((min(1, max(0, v)) * 255).rounded()) }
        return Surface(color:color, normal:normal,
                       roughness:byte(roughness * Double(factors.y)),
                       metalness:byte(metalness * Double(factors.z)))
    }
}

/// Coverage is conservative. A hit's centre can project outside the source
/// triangle, so use its closest point instead of extrapolating across a seam.
/// Both coverage engines evaluate this in the serialized grid's coordinates.
struct CellPaint {
    typealias D = SIMD3<Double>
    let material: Triangle.Material
    let a, ab, ac, reciprocalNormal: D

    init?(_ material: Triangle.Material, footprint f: GridFrame.Footprint) {
        guard case .varying = material else { return nil }
        self.material = material
        a = f.a
        ab = f.b - f.a
        ac = f.c - f.a
        reciprocalNormal = f.normal / simd_length_squared(f.normal)
    }

    func weights(at centre: D) -> D {
        let p = centre - a
        let v = simd_dot(simd_cross(p, ac), reciprocalNormal)
        let w = simd_dot(simd_cross(ab, p), reciprocalNormal)
        if v >= 0, w >= 0, v + w <= 1 { return D(1 - v - w, v, w) }

        func nearest(_ q: D, _ edge: D) -> (t: Double, distance: Double) {
            let t = min(1, max(0, simd_dot(q, edge) / simd_length_squared(edge)))
            return (t, simd_length_squared(q - t * edge))
        }
        let b = nearest(p, ab), c = nearest(p, ac), d = nearest(p - ab, ac - ab)
        if b.distance <= c.distance && b.distance <= d.distance { return D(1-b.t, b.t, 0) }
        if c.distance <= d.distance { return D(1-c.t, 0, c.t) }
        return D(0, 1-d.t, d.t)
    }

    func sample(_ x: Int, _ y: Int, _ z: Int, normal: V3) -> Surface {
        let centre = D(Double(x)+0.5, Double(y)+0.5, Double(z)+0.5)
        return material.surface(normal:normal, weights:weights(at:centre))
    }
}
