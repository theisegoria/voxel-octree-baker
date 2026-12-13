import Foundation
import simd

/// Oklab, the space the palette is clustered and its error measured in.
public enum Oklab {
    static func linear(_ byte: UInt8) -> Double {
        let c = Double(byte) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    static func encoded(_ value: Double) -> UInt8 {
        let c = min(max(value, 0), 1)
        let s = c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
        return UInt8(min(max((s * 255).rounded(), 0), 255))
    }

    public static func from(_ srgb: SIMD3<UInt8>) -> SIMD3<Double> {
        let r = linear(srgb.x), g = linear(srgb.y), b = linear(srgb.z)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return SIMD3(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                     1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                     0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    public static func srgb(_ lab: SIMD3<Double>) -> SIMD3<UInt8> {
        let l = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z
        let m = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z
        let s = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z
        let l3 = l * l * l, m3 = m * m * m, s3 = s * s * s
        return SIMD3(encoded(4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3),
                     encoded(-1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3),
                     encoded(-0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3))
    }
}

/// Section 4.2 step 4: at most `limit` colours for a list of triangle colours.
public struct ScanPalette: Sendable, Equatable {
    /// sRGB bytes of each entry. Every entry is used by at least one triangle.
    public var colours: [SIMD3<UInt8>]
    /// Palette index of each input colour.
    public var assignment: [Int]
    /// Oklab distance between a triangle's colour and its entry, over all triangles.
    public var errorMean: Double
    public var error95: Double

    public static let defaultLimit = 256
    public static let iterations = 8

    /// A deterministic k-means in Oklab, seeded from a median cut, with a fixed iteration count.
    /// When the input holds no more distinct colours than the limit, the palette is those colours and the error is zero.
    public static func quantize(_ colours: [SIMD3<UInt8>], limit: Int = defaultLimit) -> ScanPalette {
        let limit = min(max(limit, 1), 256)
        func key(_ c: SIMD3<UInt8>) -> UInt32 { UInt32(c.x) << 16 | UInt32(c.y) << 8 | UInt32(c.z) }
        func colour(_ key: UInt32) -> SIMD3<UInt8> { SIMD3(UInt8(key >> 16), UInt8((key >> 8) & 255), UInt8(key & 255)) }
        var counts = [UInt32: Int]()
        for c in colours { counts[key(c), default: 0] += 1 }
        let distinct = counts.keys.sorted()
        guard !distinct.isEmpty else { return ScanPalette(colours: [], assignment: [], errorMean: 0, error95: 0) }
        var entry = [UInt32: Int]()
        if distinct.count <= limit {
            for (index, key) in distinct.enumerated() { entry[key] = index }
            return ScanPalette(colours: distinct.map(colour), assignment: colours.map { entry[key($0)] ?? 0 }, errorMean: 0, error95: 0)
        }

        // Cluster weighted points. Above 32,768 distinct colours, cluster 5-bit bins of them instead.
        struct Point { var lab: SIMD3<Double>; var weight: Double }
        var points = [Point]()
        if distinct.count <= 32_768 {
            points = distinct.map { Point(lab: Oklab.from(colour($0)), weight: Double(counts[$0] ?? 0)) }
        } else {
            var bins = [UInt32: Point]()
            for k in distinct {
                let bin = (k >> 19 & 31) << 10 | (k >> 11 & 31) << 5 | (k >> 3 & 31)
                let weight = Double(counts[k] ?? 0)
                var point = bins[bin] ?? Point(lab: .zero, weight: 0)
                point.lab += Oklab.from(colour(k)) * weight
                point.weight += weight
                bins[bin] = point
            }
            points = bins.keys.sorted().map { Point(lab: bins[$0]!.lab / bins[$0]!.weight, weight: bins[$0]!.weight) }
        }

        // Median cut: split the box with the widest axis at its weighted median until there are `limit` boxes.
        var boxes = [Array(points.indices)]
        while boxes.count < limit {
            var best = -1, bestAxis = 0, bestRange = 0.0
            for (index, box) in boxes.enumerated() where box.count > 1 {
                var low = SIMD3<Double>(repeating: .infinity), high = -low
                for p in box { low = simd_min(low, points[p].lab); high = simd_max(high, points[p].lab) }
                let range = high - low
                for axis in 0..<3 where range[axis] > bestRange { best = index; bestAxis = axis; bestRange = range[axis] }
            }
            guard best >= 0 else { break }
            let sorted = boxes[best].sorted { points[$0].lab[bestAxis] != points[$1].lab[bestAxis] ? points[$0].lab[bestAxis] < points[$1].lab[bestAxis] : $0 < $1 }
            let total = sorted.reduce(0.0) { $0 + points[$1].weight }
            var running = 0.0, cut = 1
            for (position, p) in sorted.enumerated() {
                running += points[p].weight
                if running >= total / 2 { cut = min(max(position + 1, 1), sorted.count - 1); break }
            }
            boxes[best] = Array(sorted[..<cut])
            boxes.append(Array(sorted[cut...]))
        }
        var centres = boxes.map { box -> SIMD3<Double> in
            let weight = box.reduce(0.0) { $0 + points[$1].weight }
            return box.reduce(SIMD3<Double>.zero) { $0 + points[$1].lab * points[$1].weight } / weight
        }
        func nearest(_ lab: SIMD3<Double>) -> Int {
            var best = 0, distance = Double.infinity
            for (index, centre) in centres.enumerated() {
                let d = simd_length_squared(lab - centre)
                if d < distance { best = index; distance = d }
            }
            return best
        }
        for _ in 0..<iterations {
            var sums = [SIMD3<Double>](repeating: .zero, count: centres.count), weights = [Double](repeating: 0, count: centres.count)
            for point in points {
                let index = nearest(point.lab)
                sums[index] += point.lab * point.weight
                weights[index] += point.weight
            }
            for index in centres.indices where weights[index] > 0 { centres[index] = sums[index] / weights[index] }
        }

        // Final entries are sRGB bytes. Assign every distinct colour, drop entries nothing uses, and measure the error.
        let bytes = centres.map(Oklab.srgb)
        centres = bytes.map(Oklab.from)
        var used = [Int](repeating: -1, count: centres.count)
        var kept = [SIMD3<UInt8>](), errors = [(distance: Double, count: Int)]()
        for k in distinct {
            let lab = Oklab.from(colour(k))
            let index = nearest(lab)
            if used[index] < 0 {
                used[index] = kept.count
                kept.append(bytes[index])
            }
            entry[k] = used[index]
            errors.append((simd_length(lab - centres[index]), counts[k] ?? 0))
        }
        let total = Double(colours.count)
        let mean = errors.reduce(0.0) { $0 + $1.distance * Double($1.count) } / total
        errors.sort { $0.distance < $1.distance }
        var running = 0.0, p95 = errors.last?.distance ?? 0
        for error in errors {
            running += Double(error.count)
            if running >= total * 0.95 { p95 = error.distance; break }
        }
        return ScanPalette(colours: kept, assignment: colours.map { entry[key($0)] ?? 0 }, errorMean: mean, error95: p95)
    }
}
