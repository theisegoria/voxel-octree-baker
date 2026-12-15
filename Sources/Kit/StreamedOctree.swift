import Foundation
import SVOReader

/// SVOB version 2, the optional streaming layout.
///
/// The tree is the version 1 tree. Each chunk is stored as one independent byte
/// range with chunk-relative child indices, a version and a CRC-32, behind a
/// directory at the front of the file. A republished scene keeps the bytes and
/// the version of every chunk that did not change, and keeps an explicitly
/// empty entry for a block that lost all of its cells.
struct StreamedOctree: Sendable {
    typealias Entry = OctreeStreamInfo.Entry
    static let headerLength = 160, entryLength = 32, materialLimit = 65_535

    let depth: Int
    let generation: Int
    let solid: Bool
    /// Nominal interior attribute record of each closed source shell, in shell order.
    let materials: [[UInt8]]
    let entries: [Entry]
    let bytes: Data
    /// Canonical version 1 bytes of the same tree.
    let flattened: Data

    static func isStreamed(_ data: Data) -> Bool {
        data.count >= 8 && data.starts(with: "SVOB".utf8) && Array(data.prefix(8).suffix(4)) == [2,0,0,0]
    }

    private static func word(_ bytes: [UInt8], _ at: Int) -> Int {
        Int(bytes[at]) | Int(bytes[at+1]) << 8 | Int(bytes[at+2]) << 16 | Int(bytes[at+3]) << 24
    }
    private static func put(_ bytes: inout [UInt8], _ at: Int, _ value: Int) {
        for b in 0..<4 { bytes[at+b] = UInt8(truncatingIfNeeded: value >> (b * 8)) }
    }
    private static func words(_ values: [Int]) -> [UInt8] {
        values.flatMap { value in (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
    }
    private static func crc(_ bytes: some Sequence<UInt8>) -> UInt32 { EditLog.checksum(Data(bytes)) }

    /// Visit the level-five nodes of a resident chunk with their Morton prefixes.
    private static func links(_ root: [UInt8], nodes: Int, _ body: (_ at: Int, _ prefix: Int) throws -> Void) throws {
        let invalid = StudioError("Invalid or unsupported SVOB file.")
        func walk(_ node: Int, _ level: Int, _ prefix: Int) throws {
            guard node < nodes else { throw invalid }
            let at = node * 8
            if level == 5 { return try body(at, prefix) }
            var child = word(root, at + 4)
            for octant in 0..<8 where root[at] & (1 << octant) != 0 {
                try walk(child, level + 1, prefix << 3 | octant)
                child += 1
            }
        }
        try walk(0, 0, 0)
    }

    /// Chunk payloads of a validated version 1 tree, keyed by prefix. The resident chunk uses -1.
    private static func payloads(_ tree: Octree) throws -> [(prefix: Int, nodes: Int, leaves: Int, bytes: [UInt8])] {
        let v1 = [UInt8](tree.bytes)
        let directory = 128 + (tree.nodes + tree.leaves) * 8, attributes = 128 + tree.nodes * 8
        var result = [(prefix: Int, nodes: Int, leaves: Int, bytes: [UInt8])]()
        for index in 0..<tree.chunks {
            let at = directory + index * 24
            let firstNode = word(v1, at + 8), nodes = word(v1, at + 12)
            let firstLeaf = word(v1, at + 16), leaves = word(v1, at + 20)
            var chunk = Array(v1[(128 + firstNode * 8)..<(128 + (firstNode + nodes) * 8)])
            if index == 0 {
                if tree.depth > 6 { try links(chunk, nodes: nodes) { at, _ in put(&chunk, at + 4, 0) } }
            } else {
                for at in stride(from: 0, to: chunk.count, by: 8) {
                    put(&chunk, at + 4, word(chunk, at + 4) - (chunk[at + 1] == 0 ? firstNode : firstLeaf))
                }
            }
            chunk += v1[(attributes + firstLeaf * 8)..<(attributes + (firstLeaf + leaves) * 8)]
            result.append((index == 0 ? -1 : word(v1, at), nodes, leaves, chunk))
        }
        return result
    }

    /// Encode `tree`. With `previous`, unchanged chunks keep their version and
    /// the generation advances only when something differs.
    static func encode(_ tree: Octree, solid: Bool, materials: [[UInt8]], previous: StreamedOctree? = nil) throws -> Data {
        guard materials.count <= materialLimit, materials.allSatisfy({ $0.count == 8 }) else {
            throw StudioError("Over 65,535 closed shells. Merge shells or stream without solid interiors.")
        }
        let v1 = [UInt8](tree.bytes.prefix(128))
        var old = [Int: (Entry, [UInt8])]()
        if let previous {
            guard previous.sharesGrid(with: tree) else {
                throw StudioError("The grid changed since the previous stream. Start a new stream without --previous.")
            }
            let all = [UInt8](previous.bytes)
            for entry in previous.entries {
                old[entry.level == 0 ? -1 : entry.prefix] = (entry, Array(all[entry.offset..<(entry.offset + entry.byteCount)]))
            }
        }
        let fresh = try payloads(tree)
        var changed = previous.map { $0.solid != solid || $0.materials != materials } ?? true
        var plan = [(prefix: Int, nodes: Int, leaves: Int, bytes: [UInt8], kept: Int?)]()
        var next = fresh.makeIterator(), pending = next.next()
        let retired = old.keys.sorted()
        var cursor = retired.startIndex
        // Merge the new live chunks with the previous entries in prefix order.
        while pending != nil || cursor < retired.endIndex {
            if let chunk = pending, cursor == retired.endIndex || chunk.prefix <= retired[cursor] {
                var kept: Int?
                if let before = old[chunk.prefix], !before.0.isEmpty, before.1 == chunk.bytes { kept = before.0.version }
                if cursor < retired.endIndex, retired[cursor] == chunk.prefix { cursor += 1 }
                if kept == nil { changed = true }
                plan.append((chunk.prefix, chunk.nodes, chunk.leaves, chunk.bytes, kept))
                pending = next.next()
            } else {
                // A block of the previous stream with no cells now. Keep an older empty entry as it is.
                if let before = old[retired[cursor]]?.0 {
                    if !before.isEmpty { changed = true }
                    plan.append((before.prefix, 0, 0, [], before.isEmpty ? before.version : nil))
                }
                cursor += 1
            }
        }
        if let previous, !changed { return previous.bytes }
        let generation = (previous?.generation ?? 0) + 1
        let table = headerLength + plan.count * entryLength
        var offset = table + materials.count * 8
        var directory = [UInt8](), payload = [UInt8](), nodes = 0, leaves = 0, live = 0
        for item in plan {
            let empty = item.nodes == 0
            directory += words([max(0, item.prefix), item.prefix < 0 ? 0 : 5, item.kept ?? generation, empty ? 0 : offset,
                                item.nodes, item.leaves, empty ? 0 : Int(crc(item.bytes)), 0])
            payload += item.bytes
            offset += item.bytes.count
            nodes += item.nodes
            leaves += item.leaves
            live += empty ? 0 : 1
        }
        guard offset <= Int(UInt32.max) else { throw StudioError("The stream exceeds the 4 GiB limit of SVOB version 2.") }
        let middle = directory + materials.flatMap { $0 }
        var header = Array("SVOB".utf8) + words([2, headerLength, tree.depth, nodes, leaves, plan.count])
        header += v1[28..<44]
        header += words([headerLength, table, table + materials.count * 8])
        header += v1[56..<128]
        header += words([solid ? 1 : 0, generation, materials.count, live, offset, Int(crc(middle)), 0])
        header += words([Int(crc(header))])
        return Data(header + middle + payload)
    }

    /// Same depth, cell size and origin, bit for bit.
    func sharesGrid(with tree: Octree) -> Bool {
        depth == tree.depth && Array(bytes.prefix(44).suffix(16)) == Array(tree.bytes.prefix(44).suffix(16))
    }

    init(data: Data) throws {
        guard Self.isStreamed(data), let file = try? OctreeFile(data: data), let info = file.stream else {
            throw StudioError("Invalid or unsupported SVOB file.")
        }
        depth = file.depth
        generation = info.generation
        solid = info.solid
        materials = info.interiorMaterials.map {
            [$0.red, $0.green, $0.blue, $0.roughness, $0.normalX, $0.normalY, $0.metalness, $0.emission]
        }
        entries = info.directory
        bytes = data
        flattened = file.canonicalData
    }
}
