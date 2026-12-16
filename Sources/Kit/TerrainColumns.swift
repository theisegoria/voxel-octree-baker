import Foundation

/// Run lengths from the Y=0 base. Each source support sample owns 1 m².
struct TerrainColumns {
    struct Column {
        let rock, soil, top: Int
        func material(_ y: Int) -> Int { y < rock ? 0 : (y < soil ? 1 : 2) }
    }
    // Lower 32 bits are packed sRGB + roughness. Upper bytes encode +Y,
    // nonmetallic, zero emission in SVOB's existing octahedral attribute layout.
    static let palette: [UInt64] = [0x0000ff80dc6a625d,0x0000ff80c4446388,0x0000ff80b577b3df]
    static let singlePassLimit = 8_000_000
    static func quantise(_ cm: Int, edge: Int) -> Int { (cm*2+edge)/(2*edge) }
    static let cellSizes = [100,50,25,20,10,5,4,2,1]
    let source: TerrainSource
    let ledger: TerrainDigLedger
    let sub, depth, side, leafCount: Int
    let digs, removedCM, removedVoxels, maximumErrorCM: Int
    let columns: [Column]
    let mip: [[UInt16]]

    /// The partitioned baker passes its own leaf limit. The one-pass encoder keeps eight million.
    init(_ project: Project, leafLimit: Int = Self.singlePassLimit) throws {
        guard let source = project.terrain else { throw StudioError("A terrain bundle is required.") }
        guard let edge = Int(exactly:project["cell"]), Self.cellSizes.contains(edge) else {
            throw StudioError("Terrain cell size must be 100, 50, 25, 20, 10, 5, 4, 2 or 1 cm.")
        }
        let cuts = project.terrainDigs ?? []
        let ledger = try TerrainDigLedger(source: source, edge: edge, digs: cuts)
        // A deep cut may leave a shallow grid that fits even when its original
        // column did not. TRN1 still has only 32 bits for all removed cells.
        guard UInt32(exactly: ledger.totals.removedVoxels) != nil else {
            throw StudioError("Too many removed voxels for terrain metadata. Increase cell size or select a smaller area.")
        }
        let sub = 100/edge, width = source.width
        guard width*sub <= 1024 else { throw StudioError("Terrain exceeds 1024 cells per axis. Increase cell size.") }
        func quantise(_ cm: Int) -> Int { Self.quantise(cm,edge:edge) }
        var columns = [Column]()
        columns.reserveCapacity(width*width)
        var leaves = 0, worst = 0, extent = width*sub
        for i in 0..<(width*width) {
            if i%4096 == 0 { try Task.checkCancellation() }
            let ground = source.value(source.height,i)
            let cut = ledger.lowered[i] ?? 0
            let top = quantise(ground-cut)
            let rock = source.value(source.bedrock,i)
            let soil = rock+source.value(source.soil,i)
            columns.append(Column(rock:quantise(rock),soil:quantise(soil),top:top))
            worst = max(worst,abs(top*edge-(ground-cut)))
            extent = max(extent,top)
            leaves += top*sub*sub
            guard extent <= 1024, leaves <= leafLimit else {
                throw StudioError("Terrain exceeds the 1024-cell axis or eight-million-leaf budget. Increase cell size or split the source.")
            }
        }
        guard leaves > 0 else { throw StudioError("No ground remains at this resolution. Reduce the cut or choose smaller cells.") }
        var depth = 1
        while 1 << depth < extent { depth += 1 }
        let side = 1 << depth
        var base = [UInt16](repeating:0,count:side*side)
        for z in 0..<(width*sub) {
            for x in 0..<(width*sub) {
                base[z*side+x] = UInt16(columns[(z/sub)*width+x/sub].top)
            }
        }
        // An octant is occupied iff a column in its footprint rises above its base.
        var mip = [base], n = side
        while n > 1 {
            let previous = mip[mip.count-1]
            var coarse = [UInt16](repeating:0,count:n*n/4)
            for z in 0..<(n/2) { for x in 0..<(n/2) {
                let i = 2*z*n+2*x
                coarse[z*(n/2)+x] = max(previous[i],previous[i+1],previous[i+n],previous[i+n+1])
            } }
            mip.append(coarse)
            n /= 2
        }
        self.source = source
        self.ledger = ledger
        self.columns = columns
        self.mip = mip
        self.depth = depth
        self.sub = sub
        self.side = side
        self.digs = cuts.count
        self.removedCM = ledger.totals.groundL / 10
        self.removedVoxels = ledger.totals.removedVoxels
        self.maximumErrorCM = worst
        self.leafCount = leaves
    }

    /// Exact v1 layout, including the directory, without visiting any voxels.
    /// A square's maximum top determines the number of occupied cubes stacked
    /// above it because every column is solid from zero to its remaining top.
    struct Layout {
        let levels: [Int]
        let leaves: Int
        var nodes: Int { levels.reduce(0,+) }
        var residentNodes: Int { levels.prefix(6).reduce(0,+) }
        var chunks: Int { levels.count > 6 ? 1 + levels[5] : 1 }
        var bytes: Int { 128 + (nodes + leaves) * 8 + chunks * 24 }
    }

    var layout: Layout {
        var levels = [Int]()
        levels.reserveCapacity(depth)
        for shift in (1...depth).reversed() {
            let mask = (1 << shift) - 1
            var count = 0
            for top in mip[shift] { count += (Int(top) + mask) >> shift }
            levels.append(count)
        }
        return Layout(levels:levels,leaves:leafCount)
    }

    func encode() throws -> Data {
        struct Node {
            let slot, level, prefix, x, y, z: Int
        }
        var nodes: [UInt64] = [0], attributes = [UInt64](), records = [UInt32](), deferred = [Node]()
        let plan = layout
        guard plan.bytes <= Int(UInt32.max) else { throw PartitionedBake.Assembler.tooLarge }
        nodes.reserveCapacity(plan.nodes)
        records.reserveCapacity(plan.chunks*6)
        attributes.reserveCapacity(leafCount)
        func populate(_ parent: Node, resident: Bool) throws {
            if resident && parent.level == 5 && depth > 6 {
                deferred.append(parent)
                return
            }
            if parent.slot % 4096 == 0 { try Task.checkCancellation() }
            let shift = depth-parent.level-1, childSide = side >> shift
            let heights = mip[shift]
            let leaf = shift == 0
            let start = leaf ? attributes.count : nodes.count
            var mask = 0
            for k in 0..<8 {
                let x = parent.x*2+(k&1), y = parent.y*2+((k>>1)&1), z = parent.z*2+(k>>2)
                guard Int(heights[z*childSide+x]) > y << shift else { continue }
                mask |= 1 << k
                if leaf {
                    let column = columns[(z/sub)*source.width+x/sub]
                    attributes.append(Self.palette[column.material(y)].littleEndian)
                } else { nodes.append(0) }
            }
            nodes[parent.slot] = (UInt64(mask | (leaf ? mask<<8 : 0)) | (UInt64(start)<<32)).littleEndian
            if !leaf {
                var slot = start
                for k in 0..<8 where mask & (1<<k) != 0 {
                    let child = Node(slot:slot,level:parent.level+1,prefix:parent.prefix*8+k,
                                     x:parent.x*2+(k&1),y:parent.y*2+((k>>1)&1),z:parent.z*2+(k>>2))
                    try populate(child,resident:resident)
                    slot += 1
                }
            }
        }
        func record(_ prefix:Int, _ level:Int, _ node:Int, _ sample:Int) {
            for number in [prefix,level,node,nodes.count-node,sample,attributes.count-sample] {
                records.append(UInt32(number).littleEndian)
            }
        }
        try populate(Node(slot:0,level:0,prefix:0,x:0,y:0,z:0),resident:true)
        record(0,0,0,0)
        for root in deferred {
            let n = nodes.count, a = attributes.count
            try populate(root,resident:false)
            record(root.prefix,5,n,a)
        }
        guard nodes.count == plan.nodes, attributes.count == leafCount, records.count == plan.chunks*6 else {
            throw StudioError("Terrain traversal did not match the calculated tree layout.")
        }
        var data = header(nodes:nodes.count,chunks:records.count/6)
        data.reserveCapacity(plan.bytes)
        nodes.withUnsafeBytes { data.append(contentsOf:$0) }
        attributes.withUnsafeBytes { data.append(contentsOf:$0) }
        records.withUnsafeBytes { data.append(contentsOf:$0) }
        return data
    }

    /// The 128 header bytes with TRN1 provenance, for a tree of `nodes` nodes.
    private func header(nodes: Int, chunks: Int) -> Data {
        var data = Data("SVOB".utf8)
        func append(_ value: Int) {
            var v = UInt32(value).littleEndian
            withUnsafeBytes(of:&v) { data.append(contentsOf:$0) }
        }
        for v in [1,128,depth,nodes,leafCount,chunks] { append(v) }
        for f:Float in [1/Float(sub),Float(source.bounds.x)-0.5,0,Float(source.bounds.z)-0.5] { append(Int(f.bitPattern)) }
        for v in [128,128+nodes*8,128+(nodes+leafCount)*8,0] { append(v) }
        data.append(contentsOf:"TRN1".utf8)
        data.append(source.digest)
        for v in [source.width,sub,source.minor,removedCM,removedVoxels,digs,source.mapWidth ?? 0,0] { append(v) }
        return data
    }

    /// The same file as `encode`, one depth-five block at a time. A block is
    /// occupied when the height mip says a column rises into it. Its cells come
    /// straight from the column tops, so only one block is ever resident.
    func partitioned(spools: URL?, leafLimit: Int?, dry: Bool, emit: (Data) throws -> Void) throws -> PartitionedReport {
        try Task.checkCancellation()
        if let leafLimit, leafCount > leafLimit {
            throw StudioError("This partitioned scene is too large to hold in memory. Export it from the Mesh view or with svo-bake bake.")
        }
        guard depth > 6 else {
            let bytes = try encode()
            let tree = try Octree(data:bytes)
            try emit(bytes)
            return PartitionedReport(depth:depth,leaves:tree.leaves,nodes:tree.nodes,chunks:tree.chunks,partitions:1,
                                     candidates:0,references:0,largestPartition:tree.leaves,bytes:bytes.count,solid:nil)
        }
        // Check the complete layout before creating either spool. A file can
        // exceed the format limit even when all its attributes fit in 4 GiB.
        let plan = layout
        guard plan.bytes <= Int(UInt32.max) else { throw PartitionedBake.Assembler.tooLarge }
        let levels = depth-5, edge = 1 << levels, local = (1 << (3*levels))-1
        let tops = mip[0], coarse = mip[levels]
        let offsets = (0...local).map { Grid.position($0) }
        let assembler = try PartitionedBake.Assembler(depth:depth,spools:spools,leafLimit:leafLimit,dry:dry)
        // An entire block below every remaining bedrock ceiling can use one
        // attribute. Include every touched metre even when a metre contains
        // a non-power-of-two number of voxels. Partial edge blocks stay zero.
        var rock = [Int](repeating:0,count:32*32)
        let across = source.width*sub/edge
        for z in 0..<across {
            try Task.checkCancellation()
            for x in 0..<across {
                var minimum = side
                for row in (z*edge/sub)...(((z+1)*edge-1)/sub) {
                    for col in (x*edge/sub)...(((x+1)*edge-1)/sub) {
                        let c = columns[row*source.width+col]
                        minimum = min(minimum,c.top,c.rock)
                    }
                }
                rock[z*32+x] = minimum
            }
        }
        var keys = [Int](), visited = 0
        for block in 0..<32768 {
            let place = Grid.position(block)
            guard Int(coarse[place.z*32+place.x]) > place.y << levels else { continue }
            try Task.checkCancellation()
            visited += 1
            let corner = place &* edge
            if rock[place.z*32+place.x] >= corner.y+edge {
                try assembler.fill(block,with:Self.palette[0])
                continue
            }
            keys.removeAll(keepingCapacity:true)
            for key in 0...local {
                let p = corner &+ offsets[key]
                if Int(tops[p.z*side+p.x]) > p.y { keys.append(key) }
            }
            try assembler.add(block,keys) { key in
                let p = corner &+ offsets[key]
                return Self.palette[columns[(p.z/sub)*source.width+p.x/sub].material(p.y)]
            }
        }
        guard assembler.leaves == leafCount else { throw StudioError("Terrain traversal lost occupied voxels.") }
        let file = try assembler.finish(header:{ nodes,_,chunks in header(nodes:nodes,chunks:chunks) },emit:emit)
        guard file.nodes == plan.nodes, file.chunks == plan.chunks, file.bytes == plan.bytes else {
            throw StudioError("Terrain traversal did not match the calculated tree layout.")
        }
        return PartitionedReport(depth:depth,leaves:leafCount,nodes:file.nodes,chunks:file.chunks,partitions:visited,
                                 candidates:0,references:0,largestPartition:assembler.largest,bytes:file.bytes,solid:nil)
    }

    /// Exhaustively walk the serialized tree. Validate each occupied coordinate
    /// against the source intervals, independently from the encoder's height mip.
    func comparison(partitioned: Bool = false) throws -> [String:Any] {
        let tree: Octree, report: PartitionedReport?
        if partitioned {
            (tree,report) = try MappedBake.emitted { try self.partitioned(spools:$0,leafLimit:nil,dry:false,emit:$1) }
        } else { (tree,report) = (try Octree(data:encode()),nil) }
        var counts = [0,0,0]
        try tree.bytes.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            func visit(_ index:Int, _ level:Int, _ x:Int, _ y:Int, _ z:Int) throws {
                if index%4096 == 0 { try Task.checkCancellation() }
                let at = 128+index*8
                var child = Int(UInt32(littleEndian:buffer.loadUnaligned(fromByteOffset:at+4,as:UInt32.self)))
                for k in 0..<8 where buffer[at] & (1<<k) != 0 {
                    let a = 2*x+(k&1), b = 2*y+((k>>1)&1), c = 2*z+(k>>2)
                    if level+1 == depth {
                        guard a < source.width*sub, c < source.width*sub else { throw StudioError("Unexpected terrain column.") }
                        let column = columns[(c/sub)*source.width+a/sub]
                        let material = column.material(b)
                        let raw = buffer.loadUnaligned(fromByteOffset:tree.attributeStart+child*8,as:UInt64.self)
                        guard b < column.top, UInt64(littleEndian:raw) == Self.palette[material] else {
                            throw StudioError("Incorrect terrain support or material.")
                        }
                        counts[material] += 1
                    } else { try visit(child,level+1,a,b,c) }
                    child += 1
                }
            }
            try visit(0,0,0,0,0)
        }
        guard counts.reduce(0,+) == leafCount else { throw StudioError("Incomplete terrain coverage.") }
        var result = tree.terrainMetadata
        if let water = source.water {
            var wet = 0, litres = 0, peak = 0
            for i in columns.indices {
                let depth = source.value(water,i)
                if depth > 0 { wet += 1 }
                litres += depth
                peak = max(peak,depth)
            }
            result["initial_water_litres"] = litres
            result["remaining_water_litres"] = litres - (ledger.totals.drainedL ?? 0)
            result["wet_columns"] = wet
            result["max_initial_depth_mm"] = peak
        }
        result["source_columns"] = columns.count
        result["occupied_cells"] = leafCount
        result["bedrock_cells"] = counts[0]
        result["soil_cells"] = counts[1]
        result["sediment_cells"] = counts[2]
        result["max_height_error_cm"] = maximumErrorCM
        result.merge(ledger.totals.report) { value, _ in value }
        result["changed_columns"] = ledger.lowered.count
        result["removed_voxel_litres"] = Double(removedVoxels)*1000/Double(sub*sub*sub)
        if let report {
            result["partitions"] = report.partitions
            result["largest_partition_cells"] = report.largestPartition
            result["svob_bytes"] = report.bytes
        }
        return result
    }
}

extension Octree {
    var terrainMetadata: [String:Any] {
        func word(_ offset:Int) -> Int {
            bytes.withUnsafeBytes { Int(UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:offset,as:UInt32.self))) }
        }
        let digest = bytes[64..<96].map { String(format:"%02x",$0) }.joined()
        if bytes[60..<64].elementsEqual("TRV1".utf8) {
            var metadata: [String:Any] = ["manifest_sha256":digest,"terrain_width":word(96),"subdivisions_per_volume_cell":word(100),
                    "terrain_minor":word(104),"volume_cell_mm":word(108),"brick_count":word(112),
                    "dense_brick_count":word(116)]
            if word(120) != 0 {
                metadata["cut_count"] = word(120)
                metadata["removed_cells"] = word(124)
            }
            return metadata
        }
        guard bytes[60..<64].elementsEqual("TRN1".utf8) else { return [:] }
        var metadata: [String:Any] = ["manifest_sha256":digest,
                "terrain_width":word(96),"subdivisions_per_m":word(100),"terrain_minor":word(104),
                "removed_ground_cm":word(108),"removed_cells":word(112),"dig_count":word(116)]
        if word(120) != 0 {
            metadata["source_width"] = word(120)
            metadata["region_x"] = origin.x + 0.5
            metadata["region_z"] = origin.z + 0.5
        }
        return metadata
    }
}
