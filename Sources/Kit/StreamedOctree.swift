import Foundation
import SVOReader

extension OctreeStreamInfo {
    var materialBytes: [[UInt8]] {
        interiorMaterials.map {
            [$0.red, $0.green, $0.blue, $0.roughness, $0.normalX, $0.normalY, $0.metalness, $0.emission]
        }
    }
}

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
    /// The one validated canonical tree, shared with the preview and exports.
    let tree: Octree
    var flattened: Data { tree.bytes }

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
    private static func payloads(_ tree: Octree) throws -> [Int:Chunk] {
        let v1 = tree.bytes
        let directory = 128 + (tree.nodes + tree.leaves) * 8, attributes = 128 + tree.nodes * 8
        var result = [Int:Chunk]()
        result.reserveCapacity(tree.chunks)
        for index in 0..<tree.chunks {
            if index & 255 == 0 { try Task.checkCancellation() }
            let at = directory + index * 24
            let firstNode = v1.svobWord(at + 8), nodes = v1.svobWord(at + 12)
            let firstLeaf = v1.svobWord(at + 16), leaves = v1.svobWord(at + 20)
            var chunk = Array(v1[(128 + firstNode * 8)..<(128 + (firstNode + nodes) * 8)])
            if index == 0 {
                if tree.depth > 6 { try links(chunk, nodes: nodes) { at, _ in put(&chunk, at + 4, 0) } }
            } else {
                for at in stride(from: 0, to: chunk.count, by: 8) {
                    put(&chunk, at + 4, word(chunk, at + 4) - (chunk[at + 1] == 0 ? firstNode : firstLeaf))
                }
            }
            chunk += v1[(attributes + firstLeaf * 8)..<(attributes + (firstLeaf + leaves) * 8)]
            result[index == 0 ? -1 : v1.svobWord(at)] = Chunk(nodes:nodes,leaves:leaves,bytes:Data(chunk))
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
        if let previous, !previous.sharesGrid(with: tree) {
            throw StudioError("The grid changed since the previous stream. Start a new stream without --previous.")
        }
        return try pack(header:v1, solid:solid, materials:materials, previous:previous, live:payloads(tree))
    }

    struct Chunk {
        let nodes, leaves: Int
        let bytes: Data
    }

    /// The full and incremental writers share the generation and tombstone rules.
    /// Unmodified ranges can borrow slices of the previous stream until publication.
    private static func pack(header v1: [UInt8], solid: Bool, materials: [[UInt8]],
                             previous: StreamedOctree?, live: [Int:Chunk]) throws -> Data {
        var old = [Int:Entry]()
        if let previous {
            for e in previous.entries { old[e.level == 0 ? -1 : e.prefix] = e }
        }
        // Mesh face counts and terrain provenance can change without altering
        // a payload. Publish a new header and keep the existing chunk versions.
        var changed = previous.map {
            $0.solid != solid || $0.materials != materials || !$0.bytes[56..<128].elementsEqual(v1[56..<128])
        } ?? true
        let generation = (previous?.generation ?? 0) + 1
        let keys = Set(live.keys).union(old.keys).sorted()
        let table = headerLength + keys.count * entryLength
        var offset = table + materials.count * 8
        var directory = [UInt32](), nodes = 0, leaves = 0
        directory.reserveCapacity(keys.count * entryLength / 4)
        for prefix in keys {
            let chunk = live[prefix], prior = old[prefix]
            let kept: Bool
            if let previous, let prior, let chunk {
                kept = !prior.isEmpty && prior.nodes == chunk.nodes && prior.leaves == chunk.leaves &&
                    previous.bytes[prior.offset..<(prior.offset + prior.byteCount)] == chunk.bytes
            } else { kept = chunk == nil && prior?.isEmpty == true }
            if !kept { changed = true }
            let checksum = kept ? prior!.crc : chunk.map { EditLog.checksum($0.bytes) } ?? 0
            guard offset <= Int(UInt32.max), kept || generation <= Int(UInt32.max) else {
                throw StudioError("The SVOB version 2 size or generation limit was reached. Start a smaller, new stream.")
            }
            directory.append(UInt32(max(0,prefix)).littleEndian)
            directory.append(UInt32(prefix < 0 ? 0 : 5).littleEndian)
            directory.append(UInt32(kept ? prior!.version : generation).littleEndian)
            directory.append(UInt32(chunk == nil ? 0 : offset).littleEndian)
            directory.append(UInt32(chunk?.nodes ?? 0).littleEndian)
            directory.append(UInt32(chunk?.leaves ?? 0).littleEndian)
            directory.append(checksum.littleEndian)
            directory.append(0)
            nodes += chunk?.nodes ?? 0
            leaves += chunk?.leaves ?? 0
            offset += chunk?.bytes.count ?? 0
        }
        if let previous, !changed { return previous.bytes }
        guard generation <= Int(UInt32.max), offset <= Int(UInt32.max) else {
            throw StudioError("The SVOB version 2 size or generation limit was reached. Start a smaller, new stream.")
        }
        var middle = directory.withUnsafeBytes { Data($0) }
        for material in materials { middle.append(contentsOf:material) }
        var header = Array("SVOB".utf8) + words([2,headerLength,word(v1,12),nodes,leaves,keys.count])
        header += v1[28..<44]
        header += words([headerLength,table,table + materials.count * 8])
        header += v1[56..<128]
        header += words([solid ? 1 : 0,generation,materials.count,live.count,offset,Int(EditLog.checksum(middle)),0])
        header += words([Int(crc(header))])
        var file = Data(capacity:offset)
        file.append(contentsOf:header)
        file.append(middle)
        for key in keys { if let chunk = live[key] { file.append(chunk.bytes) } }
        return file
    }

    /// A preview and a file can have independent edit histories. Keep the live
    /// payloads, resolving versions and deletions against the file being saved.
    func republished(over destination: StreamedOctree?) throws -> StreamedOctree {
        if destination?.bytes == bytes { return self }
        var live = [Int:Chunk]()
        for entry in entries where !entry.isEmpty {
            let id = entry.level == 0 ? -1 : entry.prefix
            let data = bytes[entry.offset..<(entry.offset + entry.byteCount)]
            live[id] = Chunk(nodes:entry.nodes,leaves:entry.leaves,bytes:data)
        }
        let file = try Self.pack(header:Array(flattened.prefix(128)),solid:solid,
                                 materials:materials,previous:destination,live:live)
        return try StreamedOctree(data:file)
    }

    func replacing(_ edits: [Int:[Int:UInt64]]) throws -> StreamedOctree {
        guard !edits.isEmpty else { return self }
        let builder = try PartitionedBake.Assembler(depth:depth,spools:nil,leafLimit:nil,dry:false)
        var active = [Int:Chunk](), masks = [Int:UInt8]()
        let root = entries[0]
        let resident = Array(bytes[root.offset..<(root.offset + root.byteCount)])
        try Self.links(resident,nodes:root.nodes) { at, prefix in masks[prefix] = resident[at] }
        for e in entries.dropFirst() where !e.isEmpty && edits[e.prefix] == nil {
            active[e.prefix] = Chunk(nodes:e.nodes,leaves:e.leaves,bytes:bytes[e.offset..<(e.offset+e.byteCount)])
        }
        for (prefix, cells) in edits where !cells.isEmpty {
            try Task.checkCancellation()
            let result = builder.localChunk(cells)
            masks[prefix] = result.mask
            active[prefix] = result.chunk
        }
        let keys = active.keys.sorted()
        guard !keys.isEmpty else { throw StudioError("The edits remove the entire scene. Undo the last edit or reduce its size.") }
        let top = PartitionedBake.Assembler.resident(keys) { index,_ in (masks[keys[index]]!,0) }
        active[-1] = Chunk(nodes:top.count,leaves:0,bytes:top.withUnsafeBytes { Data($0) })
        return try StreamedOctree(data: Self.pack(header:Array(flattened.prefix(128)),solid:solid,
                                                   materials:materials,previous:self,live:active))
    }

    /// Same depth, cell size and origin, bit for bit.
    func sharesGrid(with tree: Octree) -> Bool {
        depth == tree.depth && Array(bytes.prefix(44).suffix(16)) == Array(tree.bytes.prefix(44).suffix(16))
    }

    init(data: Data) throws {
        guard Self.isStreamed(data), let file = try? OctreeFile(sharing: data), let info = file.stream else {
            throw StudioError("Invalid or unsupported SVOB file.")
        }
        depth = file.depth
        generation = info.generation
        solid = info.solid
        materials = info.materialBytes
        entries = info.directory
        bytes = data.startIndex == 0 ? data : Data(data)
        tree = Octree(validated:file)
    }
}

/// Immutable binding between a validated recipe, its edit budget and a stream.
/// A grid match alone cannot prove that a file represents the intended mesh.
public struct SolidPublication: Sendable {
    let state: SolidPaint
    let stream: StreamedOctree
    public let rebuiltPrefixes: Set<Int>
    public var bytes: Data { stream.bytes }
    public var generation: Int { stream.generation }
    public var removedCells: Int { state.stats.removed }

    public init(_ project: Project, previous: Data? = nil) throws {
        guard project.solid == true, !project.isOctree, !project.isTerrain else {
            throw StudioError("Use a closed source mesh with solid interiors to start an editable stream.")
        }
        let (tree, stats) = try Engine.bakeWithStats(project)
        guard let stats, tree.leaves <= PartitionedBake.residentLeafLimit else {
            throw StudioError("Use a smaller solid mesh or export a partitioned snapshot.")
        }
        let materials = try Solid.interiorMaterials(Triangle.scene(project))
        let base: StreamedOctree
        if let previous {
            base = try StreamedOctree(data:previous)
            guard base.solid, base.materials == materials, base.flattened == tree.bytes else {
                throw StudioError("The previous stream does not match the solid recipe. Supply the matching recipe or use --full-rebuild.")
            }
        } else {
            base = try StreamedOctree(data:StreamedOctree.encode(tree,solid:true,materials:materials))
        }
        self.init(state:SolidPaint(recipe:project,tree:base.tree,stats:stats),stream:base)
    }

    init(state: SolidPaint, stream: StreamedOctree, rebuilt: Set<Int> = []) {
        self.state = state
        self.stream = stream
        rebuiltPrefixes = rebuilt
    }

    public func appending(_ edits: [VolumeEdit], fullRebuild: Bool = false) throws -> Self {
        var next = state.recipe
        let all = (next.edits ?? []) + edits
        try VolumeEdit.validate(all)
        next.edits = all
        let tree = state.tree, levels = tree.depth - 5
        func rebuild() throws -> Self {
            let (baked, stats) = try Engine.bakeWithStats(next)
            guard let stats, baked.leaves <= PartitionedBake.residentLeafLimit else {
                throw StudioError("Use a smaller solid mesh or export a partitioned snapshot.")
            }
            let data = try StreamedOctree.encode(baked,solid:true,materials:stream.materials,previous:stream)
            let result = try StreamedOctree(data:data)
            return Self(state:SolidPaint(recipe:next,tree:result.tree,stats:stats),stream:result,
                        rebuilt:Set(result.entries.dropFirst().map(\.prefix)))
        }
        guard !fullRebuild, levels > 1 else { return try rebuild() }
        let side = 1 << tree.depth, shift = levels * 3, mask = (1 << shift) - 1
        let shapes = edits.map { EditShape($0,origin:tree.origin,cell:tree.cell,side:side) }
        var affected = Set<Int>()
        func window(_ r: ClosedRange<Int>) -> ClosedRange<Int> {
            (max(0,r.lowerBound-1) >> levels)...(min(side-1,r.upperBound+1) >> levels)
        }
        for shape in shapes {
            for z in window(shape.zs) { for y in window(shape.ys) { for x in window(shape.xs) {
                affected.insert(Grid.morton(x,y,z))
            } } }
        }
        // Bound transient dictionaries for very broad strokes on deep trees.
        guard affected.count * (mask+1) <= 2_000_000 else { return try rebuild() }
        var blocks = [Int:[Int:UInt64]]()
        var stats = state.stats, count = tree.leaves, work = SolidPaint.Work()
        // Earlier operations, including shell parity and cut normals, are already
        // materialised in the immutable attributes. Never re-quantise them.
        try tree.bytes.withUnsafeBytes { raw in
            try tree.visitLeaves(in:affected) { key,index in
                if index & 4095 == 0 { try Task.checkCancellation() }
                let value = raw.loadUnaligned(fromByteOffset:tree.attributeStart+index*8,as:UInt64.self)
                blocks[key >> shift,default:[:]][key & mask] = UInt64(littleEndian:value)
            }
        }
        var dirty = Set<Int>()
        func store(_ key: Int, _ value: UInt64?) {
            let block = key >> shift
            blocks[block,default:[:]][key & mask] = value
            dirty.insert(block)
        }
        let limit = next.partitioned == true ? PartitionedBake.residentLeafLimit : 2_000_000
        for (edit,shape) in zip(edits,shapes) {
            var impact = CellImpact(), budget = stats.remainingBudget
            let colour = (edit.effectiveMaterial ?? .amber).color
            let rgb = Surface(color:colour,normal:V3(0,1,0)).packed & 0x00ff_ffff
            work.candidates += shape.candidates
            try shape.visit(budget:&budget) { coordinate,key,p in
                let old = blocks[key >> shift]?[key & mask]
                if edit.operation.isCut {
                    guard old != nil else { return }
                    store(key,nil)
                    stats.removed += 1
                    count -= 1
                    impact.include(coordinate)
                    for axis in 0..<3 { for sign in [-1,1] {
                        var q = coordinate
                        q[axis] += sign
                        guard (0..<side).contains(q[axis]) else { continue }
                        let k = Grid.morton(q.x,q.y,q.z)
                        guard let neighbour = blocks[k >> shift]?[k & mask] else { continue }
                        let normal = -shape.normal(SIMD3<Double>(q) + SIMD3(repeating:0.5))
                        let bytes = Surface(color:.zero,normal:normal).packed
                        let channels: UInt64 = 0xffff << 32
                        store(k, (neighbour & ~channels) | (bytes & channels))
                    } }
                } else if edit.operation.isPaint {
                    guard let old else { return }
                    let value: UInt64
                    if let roughness = edit.roughness {
                        value = (old & ~(UInt64(255) << 24)) | (UInt64(roughness) << 24)
                    } else { value = (old & ~UInt64(0x00ff_ffff)) | rgb }
                    if value != old { store(key,value); work.leafWrites += 1 }
                    impact.include(coordinate,changed:value != old)
                    stats.painted += 1
                } else if old == nil {
                    count += 1
                    guard count <= limit else { throw StudioError("Edit exceeds the cell limit. Use a smaller brush or larger cells.") }
                    store(key,Surface(color:colour,normal:shape.normal(p)).packed)
                    stats.added += 1
                    impact.include(coordinate)
                }
            }
            stats.remainingBudget = budget
            stats.impacts.append(impact)
        }
        let updated = try stream.replacing(blocks.filter { dirty.contains($0.key) })
        work.prefixes = dirty
        let painted = edits.allSatisfy { $0.operation.isPaint }
        let cached = SolidPaint(recipe:next,tree:updated.tree,stats:stats,work:painted ? work : nil)
        return Self(state:cached,stream:updated,rebuilt:dirty)
    }
}
