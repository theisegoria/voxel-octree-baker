import Foundation
import simd

/// Engine sidecars never change the source snapshot, project or edit log.
enum EngineExports {
    typealias I = SIMD3<Int>
    typealias D = SIMD3<Double>

    struct Box: Equatable {
        let low, high: I
        var volume: Int {
            let d = high &- low
            return d.x*d.y*d.z
        }
    }

    struct Source {
        let tree: Octree
        var side: Int { 1 << tree.depth }
        var origin: D { D(tree.origin) }
        var cell: Double { Double(tree.cell) }
        let occupied: Set<Int>
        let reference: Project?

        init(_ bytes: Data, reference: Project? = nil, requireSolid: Bool = true) throws {
            let tree: Octree
            if requireSolid {
                guard StreamedOctree.isStreamed(bytes) else {
                    throw StudioError("No solid declaration. Use stream --solid on the original closed mesh.")
                }
                let stream = try StreamedOctree(data:bytes)
                guard stream.solid else {
                    throw StudioError("A surface has no solid interior. Close the mesh and bake with stream --solid.")
                }
                tree = try Octree(data:stream.flattened)
            } else { tree = try Octree.reading(bytes) }
            var verified: Project?
            if var recipe = reference {
                guard !recipe.isOctree, !recipe.isTerrain, (recipe.edits ?? []).isEmpty else {
                    throw StudioError("Supply the matching unedited closed mesh or solid project.")
                }
                if recipe.solid != true {
                    recipe.solid = true
                    recipe["cell"] = Double(tree.cell)*100
                }
                recipe.metal = nil
                guard try Engine.baked(recipe).bytes == tree.bytes else {
                    throw StudioError("The source does not reproduce this snapshot. Supply the exact unedited solid recipe.")
                }
                verified = recipe
            }
            try self.init(tree:tree,verifiedReference:verified)
        }

        init(tree: Octree, verifiedReference: Project?) throws {
            guard tree.leaves <= 8_000_000 else {
                throw StudioError("Engine exports support eight million occupied cells. Use a coarser bake.")
            }
            self.tree = tree
            self.reference = verifiedReference
            let n = 1 << tree.depth
            var occupied = Set<Int>()
            occupied.reserveCapacity(tree.leaves)
            try tree.visitLeaves { key, index in
                if index & 4095 == 0 { try Task.checkCancellation() }
                occupied.insert(linear(Grid.position(key),n))
            }
            self.occupied = occupied
        }

        func interior() throws -> Set<Int> {
            if var recipe = reference {
                recipe.solid = nil
                recipe.setShellParity(false)
                let shell = try Engine.baked(recipe)
                var inside = occupied
                shell.visitLeaves { key,_ in inside.remove(linear(Grid.position(key),side)) }
                return inside
            }
            let n = side
            return occupied.filter { id in
                let p = position(id,n)
                return min(p.x,p.y,p.z) > 0 && max(p.x,p.y,p.z) < n-1 &&
                    occupied.contains(id-1) && occupied.contains(id+1) &&
                    occupied.contains(id-n) && occupied.contains(id+n) &&
                    occupied.contains(id-n*n) && occupied.contains(id+n*n)
            }
        }
    }

    static func linear(_ p: I, _ side: Int) -> Int { p.x + side*(p.y + side*p.z) }
    static func position(_ id: Int, _ side: Int) -> I { I(id%side,id/side%side,id/side/side) }

    /// No scan crosses a tile boundary. Each expansion checks only its new face.
    static func merge(_ keys: Set<Int>, side: Int, tile: Int, cap: Int) throws -> [Box] {
        guard cap > 0, tile > 0 else { throw StudioError("Use a positive box cap and tile size.") }
        var remaining = keys, counts = [Int:Int](), result = [Box]()
        for id in keys.sorted() where remaining.contains(id) {
            if id & 1023 == 0 { try Task.checkCancellation() }
            let low = position(id,side), region = low / I(repeating:tile)
            let tileID = linear(region,side)
            guard counts[tileID,default:0] < cap else { continue }
            var high = low &+ I(repeating:1)
            for axis in 0..<3 {
                let end = min(side,(region[axis]+1)*tile)
                let u = (axis+1)%3, v = (axis+2)%3
                expand: while high[axis] < end {
                    var p = low
                    p[axis] = high[axis]
                    for b in low[v]..<high[v] {
                        p[v] = b
                        for a in low[u]..<high[u] {
                            p[u] = a
                            if !remaining.contains(linear(p,side)) { break expand }
                        }
                    }
                    high[axis] += 1
                }
            }
            for z in low.z..<high.z { for y in low.y..<high.y { for x in low.x..<high.x {
                remaining.remove(linear(I(x,y,z),side))
            } } }
            counts[tileID,default:0] += 1
            guard result.count < 2_000_000 else { throw StudioError("Too many boxes. Choose a coarser grid.") }
            result.append(Box(low:low,high:high))
        }
        return result
    }

    static func occluders(_ source: Source, cap: Int = 256) throws -> [Box] {
        let tile = Int(min(Double(source.side),16/source.cell))
        return try merge(source.interior(),side:source.side,tile:tile,cap:cap)
    }

    static func farfield(_ source: Source, level: Int, merged: Bool) throws -> (boxes:[Box],factor:Int) {
        guard (0...source.tree.depth).contains(level) else {
            throw StudioError("Choose a level between 0 and the source tree depth.")
        }
        let side = 1 << level, factor = source.side/side
        var coarse = Set<Int>()
        for key in source.occupied {
            let p = position(key,source.side) / I(repeating:factor)
            coarse.insert(linear(p,side))
        }
        let boxes: [Box]
        if merged {
            boxes = try merge(coarse,side:side,tile:side,cap:Int.max)
        } else {
            guard coarse.count <= 2_000_000 else { throw StudioError("Choose a coarser level or use --merge.") }
            boxes = coarse.sorted().map {
                let p = position($0,side)
                return Box(low:p,high:p &+ I(repeating:1))
            }
        }
        return (boxes.map { Box(low:$0.low &* factor,high:$0.high &* factor) },factor)
    }

    static func append(_ value: UInt32, to data: inout Data) {
        var v = value.littleEndian
        withUnsafeBytes(of:&v) { data.append(contentsOf:$0) }
    }

    static func word(_ data: Data, _ at: Int) -> UInt32 {
        data.withUnsafeBytes { UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:at,as:UInt32.self)) }
    }

    static func envelope(_ source: Source, magic: String, count: Int, stride: Int, factor: Int,
                         payload: Data) throws -> Data {
        var file = Data(magic.utf8)
        for n in [1,count,stride] { append(UInt32(n),to:&file) }
        let origin = source.tree.origin
        for n in [origin.x,origin.y,origin.z,source.tree.cell] { append(n.bitPattern,to:&file) }
        for n in [source.side,factor] { append(UInt32(n),to:&file) }
        append(EditLog.checksum(payload),to:&file)
        append(source.reference == nil ? 0 : 1,to:&file)
        file.append(Data(repeating:0,count:12))
        append(EditLog.checksum(file),to:&file)
        file.append(payload)
        try validate(file)
        return file
    }

    static func encodeBoxes(_ source: Source, _ boxes: [Box], magic: String = "SOCC", factor: Int = 1) throws -> Data {
        guard boxes.count <= 2_000_000 else { throw StudioError("Too many boxes. Choose a coarser grid.") }
        var payload = Data(capacity:boxes.count*24)
        for box in boxes {
            for p in [box.low,box.high] { for axis in 0..<3 { append(UInt32(p[axis]),to:&payload) } }
        }
        return try envelope(source,magic:magic,count:boxes.count,stride:24,factor:factor,payload:payload)
    }

    static func validate(_ data: Data) throws {
        let invalid = StudioError("Invalid engine export. Check the version, dimensions and checksums.")
        guard data.count >= 64 else { throw invalid }
        let file = data.startIndex == 0 ? data : Data(data)
        let magic = String(decoding:file.prefix(4),as:UTF8.self)
        let count = Int(word(file,8)), stride = Int(word(file,12)), side = Int(word(file,32))
        let factor = Int(word(file,36)), domain = word(file,44)
        guard word(file,4) == 1, domain <= 1, file[48..<60].allSatisfy({ $0 == 0 }),
              EditLog.checksum(file.prefix(60)) == word(file,60),
              (2...1024).contains(side), side.nonzeroBitCount == 1,
              factor > 0, factor <= side, factor.nonzeroBitCount == 1,
              [16,20,24,28].allSatisfy({ Float(bitPattern:word(file,$0)).isFinite }),
              Float(bitPattern:word(file,28)) > 0,
              EditLog.checksum(file.dropFirst(64)) == word(file,40) else { throw invalid }
        if magic == "SDEN" {
            let n = side/factor
            guard count == n*n*n else { throw invalid }
            if stride == 0 {
                guard domain == 0, count <= 134_217_728, file.count == 64+(count+7)/8 else { throw invalid }
                if count%8 != 0, file.last! >> (count%8) != 0 { throw invalid }
            } else {
                guard stride == 4, count <= 16_777_216, file.count == 64+4*count else { throw invalid }
                for i in 0..<count where !Float(bitPattern:word(file,64+i*4)).isFinite { throw invalid }
            }
            return
        }
        guard (magic == "SOCC" && factor == 1) || (magic == "SFAR" && domain == 0), stride == 24,
              count <= 2_000_000, file.count == 64+count*24 else { throw invalid }
        for i in 0..<count { for axis in 0..<3 {
            let lo = Int(word(file,64+i*24+axis*4)), hi = Int(word(file,76+i*24+axis*4))
            guard lo < hi, hi <= side, lo%factor == 0, hi%factor == 0 else { throw invalid }
        } }
    }

    /// Reuse one indexed cube. Node transformations place each box in metres.
    static func gltf(_ source: Source, _ boxes: [Box]) throws -> Data {
        guard boxes.count <= 100_000 else { throw StudioError("Too many glTF nodes. Reduce the box cap or choose a coarser grid.") }
        var object: [String:Any] = ["asset":["version":"2.0"],"scene":0,"scenes":[[String:Any]()]]
        if !boxes.isEmpty {
            var buffer = Data()
            for i in 0..<8 { for k in 0..<3 { append(Float((i>>k)&1).bitPattern,to:&buffer) } }
            let indices: [UInt8] = [0,2,3,0,3,1,4,5,7,4,7,6,0,1,5,0,5,4,
                                    2,6,7,2,7,3,0,4,6,0,6,2,1,3,7,1,7,5]
            buffer.append(contentsOf:indices)
            object["buffers"] = [["byteLength":buffer.count,"uri":"data:application/octet-stream;base64,"+buffer.base64EncodedString()]]
            object["bufferViews"] = [["buffer":0,"byteOffset":0,"byteLength":96],["buffer":0,"byteOffset":96,"byteLength":36]]
            let positions: [String:Any] = ["bufferView":0,"componentType":5126,"count":8,"type":"VEC3","min":[0,0,0],"max":[1,1,1]]
            let elements: [String:Any] = ["bufferView":1,"componentType":5121,"count":36,"type":"SCALAR"]
            object["accessors"] = [positions,elements]
            let primitive: [String:Any] = ["attributes":["POSITION":0],"indices":1]
            object["meshes"] = [["primitives":[primitive]]]
            object["nodes"] = boxes.map { box -> [String:Any] in
                let low = source.origin+D(box.low)*source.cell
                let size = D(box.high &- box.low)*source.cell
                return ["mesh":0,"translation":[low.x,low.y,low.z],"scale":[size.x,size.y,size.z]]
            }
            object["scenes"] = [["nodes":Array(boxes.indices)]]
        }
        return try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys,.withoutEscapingSlashes])
    }

    static func publishOccluders(_ source: Source, cap: Int, to url: URL) throws -> [String:Any] {
        guard url.pathExtension.lowercased() == "svoocc" else { throw StudioError("Choose a new .svoocc file.") }
        let preview = url.deletingPathExtension().appendingPathExtension("gltf")
        guard !FileManager.default.fileExists(atPath:preview.path), !FileManager.default.fileExists(atPath:url.path)
        else { throw StudioError("Choose unused paths for both the occluders and the glTF preview.") }
        let boxes = try occluders(source,cap:cap)
        let file = try encodeBoxes(source,boxes)
        let scene = try gltf(source,boxes)
        try Task.checkCancellation()
        try scene.write(to:preview,options:.withoutOverwriting)
        do { try file.write(to:url,options:.withoutOverwriting) }
        catch {
            if (try? Data(contentsOf:preview)) == scene { try? FileManager.default.removeItem(at:preview) }
            throw error
        }
        return ["boxes":boxes.count,"coverage":Double(boxes.reduce(0) { $0+$1.volume })/Double(source.occupied.count),
                "domain":source.reference == nil ? "voxels" : "source triangles","gltf":preview.path]
    }
}

/// Options shared by the command line and the Mac export sheet.
public enum EngineOutput: Equatable, Sendable {
    case occluders(cap: Int)
    case density(factor: Int, occupancy: Bool)
    case farfield(level: Int, merged: Bool)

    public var fileExtension: String {
        switch self {
        case .occluders: "svoocc"
        case .density: "svodensity"
        case .farfield: "svofar"
        }
    }

    func write(_ source: EngineExports.Source, to url: URL) throws -> [String:Any] {
        try Task.checkCancellation()
        switch self {
        case let .occluders(cap):
            guard (1...2_000_000).contains(cap) else { throw StudioError("Use a box cap between 1 and 2,000,000.") }
            return try EngineExports.publishOccluders(source,cap:cap,to:url)
        case let .density(factor,bits):
            guard url.pathExtension.lowercased() == fileExtension else { throw StudioError("Choose a new .svodensity file.") }
            let file = try EngineExports.density(source,factor:factor,occupancy:bits)
            try Task.checkCancellation()
            try file.write(to:url,options:.withoutOverwriting)
            return ["side":source.side/factor,"bytes":file.count,"sample_metres":source.cell*Double(factor),
                    "kind":bits ? "occupancy" : (source.reference == nil ? "voxel distance" : "triangle distance")]
        case let .farfield(level,merged):
            guard url.pathExtension.lowercased() == fileExtension else { throw StudioError("Choose a new .svofar file.") }
            let result = try EngineExports.farfield(source,level:level,merged:merged)
            let file = try EngineExports.encodeBoxes(source,result.boxes,magic:"SFAR",factor:result.factor)
            try Task.checkCancellation()
            try file.write(to:url,options:.withoutOverwriting)
            return ["level":level,"boxes":result.boxes.count,"bytes":file.count,
                    "source_triangles":Int(EngineExports.word(source.tree.bytes,56))]
        }
    }
}

/// Bound by Engine.preview after validation. Opening a sheet retains this exact bake.
public struct EngineExportSnapshot: Identifiable, Sendable {
    public let id = UUID()
    private let tree: Octree
    private let project: Project
    public let solid: Bool
    public var depth: Int { tree.depth }
    public var name: String { project.name }
    public var canUseMesh: Bool { solid && !project.isOctree && (project.edits ?? []).isEmpty }

    init(project: Project, tree: Octree) {
        self.tree = tree
        self.project = project
        if project.isOctree, let bytes = project.input {
            // Octree.reading has already checked the directory, flags and both CRCs.
            solid = StreamedOctree.isStreamed(bytes) && EngineExports.word(bytes,128) == 1
        } else { solid = project.solid == true && !project.isTerrain }
    }

    public func matches(_ current: Project) -> Bool { current == project }

    public func export(_ output: EngineOutput, to url: URL, useMesh: Bool = false) throws {
        try Task.checkCancellation()
        if case .farfield = output {
            guard !useMesh else { throw StudioError("Far-field boxes use the baked voxels.") }
        } else if !solid {
            throw StudioError("Use Solid interiors on a closed mesh or open a solid version 2 stream.")
        }
        guard !useMesh || canUseMesh else { throw StudioError("Use the original unedited solid mesh for triangle comparisons.") }
        var recipe = project
        recipe.metal = nil
        let source = try EngineExports.Source(tree:tree,verifiedReference:useMesh ? recipe : nil)
        _ = try output.write(source,to:url)
    }
}
