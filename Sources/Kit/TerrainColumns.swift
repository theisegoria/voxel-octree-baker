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
    static let cellSizes = [100,50,25,20,10,5,4,2,1]
    let source: TerrainSource
    let sub, depth, side, leafCount: Int
    let digs, removedCM, removedVoxels, maximumErrorCM: Int
    let columns: [Column]
    let mip: [[UInt16]]

    init(_ project: Project) throws {
        guard let source = project.terrain else { throw StudioError("A terrain bundle is required.") }
        guard let edge = Int(exactly:project["cell"]), Self.cellSizes.contains(edge) else {
            throw StudioError("Terrain cell size must be 100, 50, 25, 20, 10, 5, 4, 2 or 1 cm.")
        }
        let cuts = project.terrainDigs ?? []
        try source.validateDigs(cuts)
        let sub = 100/edge, width = source.width
        guard width*sub <= 1024 else { throw StudioError("Terrain exceeds 1024 cells per axis. Increase cell size.") }
        var changes = [Int:Int]()
        for cut in cuts { changes[cut.z*width+cut.x,default:0] += cut.depthCM }
        func quantise(_ cm: Int) -> Int { (cm*2+edge)/(2*edge) }
        var columns = [Column]()
        columns.reserveCapacity(width*width)
        var leaves = 0, removedCM = 0, removed = 0, worst = 0, extent = width*sub
        for i in 0..<(width*width) {
            if i%4096 == 0 { try Task.checkCancellation() }
            let ground = source.value(source.height,i)
            let cut = min(ground,changes[i] ?? 0)
            let top = quantise(ground-cut)
            let rock = source.value(source.bedrock,i)
            let soil = rock+source.value(source.soil,i)
            columns.append(Column(rock:quantise(rock),soil:quantise(soil),top:top))
            removedCM += cut
            removed += (quantise(ground)-top)*sub*sub
            worst = max(worst,abs(top*edge-(ground-cut)))
            extent = max(extent,top)
            leaves += top*sub*sub
            guard extent <= 1024, leaves <= 8_000_000 else {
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
        self.columns = columns
        self.mip = mip
        self.depth = depth
        self.sub = sub
        self.side = side
        self.digs = cuts.count
        self.removedCM = removedCM
        self.removedVoxels = removed
        self.maximumErrorCM = worst
        self.leafCount = leaves
    }

    func encode() throws -> Data {
        struct Node {
            let slot, level, prefix, x, y, z: Int
        }
        var nodes: [UInt64] = [0], attributes = [UInt64](), records = [UInt32](), deferred = [Node]()
        nodes.reserveCapacity(leafCount/5)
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
        guard attributes.count == leafCount else { throw StudioError("Terrain traversal lost occupied voxels.") }
        var data = Data("SVOB".utf8)
        func append(_ value: Int) {
            var v = UInt32(value).littleEndian
            withUnsafeBytes(of:&v) { data.append(contentsOf:$0) }
        }
        for v in [1,128,depth,nodes.count,leafCount,records.count/6] { append(v) }
        for f:Float in [1/Float(sub),-0.5,0,-0.5] { append(Int(f.bitPattern)) }
        for v in [128,128+nodes.count*8,128+(nodes.count+leafCount)*8,0] { append(v) }
        data.append(contentsOf:"TRN1".utf8)
        data.append(source.digest)
        for v in [source.width,sub,source.minor,removedCM,removedVoxels,digs,0,0] { append(v) }
        nodes.withUnsafeBytes { data.append(contentsOf:$0) }
        attributes.withUnsafeBytes { data.append(contentsOf:$0) }
        records.withUnsafeBytes { data.append(contentsOf:$0) }
        return data
    }

    /// Exhaustively walk the serialized tree. Validate each occupied coordinate
    /// against the source intervals, independently from the encoder's height mip.
    func comparison() throws -> [String:Any] {
        let tree = try Octree(data:encode())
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
        result["source_columns"] = columns.count
        result["occupied_cells"] = leafCount
        result["bedrock_cells"] = counts[0]
        result["soil_cells"] = counts[1]
        result["sediment_cells"] = counts[2]
        result["max_height_error_cm"] = maximumErrorCM
        result["removed_ground_litres"] = removedCM*10
        result["removed_voxel_litres"] = Double(removedVoxels)*1000/Double(sub*sub*sub)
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
            return ["manifest_sha256":digest,"terrain_width":word(96),"subdivisions_per_volume_cell":word(100),
                    "terrain_minor":word(104),"volume_cell_mm":word(108),"brick_count":word(112),
                    "dense_brick_count":word(116)]
        }
        guard bytes[60..<64].elementsEqual("TRN1".utf8) else { return [:] }
        return ["manifest_sha256":bytes[64..<96].map { String(format:"%02x",$0) }.joined(),
                "terrain_width":word(96),"subdivisions_per_m":word(100),"terrain_minor":word(104),
                "removed_ground_cm":word(108),"removed_cells":word(112),"dig_count":word(116)]
    }
}
