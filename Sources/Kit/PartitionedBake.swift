import Foundation
import SVOReader
import simd

/// Counts from one partitioned bake. They describe the work, not the file.
public struct PartitionedReport: Sendable, Equatable {
    public let depth: Int
    public let leaves: Int
    public let nodes: Int
    public let chunks: Int
    /// Depth-five Morton blocks that were baked, whether or not they kept a cell.
    public let partitions: Int
    public let candidates: Int
    /// Triangle and partition pairs held in the bin table.
    public let references: Int
    /// Most cells resident at once, the occupancy of the fullest partition.
    public let largestPartition: Int
    public let bytes: Int
    /// Solid counts over the whole grid. Nil for a surface shell.
    let solid: SolidStats?
    /// Metal surface path only: boundary cells the CPU decided, and GPU batches.
    var gpuRechecks: Int? = nil
    var gpuBatches = 0
}

/// Surface bake that holds one depth-five Morton block of cells at a time.
///
/// Every cell is tested with the single-pass arithmetic from `GridFrame`, on the
/// CPU or by the Metal kernel with CPU arbitration at interval limits, and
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
    /// Filled span cells plus edit bounds, 64 single-pass budgets.
    static let solidBudget = 4_800_000_000
    /// Column crossings over all shells, 64 single-pass shell budgets.
    static let crossingLimit = 256_000_000
    /// Crossings sorted together. A window of columns holding more is split.
    static let crossingBatch = 2_000_000
    /// Metal surface path: candidates queued from consecutive blocks before one GPU batch.
    static let groupCandidates = 1 << 20

    private static func check(_ project: Project) throws {
        guard !project.isOctree else {
            throw StudioError("Partitioned bakes need a mesh or terrain source, not a baked file.")
        }
    }

    /// `faces` collects the triangle lists of a refinement index. It needs a CPU surface bake.
    private static func bake(_ project: Project, spools: URL?, leafLimit: Int?, dry: Bool = false, belowZero: Bool = false,
                             faces: RefinedScene.Builder? = nil, collecting: RemovalCollector? = nil,
                             emit: (Data) throws -> Void) throws -> PartitionedReport {
        try check(project)
        if faces != nil, project.isTerrain || project.solid == true {
            throw StudioError("Refinement needs an original mesh surface or a combined terrain mesh.")
        }
        if project.metal == true, project.isTerrain {
            throw StudioError("Terrain columns use the CPU. Turn off Metal surface bake.")
        }
        if project.isVolume {
            return try VolumeField(project, partitioned:true, belowZero:belowZero).partitioned(spools: spools, leafLimit: leafLimit, dry: dry, emit: emit)
        }
        if project.isTerrain {
            return try TerrainColumns(project, leafLimit: .max).partitioned(spools: spools, leafLimit: leafLimit, dry: dry, emit: emit)
        }
        let solid = project.solid == true
        return try run(Triangle.scene(project), size: Float(project["cell"]) / 100, scale: Float(project["scale"]),
                       fit: project["fit"] > 0.5, solid: solid, shellParity: project.shellParity == true,
                       edits: solid ? project.edits ?? [] : [],
                       spools: spools, leafLimit: leafLimit, dry: dry, faces: faces,
                       metal: project.metal == true ? .automatic : nil, collecting: collecting, emit: emit)
    }

    /// Assemble the snapshot in memory. Intended for previews, comparisons and tests.
    static func data(_ project: Project) throws -> (Data, PartitionedReport) {
        var bytes = Data()
        let report = try bake(project, spools: nil, leafLimit: residentLeafLimit) { bytes.append($0) }
        return (bytes, report)
    }

    static func data(_ source: [Triangle], size: Float, scale: Float = 1, fit: Bool = false,
                     solid: Bool = false, shellParity: Bool = false, edits: [VolumeEdit] = [],
                     batch: Int = crossingBatch, faces: RefinedScene.Builder? = nil,
                     metal: MetalVoxelizer.Library? = nil) throws -> (Data, PartitionedReport) {
        var bytes = Data()
        let report = try run(source, size: size, scale: scale, fit: fit, solid: solid, shellParity: shellParity,
                             edits: edits, spools: nil,
                             leafLimit: residentLeafLimit, dry: false, batch: batch, faces: faces,
                             metal: metal) { bytes.append($0) }
        return (bytes, report)
    }

    /// Run the whole bake and keep nothing. Checks that a recipe yields an occupied tree of any size.
    @discardableResult
    static func validate(_ project: Project, collecting: RemovalCollector? = nil) throws -> PartitionedReport {
        try bake(project, spools: nil, leafLimit: nil, dry: true, collecting:collecting) { _ in }
    }

    /// Stream the snapshot to `url`. The finished file is validated through a
    /// private mapping before it replaces the destination.
    @discardableResult
    static func write(_ project: Project, to url: URL, exclusive: Bool = false, belowZero: Bool = false,
                      faces: RefinedScene.Builder? = nil) throws -> PartitionedReport {
        try writeValidated(project, to: url, exclusive: exclusive, belowZero: belowZero, faces: faces).report
    }

    /// Keep the exact mapping checked before publication for callers that also need a reader.
    static func writeValidated(_ project: Project, to url: URL, exclusive: Bool = false, belowZero: Bool = false,
                               faces: RefinedScene.Builder? = nil) throws -> (file: OctreeFile, report: PartitionedReport) {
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
            report = try bake(project, spools: folder.appendingPathComponent(stem), leafLimit: nil, belowZero:belowZero, faces: faces) { block in
                pending.append(block)
                if pending.count >= 1 << 20 {
                    try autoreleasepool { try handle.write(contentsOf: pending) }
                    pending.removeAll(keepingCapacity: true)
                }
            }
            try handle.write(contentsOf: pending)
            try handle.synchronize()
        }
        // The Data initializer takes an owned copy of the entire input. The
        // file initializer validates the same structure directly on the map.
        guard let tree = try? OctreeFile(contentsOf:temporary),
              tree.version == 1, tree.depth == report.depth, tree.byteCount == report.bytes,
              tree.leafCount == report.leaves, tree.nodeCount == report.nodes, tree.chunkCount == report.chunks else {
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
        return (tree, report)
    }

    /// Append-only byte store: in memory, in a hidden sibling of the output, or counted and dropped.
    private final class Spool {
        private(set) var count = 0
        private var memory = Data()
        private let handle: FileHandle?
        private let discard: Bool

        init(_ url: URL?, discard: Bool) throws {
            self.discard = discard
            if let url, !discard {
                guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                    throw StudioError("Cannot create the bake in this folder. Choose a writable local folder.")
                }
                handle = try FileHandle(forUpdating: url)
            } else { handle = nil }
        }
        deinit { try? handle?.close() }

        func append(_ words: [UInt64], count wordCount: Int) throws {
            count += wordCount * 8
            if discard { return }
            precondition(words.count == wordCount)
            words.withUnsafeBytes { memory.append(contentsOf:$0) }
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

    /// Builds an SVOB version 1 file from depth-five blocks delivered in Morton
    /// order. It reproduces `Octree.encode`: the six resident levels first, then
    /// one subtree per occupied block. Subtree nodes and attributes are spooled,
    /// so the writer never holds the whole tree.
    final class Assembler {
        let depth: Int
        private let nodeSpool, leafSpool: Spool
        private let leafLimit: Int?
        private let dry: Bool
        private var masks: [UInt8]
        private var nodes = [UInt64](), attributes = [UInt64]()
        private let capacity: Int
        private struct Block {
            let prefix: Int
            let mask: UInt8
            let nodeStart, nodeCount, leafStart, leafCount: Int
        }
        private var blocks = [Block]()
        private(set) var leaves = 0, largest = 0

        /// A dry assembler retains the block directory but no node or leaf bytes.
        init(depth: Int, spools: URL?, leafLimit: Int?, dry: Bool) throws {
            self.depth = depth
            self.leafLimit = leafLimit
            self.dry = dry
            precondition((7...10).contains(depth))
            capacity = 1 << ((depth-5)*3)
            masks = [UInt8](repeating:0,count:(capacity-1)/7)
            nodeSpool = try Spool(spools.map { URL(fileURLWithPath: $0.path + ".nodes") }, discard: dry)
            leafSpool = try Spool(spools.map { URL(fileURLWithPath: $0.path + ".leaves") }, discard: dry)
        }

        /// A depth-five block has at most 4,681 internal nodes. Address their
        /// child masks as an implicit, complete 8-ary tree. Each occupied key
        /// contributes one bit, then propagates only through newly occupied
        /// ancestors. No per-node arrays or repeated scans of key ranges.
        private static func mark(_ masks: inout [UInt8], keys: some Sequence<Int>, full: Bool) -> Int {
            masks.withUnsafeMutableBufferPointer { $0.update(repeating:full ? .max : 0) }
            if full { return masks.count }
            let firstLeafNode = masks.count / 8
            var occupied = 1
            for key in keys {
                var index = firstLeafNode + (key >> 3)
                var bit = UInt8(1) << (key & 7)
                while true {
                    let previous = masks[index]
                    masks[index] = previous | bit
                    if previous != 0 || index == 0 { break }
                    occupied += 1
                    bit = 1 << ((index - 1) & 7)
                    index = (index - 1) >> 3
                }
            }
            return occupied
        }

        /// Reserve all siblings before visiting the first child, as required
        /// by the v1 directory. Leaf attributes follow ascending Morton keys.
        private func buildNodes(_ count: Int, base: Int) {
            nodes.removeAll(keepingCapacity:true)
            nodes.append(contentsOf:repeatElement(0,count:count))
            let masks = self.masks, leafStart = masks.count / 8
            var next = 0, sample = leaves
            func emitChildren(of parent: Int) {
                var bits = masks[parent]
                var slot = next
                next += bits.nonzeroBitCount
                while bits != 0 {
                    let child = parent*8 + 1 + bits.trailingZeroBitCount
                    bits &= bits-1
                    let mask = masks[child]
                    let leaf = child >= leafStart
                    let first = leaf ? sample : base+next
                    let pair = UInt64(mask) * (leaf ? 257 : 1)
                    nodes[slot] = (pair | (UInt64(first) << 32)).littleEndian
                    if leaf { sample += mask.nonzeroBitCount }
                    else { emitChildren(of:child) }
                    slot += 1
                }
            }
            emitChildren(of:0)
            assert(next == count)
        }

        /// Emit one independent v2 subtree. The mask of its parent lives
        /// in the resident chunk. Do not advance either v1 spool here.
        func localChunk(_ values: [Int:UInt64]) -> (mask: UInt8, chunk: StreamedOctree.Chunk) {
            precondition(leaves == 0 && !values.isEmpty)
            let keys = values.keys.sorted()
            let count = Self.mark(&masks, keys:keys, full:keys.count == capacity) - 1
            buildNodes(count,base:0)
            var data = nodes.withUnsafeBytes { Data($0) }
            let attributes = keys.map { values[$0]!.littleEndian }
            attributes.withUnsafeBytes { data.append(contentsOf:$0) }
            return (masks[0], .init(nodes:count,leaves:keys.count,bytes:data))
        }

        /// Keys are unique ascending Morton indices within the block.
        func add(_ block: Int, _ keys: [Int], _ attribute: (Int) -> UInt64) throws {
            if keys.isEmpty { return }
            try append(block, keys, constant:nil, attribute)
        }

        /// A filled uniform block needs neither keys nor an attribute lookup.
        func fill(_ block: Int, with value: UInt64) throws {
            try append(block, [], constant:value) { _ in value }
        }

        private func append(_ block: Int, _ keys: [Int], constant: UInt64?, _ attribute: (Int) -> UInt64) throws {
            let count = constant == nil ? keys.count : capacity
            largest = max(largest, count)
            if let leafLimit, leaves + count > leafLimit {
                throw StudioError("This partitioned scene is too large to hold in memory. Export it from the Mesh view or with svo-bake bake.")
            }
            let nodeBase = nodeSpool.count/8
            let nodeCount = Self.mark(&masks,keys:keys,full:count == capacity)-1
            guard 128 + (nodeBase + nodeCount + leaves + count)*8 <= Int(UInt32.max) else { throw Self.tooLarge }
            if !dry {
                buildNodes(nodeCount,base:nodeBase)
                attributes.removeAll(keepingCapacity:true)
                attributes.reserveCapacity(count)
                if let constant {
                    attributes.append(contentsOf:repeatElement(constant.littleEndian,count:count))
                } else {
                    for key in keys { attributes.append(attribute(key).littleEndian) }
                }
            }
            blocks.append(Block(prefix:block, mask:masks[0], nodeStart:nodeBase, nodeCount:nodeCount,
                                leafStart:leaves, leafCount:count))
            leaves += count
            try nodeSpool.append(nodes,count:nodeCount)
            try leafSpool.append(attributes,count:count)
        }
        static let tooLarge = StudioError("Partitioned bake exceeds the 4 GiB limit of SVOB version 1. Increase cell size.")

        static func resident(_ prefixes: [Int], child: (Int, Int) -> (mask:UInt8, first:Int)) -> [UInt64] {
            var top = [UInt8](repeating:0,count:(32*32*32-1)/7)
            let residentCount = Self.mark(&top,keys:prefixes,full:prefixes.count == 32768) + prefixes.count
            var resident = [UInt64](repeating:0,count:residentCount)
            var next = 1, block = 0
            func populate(_ parent: Int, _ slot: Int) {
                if parent >= top.count {
                    // A v1 child points into the spool. A v2 child resolves by prefix.
                    let head = child(block,residentCount)
                    resident[slot] = (UInt64(head.mask) | (UInt64(head.first) << 32)).littleEndian
                    block += 1
                    return
                }
                var bits = top[parent]
                resident[slot] = (UInt64(bits) | (UInt64(next) << 32)).littleEndian
                var index = next
                next += bits.nonzeroBitCount
                while bits != 0 {
                    populate(parent*8 + 1 + bits.trailingZeroBitCount,index)
                    bits &= bits-1
                    index += 1
                }
            }
            populate(0,0)
            assert(next == residentCount && block == prefixes.count)
            return resident
        }

        /// Emit the file. `header` receives the node, leaf and chunk counts and returns the 128 header bytes.
        func finish(header: (Int, Int, Int) -> Data, emit: (Data) throws -> Void) throws -> (nodes: Int, chunks: Int, bytes: Int) {
            // Resident levels zero through five over the occupied block prefixes.
            try Task.checkCancellation()
            let blocks = self.blocks
            let resident = Self.resident(blocks.map(\.prefix)) { slot, count in
                (blocks[slot].mask, count + blocks[slot].nodeStart)
            }
            let residentCount = resident.count
            let nodeCount = residentCount + nodeSpool.count / 8, chunks = blocks.count + 1
            let total = 128 + (nodeCount + leaves) * 8 + chunks * 24
            guard total <= Int(UInt32.max) else { throw Self.tooLarge }
            if dry { return (nodeCount, chunks, total) }
            try emit(header(nodeCount, leaves, chunks))
            try resident.withUnsafeBytes { try emit(Data($0)) }
            let offset = UInt32(residentCount)
            try nodeSpool.replay { block in
                try Task.checkCancellation()
                block.withUnsafeMutableBytes { raw in
                    for at in stride(from: 0, to: raw.count, by: 8) where raw[at + 1] == 0 {
                        let first = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: at + 4, as: UInt32.self))
                        raw.storeBytes(of: (first + offset).littleEndian, toByteOffset: at + 4, as: UInt32.self)
                    }
                }
                try emit(block)
            }
            try leafSpool.replay {
                try Task.checkCancellation()
                try emit($0)
            }
            var directory: [UInt32] = [0,0,0,offset.littleEndian,0,0]
            directory.reserveCapacity(chunks * 6)
            for entry in blocks {
                directory.append(UInt32(entry.prefix).littleEndian)
                directory.append(UInt32(5).littleEndian)
                directory.append(UInt32(residentCount + entry.nodeStart).littleEndian)
                directory.append(UInt32(entry.nodeCount).littleEndian)
                directory.append(UInt32(entry.leafStart).littleEndian)
                directory.append(UInt32(entry.leafCount).littleEndian)
            }
            try directory.withUnsafeBytes { try emit(Data($0)) }
            return (nodeCount, chunks, total)
        }
    }

    /// Owned cells are the first side³ bits in local Morton order. Margin
    /// cells follow them and can affect cut normals, but never reach the file.
    private struct BlockOccupancy {
        private var words: [UInt64]
        private let ownedWords: Int

        init(volume: Int, owned: Int) {
            // Partitioned blocks have sides 4, 8, 16 or 32.
            precondition(owned.isMultiple(of:64))
            ownedWords = owned / 64
            words = Array(repeating:0,count:(volume+63)/64)
        }

        mutating func reset() {
            words.withUnsafeMutableBufferPointer { $0.update(repeating:0) }
        }

        subscript(_ key: Int) -> Bool {
            get { words[key >> 6] & (1 << (key & 63)) != 0 }
            set {
                let bit = UInt64(1) << (key & 63)
                if newValue { words[key >> 6] |= bit }
                else { words[key >> 6] &= ~bit }
            }
        }

        func collect(into keys: inout [Int]) {
            keys.removeAll(keepingCapacity:true)
            for i in 0..<ownedWords {
                var bits = words[i]
                while bits != 0 {
                    keys.append(i*64 + bits.trailingZeroBitCount)
                    bits &= bits-1
                }
            }
        }
    }

    private struct Hit {
        let z: Double
        let index, column: UInt32
    }

    private static func run(_ source: [Triangle], size: Float, scale: Float, fit: Bool, solid: Bool,
                            shellParity: Bool, edits: [VolumeEdit],
                            spools: URL?, leafLimit: Int?, dry: Bool, batch: Int = crossingBatch,
                            faces: RefinedScene.Builder? = nil, metal: MetalVoxelizer.Library? = nil,
                            collecting: RemovalCollector? = nil, emit: (Data) throws -> Void) throws -> PartitionedReport {
        if faces != nil {
            guard !solid, edits.isEmpty, metal == nil, source.count <= RefinedScene.Builder.triangleLimit else {
                throw StudioError("Triangle refinement requires a CPU surface bake with at most one million triangles.")
            }
        }
        let frame = try GridFrame(source, size: size, limit: 1024, scale: scale, fit: fit)
        let depth = frame.depth
        collecting?.origin = frame.base
        collecting?.cell = frame.cell
        faces?.place(source, scale: scale, origin: frame.base, cell: frame.cell)
        guard depth > 6 else {
            // A tree this shallow is one resident chunk of at most 262,144 cells.
            let grid = try Grid(source, size: size, limit: 1024, scale: scale, fit: fit, solid: solid,
                                shellParity: shellParity, edits: edits,
                                metal: metal != nil, retainFaces: faces != nil, library: metal ?? .automatic, collecting: collecting)
            let bytes = Octree.encode(grid)
            let tree = try Octree(data: bytes)
            if let faces, let lists = grid.faceLists {
                for key in lists.keys.sorted() { try faces.append(lists[key] ?? []) }
            }
            try emit(bytes)
            return PartitionedReport(depth: depth, leaves: tree.leaves, nodes: tree.nodes, chunks: tree.chunks,
                                     partitions: 1, candidates: grid.candidates, references: source.count,
                                     largestPartition: tree.leaves, bytes: bytes.count, solid: grid.solidStats,
                                     gpuRechecks: grid.gpuRechecks, gpuBatches: grid.gpuBatches)
        }
        typealias D = SIMD3<Double>
        let levels = depth - 5, side = 1 << levels, local = (1 << (3 * levels)) - 1, last = frame.maxCoord
        if solid { try VolumeEdit.validate(edits) }
        let shapes = edits.map { EditShape($0, origin: frame.base, cell: frame.cell, side: last + 1) }
        // A cut turns the normals of the cells beside it, so each block is baked
        // with a one-cell margin of its neighbours whenever the log holds a cut.
        let pad = edits.contains(where: { $0.operation.isCut }) ? 1 : 0
        func blocks(_ range: ClosedRange<Int>) -> ClosedRange<Int> {
            (max(0, range.lowerBound - pad) >> levels)...(min(last, range.upperBound + pad) >> levels)
        }
        func clamp(_ range: ClosedRange<Int>, _ window: ClosedRange<Int>) -> ClosedRange<Int>? {
            let low = max(range.lowerBound, window.lowerBound), high = min(range.upperBound, window.upperBound)
            return low <= high ? low...high : nil
        }

        // Bin triangles by the blocks their candidate bounds touch, in source order.
        var starts = [Int](repeating: 0, count: 32769)
        var candidates = 0, references = 0
        for (index, tri) in source.enumerated() {
            if index % 256 == 0 { try Task.checkCancellation() }
            guard let item = frame.footprint(tri) else { continue }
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
            guard let item = frame.footprint(tri) else { continue }
            for z in blocks(item.zs) { for y in blocks(item.ys) { for x in blocks(item.xs) {
                let block = Grid.morton(x, y, z)
                bins[cursor[block]] = UInt32(index)
                cursor[block] += 1
            } } }
        }
        var wanted = [Bool](repeating: false, count: 32768)
        for block in 0..<32768 where starts[block] < starts[block + 1] { wanted[block] = true }

        // Solid fill. Triangles are binned again by the 32 × 32 column tiles under
        // their footprints. Adjacent Z siblings share the same projected window.
        let scan = Solid.Scan(scale: frame.scale, origin: frame.base, cell: frame.cell, side: last + 1)
        var roots = [Int](), tiles = [Int](repeating: 0, count: 1025), tileBins = [UInt32]()
        var stats = SolidStats(impacts:Array(repeating:CellImpact(),count:solid ? edits.count : 0)), budget = solidBudget
        /// Fill spans of the columns in a window, per column in single-pass order:
        /// Union sorts by shell first. Even–odd pairs all crossings by height.
        /// `slots` index `tileBins`.
        func spans(_ slots: Range<Int>, _ xs: ClosedRange<Int>, _ ys: ClosedRange<Int>,
                   _ body: (Int, Int, ClosedRange<Int>, Int) throws -> Void) throws {
            var hits = [Hit]()
            for slot in slots {
                if slot & 255 == 0 { try Task.checkCancellation() }
                let index = tileBins[slot]
                try scan.crossings(source[Int(index)], xs: xs, ys: ys) { x, y, z in
                    hits.append(Hit(z: z, index: index, column: UInt32((y - ys.lowerBound) * xs.count + x - xs.lowerBound)))
                }
                guard hits.count > batch, xs.count > 1 || ys.count > 1 else { continue }
                // Too many crossings to sort at once. Halve the window. One column is never split.
                hits = []
                if ys.count >= xs.count {
                    let middle = ys.lowerBound + ys.count / 2
                    try spans(slots, xs, ys.lowerBound...(middle - 1), body)
                    try spans(slots, xs, middle...ys.upperBound, body)
                } else {
                    let middle = xs.lowerBound + xs.count / 2
                    try spans(slots, xs.lowerBound...(middle - 1), ys, body)
                    try spans(slots, middle...xs.upperBound, ys, body)
                }
                return
            }
            hits.sort { a, b in
                if a.column != b.column { return a.column < b.column }
                if !shellParity {
                    let first = roots[Int(a.index)], second = roots[Int(b.index)]
                    if first != second { return first < second }
                }
                return a.z == b.z ? a.index < b.index : a.z < b.z
            }
            var at = 0
            while at < hits.count {
                let first = at, column = hits[at].column, root = roots[Int(hits[at].index)]
                repeat { at += 1 } while at < hits.count && hits[at].column == column && (shellParity || roots[Int(hits[at].index)] == root)
                guard (at - first).isMultiple(of: 2) else {
                    throw StudioError("Ambiguous solid crossing. Repair the mesh or use surface mode.")
                }
                if shellParity { try Solid.validateParity(hits[first..<at].lazy.map { roots[Int($0.index)] }) }
                let x = xs.lowerBound + Int(column) % xs.count, y = ys.lowerBound + Int(column) / xs.count
                for j in stride(from: first, to: at, by: 2) {
                    try body(x, y, scan.clip(hits[j].z)...scan.clip(hits[j + 1].z), Int(hits[j].index))
                }
            }
        }
        if solid {
            roots = try Solid.roots(source,validating:shellParity ? scan : nil)
            stats.multipleShells = roots.contains { $0 != 0 }
            var tileReferences = 0
            for (index, tri) in source.enumerated() {
                if index % 256 == 0 { try Task.checkCancellation() }
                guard let shadow = scan.footprint(tri) else { continue }
                let xs = blocks(shadow.xs), ys = blocks(shadow.ys)
                tileReferences += xs.count * ys.count
                for y in ys { for x in xs { tiles[y * 32 + x + 1] += 1 } }
            }
            for i in 1...1024 { tiles[i] += tiles[i - 1] }
            tileBins = [UInt32](repeating: 0, count: tileReferences)
            var next = tiles
            for (index, tri) in source.enumerated() {
                if index % 256 == 0 { try Task.checkCancellation() }
                guard let shadow = scan.footprint(tri) else { continue }
                for y in blocks(shadow.ys) { for x in blocks(shadow.xs) {
                    tileBins[next[y * 32 + x]] = UInt32(index)
                    next[y * 32 + x] += 1
                } }
            }
            // One pass over every tile checks each column, charges the budget
            // and marks the blocks that hold interior cells but no triangle.
            var crossings = 0
            for tile in 0..<1024 where tiles[tile] < tiles[tile + 1] {
                try Task.checkCancellation()
                let x = (tile & 31) * side, y = (tile >> 5) * side
                try spans(tiles[tile]..<tiles[tile + 1], x...(x + side - 1), y...(y + side - 1)) { _, _, zs, _ in
                    crossings += 2
                    guard crossings <= crossingLimit else {
                        throw StudioError("Solid scan exceeds the crossing budget. Increase cell size.")
                    }
                    budget -= zs.count
                    guard budget >= 0 else { throw StudioError("Solid volume exceeds budget. Increase cell size.") }
                    for z in (zs.lowerBound >> levels)...(zs.upperBound >> levels) {
                        wanted[Grid.morton(tile & 31, tile >> 5, z)] = true
                    }
                }
            }
            for (edit, shape) in zip(edits, shapes) {
                budget -= shape.candidates
                guard budget >= 0 else { throw StudioError("Edit bounds exceed the bake budget. Reduce the radius or edit count.") }
                if edit.operation.isCut || edit.operation.isPaint { continue }
                // Only an addition can occupy a block that the mesh left empty.
                for z in (shape.zs.lowerBound >> levels)...(shape.zs.upperBound >> levels) {
                    for y in (shape.ys.lowerBound >> levels)...(shape.ys.upperBound >> levels) {
                        for x in (shape.xs.lowerBound >> levels)...(shape.xs.upperBound >> levels) {
                            wanted[Grid.morton(x, y, z)] = true
                        }
                    }
                }
            }
            stats.remainingBudget = budget
        }

        let assembler = try Assembler(depth: depth, spools: spools, leafLimit: leafLimit, dry: dry)
        let voxelizer = try metal.map { try MetalVoxelizer($0) }
        let width = side + 2 * pad, volume = width * width * width
        var occupied = BlockOccupancy(volume:volume,owned:local+1)
        var samples = [Surface](repeating: Surface(color: .zero, normal: .zero), count: volume)
        // Convert row-major coordinates to Morton slots once per bake. Even
        // the largest padded block has only 34³ slots, which fit in UInt16.
        var slots = [UInt16](repeating:.max,count:volume)
        for key in 0...local {
            let p = Grid.position(key)
            slots[p.x + pad + width * (p.y + pad + width * (p.z + pad))] = UInt16(key)
        }
        if pad != 0 {
            var margin = local + 1
            for index in slots.indices where slots[index] == .max {
                slots[index] = UInt16(margin)
                margin += 1
            }
        }
        var keys = [Int](), visited = 0
        // Refinement only: each accepted test as a cell slot and a triangle, in test order.
        var hitSlots = [Int32](), hitFaces = [UInt32](), ordered = [UInt32]()
        var firsts = [Int](repeating:0,count:faces == nil ? 0 : volume)
        // Metal only: the covered cells of a group of blocks, in queue order, tagged
        // with the block's place in the group. Each cell is tested as the CPU tests it.
        var groupTags = [Int32](), groupKeys = [Int32](), groupSamples = [Surface]()
        var groupEnd = 0, groupCursor = 0, groupSerial = 0
        // The four XY pairs of a Morton sibling group differ only in Z.
        // Retain complete lists only. A large list is recomputed as usual.
        typealias Span = (x:Int, y:Int, zs:ClosedRange<Int>, face:Int)
        var siblings = [(block:Int, spans:[Span])](repeating:(-1,[]),count:4)
        let spanLimit = min(batch,2048)
        /// Candidate ranges of a block's triangles inside its padded window, in source order.
        func coverage(_ block: Int) -> [(xs: ClosedRange<Int>, ys: ClosedRange<Int>, zs: ClosedRange<Int>,
                                         test: BoxTest, sample: Surface)] {
            let corner = Grid.position(block) &* side, low = corner &- SIMD3(repeating: pad)
            let wx = max(0, low.x)...min(last, corner.x + side - 1 + pad)
            let wy = max(0, low.y)...min(last, corner.y + side - 1 + pad)
            let wz = max(0, low.z)...min(last, corner.z + side - 1 + pad)
            return (starts[block]..<starts[block + 1]).compactMap { entry in
                guard let item = frame.candidate(source[Int(bins[entry])]),
                      let xs = clamp(item.xs, wx), let ys = clamp(item.ys, wy), let zs = clamp(item.zs, wz) else { return nil }
                return (xs, ys, zs, item.test, item.sample)
            }
        }
        for block in 0..<32768 where wanted[block] {
            try Task.checkCancellation()
            visited += 1
            let place = Grid.position(block), corner = place &* side
            let low = corner &- SIMD3(repeating: pad)
            func window(_ k: Int) -> ClosedRange<Int> { max(0, low[k])...min(last, corner[k] + side - 1 + pad) }
            let wx = window(0), wy = window(1), wz = window(2)
            func slot(_ x: Int, _ y: Int, _ z: Int) -> Int {
                Int(slots[x - low.x + width * (y - low.y + width * (z - low.z))])
            }
            occupied.reset()
            func mark(_ x: Int, _ y: Int, _ z: Int, _ sample: Surface) {
                let at = slot(x, y, z)
                if solid && at <= local && !occupied[at] { stats.shell += 1 }
                occupied[at] = true
                samples[at] = sample
            }
            if let voxelizer {
                if block >= groupEnd {
                    // Queue whole blocks, from this one on, until a GPU batch is full.
                    // A block that fills a batch alone is applied as its cells arrive.
                    groupTags.removeAll(keepingCapacity: true)
                    groupKeys.removeAll(keepingCapacity: true)
                    groupSamples.removeAll(keepingCapacity: true)
                    groupCursor = 0
                    groupSerial = 0
                    var next = block, queued = 0, tag = 0, alone = false
                    func store(_ tag: Int, _ key: Int, _ sample: Surface) {
                        if alone {
                            let p = Grid.position(key)
                            mark(p.x, p.y, p.z, sample)
                        } else {
                            groupTags.append(Int32(tag))
                            groupKeys.append(Int32(key))
                            groupSamples.append(sample)
                        }
                    }
                    while next < 32768 && queued < groupCandidates {
                        guard wanted[next] else { next += 1; continue }
                        let jobs = coverage(next)
                        let count = jobs.reduce(0) { $0 + $1.xs.count * $1.ys.count * $1.zs.count }
                        if tag > 0 && queued + count > groupCandidates { break }
                        alone = tag == 0 && count >= groupCandidates
                        for job in jobs {
                            try voxelizer.append(job.xs, job.ys, job.zs, test: job.test, sample: job.sample,
                                                 tag: tag, accept: store)
                        }
                        queued += count
                        tag += 1
                        next += 1
                    }
                    try voxelizer.flush(store)
                    groupEnd = next
                }
                let tag = Int32(groupSerial)
                groupSerial += 1
                while groupCursor < groupTags.count && groupTags[groupCursor] == tag {
                    let p = Grid.position(Int(groupKeys[groupCursor]))
                    mark(p.x, p.y, p.z, groupSamples[groupCursor])
                    groupCursor += 1
                }
            } else {
                let available = faces?.remainingReferences ?? 0
                for entry in starts[block]..<starts[block + 1] {
                    if entry & 255 == 0 { try Task.checkCancellation() }
                    guard let item = frame.candidate(source[Int(bins[entry])]),
                          let xs = clamp(item.xs, wx), let ys = clamp(item.ys, wy), let zs = clamp(item.zs, wz) else { continue }
                    for z in zs { for y in ys { for x in xs
                        where item.test.intersects(V3(Float(x) + 0.5, Float(y) + 0.5, Float(z) + 0.5)) {
                        mark(x, y, z, item.sample)
                        if faces != nil {
                            guard hitFaces.count < available else {
                                throw StudioError("Over eight million triangle references. Split the mesh or increase cell size.")
                            }
                            hitSlots.append(Int32(slot(x, y, z)))
                            hitFaces.append(bins[entry])
                        }
                    } } }
                }
            }
            if solid {
                let tile = place.y * 32 + place.x
                func fill(_ x: Int, _ y: Int, _ span: ClosedRange<Int>, _ index: Int) {
                    guard let zs = clamp(span, wz) else { return }
                    let material = Surface(color: source[index].color * 0.62, normal: V3(0, 0, -1))
                    for z in zs {
                        let at = slot(x, y, z)
                        if occupied[at] { continue }
                        occupied[at] = true
                        samples[at] = material
                        if at <= local { stats.filled += 1 }
                    }
                }
                let pair = block & 3
                if siblings[pair].block == block {
                    for row in siblings[pair].spans { fill(row.x,row.y,row.zs,row.face) }
                    siblings[pair].block = -1
                } else if block & 4 == 0 && wanted[block | 4] {
                    siblings[pair].spans.removeAll(keepingCapacity:true)
                    siblings[pair].block = block | 4
                    try spans(tiles[tile]..<tiles[tile + 1], wx, wy) { x,y,zs,face in
                        fill(x,y,zs,face)
                        if siblings[pair].spans.count < spanLimit {
                            siblings[pair].spans.append((x,y,zs,face))
                        } else {
                            siblings[pair].block = -1
                        }
                    }
                } else {
                    try spans(tiles[tile]..<tiles[tile + 1], wx, wy, fill)
                }
                // The edit log, in order, over this block and its margin. Each
                // step repeats `Solid.fill` and visits cells in the same order.
                for (step, pair) in zip(edits, shapes).enumerated() {
                    let (edit, shape) = pair
                    guard let xs = clamp(shape.xs, wx), let ys = clamp(shape.ys, wy), let zs = clamp(shape.zs, wz) else { continue }
                    let accent = (edit.effectiveMaterial ?? .amber).color
                    for z in zs { for y in ys { for x in xs {
                        let p = D(Double(x) + 0.5, Double(y) + 0.5, Double(z) + 0.5)
                        guard shape.intersects(p) else { continue }
                        let at = slot(x, y, z)
                        if edit.operation.isCut {
                            guard occupied[at] else { continue }
                            occupied[at] = false
                            if at <= local {
                                if let collecting, collecting.index == step {
                                    try collecting.include(key:Grid.morton(x,y,z),surface:samples[at])
                                }
                                stats.removed += 1
                                stats.impacts[step].include(SIMD3(x,y,z))
                            }
                            for axis in 0...2 { for sign in [-1, 1] {
                                var q = SIMD3(x, y, z)
                                q[axis] += sign
                                guard [wx, wy, wz][axis].contains(q[axis]) else { continue }
                                let neighbor = slot(q.x, q.y, q.z)
                                if occupied[neighbor] { samples[neighbor].normal = -shape.normal(D(q) + D(repeating: 0.5)) }
                            } }
                        } else if edit.operation.isPaint {
                            guard occupied[at] else { continue }
                            let changed = samples[at].applyPaint(edit,accent:accent)
                            if at <= local {
                                stats.painted += 1
                                stats.impacts[step].include(SIMD3(x,y,z),changed:changed)
                            }
                        } else if !occupied[at] {
                            occupied[at] = true
                            samples[at] = Surface(color: accent, normal: shape.normal(p))
                            if at <= local {
                                stats.added += 1
                                stats.impacts[step].include(SIMD3(x,y,z))
                            }
                        }
                    } } }
                }
            }
            occupied.collect(into:&keys)
            if let faces {
                // Count only occupied slots. Scatter backwards from cumulative
                // ends so coincident faces remain in the original source order.
                for at in hitSlots { firsts[Int(at)] += 1 }
                var end = 0
                for key in keys {
                    end += firsts[key]
                    firsts[key] = end
                }
                ordered.removeAll(keepingCapacity:true)
                ordered.append(contentsOf:repeatElement(0,count:hitFaces.count))
                for i in hitSlots.indices.reversed() {
                    let at = Int(hitSlots[i])
                    firsts[at] -= 1
                    ordered[firsts[at]] = hitFaces[i]
                }
                for (i,key) in keys.enumerated() {
                    let limit = i+1 < keys.count ? firsts[keys[i+1]] : ordered.count
                    try faces.append(ordered[firsts[key]..<limit])
                    firsts[key] = 0
                }
                hitSlots.removeAll(keepingCapacity: true)
                hitFaces.removeAll(keepingCapacity: true)
            }
            try assembler.add(block, keys) { key in
                samples[key].packed
            }
        }
        guard assembler.leaves > 0 else {
            throw StudioError(edits.isEmpty ? "Scene contains only degenerate triangles."
                              : "The edits remove the entire scene. Undo the last edit or reduce its size.")
        }
        let file = try assembler.finish(header: { nodes, leaves, chunks in
            var header = Data("SVOB".utf8)
            header.append(words([1, 128, depth, nodes, leaves, chunks]))
            header.append(words([frame.cell, frame.base.x, frame.base.y, frame.base.z].map { Int($0.bitPattern) }))
            header.append(words([128, 128 + nodes * 8, 128 + (nodes + leaves) * 8, source.count]))
            header.append(contentsOf: repeatElement(UInt8(0), count: 128 - header.count))
            return header
        }, emit: emit)
        return PartitionedReport(depth: depth, leaves: assembler.leaves, nodes: file.nodes, chunks: file.chunks,
                                 partitions: visited, candidates: candidates, references: references,
                                 largestPartition: assembler.largest, bytes: file.bytes, solid: solid ? stats : nil,
                                 gpuRechecks: voxelizer?.rechecks, gpuBatches: voxelizer?.batches ?? 0)
    }
}
