internal import CNeuralLight
import Darwin
import Foundation
import simd

/// Neural Light Studio field in world metres. Version 3 reads the base state.
public struct VoxelLightField: Sendable {
    let data: Data
    public let version, layers: Int
    public let origin: SIMD3<Float>
    public let extent: Float

    public init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url))
    }

    public init(data: Data) throws {
        let invalid = StudioError("Choose a valid Neural Light Studio field (.nlight).")
        guard data.count >= 64 else { throw invalid }
        // Snapshot before validation. Resampling must keep using the exact
        // header and weights even after the source file changes or closes.
        let aligned = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in Data(bytes) }
        let header: NLHeader = try aligned.withUnsafeBytes { raw in
            guard nl_validate(raw.baseAddress, raw.count) == 1 else { throw invalid }
            let h = raw.loadUnaligned(as: NLHeader.self)
            let offset = 64 + Int(h.grid_bytes)
            for i in 0..<Int(h.weight_count) {
                let value = raw.loadUnaligned(fromByteOffset: offset + 4 * i, as: Float.self)
                guard value.isFinite else { throw invalid }
            }
            return h
        }
        origin = SIMD3(header.origin.0,header.origin.1,header.origin.2)
        extent = header.extent
        version = Int(header.version)
        layers = Int(header.layers)
        self.data = aligned
    }

    static func decode(_ model: UnsafeRawBufferPointer, atUnitPosition position: V3, normal n: V3,
                       gains: [Float], logits: inout [Float]) throws -> V3 {
        let bad = StudioError("The field produced non-finite irradiance. Check the light weights and scene coordinates.")
        // Check logits before the non-negative clamp can hide NaNs.
        withUnsafeBytes(of: position) { xyz in
            withUnsafeBytes(of: n) { normal in
                nl_logits_unit(model.baseAddress, xyz.bindMemory(to: Float.self).baseAddress,
                               normal.bindMemory(to: Float.self).baseAddress, &logits)
            }
        }
        var rgb = V3.zero
        for layer in gains.indices {
            for channel in 0..<3 {
                let value = logits[3 * layer + channel]
                guard value.isFinite else { throw bad }
                let contribution = gains[layer] * max(0, expm1f(value))
                rgb[channel] += contribution
            }
        }
        guard rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite else { throw bad }
        return rgb
    }

    static func normal(_ u: UInt8, _ v: UInt8) -> V3 {
        var x = Float(u) / 127.5 - 1, y = Float(v) / 127.5 - 1
        let z = 1 - abs(x) - abs(y)
        if z < 0 {
            (x,y) = ((1 - abs(y)) * (x < 0 ? -1 : 1), (1 - abs(x)) * (y < 0 ? -1 : 1))
        }
        return simd_normalize(V3(x,y,z))
    }
}

/// The RGB buffer uses physical leaf indices from the paired version 1 tree.
/// Missing coverage has a separate flag so valid black samples stay usable.
public struct VoxelIrradiance: Sendable {
    public struct Report: Codable, Sendable, Equatable {
        public let format: String
        public let fieldVersion, leaves, sampled, outside: Int
        public let gains: [Float]
        public let meanRGB: [Double]
        public let peak: Float
        public let treeCRC32, fieldCRC32, samplesCRC32: UInt32
        public internal(set) var comparison: Comparison?
    }

    public internal(set) var report: Report
    let field: VoxelLightField
    let tree: Octree
    let bytes: Data

    public init(project: Project, field: VoxelLightField, gains: [Float]? = nil) throws {
        let gains = gains ?? Array(repeating: Float(1), count: field.layers)
        guard gains.count == field.layers, gains.allSatisfy({ (0...3).contains($0) }) else {
            throw StudioError("Supply one gain between 0 and 3 for every light layer.")
        }
        try Task.checkCancellation()
        let tree = try Engine.baked(project)
        // Bound the new 16-byte records independently of the partitioned bake.
        guard tree.leaves <= 16_777_216 else {
            throw StudioError("Lighting supports up to 16,777,216 cells. Increase the cell size or split the scene.")
        }
        var result = Data(count: 64 + 16 * tree.leaves)
        var count = 0, visited = 0, peak: Float = 0
        var total = SIMD3<Double>.zero
        var logits = [Float](repeating: 0, count: 3 * field.layers)
        // Subtract the stored origins before adding a sub-cell displacement.
        // A Float world position can round several cells away from the centre.
        let origin = SIMD3<Double>(tree.origin) - SIMD3<Double>(field.origin)
        let cell = Double(tree.cell), extent = Double(field.extent)
        try field.data.withUnsafeBytes { model in
            try result.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                try tree.visitLeaves { key, index in
                    if visited % 1024 == 0 { try Task.checkCancellation() }
                    visited += 1
                    let centre = SIMD3<Double>(Grid.position(key)) + SIMD3<Double>(repeating: 0.5)
                    let local = origin + centre * cell
                    // Keep closed field faces at the decoder's Float precision.
                    // Check the low face before narrowing a tiny negative to -0.
                    guard simd_reduce_min(local) >= 0 else { return }
                    let p = V3(local / extent)
                    guard simd_reduce_max(p) <= 1 else { return }
                    let a = tree.attributeStart + 8 * index
                    let n = VoxelLightField.normal(tree.bytes[a + 4], tree.bytes[a + 5])
                    let rgb = try VoxelLightField.decode(model, atUnitPosition: p, normal: n, gains: gains, logits: &logits)
                    let offset = 64 + index * 16
                    for channel in 0..<3 {
                        buffer.storeBytes(of: rgb[channel].bitPattern.littleEndian,
                                          toByteOffset: offset + 4 * channel, as: UInt32.self)
                    }
                    buffer.storeBytes(of: UInt32(1).littleEndian, toByteOffset: offset + 12, as: UInt32.self)
                    peak = max(peak,simd_reduce_max(rgb))
                    total += SIMD3<Double>(rgb)
                    count += 1
                }
            }
        }
        guard count > 0 else {
            throw StudioError("No occupied cell centres fall inside the light field. Check world placement and scale in metres.")
        }
        try Task.checkCancellation()
        let treeCRC = EditLog.checksum(tree.bytes)
        let fieldCRC = EditLog.checksum(field.data)
        let samplesCRC = EditLog.checksum(result.dropFirst(64))
        let words: [UInt32] = [0x494c5653, 1, 64, 16, UInt32(tree.leaves), UInt32(count),
                               UInt32(field.version), UInt32(field.layers), treeCRC, fieldCRC, samplesCRC, 0, 0, 0, 0]
        var header = Data()
        for word in words { withUnsafeBytes(of: word.littleEndian) { header.append(contentsOf: $0) } }
        let checksum = EditLog.checksum(header)
        withUnsafeBytes(of: checksum.littleEndian) { header.append(contentsOf: $0) }
        result.replaceSubrange(0..<64, with: header)
        self.field = field
        self.tree = tree
        self.bytes = result
        self.report = Report(format: "svo.irradiance.v1", fieldVersion: field.version, leaves: tree.leaves,
                             sampled: count, outside: tree.leaves - count, gains: gains,
                             meanRGB: [total.x,total.y,total.z].map { $0 / Double(count) },
                             peak: peak, treeCRC32: treeCRC, fieldCRC32: fieldCRC, samplesCRC32: samplesCRC)
    }

    /// Opaque RGBA8. A diagonal stripe identifies uncovered cells even without colour.
    /// Only the display applies a compressive curve. The export is linear Float32.
    public func preview(width: Int) throws -> Data {
        guard (1...1024).contains(width) else { throw StudioError("Choose a lighting preview up to 1,024 pixels wide.") }
        var rgba = Data()
        rgba.reserveCapacity(width * width * 4)
        try bytes.withUnsafeBytes { (samples: UnsafeRawBufferPointer) in
            try tree.traceImage(width: width, row: { try Task.checkCancellation() }) { x,y,hit in
                guard let hit else {
                    rgba.append(contentsOf: [22,29,40,255])
                    return
                }
                let i = 64 + (hit.offset - tree.attributeStart) / 8 * 16
                if samples[i+12] == 0 {
                    rgba.append(contentsOf: (x+y) % 10 < 5 ? [232,91,155,255] : [77,35,65,255])
                    return
                }
                for c in 0..<3 {
                    let v = samples.loadUnaligned(fromByteOffset: i + 4*c, as: Float.self)
                    let linear = v / (1+v)
                    let srgb = linear < 0.0031308 ? 12.92*linear : 1.055*pow(linear,1/2.4)-0.055
                    rgba.append(UInt8(clamping: Int((srgb * 255).rounded())))
                }
                rgba.append(255)
            }
        }
        return rgba
    }

    func reportData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(report)
    }

    /// Publish all three files together, keeping existing destinations intact.
    public func write(to url: URL) throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent().appendingPathComponent(".svolight-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        try tree.bytes.write(to: folder.appendingPathComponent("Scene.svo"), options: .withoutOverwriting)
        try bytes.write(to: folder.appendingPathComponent("Scene.svolight"), options: .withoutOverwriting)
        try reportData().write(to: folder.appendingPathComponent("Lighting.json"), options: .withoutOverwriting)
        try Task.checkCancellation()
        guard renamex_np(folder.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
            throw StudioError("Choose a new folder name for the lit octree.")
        }
    }

    static func command(_ args: [String]) throws -> String {
        guard args.count >= 6 else { throw StudioError(Engine.help) }
        let input = URL(fileURLWithPath: args[1])
        var options = [String:String](), json = false, i = 2
        while i < args.count {
            let key = args[i]
            i += 1
            if key == "--json" && !json { json = true; continue }
            guard ["--field","--gains","--reference","--out"].contains(key), options[key] == nil,
                  i < args.count, !args[i].isEmpty, !args[i].hasPrefix("--") else {
                throw StudioError(Engine.help)
            }
            options[key] = args[i]
            i += 1
        }
        guard let source = options["--field"], let output = options["--out"] else { throw StudioError(Engine.help) }
        let field = try VoxelLightField(contentsOf: URL(fileURLWithPath: source))
        let gains = try options["--gains"].map { list in
            try list.split(separator: ",", omittingEmptySubsequences: false).map { part in
                guard let value = Float(part) else { throw StudioError("Use comma-separated numeric light gains.") }
                return value
            }
        }
        let data = try Data(contentsOf: input)
        var project = Project()
        switch input.pathExtension.lowercased() {
        case Studio.projectExtension: project = try Project.read(data)
        case "svo": project.input = data; project.inputName = input.lastPathComponent
        default: throw StudioError(Engine.help)
        }
        var result = try Self(project: project, field: field, gains: gains)
        if let path = options["--reference"] {
            result = try result.comparing(to: URL(fileURLWithPath: path))
        }
        try result.write(to: URL(fileURLWithPath: output))
        if json { return String(decoding: try result.reportData(), as: UTF8.self) }
        if let check = result.report.comparison {
            return "Matched \(check.matched) of \(check.heldOut) held-out receivers. See Lighting.json for field and voxel errors."
        }
        return "Sampled \(result.report.sampled) of \(result.report.leaves) cells. \(result.report.outside) outside the field."
    }
}
