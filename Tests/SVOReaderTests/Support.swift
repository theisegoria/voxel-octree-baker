import CryptoKit
import Foundation
import SVORuntimeBridge
import simd
@testable import SVOReader

enum Fixture {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../iOS/Fixtures").standardizedFileURL
    /// The aqueduct demo at 5 cm, version 1, depth 5.
    static var aqueduct: URL { folder.appendingPathComponent("Aqueduct.svo") }
    /// The solid cube at 5 cm as a version 2 stream, generation 1 and, after a box cut, generation 2.
    static var cubeFirst: URL { folder.appendingPathComponent("CubeLive.gen1.svo") }
    static var cubeSecond: URL { folder.appendingPathComponent("CubeLive.gen2.svo") }
    /// The cube's surface at 1.25 cm, a depth 7 version 2 stream of 2,403 chunks.
    static var shell: URL { folder.appendingPathComponent("CubeShell.svo") }
    static func data(_ url: URL) throws -> Data { try Data(contentsOf: url) }
}

func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

/// SplitMix64, so every run casts the same rays.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
    mutating func unit() -> Float { Float(next() >> 40) / Float(1 << 24) }
    mutating func direction() -> SIMD3<Float> {
        while true {
            let v = SIMD3(unit(), unit(), unit()) * 2 - 1
            let length = simd_length(v)
            if length > 0.05, length <= 1 { return v / length }
        }
    }
}

/// Rays that start outside or inside the root cube and point roughly at it.
func rays(_ count: Int, side: Int, seed: UInt64) -> [(origin: SIMD3<Float>, direction: SIMD3<Float>)] {
    var random = Seeded(state: seed)
    let extent = Float(side)
    return (0..<count).map { index in
        let centre = SIMD3<Float>(repeating: extent / 2)
        if index % 4 == 0 {
            return (SIMD3(random.unit(), random.unit(), random.unit()) * extent, random.direction())
        }
        let origin = centre + random.direction() * extent * (1 + random.unit())
        let aim = SIMD3(random.unit(), random.unit(), random.unit()) * extent
        return (origin, simd_normalize(aim - origin))
    }
}

/// Builds canonical SVOB version 1 bytes from a set of cells, in the layout the baker writes.
enum Synthetic {
    static func key(_ p: SIMD3<Int32>, depth: Int) -> Int {
        var key = 0
        for k in stride(from: depth - 1, through: 0, by: -1) {
            let shift = Int32(k)
            key = key << 3 | Int((p.x >> shift) & 1) | Int((p.y >> shift) & 1) << 1 | Int((p.z >> shift) & 1) << 2
        }
        return key
    }

    static func encode(_ cells: [SIMD3<Int32>: [UInt8]], depth: Int, cell: Float = 0.25, origin: SIMD3<Float> = SIMD3(-1, 0, 2)) -> Data {
        var byKey = [Int: [UInt8]]()
        for (position, bytes) in cells { byKey[key(position, depth: depth)] = bytes }
        let keys = byKey.keys.sorted()
        var nodes = [UInt8](), attributes = [UInt8](), directory = [UInt8]()
        struct Work { let prefix: Int, level: Int, range: Range<Int>, index: Int }
        var deferred = [Work]()
        func u32(_ bytes: inout [UInt8], _ value: Int) { for b in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: value >> (b * 8))) } }
        func allocate() -> Int {
            nodes += [UInt8](repeating: 0, count: 8)
            return nodes.count / 8 - 1
        }
        func populate(_ item: Work, top: Bool) {
            if top && item.level == 5 && depth > 6 {
                deferred.append(item)
                return
            }
            let leaf = item.level == depth - 1
            let start = (leaf ? attributes.count : nodes.count) / 8
            let shift = (depth - item.level - 1) * 3
            var cursor = item.range.lowerBound
            var mask: UInt8 = 0
            var children = [Work]()
            while cursor < item.range.upperBound {
                let first = cursor, prefix = keys[cursor] >> shift
                mask |= 1 << UInt8(prefix & 7)
                repeat { cursor += 1 } while cursor < item.range.upperBound && keys[cursor] >> shift == prefix
                if leaf {
                    attributes += byKey[keys[first]] ?? [UInt8](repeating: 0, count: 8)
                } else {
                    children.append(Work(prefix: prefix, level: item.level + 1, range: first..<cursor, index: allocate()))
                }
            }
            let at = item.index * 8
            nodes[at] = mask
            nodes[at + 1] = leaf ? mask : 0
            for b in 0..<4 { nodes[at + 4 + b] = UInt8(truncatingIfNeeded: start >> (b * 8)) }
            for child in children { populate(child, top: top) }
        }
        func record(_ prefix: Int, _ level: Int, _ nodeStart: Int, _ leafStart: Int) {
            for value in [prefix, level, nodeStart, nodes.count / 8 - nodeStart, leafStart, attributes.count / 8 - leafStart] { u32(&directory, value) }
        }
        populate(Work(prefix: 0, level: 0, range: keys.indices, index: allocate()), top: true)
        record(0, 0, 0, 0)
        for item in deferred {
            let start = nodes.count / 8, first = attributes.count / 8
            populate(item, top: false)
            record(item.prefix, item.level, start, first)
        }
        var bytes = Array("SVOB".utf8)
        for value in [1, 128, depth, nodes.count / 8, keys.count, directory.count / 24] { u32(&bytes, value) }
        for value in [cell, origin.x, origin.y, origin.z] { u32(&bytes, Int(value.bitPattern)) }
        for value in [128, 128 + nodes.count, 128 + nodes.count + attributes.count, 12] { u32(&bytes, value) }
        bytes += [UInt8](repeating: 0, count: 128 - bytes.count)
        return Data(bytes + nodes + attributes + directory)
    }

    /// A seeded cloud of cells with distinct attribute bytes.
    static func cloud(depth: Int, count: Int, seed: UInt64) -> [SIMD3<Int32>: [UInt8]] {
        var random = Seeded(state: seed)
        let side = UInt64(1) << UInt64(depth)
        var cells = [SIMD3<Int32>: [UInt8]]()
        while cells.count < count {
            let p = SIMD3(Int32(random.next() % side), Int32(random.next() % side), Int32(random.next() % side))
            cells[p] = (0..<8).map { _ in UInt8(truncatingIfNeeded: random.next()) }
        }
        return cells
    }
}

extension Data {
    func word(_ at: Int) -> Int { Int(self[startIndex + at]) | Int(self[startIndex + at + 1]) << 8 | Int(self[startIndex + at + 2]) << 16 | Int(self[startIndex + at + 3]) << 24 }
    mutating func setWord(_ at: Int, _ value: Int) { for b in 0..<4 { self[startIndex + at + b] = UInt8(truncatingIfNeeded: value >> (b * 8)) } }
    func crc(_ range: Range<Int>) -> Int {
        let slice = [UInt8](self[(startIndex + range.lowerBound)..<(startIndex + range.upperBound)])
        return Int(svo_bridge_crc32(slice, slice.count))
    }
    /// Recomputes both header checksums of a version 2 stream after a deliberate edit of its directory.
    mutating func resealStream() {
        let first = word(52)
        setWord(148, crc(160..<first))
        setWord(156, crc(0..<156))
    }
}
