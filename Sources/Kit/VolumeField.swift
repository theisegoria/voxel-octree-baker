import CryptoKit
import Foundation
import simd

public extension Project {
    /// A Terrain 1.3 bundle whose distance bricks are read directly.
    var isVolume: Bool { volume != nil }
    /// Voxel edges in centimetres that divide the volume cell evenly.
    var volumeCellSizes: [Double] { volume.map { VolumeField.cellSizes($0.cellM) } ?? [] }
    var volumeCellM: Double { volume?.cellM ?? 0 }
}

/// The manifest is Project.input. The ground raster and the three volume
/// members stay in the project, so a saved document needs no bookmarks.
struct VolumeSource: Codable, Equatable, Sendable {
    let width: Int
    let cellM: Double
    let digest: Data
    let height, index, sdf, material: Data

    static func importing(_ folder: URL, manifest: Data, into project: Project) throws -> Project {
        let assets = try StudioLink.VolumeAssets(folder:folder,manifest:manifest)
        let paths = StudioLink.VolumeAssets.paths
        guard let height = assets.files["height.u16"], let index = assets.files[paths[0]],
              let sdf = assets.files[paths[1]], let material = assets.files[paths[2]] else {
            throw StudioError("Incomplete or inconsistent Terrain 1.3 volume.")
        }
        let cellM = assets.summary.cellM
        var result = project
        result.setMorphPose(nil)
        result.solid = nil; result.metal = nil; result.partitioned = nil
        result.edits = nil; result.terrainDigs = nil; result.terrain = nil
        result["cell"] = VolumeField.cellSizes(cellM)[0]; result["scale"] = 1; result["fit"] = 0
        result.inputName = folder.lastPathComponent
        result.input = manifest
        result.name = folder.deletingPathExtension().lastPathComponent
        result.volume = VolumeSource(width:Int((Double(height.count)/2).squareRoot().rounded()),cellM:cellM,
                                     digest:Data(SHA256.hash(data:manifest)),
                                     height:height,index:index,sdf:sdf,material:material)
        try result.volume?.validate(result)
        // Build the field once so that an unusable bundle fails at import.
        _ = try VolumeField(result)
        return result
    }

    static func validateCuts(_ edits: [VolumeEdit]) throws {
        guard edits.allSatisfy({ [.cut,.cutBox,.cutCapsule].contains($0.operation) }) else {
            throw StudioError("Distance bricks support sphere, box and capsule cuts only.")
        }
        try VolumeEdit.validate(edits)
    }

    /// Repeat the bundle checks on the embedded copies. A saved project must
    /// not be able to pair one manifest with another bundle's bricks.
    func validate(_ project: Project) throws {
        guard let input = project.input, let name = project.inputName, name.lowercased().hasSuffix(".terrain"),
              project.terrain == nil, project.solid != true, project.metal != true,
              (project.terrainDigs ?? []).isEmpty,
              project["scale"] == 1, project["fit"] == 0 else {
            throw StudioError("Distance bricks use their own grid. Choose a cell size instead of solid, dig or mesh options.")
        }
        try Self.validateCuts(project.edits ?? [])
        let invalid = StudioError("Terrain volume dimensions, manifest hash or checksums are inconsistent.")
        guard input.count <= 1_048_576,
              let m = try? JSONDecoder().decode(StudioLink.VolumeAssets.Manifest.self,from:input) else { throw invalid }
        let v = m.volume
        guard m.format == "terrain", m.version == 1, m.versionMinor == 3, m.width == width, m.height == width,
              [65,129,257,513,1025,2049].contains(width), m.layout == "row-major-zx", m.byteOrder == "little",
              m.spacingMeters == 1, m.verticalMetersPerUnit == 0.01,
              v.schemaVersion == 1, v.brickSide == 8, v.cellM == cellM, [0.25,0.5,1,2].contains(cellM),
              digest == Data(SHA256.hash(data:input)),
              height.count == width*width*2, EditLog.checksum(height) == v.heightCRC32,
              v.members.map(\.path) == StudioLink.VolumeAssets.paths,
              zip(v.members,[index,sdf,material]).allSatisfy({ member,data in
                  member.bytes == data.count && member.crc32 == EditLog.checksum(data)
              }),
              sdf.count == v.denseBrickCount*1024, material.count == v.denseBrickCount*512 else { throw invalid }
    }
}

/// The signed field on its own lattice. Node [x, y, z] sits at that index
/// times the volume cell, with Y up from zero. A voxel is solid when the
/// trilinear field at its centre is zero or negative, the same sign rule as
/// the stored codes. At one voxel per cell the centres are the nodes.
struct VolumeField {
    typealias I = SIMD3<Int>
    static let band = 24576
    static let nodeBudget = 48_000_000, voxelBudget = 64_000_000, leafBudget = 8_000_000
    /// Slot 0 is ground. The three layer colours repeat, as in the bundle's mesh.
    static let palette = [V3(0.35,0.46,0.25),V3(0.58,0.44,0.32),V3(0.29,0.35,0.39),V3(0.72,0.64,0.49)]

    static func cellSizes(_ cellM: Double) -> [Double] {
        [1,2,4,8].map { cellM*100/$0 }.filter { $0 <= 100 }
    }
    static func color(_ slot: UInt8) -> V3 { palette[slot == 0 ? 0 : 1+(Int(slot)-1)%3] }
    static func code(_ cells: Double) -> Int16 { Int16((max(-3,min(3,cells))*8192).rounded()) }

    let source: VolumeSource
    let sub: Int
    /// Lattice node counts. X and Z cover the map. Y ends one layer above the last solid node.
    let nodes: I
    /// World lattice Y of the first stored row. Zero preserves legacy bakes.
    let minimumY: Int
    let brickCount, denseCount: Int
    private let codes: [Int16]
    private let slots: [UInt8]
    private let ground: [Double]
    private let lookup: [I:StudioLink.VolumeAssets.Index.Brick]
    private var cuts = VolumeCuts()

    var voxels: I { nodes &* sub }
    var cell: Float { Float(source.cellM/Double(sub)) }
    var origin: V3 { V3(Float(-source.cellM/2), Float((Double(minimumY)-0.5)*source.cellM), Float(-source.cellM/2)) }

    /// A partitioned bake samples one block at a time, so only the lattice and the axes bound it.
    init(_ project: Project, partitioned: Bool = false, belowZero: Bool = false) throws {
        guard let source = project.volume else { throw StudioError("A Terrain 1.3 bundle with distance bricks is required.") }
        try VolumeSource.validateCuts(project.edits ?? [])
        let c = source.cellM, sizes = Self.cellSizes(c)
        guard let choice = sizes.firstIndex(of:project["cell"]) else {
            let list = sizes.map { String(format:"%g",$0) }.joined(separator:", ")
            throw StudioError("These distance bricks bake at a cell size of \(list) cm.")
        }
        let sub = [1,2,4,8].filter { c*100/Double($0) <= 100 }[choice]
        let invalid = StudioError("Incomplete or inconsistent Terrain 1.3 volume.")
        guard let index = try? JSONDecoder().decode(StudioLink.VolumeAssets.Index.self,from:source.index),
              index.schemaVersion == 1, index.brickSide == 8, index.bandCells == 3, index.unitsPerCell == 8192,
              index.cellM == c, (1...4096).contains(index.bricks.count),
              let span = Int(exactly:Double(source.width-1)/c), (1...512).contains(span),
              source.height.count == source.width*source.width*2 else { throw invalid }
        let n = span+1, size = source.width
        // The same bilinear arithmetic as the exporter, one elevation per lattice column.
        var ground = [Double](), top = 0
        ground.reserveCapacity(n*n)
        func height(_ i: Int) -> Double { Double(Int(source.height[2*i]) | Int(source.height[2*i+1]) << 8) }
        for z in 0..<n {
            let fz = Double(z)*c, z0 = min(size-2,Int(fz)), v = fz-Double(z0)
            for x in 0..<n {
                let fx = Double(x)*c, x0 = min(size-2,Int(fx)), u = fx-Double(x0)
                let i = z0*size+x0
                let a = height(i)*(1-u)+height(i+1)*u
                let b = height(i+size)*(1-u)+height(i+size+1)*u
                let h = ((1-v)*a+v*b)/100
                ground.append(h)
                top = max(top,Int(floor(h/c))+1)
            }
        }
        var minimumY = 0
        var dense = 0, prior: I?, lookup = [I:StudioLink.VolumeAssets.Index.Brick]()
        for brick in index.bricks {
            let key = brick.index
            if let p = prior { guard (p.z,p.y,p.x) < (key.z,key.y,key.x) else { throw invalid } }
            prior = key
            guard (0...2).allSatisfy({ (-4096...4096).contains(key[$0]) }) else { throw invalid }
            if let first = brick.firstSample {
                guard first == dense*512, brick.constant == nil, brick.material == nil else { throw invalid }
                dense += 1
            } else {
                guard let value = brick.constant, abs(Int(value)) == Self.band, brick.material != nil else { throw invalid }
            }
            lookup[key] = brick
            // Negative-Y extent is opt-in to preserve existing fixture bytes.
            if belowZero, key.x >= 0, key.z >= 0, key.x*8 < n, key.z*8 < n {
                minimumY = min(minimumY,key.y*8)
            }
            if key.y >= 0 { top = max(top,key.y*8+7) }
        }
        guard source.sdf.count == dense*1024, source.material.count == dense*512 else { throw invalid }
        let ny = top+2-minimumY
        guard n*n*ny <= Self.nodeBudget, partitioned || n*n*ny*sub*sub*sub <= Self.voxelBudget, n*sub <= 1024, ny*sub <= 1024 else {
            throw StudioError("The distance field exceeds the 1024-cell axis or 64-million-sample budget. Increase cell size.")
        }
        var codes = [Int16](repeating:Int16(Self.band),count:n*ny*n), slots = [UInt8](repeating:0,count:n*ny*n)
        for z in 0..<n {
            if z%16 == 0 { try Task.checkCancellation() }
            for x in 0..<n {
                let h = ground[z*n+x]
                for y in 0..<ny { codes[x+n*(y+ny*z)] = Self.code(Double(y+minimumY)-h/c) }
            }
        }
        for brick in index.bricks {
            try Task.checkCancellation()
            let base = brick.index &* 8
            for local in 0..<512 {
                let p = base &+ I(local & 7,((local>>3) & 7)-minimumY,local>>6)
                guard (0..<n).contains(p.x), (0..<ny).contains(p.y), (0..<n).contains(p.z) else { continue }
                let at = p.x+n*(p.y+ny*p.z)
                if let first = brick.firstSample {
                    let i = first+local
                    let value = Int16(truncatingIfNeeded:Int(source.sdf[2*i]) | Int(source.sdf[2*i+1]) << 8)
                    guard abs(Int(value)) <= Self.band else { throw invalid }
                    codes[at] = value
                    slots[at] = source.material[i]
                } else if let value = brick.constant, let slot = brick.material {
                    codes[at] = value
                    slots[at] = slot
                }
            }
        }
        self.source = source
        self.sub = sub
        self.nodes = I(n,ny,n)
        self.minimumY = minimumY
        self.codes = codes
        self.slots = slots
        self.ground = ground
        self.lookup = lookup
        brickCount = index.bricks.count
        denseCount = dense
        if let edits = project.edits, !edits.isEmpty {
            // Evaluate the shapes once, on the final voxel grid. Every path
            // below reads the same mask without altering the source lattice.
            var mask = VolumeCuts()
            let w: Weights = (weights(nodes.x),weights(nodes.y),weights(nodes.z))
            for edit in edits {
                try mask.append(edit,field:self) { xs,y,z,visit in row(xs,y,z,w,visit) }
            }
            cuts = mask
            guard try hasSolid(excluding:VolumeCuts()) else {
                throw StudioError("The cuts remove every solid cell. Keep some terrain in the volume.")
            }
        }
    }

    private func at(_ p: I) -> Int { p.x+nodes.x*(p.y+nodes.y*p.z) }

    /// Lower node and the upper node's weight in units of 1/(2·sub), per voxel
    /// along one axis. Centres beyond the outer nodes clamp to them.
    private func weights(_ count: Int) -> [(Int,Int)] {
        (0..<count*sub).map { v in
            let a = min(2*sub*(count-1),max(0,2*v+1-sub))
            let low = min(count-2,a/(2*sub))
            return (low,a-low*2*sub)
        }
    }

    /// Morton keys of every solid voxel, ascending.
    func keys() throws -> [Int] {
        var keys = [Int]()
        let size = voxels
        let w: Weights = (weights(nodes.x),weights(nodes.y),weights(nodes.z))
        for z in 0..<size.z {
            if z%8 == 0 { try Task.checkCancellation() }
            for y in 0..<size.y {
                row(0..<size.x,y,z,w) { x in keys.append(Grid.morton(x,y,z)) }
            }
            guard keys.count <= Self.leafBudget else { throw Self.tooLarge }
        }
        guard !keys.isEmpty else { throw StudioError("The distance field has no solid cells.") }
        keys.sort()
        return keys
    }
    private static let tooLarge = StudioError("The distance field exceeds eight million solid cells. Increase cell size.")

    /// Colour from the material slot of the voxel's own node. The normal is
    /// the field gradient there, by central differences over clamped neighbours.
    private func attribute(_ key: Int) -> UInt64 {
        let voxel = Grid.position(key)
        let p = voxel / I(repeating:sub)
        var gradient = V3.zero
        for k in 0..<3 {
            var low = p, high = p
            low[k] = max(0,p[k]-1)
            high[k] = min(nodes[k]-1,p[k]+1)
            gradient[k] = Float(Int(codes[at(high)])-Int(codes[at(low)]))
        }
        if cuts.removed > 0, let normal = cuts.wallNormal(voxel) { gradient = normal }
        let length = simd_length(gradient)
        let surface = Surface(color:Self.color(slots[at(p)]),normal:length > 0 ? gradient/length : V3(0,1,0))
        return surface.packed
    }

    func encode() throws -> Data {
        let keys = try keys()
        var extent = max(voxels.x,voxels.z)
        for key in keys { extent = max(extent,Grid.position(key).y+1) }
        var depth = 1
        while 1 << depth < extent { depth += 1 }
        struct Work {
            let slot, level, prefix: Int
            let range: Range<Int>
        }
        var nodes: [UInt64] = [0], attributes = [UInt64](), records = [UInt32](), deferred = [Work]()
        attributes.reserveCapacity(keys.count)
        func populate(_ item: Work, resident: Bool) throws {
            if resident && item.level == 5 && depth > 6 {
                deferred.append(item)
                return
            }
            if item.slot%4096 == 0 { try Task.checkCancellation() }
            let leaf = item.level == depth-1, shift = (depth-item.level-1)*3
            let start = leaf ? attributes.count : nodes.count
            var cursor = item.range.lowerBound, mask = 0, children = [Work]()
            while cursor < item.range.upperBound {
                let first = cursor, prefix = keys[cursor] >> shift
                mask |= 1 << (prefix & 7)
                repeat { cursor += 1 } while cursor < item.range.upperBound && keys[cursor] >> shift == prefix
                if leaf { attributes.append(attribute(keys[first]).littleEndian) }
                else {
                    children.append(Work(slot:nodes.count,level:item.level+1,prefix:prefix,range:first..<cursor))
                    nodes.append(0)
                }
            }
            nodes[item.slot] = (UInt64(mask | (leaf ? mask<<8 : 0)) | UInt64(start)<<32).littleEndian
            for child in children { try populate(child,resident:resident) }
        }
        func record(_ prefix: Int, _ level: Int, _ node: Int, _ sample: Int) {
            for number in [prefix,level,node,nodes.count-node,sample,attributes.count-sample] {
                records.append(UInt32(number).littleEndian)
            }
        }
        try populate(Work(slot:0,level:0,prefix:0,range:keys.indices),resident:true)
        record(0,0,0,0)
        for root in deferred {
            let n = nodes.count, a = attributes.count
            try populate(root,resident:false)
            record(root.prefix,5,n,a)
        }
        guard attributes.count == keys.count else { throw StudioError("Volume traversal lost solid voxels.") }
        var data = header(depth:depth,nodes:nodes.count,leaves:keys.count,chunks:records.count/6)
        nodes.withUnsafeBytes { data.append(contentsOf:$0) }
        attributes.withUnsafeBytes { data.append(contentsOf:$0) }
        records.withUnsafeBytes { data.append(contentsOf:$0) }
        return data
    }

    /// The 128 header bytes with TRV1 provenance.
    private func header(depth: Int, nodes: Int, leaves: Int, chunks: Int) -> Data {
        var data = Data("SVOB".utf8)
        func append(_ value: Int) {
            var v = UInt32(value).littleEndian
            withUnsafeBytes(of:&v) { data.append(contentsOf:$0) }
        }
        for v in [1,128,depth,nodes,leaves,chunks] { append(v) }
        for f in [cell,origin.x,origin.y,origin.z] { append(Int(f.bitPattern)) }
        for v in [128,128+nodes*8,128+(nodes+leaves)*8,0] { append(v) }
        data.append(contentsOf:"TRV1".utf8)
        data.append(source.digest)
        for v in [source.width,sub,3,Int(source.cellM*1000),brickCount,denseCount,cuts.shapes.count,cuts.removed] { append(v) }
        return data
    }

    private typealias Weights = (x: [(Int,Int)], y: [(Int,Int)], z: [(Int,Int)])

    /// Solid voxels of one row along X, by the integer arithmetic of `keys()`.
    private func row(_ xs: Range<Int>, _ y: Int, _ z: Int, _ w: Weights, _ body: (Int) -> Void) {
        if sub == 1 {
            // One voxel per cell: the voxels are the lattice nodes.
            let base = nodes.x*(y+nodes.y*z)
            for x in xs where codes[base+x] <= 0 && !cuts.contains(I(x,y,z)) { body(x) }
            return
        }
        let full = 2*sub, (y0,fy) = w.y[y], (z0,fz) = w.z[z]
        let rows = [at(I(0,y0,z0)),at(I(0,y0+1,z0)),at(I(0,y0,z0+1)),at(I(0,y0+1,z0+1))]
        let scale = [(full-fy)*(full-fz),fy*(full-fz),(full-fy)*fz,fy*fz]
        for x in xs {
            let (x0,fx) = w.x[x]
            var sum = 0
            for k in 0..<4 where scale[k] != 0 {
                sum += scale[k]*((full-fx)*Int(codes[rows[k]+x0])+fx*Int(codes[rows[k]+x0+1]))
            }
            if sum <= 0 && !cuts.contains(I(x,y,z)) { body(x) }
        }
    }

    /// The same file as `encode`, sampled one depth-five block at a time. No
    /// key list of the whole field exists, so the leaf count is bounded only by
    /// the file. The tree depth needs the highest solid layer, found from the top.
    func partitioned(spools: URL?, leafLimit: Int?, dry: Bool, emit: (Data) throws -> Void) throws -> PartitionedReport {
        let size = voxels
        let w: Weights = (weights(nodes.x),weights(nodes.y),weights(nodes.z))
        var top = 0
        search: for y in stride(from:size.y-1,through:0,by:-1) {
            try Task.checkCancellation()
            for z in 0..<size.z {
                row(0..<size.x,y,z,w) { _ in top = y+1 }
                if top > 0 { break search }
            }
        }
        guard top > 0 else { throw StudioError("The distance field has no solid cells.") }
        var depth = 1
        while 1 << depth < max(size.x,size.z,top) { depth += 1 }
        guard depth > 6 else {
            let bytes = try encode()
            let tree = try Octree(data:bytes)
            try emit(bytes)
            return PartitionedReport(depth:depth,leaves:tree.leaves,nodes:tree.nodes,chunks:tree.chunks,partitions:1,
                                     candidates:0,references:0,largestPartition:tree.leaves,bytes:bytes.count,solid:nil)
        }
        let levels = depth-5, edge = 1 << levels, local = (1 << (3*levels))-1
        // Row-major slot of each local Morton key.
        let slots: [Int32] = (0...local).map { key in
            let p = Grid.position(key)
            return Int32(p.x+edge*(p.y+edge*p.z))
        }
        let assembler = try PartitionedBake.Assembler(depth:depth,spools:spools,leafLimit:leafLimit,dry:dry)
        var occupied = [Bool](repeating:false,count:local+1), keys = [Int](), visited = 0
        for block in 0..<32768 {
            let corner = Grid.position(block) &* edge
            guard corner.x < size.x, corner.y < top, corner.z < size.z else { continue }
            try Task.checkCancellation()
            visited += 1
            occupied.withUnsafeMutableBufferPointer { $0.update(repeating:false) }
            var any = false
            for z in corner.z..<min(size.z,corner.z+edge) {
                for y in corner.y..<min(top,corner.y+edge) {
                    row(corner.x..<min(size.x,corner.x+edge),y,z,w) { x in
                        occupied[x-corner.x+edge*(y-corner.y+edge*(z-corner.z))] = true
                        any = true
                    }
                }
            }
            if !any { continue }
            keys.removeAll(keepingCapacity:true)
            for key in 0...local where occupied[Int(slots[key])] { keys.append(key) }
            let high = block << (3*levels)
            try assembler.add(block,keys) { attribute(high | $0) }
        }
        let leaves = assembler.leaves
        let file = try assembler.finish(header:{ nodes,_,chunks in
            header(depth:depth,nodes:nodes,leaves:leaves,chunks:chunks)
        },emit:emit)
        return PartitionedReport(depth:depth,leaves:leaves,nodes:file.nodes,chunks:file.chunks,partitions:visited,
                                 candidates:0,references:0,largestPartition:assembler.largest,bytes:file.bytes,solid:nil)
    }

    /// One node straight from the bundle members: a dense sample, a constant
    /// brick or the unedited ground. It never touches the baked lattice.
    private func stored(_ local: I) -> (code: Int, slot: UInt8) {
        let p = local &+ I(0,minimumY,0)
        if let brick = lookup[I(p.x>>3,p.y>>3,p.z>>3)] {
            if let first = brick.firstSample {
                let i = first+(p.x & 7)+8*(p.y & 7)+64*(p.z & 7)
                return (Int(Int16(truncatingIfNeeded:Int(source.sdf[2*i]) | Int(source.sdf[2*i+1]) << 8)),source.material[i])
            }
            return (Int(brick.constant ?? 0),brick.material ?? 0)
        }
        return (Int(Self.code(Double(p.y)-ground[p.z*nodes.x+p.x]/source.cellM)),0)
    }

    /// Floating-point trilinear sample at a voxel centre, for the comparison.
    private func reference(_ v: I) -> Bool {
        var low = I.zero, t = SIMD3<Double>.zero
        for k in 0..<3 {
            let centre = min(Double(nodes[k]-1),max(0,(Double(v[k])+0.5)/Double(sub)-0.5))
            low[k] = min(nodes[k]-2,Int(centre))
            t[k] = centre-Double(low[k])
        }
        var sum = 0.0
        for corner in 0..<8 {
            let step = I(corner & 1,(corner>>1) & 1,corner>>2)
            let weight = (0..<3).reduce(1.0) { $0*(step[$1] == 1 ? t[$1] : 1-t[$1]) }
            if weight != 0 { sum += weight*Double(stored(low &+ step).code) }
        }
        return sum <= 0 && !cuts.reference(v)
    }

    /// Walk the serialized tree and test each leaf against the bundle members,
    /// then count the reference over the whole range so nothing is missing.
    func comparison(partitioned: Bool = false) throws -> [String:Any] {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let tree: Octree, report: PartitionedReport?
        if partitioned {
            (tree,report) = try MappedBake.emitted { try self.partitioned(spools:$0,leafLimit:nil,dry:false,emit:$1) }
        } else { (tree,report) = (try Octree(data:encode()),nil) }
        let t1 = DispatchTime.now().uptimeNanoseconds
        var ground = 0, layers = 0, surplus = 0
        try tree.bytes.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            func visit(_ index: Int, _ level: Int, _ p: I) throws {
                if index%4096 == 0 { try Task.checkCancellation() }
                let at = 128+index*8
                var child = Int(UInt32(littleEndian:buffer.loadUnaligned(fromByteOffset:at+4,as:UInt32.self)))
                for k in 0..<8 where buffer[at] & (1<<k) != 0 {
                    let q = p &* 2 &+ I(k & 1,(k>>1) & 1,k>>2)
                    if level+1 == tree.depth {
                        guard q.x < voxels.x, q.y < voxels.y, q.z < voxels.z, reference(q) else {
                            surplus += 1
                            child += 1
                            continue
                        }
                        if stored(q / I(repeating:sub)).slot == 0 { ground += 1 } else { layers += 1 }
                    } else { try visit(child,level+1,q) }
                    child += 1
                }
            }
            try visit(0,0,.zero)
        }
        var expected = 0
        for z in 0..<voxels.z {
            if z%8 == 0 { try Task.checkCancellation() }
            for y in 0..<voxels.y { for x in 0..<voxels.x where reference(I(x,y,z)) { expected += 1 } }
        }
        let missing = expected-(tree.leaves-surplus)
        guard surplus == 0, missing == 0 else {
            throw StudioError("The octree disagrees with the distance bricks: \(surplus) extra and \(missing) missing cells.")
        }
        var result = tree.terrainMetadata
        result["occupied_cells"] = tree.leaves
        if !cuts.shapes.isEmpty { result["removed_cubic_metres"] = Double(cuts.removed) * pow(Double(cell),3) }
        result["ground_cells"] = ground
        result["layer_cells"] = layers
        result["extra_cells"] = surplus
        result["missing_cells"] = missing
        result["lattice_nodes"] = nodes.x*nodes.y*nodes.z
        result["voxel_size_m"] = Double(cell)
        result["tree_depth"] = tree.depth
        result["bytes"] = tree.bytes.count
        result["bake_ms"] = Double(t1-t0)/1e6
        if let report {
            result["partitions"] = report.partitions
            result["largest_partition_cells"] = report.largestPartition
        }
        return result
    }
}

/// A frozen copy of the source lattice and previous cuts. Used across drags
/// so a preview never rebuilds a whole octree on the main thread.
public struct VolumeCutPlan: Sendable {
    private let field: VolumeField
    public let initial: VolumeEdit

    public init(project: Project, replacing: Int? = nil) throws {
        var base = project
        let prior: VolumeEdit?
        var edits = project.edits ?? []
        if let replacing {
            guard edits.indices.contains(replacing) else { throw StudioError("Select an existing cut.") }
            prior = edits.remove(at:replacing)
        } else { prior = nil }
        guard edits.count < 128 else { throw StudioError("Keep at most 128 cuts.") }
        base.edits = edits.isEmpty ? nil : edits
        field = try VolumeField(base,partitioned:base.partitioned == true)
        initial = prior ?? field.defaultCut
    }

    public var edge: Double { Double(field.cell) }
    public var lower: Double { Double(field.origin.x) }
    public var width: Int { field.voxels.x }
    public var levels: Int { field.voxels.y }

    public struct Slice: Sendable {
        public let rgba: Data
        public let removed, highlighted: Int
        public let emptiesScene: Bool
        public var canApply: Bool { removed > 0 && !emptiesScene }
    }

    public func preview(_ edit: VolumeEdit, throughEnd: Bool = false) throws -> Slice {
        try VolumeSource.validateCuts([edit])
        return try field.slice(edit,throughEnd:throughEnd)
    }
}

private extension VolumeField {
    var defaultCut: VolumeEdit {
        let mid = source.width/2
        let i = 2*(mid*source.width+mid)
        let h = Double(Int(source.height[i]) + Int(source.height[i+1])*256)/100
        return VolumeEdit(operation:.cut,center:SIMD3(Double(mid),h,Double(mid)),radius:max(2,3*Double(cell)))
    }

    func hasSolid(excluding pending: VolumeCuts) throws -> Bool {
        let size = voxels
        let w: Weights = (weights(nodes.x),weights(nodes.y),weights(nodes.z))
        for z in 0..<size.z {
            try Task.checkCancellation()
            for y in 0..<size.y {
                var any = false
                row(0..<size.x,y,z,w) { x in
                    if !any && !pending.contains(I(x,y,z)) { any = true }
                }
                if any { return true }
            }
        }
        return false
    }

    func slice(_ edit: VolumeEdit, throughEnd: Bool) throws -> VolumeCutPlan.Slice {
        let size = voxels
        let w: Weights = (weights(nodes.x),weights(nodes.y),weights(nodes.z))
        var proposed = VolumeCuts()
        try proposed.append(edit,field:self,priorCandidates:cuts.candidates) { xs,y,z,visit in
            row(xs,y,z,w,visit)
        }
        let height = throughEnd ? edit.end?.y ?? edit.center.y : edit.center.y
        let y = min(size.y-1,max(0,Int(floor((height-Double(origin.y))/Double(cell)))))
        var pixels = [UInt32](repeating:0xff271c15,count:size.x*size.z)
        var marked = 0
        let colors: [UInt32] = [0xff8eb57e,0xff8da8cf,0xffb09785,0xff9fcde5]
        for z in 0..<size.z {
            try Task.checkCancellation()
            row(0..<size.x,y,z,w) { x in
                let p = I(x,y,z), atPixel = z*size.x+x
                let slot = Int(slots[at(p / I(repeating:sub))])
                if proposed.contains(p) {
                    pixels[atPixel] = 0xff416dff
                    marked += 1
                } else { pixels[atPixel] = colors[slot == 0 ? 0 : 1+(slot-1)%3] }
            }
        }
        let empty = try !hasSolid(excluding:proposed)
        return .init(rgba:pixels.withUnsafeBytes { Data($0) },removed:proposed.removed,
                     highlighted:marked,emptiesScene:empty)
    }
}
