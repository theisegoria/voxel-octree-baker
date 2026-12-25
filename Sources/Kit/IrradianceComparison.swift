import Foundation
import simd

extension VoxelIrradiance {
    /// Both predictors use exactly the same traced receivers and lamp gains.
    /// Uncovered cells have no RGB measurement, even if the reference is black.
    public struct Comparison: Codable, Equatable, Sendable {
        public struct ErrorMetrics: Codable, Equatable, Sendable {
            public let relativeMSE: Double?
            public let rmsRGBDistance, peakRGBDistance: Double
        }

        public let referenceCRC32: UInt32
        public let rows, heldOut, matched, emptyCells, outsideField: Int
        public let field, voxel: ErrorMetrics
        public let meanCentreDistanceMetres: Double
        public let normalDisagreements: Int
    }

    /// Use all rows from neural-light sample, in original order. The raw
    /// sample format carries no scene ID. The caller must pair the same bake.
    public func comparing(to url: URL) throws -> Self {
        try Task.checkCancellation()
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 65_536 * (6 + 3 * field.layers) * 4
        var rows = Data()
        while let part = try file.read(upToCount: min(1 << 20, limit + 1 - rows.count)), !part.isEmpty {
            try Task.checkCancellation()
            rows.append(part)
            guard rows.count <= limit else { throw StudioError("Use at most 65,536 reference rows.") }
        }
        return try comparing(samples: rows)
    }

    func comparing(samples: Data) throws -> Self {
        // v3 trains on stationary geometry only, which changes both the row
        // ordering and the split. A full-scene sample cannot identify that set.
        guard field.version < 3 else {
            throw StudioError("Choose a static light field. Geometry states use a different set of receivers.")
        }
        let stride = (6 + 3 * field.layers) * 4
        let count = samples.count / stride
        let invalid = StudioError("Use the complete .f32 sample file from the same lighting project and layer count.")
        guard (4...65_536).contains(count), samples.count == count * stride else { throw invalid }
        var direct = Residual(), transferred = Residual()
        var matched = 0, missing = 0, outside = 0, disagreements = 0
        var energy = 0.0, distance = 0.0
        var logits = [Float](repeating: 0, count: 3 * field.layers)
        let gains = report.gains
        let side = Double(1 << tree.depth)
        let origin = SIMD3<Double>(field.origin) - SIMD3<Double>(tree.origin)
        let extent = Double(field.extent), cell = Double(tree.cell)
        try field.data.withUnsafeBytes { model in
            try bytes.withUnsafeBytes { (export: UnsafeRawBufferPointer) in
                try samples.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    for row in 0..<count {
                        if row.isMultiple(of: 256) { try Task.checkCancellation() }
                        let offset = row * stride
                        let p = raw.triplet(offset), n = raw.triplet(offset + 12)
                        // Allow a few ulps from barycentric interpolation at a cube face.
                        guard p.unitCubeWithRounding, abs(simd_length_squared(n) - 1) < 0.001 else { throw invalid }
                        var target = SIMD3<Double>.zero
                        for k in gains.indices {
                            let layer = raw.triplet(offset + 24 + k * 12)
                            guard layer.x >= 0, layer.y >= 0, layer.z >= 0,
                                  layer.x.isFinite, layer.y.isFinite, layer.z.isFinite else { throw invalid }
                            target += SIMD3<Double>(layer) * Double(gains[k])
                        }
                        // Match the training exclusion by original row ID, before checking coverage.
                        guard row % 7 == 3 else { continue }
                        // Keep the original receiver for inference and resolve
                        // half-open cell boundaries without a Float world point.
                        let q = (origin + SIMD3<Double>(p) * extent) / cell
                        guard q.x >= 0, q.y >= 0, q.z >= 0, q.x < side, q.y < side, q.z < side,
                              let a = tree.attribute(Grid.morton(Int(q.x), Int(q.y), Int(q.z))) else {
                            missing += 1
                            continue
                        }
                        let record = 64 + ((a - tree.attributeStart) / 8) * 16
                        guard export[record + 12] == 1 else { outside += 1; continue }
                        let surface = try VoxelLightField.decode(model, atUnitPosition: p, normal: n, gains: gains, logits: &logits)
                        direct.add(surface, target)
                        transferred.add(export.triplet(record), target)
                        energy += simd_length_squared(target)
                        distance += simd_length(q - floor(q) - SIMD3<Double>(repeating: 0.5)) * cell
                        let cellNormal = VoxelLightField.normal(tree.bytes[a + 4], tree.bytes[a + 5])
                        if simd_dot(n, cellNormal) < 0.95 { disagreements += 1 }
                        matched += 1
                    }
                }
            }
        }
        guard matched > 0 else {
            throw StudioError("No validation receivers matched lit cells. Check scene placement and the reference file.")
        }
        var result = self
        result.report.comparison = Comparison(
            referenceCRC32: EditLog.checksum(samples), rows: count, heldOut: matched + missing + outside,
            matched: matched, emptyCells: missing, outsideField: outside,
            field: direct.metrics(count: matched, energy: energy),
            voxel: transferred.metrics(count: matched, energy: energy),
            meanCentreDistanceMetres: distance / Double(matched), normalDisagreements: disagreements)
        return result
    }
}

private extension UnsafeRawBufferPointer {
    func triplet(_ offset: Int) -> V3 {
        // The file has packed 12-byte triples. SIMD3<Float> has 16-byte stride.
        V3(loadUnaligned(fromByteOffset: offset, as: Float.self),
           loadUnaligned(fromByteOffset: offset + 4, as: Float.self),
           loadUnaligned(fromByteOffset: offset + 8, as: Float.self))
    }
}

private extension SIMD3 where Scalar == Float {
    var unitCubeWithRounding: Bool {
        let bounds: ClosedRange<Float> = -0.000001...1.000001
        return bounds.contains(x) && bounds.contains(y) && bounds.contains(z)
    }
}

private struct Residual {
    var sum = 0.0, peak = 0.0
    mutating func add(_ prediction: V3, _ reference: SIMD3<Double>) {
        let square = simd_length_squared(SIMD3<Double>(prediction) - reference)
        sum += square
        peak = max(peak, square)
    }

    func metrics(count: Int, energy: Double) -> VoxelIrradiance.Comparison.ErrorMetrics {
        .init(relativeMSE: energy > 1e-12 ? sum / energy : nil,
              rmsRGBDistance: sqrt(sum / Double(count)), peakRGBDistance: sqrt(peak))
    }
}
