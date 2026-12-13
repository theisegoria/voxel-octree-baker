import Foundation

/// SVOB version 2, the optional streaming layout.
///
/// The tree is the version 1 tree. Each chunk is stored as one independent byte
/// range with chunk-relative child indices, a version and a CRC-32, behind a
/// directory at the front of the file. A republished scene keeps the bytes and
/// the version of every chunk that did not change, and keeps an explicitly
/// empty entry for a block that lost all of its cells.
struct StreamedOctree: Sendable {
    struct Entry: Equatable, Sendable {
        let prefix: Int
        let level: Int
        let version: Int
        let offset: Int
        let nodes: Int
        let leaves: Int
        let crc: UInt32
        var isEmpty: Bool { nodes == 0 }
        var byteCount: Int { (nodes + leaves) * 8 }
    }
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
        let invalid = StudioError("Invalid or unsupported SVOB file.")
        let all = [UInt8](data)
        func word(_ at: Int) -> Int { Self.word(all, at) }
        guard all.count >= Self.headerLength, Self.isStreamed(data), word(8) == Self.headerLength,
              UInt32(word(156)) == Self.crc(all[0..<156]) else { throw invalid }
        let depth = word(12), count = word(24), flags = word(128), generation = word(132), shells = word(136)
        let table = Self.headerLength + count * Self.entryLength, first = table + shells * 8
        guard (1...10).contains(depth), (1...65_536).contains(count), flags & ~1 == 0, generation >= 1,
              shells <= Self.materialLimit, flags == 1 || shells == 0, word(152) == 0,
              word(44) == Self.headerLength, word(48) == table, word(52) == first, word(144) == all.count,
              first <= all.count, UInt32(word(148)) == Self.crc(all[Self.headerLength..<first]) else { throw invalid }
        var entries = [Entry](), offset = first, nodes = 0, leaves = 0, live = 0
        for index in 0..<count {
            let at = Self.headerLength + index * Self.entryLength
            let entry = Entry(prefix: word(at), level: word(at + 4), version: word(at + 8), offset: word(at + 12),
                              nodes: word(at + 16), leaves: word(at + 20), crc: UInt32(word(at + 24)))
            guard entry.level == (index == 0 ? 0 : 5), entry.prefix < 32768, (1...generation).contains(entry.version),
                  word(at + 28) == 0, index == 0 ? entry.prefix == 0 : (index == 1 || entry.prefix > entries[index - 1].prefix),
                  depth > 6 || count == 1 else { throw invalid }
            if entry.isEmpty {
                guard index > 0, entry.leaves == 0, entry.offset == 0, entry.crc == 0 else { throw invalid }
            } else {
                guard entry.offset == offset, offset + entry.byteCount <= all.count,
                      entry.crc == Self.crc(all[offset..<(offset + entry.byteCount)]) else { throw invalid }
                offset += entry.byteCount
                nodes += entry.nodes
                leaves += entry.leaves
                live += 1
            }
            entries.append(entry)
        }
        guard offset == all.count, nodes == word(16), leaves == word(20), live == word(140), leaves > 0,
              (depth > 6) == (entries[0].leaves == 0) else { throw invalid }

        // Rebuild the version 1 layout, then let its validator check the whole tree.
        var starts = [Int: (node: Int, leaf: Int)](), node = entries[0].nodes, leaf = entries[0].leaves
        for entry in entries.dropFirst() where !entry.isEmpty {
            starts[entry.prefix] = (node, leaf)
            node += entry.nodes
            leaf += entry.leaves
        }
        var flatNodes = [UInt8](), flatLeaves = [UInt8](), directory = [UInt8]()
        flatNodes.reserveCapacity(nodes * 8)
        flatLeaves.reserveCapacity(leaves * 8)
        for (index, entry) in entries.enumerated() where !entry.isEmpty {
            var chunk = Array(all[entry.offset..<(entry.offset + entry.nodes * 8)])
            if index == 0 {
                var linked = 0
                if depth > 6 {
                    try Self.links(chunk, nodes: entry.nodes) { at, prefix in
                        guard Self.word(chunk, at + 4) == 0, let start = starts[prefix] else { throw invalid }
                        Self.put(&chunk, at + 4, start.node)
                        linked += 1
                    }
                }
                guard linked == starts.count else { throw invalid }
                directory += Self.words([0, 0, 0, entry.nodes, 0, entry.leaves])
            } else {
                guard let start = starts[entry.prefix] else { throw invalid }
                for at in stride(from: 0, to: chunk.count, by: 8) {
                    let inner = chunk[at + 1] == 0, local = Self.word(chunk, at + 4)
                    guard local + chunk[at].nonzeroBitCount <= (inner ? entry.nodes : entry.leaves) else { throw invalid }
                    Self.put(&chunk, at + 4, local + (inner ? start.node : start.leaf))
                }
                directory += Self.words([entry.prefix, 5, start.node, entry.nodes, start.leaf, entry.leaves])
            }
            flatNodes += chunk
            flatLeaves += all[(entry.offset + entry.nodes * 8)..<(entry.offset + entry.byteCount)]
        }
        var header = Array("SVOB".utf8) + Self.words([1, 128, depth, nodes, leaves, live])
        header += all[28..<44]
        header += Self.words([128, 128 + nodes * 8, 128 + (nodes + leaves) * 8])
        header += all[56..<128]
        let flat = Data(header + flatNodes + flatLeaves + directory)
        _ = try Octree(data: flat)
        self.depth = depth
        self.generation = generation
        solid = flags == 1
        materials = (0..<shells).map { Array(all[(table + $0 * 8)..<(table + $0 * 8 + 8)]) }
        self.entries = entries
        bytes = data
        flattened = flat
    }
}

extension Octree {
    /// Accept either on-disk version. A version 2 stream is flattened to the version 1 tree.
    static func reading(_ data: Data) throws -> Octree {
        StreamedOctree.isStreamed(data) ? try Octree(data: StreamedOctree(data: data).flattened) : try Octree(data: data)
    }
}
