import Foundation
import SVORuntimeBridge
import simd

/// The eight attribute bytes of one occupied cell.
public struct OctreeAttribute: Equatable, Sendable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8
    public let roughness: UInt8
    public let normalX: UInt8
    public let normalY: UInt8
    public let metalness: UInt8
    public let emission: UInt8

    init(_ bytes: UnsafeRawBufferPointer, at offset: Int) {
        red = bytes[offset]
        green = bytes[offset + 1]
        blue = bytes[offset + 2]
        roughness = bytes[offset + 3]
        normalX = bytes[offset + 4]
        normalY = bytes[offset + 5]
        metalness = bytes[offset + 6]
        emission = bytes[offset + 7]
    }

    /// sRGB colour, each channel 0 to 1.
    public var colour: SIMD3<Float> { SIMD3(Float(red), Float(green), Float(blue)) / 255 }

    /// Unit normal decoded from the two octahedral bytes.
    public var normal: SIMD3<Float> {
        let oct = SIMD2(Float(normalX), Float(normalY)) / 127.5 - 1
        var n = SIMD3(oct.x, oct.y, 1 - abs(oct.x) - abs(oct.y))
        if n.z < 0 {
            n = SIMD3((1 - abs(oct.y)) * (oct.x < 0 ? -1 : 1), (1 - abs(oct.x)) * (oct.y < 0 ? -1 : 1), n.z)
        }
        return simd_normalize(n)
    }
}

/// An occupied voxel reached by a bounded world-space ray. Values are owned by the hit.
public struct OctreeWorldHit: Equatable, Sendable {
    public let cell: SIMD3<Int32>
    /// Outward signs of crossed faces. Multiple axes can tie. An interior start gives zero.
    public let entryFaces: SIMD3<Int32>
    /// World position and distance along the ray, in metres.
    public let position: SIMD3<Double>
    public let distance: Double
    public let attribute: OctreeAttribute
}

/// One distinct cell colour and how many cells carry it.
public struct OctreeColour: Equatable, Sendable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8
    public let count: Int
}

/// What a version 2 stream adds to the tree.
public struct OctreeStreamInfo: Equatable, Sendable {
    public let generation: Int
    /// Validated offsets refer to the original stream, before flattening.
    public struct Entry: Equatable, Sendable {
        public let prefix: Int, level: Int, version: Int, offset: Int, nodes: Int, leaves: Int
        public let crc: UInt32
        public var isEmpty: Bool { nodes == 0 }
        public var byteCount: Int { (nodes + leaves) * 8 }
    }
    public let directory: [Entry]
    public var entries: Int { directory.count }
    public let liveChunks: Int
    public let emptyEntries: Int
    public let solid: Bool
    /// Nominal interior attribute of each closed source shell.
    public let interiorMaterials: [OctreeAttribute]
}

/// What the header says the tree was baked from.
public enum OctreeSource: Equatable, Sendable {
    case mesh(triangles: Int)
    case terrainColumns
    case terrainBricks
}

/// Header fields only. Reading one does not validate the tree.
public struct OctreeSummary: Equatable, Sendable {
    public let version: Int
    public let depth: Int
    public let nodeCount: Int
    public let leafCount: Int
    public let cellSize: Float
    public let origin: SIMD3<Float>

    public var side: Int { 1 << depth }

    /// Reads the first bytes of a file. Throws when they are not an SVOB header of version 1 or 2.
    public static func read(from url: URL) throws -> OctreeSummary {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) } catch { throw OctreeError.unreadable(error.localizedDescription) }
        defer { try? handle.close() }
        let head: Data
        do { head = try handle.read(upToCount: 128) ?? Data() } catch { throw OctreeError.unreadable(error.localizedDescription) }
        return try OctreeSummary(header: head)
    }

    public init(header: Data) throws {
        guard header.count >= 128 else { throw OctreeError.tooSmall(bytes: header.count) }
        let storage = OctreeStorage(copying: header.prefix(128))
        try self.init(storage)
    }

    init(_ storage: OctreeStorage) throws {
        guard storage.count >= 128 else { throw OctreeError.tooSmall(bytes: storage.count) }
        guard storage.word(0) == 0x424f_5653 else { throw OctreeError.notAnOctree }
        let version = storage.word(4)
        guard version == 1 || version == 2 else { throw OctreeError.unsupportedVersion(version) }
        let depth = storage.word(12), cell = storage.scalar(28)
        let origin = SIMD3(storage.scalar(32), storage.scalar(36), storage.scalar(40))
        guard storage.word(8) == (version == 1 ? 128 : 160) else { throw OctreeError.header("unexpected header length \(storage.word(8))") }
        guard (1...10).contains(depth) else { throw OctreeError.header("tree depth \(depth) is outside 1 to 10") }
        guard storage.word(16) > 0, storage.word(20) > 0 else { throw OctreeError.header("the tree has no nodes or no cells") }
        guard cell.isFinite, cell > 0 else { throw OctreeError.header("the cell size is not a positive number") }
        guard origin.x.isFinite, origin.y.isFinite, origin.z.isFinite else { throw OctreeError.header("the origin is not finite") }
        self.version = version
        self.depth = depth
        nodeCount = storage.word(16)
        leafCount = storage.word(20)
        cellSize = cell
        self.origin = origin
    }
}

/// A validated baked octree, held as canonical SVOB version 1 bytes.
///
/// Version 2 streams are checked and flattened on open. Cell and ray queries go through the portable
/// reader in `Runtime/svo.hpp`. An instance is immutable and safe to share between threads.
public final class OctreeFile: @unchecked Sendable {
    /// The version of the bytes that were opened, 1 or 2.
    public let version: Int
    public let depth: Int
    public let nodeCount: Int
    public let leafCount: Int
    /// Directory entries of the version 1 layout: one resident chunk plus one per occupied depth-five block.
    public let chunkCount: Int
    /// Nodes at each level, root first.
    public let levelCounts: [Int]
    /// Edge of one cell in metres.
    public let cellSize: Float
    /// World position in metres of the minimum corner of cell (0, 0, 0).
    public let origin: SIMD3<Float>
    /// Smallest and largest occupied cell coordinate on each axis, both inclusive.
    public let occupiedMinimum: SIMD3<Int32>
    public let occupiedMaximum: SIMD3<Int32>
    public let source: OctreeSource
    /// Present when the opened bytes were a version 2 stream.
    public let stream: OctreeStreamInfo?

    let storage: OctreeStorage
    let attributeStart: Int
    private let runtime: OpaquePointer

    /// Cells per axis of the root cube.
    public var side: Int { 1 << depth }
    /// World bounds of the root cube in metres.
    public var boundsMinimum: SIMD3<Float> { origin }
    public var boundsMaximum: SIMD3<Float> { origin + SIMD3(repeating: Float(side) * cellSize) }
    /// World bounds of the occupied cells in metres.
    public var occupiedBoundsMinimum: SIMD3<Float> { origin + SIMD3<Float>(occupiedMinimum) * cellSize }
    public var occupiedBoundsMaximum: SIMD3<Float> { origin + (SIMD3<Float>(occupiedMaximum) + 1) * cellSize }
    /// Size of the canonical version 1 bytes.
    public var byteCount: Int { storage.count }

    /// Opens the file read-only and validates a private mapping.
    public convenience init(contentsOf url: URL) throws {
        try self.init(storage: OctreeStorage(mapping: url))
    }

    /// Copies and validates bytes held in memory.
    public convenience init(data: Data) throws {
        guard data.count >= 128 else { throw OctreeError.tooSmall(bytes: data.count) }
        try self.init(storage: OctreeStorage(copying: data))
    }

    /// Validates a Swift value without an eager copy. Callers with externally mutable
    /// storage must use init(data:) to take an independent snapshot instead.
    public convenience init(sharing data: Data) throws {
        guard data.count >= 128 else { throw OctreeError.tooSmall(bytes: data.count) }
        try self.init(storage: OctreeStorage(sharing: data))
    }

    init(storage opened: OctreeStorage) throws {
        let summary = try OctreeSummary(opened)
        var flat = opened
        var info: OctreeStreamInfo?
        if summary.version == 2 {
            let result = try Self.flatten(opened)
            flat = result.storage
            info = result.info
        }
        let layout = try Self.validate(flat)
        var message = [CChar](repeating: 0, count: 160)
        guard let handle = svo_bridge_open(flat.buffer.bindMemory(to: UInt8.self).baseAddress, flat.count, &message, message.count) else {
            throw OctreeError.runtimeReader(String(decoding: message.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
        guard Int(svo_bridge_side(handle)) == 1 << layout.depth, Int(svo_bridge_count(handle)) == layout.leaves else {
            svo_bridge_close(handle)
            throw OctreeError.runtimeReader("the reader reports a different tree")
        }
        runtime = handle
        storage = flat
        version = summary.version
        depth = layout.depth
        nodeCount = layout.nodes
        leafCount = layout.leaves
        chunkCount = layout.chunks
        levelCounts = layout.levelCounts
        cellSize = flat.scalar(28)
        origin = SIMD3(flat.scalar(32), flat.scalar(36), flat.scalar(40))
        occupiedMinimum = layout.minimum
        occupiedMaximum = layout.maximum
        attributeStart = 128 + layout.nodes * 8
        stream = info
        switch flat.word(60) {
        case 0x314e_5254: source = .terrainColumns
        case 0x3156_5254: source = .terrainBricks
        default: source = .mesh(triangles: flat.word(56))
        }
    }

    deinit { svo_bridge_close(runtime) }

    /// The canonical version 1 bytes, for example to fill a GPU buffer.
    public func withBytes<Result>(_ body: (UnsafeRawBufferPointer) throws -> Result) rethrows -> Result {
        try body(storage.buffer)
    }

    /// Attribute index of an occupied cell, from the portable reader.
    public func leafIndex(x: Int, y: Int, z: Int) -> UInt32? {
        guard let cx = Int32(exactly: x), let cy = Int32(exactly: y), let cz = Int32(exactly: z) else { return nil }
        var index: UInt32 = 0
        return svo_bridge_lookup(runtime, cx, cy, cz, &index) ? index : nil
    }

    public func attribute(at index: UInt32) -> OctreeAttribute? {
        guard Int(index) < leafCount else { return nil }
        return OctreeAttribute(storage.buffer, at: attributeStart + Int(index) * 8)
    }

    /// First occupied cell along a grid-space ray, from the portable reader.
    public func cast(origin: SIMD3<Float>, direction: SIMD3<Float>) -> OctreeHit? {
        var attribute: UInt32 = 0, distance: Float = 0
        let found = withUnsafeBytes(of: origin) { p in
            withUnsafeBytes(of: direction) { d in
                svo_bridge_cast(runtime, p.bindMemory(to: Float.self).baseAddress, d.bindMemory(to: Float.self).baseAddress,
                                &attribute, &distance)
            }
        }
        return found ? OctreeHit(attribute: attribute, distance: distance) : nil
    }

    /// First occupied voxel up to and including maxDistance metres. Direction need
    /// not have unit length. Invalid rays and rays outside the grid return nil.
    public func castWorld(origin: SIMD3<Double>, direction: SIMD3<Double>, maxDistance: Double) -> OctreeWorldHit? {
        var hit = svo_bridge_world_hit()
        let found = withUnsafeBytes(of: origin) { p in
            withUnsafeBytes(of: direction) { d in
                svo_bridge_cast_world(runtime, p.bindMemory(to: Double.self).baseAddress,
                                      d.bindMemory(to: Double.self).baseAddress, maxDistance, &hit)
            }
        }
        guard found else { return nil }
        return OctreeWorldHit(
            cell: SIMD3(hit.cell.0, hit.cell.1, hit.cell.2),
            entryFaces: SIMD3(hit.entry_faces.0, hit.entry_faces.1, hit.entry_faces.2),
            position: SIMD3(hit.position_m.0, hit.position_m.1, hit.position_m.2),
            distance: hit.distance_m,
            attribute: withUnsafeBytes(of: hit.attribute) { OctreeAttribute($0, at: 0) }
        )
    }

    /// World position in metres of a grid-space point.
    public func worldPosition(ofGrid point: SIMD3<Float>) -> SIMD3<Float> { origin + point * cellSize }

    /// The most common cell colours, most frequent first. Counting stops adding new colours after 65,536 distinct values.
    public func colours(limit: Int = 16) -> [OctreeColour] {
        var counts = [UInt32: Int]()
        for index in 0..<leafCount {
            let key = UInt32(storage.word(attributeStart + index * 8)) & 0x00ff_ffff
            if let count = counts[key] {
                counts[key] = count + 1
            } else if counts.count < 65_536 {
                counts[key] = 1
            }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(max(limit, 0)).map {
            OctreeColour(red: UInt8($0.key & 255), green: UInt8(($0.key >> 8) & 255), blue: UInt8(($0.key >> 16) & 255), count: $0.value)
        }
    }
}

// MARK: - Validation

extension OctreeFile {
    struct Layout {
        var depth = 0, nodes = 0, leaves = 0, chunks = 0
        var levelCounts = [Int]()
        var minimum = SIMD3<Int32>(repeating: .max)
        var maximum = SIMD3<Int32>(repeating: .min)
    }

    /// Each child run covers at most eight consecutive indices, hence at most two words.
    private struct Coverage {
        private var words: [UInt64]

        init(count: Int) { words = Array(repeating: 0, count: (count + 63) / 64) }

        mutating func insert(_ first: Int, count: Int) -> Int? {
            let word = first >> 6, shift = first & 63
            let bits = (UInt64(1) << count) - 1
            let low = bits << shift
            let overlap = words[word] & low
            if overlap != 0 { return word * 64 + overlap.trailingZeroBitCount }
            words[word] |= low
            if shift + count > 64 {
                let high = bits >> (64 - shift)
                let overlap = words[word + 1] & high
                if overlap != 0 { return (word + 1) * 64 + overlap.trailingZeroBitCount }
                words[word + 1] |= high
            }
            return nil
        }
    }

    /// For each leaf mask, the first and last occupied half on each axis.
    private static let leafBounds: [(minimum: SIMD3<Int32>, maximum: SIMD3<Int32>)] = (0..<256).map { mask in
        let lo = SIMD3<Int32>(mask & 0x55 == 0 ? 1 : 0, mask & 0x33 == 0 ? 1 : 0, mask & 0x0f == 0 ? 1 : 0)
        let hi = SIMD3<Int32>(mask & 0xaa == 0 ? 0 : 1, mask & 0xcc == 0 ? 0 : 1, mask & 0xf0 == 0 ? 0 : 1)
        return (lo, hi)
    }

    /// Checks every header field, directory entry and node of version 1 bytes.
    static func validate(_ data: OctreeStorage) throws -> Layout {
        let summary = try OctreeSummary(data)
        guard summary.version == 1 else { throw OctreeError.unsupportedVersion(summary.version) }
        let depth = summary.depth, nodes = summary.nodeCount, leaves = summary.leafCount, chunks = data.word(24)
        guard chunks > 0, chunks <= 32_769 else { throw OctreeError.header("directory entry count \(chunks) is outside 1 to 32,769") }
        let directory = 128 + (nodes + leaves) * 8
        guard data.word(44) == 128, data.word(48) == 128 + nodes * 8, data.word(52) == directory else {
            throw OctreeError.header("the section offsets do not follow the node and cell counts")
        }
        let expected = UInt64(directory) + UInt64(chunks) * 24
        guard UInt64(data.count) == expected else { throw OctreeError.sizeMismatch(expected: expected, actual: UInt64(data.count)) }
        guard (depth <= 6) == (chunks == 1) else {
            throw OctreeError.directory("a depth \(depth) tree cannot have \(chunks) entries")
        }
        var firstNode = 0, firstLeaf = 0
        for index in 0..<chunks {
            let at = directory + index * 24
            guard data.word(at + 4) == (index == 0 ? 0 : 5) else { throw OctreeError.directory("entry \(index) has the wrong level") }
            guard data.word(at) < 32_768, index == 0 ? data.word(at) == 0 : (index == 1 || data.word(at) > data.word(at - 24)) else {
                throw OctreeError.directory("entry \(index) is out of Morton order")
            }
            guard data.word(at + 8) == firstNode, data.word(at + 16) == firstLeaf else {
                throw OctreeError.directory("entry \(index) does not start where the previous one ends")
            }
            firstNode += data.word(at + 12)
            firstLeaf += data.word(at + 20)
        }
        guard firstNode == nodes, firstLeaf == leaves else {
            throw OctreeError.directory("the entries do not add up to the node and cell counts")
        }

        var layout = Layout(depth: depth, nodes: nodes, leaves: leaves, chunks: chunks, levelCounts: [Int](repeating: 0, count: depth))
        let residentNodes = data.word(directory + 12)
        guard residentNodes != 0, depth <= 6 || data.word(directory + 20) == 0 else {
            throw OctreeError.directory("the resident chunk has invalid node or cell counts")
        }
        var seen = Coverage(count: nodes), used = Coverage(count: leaves)
        struct Visit {
            let node: Int
            let level: Int
            let prefix: Int
            let corner: SIMD3<Int32>
        }
        var pending = [Visit(node: 0, level: 0, prefix: 0, corner: .zero)]
        pending.reserveCapacity(1 + 7 * (depth - 1))
        // The stack visits whole subtrees in descending Morton order. A depth-five
        // node selects the next record before any of its children can be visited.
        var nextChunk = chunks - 1
        var chunkNodes = 0..<residentNodes, chunkLeaves = 0..<leaves
        var visitedNodes = 0, visitedLeaves = 0
        while let visit = pending.popLast() {
            let node = visit.node
            guard seen.insert(node, count: 1) == nil else { throw OctreeError.structure("node \(node) is referenced twice") }
            visitedNodes += 1
            layout.levelCounts[visit.level] += 1
            let at = 128 + node * 8
            let mask = data.byte(at), last = visit.level == depth - 1
            let first = data.word(at + 4), end = first + mask.nonzeroBitCount
            guard mask != 0 else { throw OctreeError.structure("node \(node) has no children") }
            guard data.byte(at + 1) == (last ? mask : 0) else { throw OctreeError.structure("node \(node) has the wrong leaf mask") }
            guard end <= (last ? leaves : nodes) else { throw OctreeError.structure("node \(node) points past the end of its section") }
            if depth > 6 {
                if visit.level == 5 {
                    let record = directory + nextChunk * 24
                    guard nextChunk > 0, data.word(record) == visit.prefix, data.word(record + 8) == first else {
                        throw OctreeError.directory("node \(node) does not match its depth-five chunk")
                    }
                    let start = data.word(record + 16)
                    chunkNodes = first..<(first + data.word(record + 12))
                    chunkLeaves = start..<(start + data.word(record + 20))
                    nextChunk -= 1
                }
                let bounds = visit.level < 5 ? 0..<residentNodes : (last ? chunkLeaves : chunkNodes)
                guard first >= bounds.lowerBound, end <= bounds.upperBound else {
                    throw OctreeError.directory("node \(node) points outside its chunk")
                }
            }
            if last {
                if let duplicate = used.insert(first, count: end - first) {
                    throw OctreeError.structure("cell \(duplicate) is referenced twice")
                }
                visitedLeaves += end - first
                let bounds = leafBounds[Int(mask)]
                layout.minimum = simd_min(layout.minimum, visit.corner &+ bounds.minimum)
                layout.maximum = simd_max(layout.maximum, visit.corner &+ bounds.maximum)
                continue
            }
            let half = Int32(1) << Int32(depth - 1 - visit.level)
            var child = first
            var remaining = mask
            while remaining != 0 {
                let octant = remaining.trailingZeroBitCount
                remaining &= remaining - 1
                let corner = visit.corner &+ SIMD3(Int32(octant & 1), Int32((octant >> 1) & 1), Int32((octant >> 2) & 1)) &* half
                pending.append(Visit(node: child, level: visit.level + 1, prefix: visit.prefix << 3 | octant, corner: corner))
                child += 1
            }
        }
        guard nextChunk == 0 else { throw OctreeError.directory("a chunk is not linked from the resident tree") }
        guard visitedNodes == nodes else { throw OctreeError.structure("\(nodes - visitedNodes) nodes are not reachable from the root") }
        guard visitedLeaves == leaves else { throw OctreeError.structure("\(leaves - visitedLeaves) cells are not reachable from the root") }
        return layout
    }

    /// Checks a version 2 stream and rebuilds the version 1 layout of the same tree.
    static func flatten(_ data: OctreeStorage) throws -> (storage: OctreeStorage, info: OctreeStreamInfo) {
        guard data.count >= 160 else { throw OctreeError.tooSmall(bytes: data.count) }
        guard data.word(0) == 0x424f_5653 else { throw OctreeError.notAnOctree }
        guard data.word(4) == 2 else { throw OctreeError.unsupportedVersion(data.word(4)) }
        guard data.word(8) == 160 else { throw OctreeError.header("unexpected header length \(data.word(8))") }
        func crc(_ range: Range<Int>) -> Int {
            let bytes = UnsafeRawBufferPointer(rebasing: data.buffer[range]).bindMemory(to: UInt8.self)
            return Int(svo_bridge_crc32(bytes.baseAddress, bytes.count))
        }
        guard crc(0..<156) == data.word(156) else { throw OctreeError.checksum("the stream header") }
        let depth = data.word(12), count = data.word(24), flags = data.word(128), generation = data.word(132), shells = data.word(136)
        guard (1...10).contains(depth) else { throw OctreeError.header("tree depth \(depth) is outside 1 to 10") }
        guard (1...65_536).contains(count) else { throw OctreeError.header("directory entry count \(count) is outside 1 to 65,536") }
        guard flags & ~1 == 0, generation >= 1, shells <= 65_535, flags == 1 || shells == 0, data.word(152) == 0 else {
            throw OctreeError.header("the stream flags, generation or material count are not allowed")
        }
        let table = 160 + count * 32, first = table + shells * 8
        guard data.word(44) == 160, data.word(48) == table, data.word(52) == first else {
            throw OctreeError.header("the section offsets do not follow the entry and material counts")
        }
        guard data.word(144) == data.count else {
            throw OctreeError.sizeMismatch(expected: UInt64(data.word(144)), actual: UInt64(data.count))
        }
        guard first <= data.count else { throw OctreeError.header("the directory runs past the end of the file") }
        guard crc(160..<first) == data.word(148) else { throw OctreeError.checksum("the stream directory and material table") }
        guard depth > 6 || count == 1 else { throw OctreeError.directory("a depth \(depth) stream cannot have \(count) entries") }

        var entries = [OctreeStreamInfo.Entry](), offset = first, nodes = 0, leaves = 0, live = 0
        entries.reserveCapacity(count)
        for index in 0..<count {
            let at = 160 + index * 32
            let entry = OctreeStreamInfo.Entry(prefix: data.word(at), level: data.word(at + 4), version: data.word(at + 8),
                                               offset: data.word(at + 12), nodes: data.word(at + 16),
                                               leaves: data.word(at + 20), crc: UInt32(data.word(at + 24)))
            guard entry.level == (index == 0 ? 0 : 5), entry.prefix < 32_768, (1...generation).contains(entry.version),
                  data.word(at + 28) == 0 else { throw OctreeError.directory("entry \(index) has a field outside its range") }
            guard index == 0 ? entry.prefix == 0 : (index == 1 || entry.prefix > entries[index - 1].prefix) else {
                throw OctreeError.directory("entry \(index) is out of Morton order")
            }
            if entry.isEmpty {
                guard index > 0, entry.leaves == 0, entry.offset == 0, data.word(at + 24) == 0 else {
                    throw OctreeError.directory("empty entry \(index) carries data")
                }
            } else {
                guard entry.offset == offset, offset + entry.byteCount <= data.count else {
                    throw OctreeError.directory("chunk \(index) is not packed behind the previous one")
                }
                guard crc(offset..<(offset + entry.byteCount)) == data.word(at + 24) else { throw OctreeError.checksum("chunk \(index)") }
                offset += entry.byteCount
                nodes += entry.nodes
                leaves += entry.leaves
                live += 1
            }
            entries.append(entry)
        }
        guard offset == data.count, nodes == data.word(16), leaves == data.word(20), live == data.word(140), leaves > 0,
              (depth > 6) == (entries[0].leaves == 0) else {
            throw OctreeError.directory("the entries do not add up to the header totals")
        }

        var starts = [Int: (node: Int, leaf: Int)](), node = entries[0].nodes, leaf = entries[0].leaves
        for entry in entries.dropFirst() where !entry.isEmpty {
            starts[entry.prefix] = (node, leaf)
            node += entry.nodes
            leaf += entry.leaves
        }
        let total = 128 + (nodes + leaves) * 8 + live * 24
        let out = UnsafeMutableRawBufferPointer.allocate(byteCount: total, alignment: 16)
        var adopted = false
        defer { if !adopted { out.deallocate() } }
        func put(_ at: Int, _ value: Int) { out.storeBytes(of: UInt32(value).littleEndian, toByteOffset: at, as: UInt32.self) }
        func word(_ at: Int) -> Int { Int(UInt32(littleEndian: out.loadUnaligned(fromByteOffset: at, as: UInt32.self))) }
        func copy(_ range: Range<Int>, to at: Int) {
            UnsafeMutableRawBufferPointer(rebasing: out[at..<(at + range.count)]).copyMemory(from: UnsafeRawBufferPointer(rebasing: data.buffer[range]))
        }
        for (index, value) in [0x424f_5653, 1, 128, depth, nodes, leaves, live].enumerated() { put(index * 4, value) }
        copy(28..<44, to: 28)
        for (index, value) in [128, 128 + nodes * 8, 128 + (nodes + leaves) * 8].enumerated() { put(44 + index * 4, value) }
        copy(56..<128, to: 56)

        var nodeAt = 128, leafAt = 128 + nodes * 8, directoryAt = 128 + (nodes + leaves) * 8
        for (index, entry) in entries.enumerated() where !entry.isEmpty {
            copy(entry.offset..<(entry.offset + entry.nodes * 8), to: nodeAt)
            copy((entry.offset + entry.nodes * 8)..<(entry.offset + entry.byteCount), to: leafAt)
            var record = [0, 0, 0, entry.nodes, 0, entry.leaves]
            if index == 0 {
                var linked = 0
                if depth > 6 {
                    // Resident nodes above level five index resident nodes. A level-five node is linked to its subtree.
                    var pending = [(node: 0, level: 0, prefix: 0)]
                    while let visit = pending.popLast() {
                        guard visit.node < entry.nodes else { throw OctreeError.structure("a resident node points outside the resident chunk") }
                        let at = 128 + visit.node * 8
                        if visit.level == 5 {
                            guard word(at + 4) == 0, let start = starts[visit.prefix] else {
                                throw OctreeError.structure("a level-five node has no live subtree")
                            }
                            put(at + 4, start.node)
                            linked += 1
                            continue
                        }
                        var child = word(at + 4)
                        for octant in 0..<8 where out[at] & (1 << octant) != 0 {
                            pending.append((child, visit.level + 1, visit.prefix << 3 | octant))
                            child += 1
                        }
                    }
                }
                guard linked == starts.count else { throw OctreeError.structure("a live subtree is not linked from the resident chunk") }
            } else {
                guard let start = starts[entry.prefix] else { throw OctreeError.structure("a subtree has no start") }
                for at in stride(from: nodeAt, to: nodeAt + entry.nodes * 8, by: 8) {
                    let inner = out[at + 1] == 0, local = word(at + 4)
                    guard local + out[at].nonzeroBitCount <= (inner ? entry.nodes : entry.leaves) else {
                        throw OctreeError.structure("a node of chunk \(index) points outside its chunk")
                    }
                    put(at + 4, local + (inner ? start.node : start.leaf))
                }
                record = [entry.prefix, 5, start.node, entry.nodes, start.leaf, entry.leaves]
            }
            for (field, value) in record.enumerated() { put(directoryAt + field * 4, value) }
            nodeAt += entry.nodes * 8
            leafAt += entry.leaves * 8
            directoryAt += 24
        }
        let materials = (0..<shells).map { OctreeAttribute(data.buffer, at: table + $0 * 8) }
        let info = OctreeStreamInfo(generation: generation, directory: entries, liveChunks: live, emptyEntries: count - live,
                                    solid: flags == 1, interiorMaterials: materials)
        let flat = OctreeStorage(adopting: out)
        adopted = true
        return (flat, info)
    }

    /// The canonical version 1 bytes as `Data`. This copies.
    public var canonicalData: Data { Data(storage.buffer) }

    /// Retains the validated storage. Mutating the result leaves the reader unchanged.
    public var sharedCanonicalData: Data { storage.sharedData }
}
