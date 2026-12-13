import Foundation
import simd

/// Counts from one partitioned bake. They describe the work, not the file.
public struct PartitionedReport: Sendable, Equatable {
    public let depth: Int
    public let leaves: Int
    public let nodes: Int
    public let chunks: Int
    /// Depth-five Morton blocks that received at least one triangle reference.
    public let partitions: Int
    public let candidates: Int
    /// Triangle and partition pairs held in the bin table.
    public let references: Int
    /// Most cells resident at once, the occupancy of the fullest partition.
    public let largestPartition: Int
    public let bytes: Int
}

/// CPU surface bake that holds one depth-five Morton block of cells at a time.
///
/// Every cell is tested with the single-pass arithmetic from `GridFrame`, and
/// triangles are visited in source order inside a block, so the last overlapping
/// triangle still wins. The encoder reproduces `Octree.encode`: the six resident
/// levels first, then one subtree per occupied block in Morton order. Subtree
/// nodes and attributes are spooled, so the writer never holds the whole tree.
enum PartitionedBake {
    /// Candidate box tests across all partitions, 64 single-pass budgets.
    static let candidateLimit = 4_800_000_000
    static let referenceLimit = 64_000_000
    /// Leaves an in-memory result may hold. Larger scenes go straight to a file.
    static let residentLeafLimit = 24_000_000

    private static func check(_ project: Project) throws {
        guard !project.isTerrain, !project.isOctree else {
            throw StudioError("Partitioned bakes need a source triangle mesh.")
        }
        guard project.solid != true, project.metal != true else {
            throw StudioError("Partitioned bakes use the CPU surface path. Turn off Solid interiors and Metal surface bake.")
        }
    }

    /// Assemble the snapshot in memory. Intended for previews, comparisons and tests.
    static func data(_ project: Project) throws -> (Data, PartitionedReport) {
        try check(project)
        return try data(Triangle.scene(project), size: Float(project["cell"]) / 100, scale: Float(project["scale"]),
                        fit: project["fit"] > 0.5)
    }

    static func data(_ source: [Triangle], size: Float, scale: Float = 1, fit: Bool = false) throws -> (Data, PartitionedReport) {
        var bytes = Data()
        let report = try run(source, size: size, scale: scale, fit: fit, spools: nil,
                             leafLimit: residentLeafLimit) { bytes.append($0) }
        return (bytes, report)
    }

    /// Stream the snapshot to `url`. The finished file is validated through a
    /// read-only mapping before it replaces the destination.
    @discardableResult
    static func write(_ project: Project, to url: URL, exclusive: Bool = false) throws -> PartitionedReport {
        try check(project)
        let folder = url.deletingLastPathComponent()
        let stem = ".svob-" + UUID().uuidString
        let temporary = folder.appendingPathComponent(stem)
        defer {
            for suffix in ["", ".nodes", ".leaves"] {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(stem + suffix))
            }
        }
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
            throw StudioError("Cannot create the bake in this folder. Choose a writable local folder.")
        }
        let handle = try FileHandle(forWritingTo: temporary)
        var pending = Data()
        let report: PartitionedReport
        do {
            defer { try? handle.close() }
            report = try run(Triangle.scene(project), size: Float(project["cell"]) / 100, scale: Float(project["scale"]),
                             fit: project["fit"] > 0.5, spools: folder.appendingPathComponent(stem), leafLimit: nil) { block in
                pending.append(block)
                if pending.count >= 1 << 20 {
                    try autoreleasepool { try handle.write(contentsOf: pending) }
                    pending.removeAll(keepingCapacity: true)
                }
            }
            try handle.write(contentsOf: pending)
            try handle.synchronize()
        }
        let tree = try Octree(data: Data(contentsOf: temporary, options: .alwaysMapped))
        guard tree.leaves == report.leaves, tree.nodes == report.nodes, tree.chunks == report.chunks else {
            throw StudioError("Invalid or unsupported SVOB file.")
        }
        try Task.checkCancellation()
        if exclusive {
            guard renamex_np(temporary.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { throw StudioError("Choose a new destination. Existing files are preserved.") }
                throw StudioError("Cannot publish the new file. Choose a writable local folder.")
            }
        } else {
            guard rename(temporary.path, url.path) == 0 else {
                throw StudioError("Cannot publish the new file. Choose a writable local folder.")
            }
        }
        return report
    }

    /// Append-only byte store, in memory or in a hidden sibling of the output.
    private final class Spool {
        private(set) var count = 0
        private var memory = Data()
        private let handle: FileHandle?

        init(_ url: URL?) throws {
            if let url {
                guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                    throw StudioError("Cannot create the bake in this folder. Choose a writable local folder.")
                }
                handle = try FileHandle(forUpdating: url)
            } else { handle = nil }
        }
        deinit { try? handle?.close() }

        func append(_ data: Data) throws {
            count += data.count
            memory.append(data)
            if handle != nil, memory.count >= 1 << 20 { try flush() }
        }
        private func flush() throws {
            // Foundation file handles autorelease their buffers. Drain them per block.
            try autoreleasepool { try handle?.write(contentsOf: memory) }
            memory.removeAll(keepingCapacity: true)
        }
        /// Replay the stored bytes in order, in blocks that are multiples of eight bytes.
        func replay(_ body: (inout Data) throws -> Void) throws {
            guard let handle else {
                var at = 0
                while at < memory.count {
                    let end = min(memory.count, at + (1 << 20))
                    var block = memory.subdata(in: at..<end)
                    try body(&block)
                    at = end
                }
                return
            }
            try flush()
            try handle.seek(toOffset: 0)
            var remaining = count
            while remaining > 0 {
                let wanted = min(remaining, 1 << 20)
                try autoreleasepool {
                    var block = Data(capacity: wanted)
                    while block.count < wanted {
                        guard let part = try handle.read(upToCount: wanted - block.count), !part.isEmpty else {
                            throw StudioError("Cannot read the temporary bake data. Check the available disk space.")
                        }
                        block.append(part)
                    }
                    try body(&block)
                }
                remaining -= wanted
            }
        }
    }

    private static func words(_ values: [Int]) -> Data {
        var data = Data(capacity: values.count * 4)
        for value in values {
            var word = UInt32(value).littleEndian
            withUnsafeBytes(of: &word) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// One node record. `first` is absolute for leaf-level nodes. For inner
    /// nodes it counts from the first subtree node until the final fix-up.
    private static func node(_ mask: UInt8, leaf: Bool, first: Int) -> [UInt8] {
        [mask, leaf ? mask : 0, 0, 0] + (0..<4).map { UInt8(truncatingIfNeeded: first >> ($0 * 8)) }
    }

    private static func run(_ source: [Triangle], size: Float, scale: Float, fit: Bool, spools: URL?, leafLimit: Int?,
                            emit: (Data) throws -> Void) throws -> PartitionedReport {
        let frame = try GridFrame(source, size: size, limit: 1024, scale: scale, fit: fit)
        let depth = frame.depth
        guard depth > 6 else {
            // A tree this shallow is one resident chunk of at most 262,144 cells.
            let grid = try Grid(source, size: size, limit: 1024, scale: scale, fit: fit)
            let bytes = Octree.encode(grid)
            let tree = try Octree(data: bytes)
            try emit(bytes)
            return PartitionedReport(depth: depth, leaves: tree.leaves, nodes: tree.nodes, chunks: tree.chunks,
                                     partitions: 1, candidates: grid.candidates, references: source.count,
                                     largestPartition: tree.leaves, bytes: bytes.count)
        }
        let levels = depth - 5, side = 1 << levels, local = (1 << (3 * levels)) - 1
        func blocks(_ range: ClosedRange<Int>) -> ClosedRange<Int> { (range.lowerBound >> levels)...(range.upperBound >> levels) }

        // Bin triangles by the blocks their candidate bounds touch, in source order.
        var starts = [Int](repeating: 0, count: 32769)
        var candidates = 0, references = 0
        for (index, tri) in source.enumerated() {
            if index % 256 == 0 { try Task.checkCancellation() }
            guard let item = frame.candidate(tri) else { continue }
            candidates += item.count
            guard candidates <= candidateLimit else {
                throw StudioError("Triangle bounds exceed the partitioned bake budget. Use larger cells or split the scene.")
            }
            let xs = blocks(item.xs), ys = blocks(item.ys), zs = blocks(item.zs)
            references += xs.count * ys.count * zs.count
            guard references <= referenceLimit else {
                throw StudioError("Triangles span too many partitions. Use larger cells or split large faces.")
            }
            for z in zs { for y in ys { for x in xs { starts[Grid.morton(x, y, z) + 1] += 1 } } }
        }
        guard references > 0 else { throw StudioError("Scene contains only degenerate triangles.") }
        for i in 1...32768 { starts[i] += starts[i - 1] }
        var bins = [UInt32](repeating: 0, count: references), cursor = starts
        for (index, tri) in source.enumerated() {
            if index % 256 == 0 { try Task.checkCancellation() }
            guard let item = frame.candidate(tri) else { continue }
            for z in blocks(item.zs) { for y in blocks(item.ys) { for x in blocks(item.xs) {
                let block = Grid.morton(x, y, z)
                bins[cursor[block]] = UInt32(index)
                cursor[block] += 1
            } } }
        }

        let nodeSpool = try Spool(spools.map { URL(fileURLWithPath: $0.path + ".nodes") })
        let leafSpool = try Spool(spools.map { URL(fileURLWithPath: $0.path + ".leaves") })
        var occupied = [Bool](repeating: false, count: local + 1)
        var samples = [Surface](repeating: Surface(color: .zero, normal: .zero), count: local + 1)
        var touched = [Int]()
        var prefixes = [Int](), heads = [(mask: UInt8, first: Int)](), entries = [[Int]]()
        var leaves = 0, visited = 0, largest = 0
        for block in 0..<32768 where starts[block] < starts[block + 1] {
            try Task.checkCancellation()
            visited += 1
            let corner = Grid.position(block) &* side
            func clamp(_ range: ClosedRange<Int>, _ k: Int) -> ClosedRange<Int>? {
                let low = max(range.lowerBound, corner[k]), high = min(range.upperBound, corner[k] + side - 1)
                return low <= high ? low...high : nil
            }
            for slot in starts[block]..<starts[block + 1] {
                guard let item = frame.candidate(source[Int(bins[slot])]),
                      let xs = clamp(item.xs, 0), let ys = clamp(item.ys, 1), let zs = clamp(item.zs, 2) else { continue }
                for z in zs { for y in ys { for x in xs
                    where item.test.intersects(V3(Float(x) + 0.5, Float(y) + 0.5, Float(z) + 0.5)) {
                    let key = Grid.morton(x, y, z) & local
                    if !occupied[key] {
                        occupied[key] = true
                        touched.append(key)
                    }
                    samples[key] = item.sample
                } } }
            }
            if touched.isEmpty { continue }
            touched.sort()
            largest = max(largest, touched.count)
            if let leafLimit, leaves + touched.count > leafLimit {
                throw StudioError("This partitioned scene is too large to hold in memory. Export it from the Mesh view or with svo-bake bake.")
            }
            // The subtree below one resident level-five node, in `Octree.encode` order.
            let nodeBase = nodeSpool.count / 8, leafBase = leaves
            var nodes = Data(), attributes = Data()
            func populate(_ level: Int, _ range: Range<Int>, _ slot: Int?) -> (UInt8, Int) {
                let leaf = level == depth - 1
                let start = leaf ? leafBase + attributes.count / 8 : nodeBase + nodes.count / 8
                let shift = (depth - level - 1) * 3
                var at = range.lowerBound, mask: UInt8 = 0
                var children = [(Range<Int>, Int)]()
                while at < range.upperBound {
                    let first = at, prefix = touched[at] >> shift
                    mask |= 1 << (prefix & 7)
                    repeat { at += 1 } while at < range.upperBound && touched[at] >> shift == prefix
                    if leaf {
                        attributes.append(contentsOf: samples[touched[first]].bytes)
                    } else {
                        children.append((first..<at, nodes.count))
                        nodes.append(contentsOf: repeatElement(UInt8(0), count: 8))
                    }
                }
                if let slot { nodes.replaceSubrange(slot..<(slot + 8), with: node(mask, leaf: leaf, first: start)) }
                for child in children { _ = populate(level + 1, child.0, child.1) }
                return (mask, start)
            }
            let head = populate(5, touched.indices, nil)
            prefixes.append(block)
            heads.append((head.0, head.1))
            entries.append([block, 5, nodeBase, nodes.count / 8, leafBase, attributes.count / 8])
            leaves += attributes.count / 8
            try nodeSpool.append(nodes)
            try leafSpool.append(attributes)
            for key in touched { occupied[key] = false }
            touched.removeAll(keepingCapacity: true)
        }
        guard leaves > 0 else { throw StudioError("Scene contains only degenerate triangles.") }

        // Resident levels zero through five over the occupied block prefixes.
        var resident = Data(), slots = [Int](repeating: 0, count: prefixes.count)
        func allocate() -> Int {
            resident.append(contentsOf: repeatElement(UInt8(0), count: 8))
            return resident.count / 8 - 1
        }
        func top(_ level: Int, _ range: Range<Int>, _ index: Int) {
            let start = resident.count / 8, shift = (4 - level) * 3
            var at = range.lowerBound, mask: UInt8 = 0
            var children = [(Range<Int>, Int)]()
            while at < range.upperBound {
                let first = at, prefix = prefixes[at] >> shift
                mask |= 1 << (prefix & 7)
                repeat { at += 1 } while at < range.upperBound && prefixes[at] >> shift == prefix
                children.append((first..<at, allocate()))
            }
            resident.replaceSubrange((index * 8)..<(index * 8 + 8), with: node(mask, leaf: false, first: start))
            for child in children {
                if level == 4 { slots[child.0.lowerBound] = child.1 } else { top(level + 1, child.0, child.1) }
            }
        }
        top(0, prefixes.indices, allocate())
        let residentCount = resident.count / 8
        for (i, head) in heads.enumerated() {
            resident.replaceSubrange((slots[i] * 8)..<(slots[i] * 8 + 8),
                                     with: node(head.mask, leaf: false, first: residentCount + head.first))
        }

        let nodeCount = residentCount + nodeSpool.count / 8, chunks = entries.count + 1
        let total = 128 + (nodeCount + leaves) * 8 + chunks * 24
        guard total <= Int(UInt32.max) else {
            throw StudioError("Partitioned bake exceeds the 4 GiB limit of SVOB version 1. Increase cell size.")
        }
        var header = Data("SVOB".utf8)
        header.append(words([1, 128, depth, nodeCount, leaves, chunks]))
        header.append(words([frame.cell, frame.base.x, frame.base.y, frame.base.z].map { Int($0.bitPattern) }))
        header.append(words([128, 128 + nodeCount * 8, 128 + (nodeCount + leaves) * 8, source.count]))
        header.append(contentsOf: repeatElement(UInt8(0), count: 128 - header.count))
        try emit(header)
        try emit(resident)
        let offset = UInt32(residentCount)
        try nodeSpool.replay { block in
            block.withUnsafeMutableBytes { raw in
                for at in stride(from: 0, to: raw.count, by: 8) where raw[at + 1] == 0 {
                    let first = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: at + 4, as: UInt32.self))
                    raw.storeBytes(of: (first + offset).littleEndian, toByteOffset: at + 4, as: UInt32.self)
                }
            }
            try emit(block)
        }
        try leafSpool.replay { try emit($0) }
        var directory = words([0, 0, 0, residentCount, 0, 0])
        for entry in entries {
            directory.append(words([entry[0], entry[1], residentCount + entry[2], entry[3], entry[4], entry[5]]))
        }
        try emit(directory)
        return PartitionedReport(depth: depth, leaves: leaves, nodes: nodeCount, chunks: chunks, partitions: visited,
                                 candidates: candidates, references: references, largestPartition: largest, bytes: total)
    }
}
