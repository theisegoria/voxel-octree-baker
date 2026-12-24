import Foundation
import simd

/// Immutable pair of a standard SVOB snapshot and its optional SVOR triangle index.
/// A surface hit is distinct from a conservative occupancy hit.
public struct RefinedScene: Sendable {
    public typealias Vector = SIMD3<Double>
    public struct Hit: Sendable {
        public let distanceMeters: Double
        public let triangle: Int
        public let barycentric: Vector
        public let attribute: Int
    }

    let tree: Octree
    private let offsets, indices: [UInt32]
    private let vertices: [V3]
    public var triangleCount: Int { vertices.count / 3 }
    public var referenceCount: Int { indices.count }

    static func encode(tree: Octree, grid: Grid, faces: [Triangle], scale: Float) throws -> Data {
        guard let lists = grid.faceLists, lists.count == tree.leaves,
              faces.count == grid.triangles else { throw StudioError("Missing surface references.") }
        let builder = Builder()
        // SVOB assigns attributes in Morton order, even when subtrees are deferred.
        for (i,key) in lists.keys.sorted().enumerated() {
            if i.isMultiple(of:4096) { try Task.checkCancellation() }
            guard let ids = lists[key], tree.attribute(key) == tree.attributeStart + i*8 else {
                throw StudioError("Unexpected leaf ordering.")
            }
            try builder.append(ids)
        }
        builder.place(faces, scale:scale, origin:grid.origin, cell:grid.voxelSize)
        return builder.encode(snapshot:tree.bytes)
    }

    /// Collects the triangle lists of the occupied cells in attribute order and
    /// writes the SVOR 1 index. The single-pass and partitioned bakers share it.
    final class Builder {
        static let leafLimit = 2_000_000, referenceLimit = 8_000_000, triangleLimit = 1_000_000
        private var offsets: [UInt32] = [0], references = [UInt32](), vertices = [UInt32]()
        private(set) var triangles = 0
        var leaves: Int { offsets.count - 1 }
        var remainingReferences: Int { Self.referenceLimit - references.count }

        /// One leaf's overlapping source triangles, ascending.
        func append<S: Sequence>(_ ids: S) throws where S.Element == UInt32 {
            references.append(contentsOf:ids)
            guard references.count <= Self.referenceLimit else {
                throw StudioError("Over eight million triangle references. Split the mesh or increase cell size.")
            }
            guard leaves < Self.leafLimit else {
                throw StudioError("Triangle refinement holds at most two million cells. Increase cell size.")
            }
            offsets.append(UInt32(references.count))
        }

        /// Source vertices in grid coordinates, with the bake's scale and origin.
        func place(_ faces: [Triangle], scale: Float, origin: V3, cell: Float) {
            triangles = faces.count
            vertices.removeAll()
            vertices.reserveCapacity(faces.count*9)
            for triangle in faces {
                for point in [triangle.a,triangle.b,triangle.c] {
                    let v = V3(GridFrame.point(point,scale:scale,origin:origin,cell:cell))
                    vertices.append(v.x.bitPattern)
                    vertices.append(v.y.bitPattern)
                    vertices.append(v.z.bitPattern)
                }
            }
        }

        func encode(snapshot: Data) -> Data {
            var body = Data(capacity:4*(offsets.count+references.count+vertices.count))
            for words in [offsets,references,vertices] { words.withUnsafeBytes { body.append(contentsOf:$0) } }
            let header: [UInt32] = [0x524f5653,1,UInt32(snapshot.count),EditLog.checksum(snapshot),
                                   UInt32(triangles),UInt32(leaves),UInt32(references.count),EditLog.checksum(body)]
            return header.withUnsafeBytes { Data($0) } + body
        }
    }

    public init(snapshot: Data, refinement: Data) throws {
        try self.init(snapshot: snapshot, refinement: refinement, validated: nil)
    }

    private init(snapshot: Data, refinement: Data, validated: Octree?) throws {
        let bad = StudioError("Invalid triangle index or mismatched SVOB and SVOR files.")
        guard (32...76_000_036).contains(refinement.count), snapshot.count >= 128 else { throw bad }
        let bytes = Data(refinement)
        func word(_ pos: Int) -> UInt32 {
            bytes.withUnsafeBytes { UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:pos,as:UInt32.self)) }
        }
        let triangles = Int(word(16)), leaves = Int(word(20)), refs = Int(word(24))
        guard word(0) == 0x524f5653, word(4) == 1,
              Int(word(8)) == snapshot.count, (1...1_000_000).contains(triangles),
              (1...2_000_000).contains(leaves), (leaves...8_000_000).contains(refs),
              bytes.count == 32+4*(leaves+1+refs+triangles*9),
              snapshot.withUnsafeBytes({ $0.loadUnaligned(fromByteOffset:56,as:UInt32.self) }) == triangles,
              word(12) == EditLog.checksum(snapshot), word(28) == EditLog.checksum(bytes.dropFirst(32)) else {
            throw bad
        }
        let tree = try validated ?? Octree(data: snapshot)
        guard tree.leaves == leaves else { throw bad }
        let refStart = 32+4*(leaves+1), vertexStart = refStart+4*refs
        let offsets = (0...leaves).map { word(32+4*$0) }
        let indices = (0..<refs).map { word(refStart+4*$0) }
        guard offsets[0] == 0, offsets[leaves] == refs else { throw bad }
        for i in 0..<leaves {
            let lo = Int(offsets[i]), hi = Int(offsets[i+1])
            guard lo < hi, hi <= refs else { throw bad }
            for j in lo..<hi {
                guard indices[j] < triangles, j == lo || indices[j-1] < indices[j] else { throw bad }
            }
        }
        var vertices = [V3]()
        vertices.reserveCapacity(3*triangles)
        for offset in stride(from:vertexStart,to:bytes.count,by:12) {
            let p = V3(Float(bitPattern:word(offset)),Float(bitPattern:word(offset+4)),Float(bitPattern:word(offset+8)))
            guard p.x.isFinite,p.y.isFinite,p.z.isFinite,p.min() >= 0,p.max() <= Float(1<<tree.depth) else { throw bad }
            vertices.append(p)
        }
        self.tree = tree
        self.offsets = offsets
        self.indices = indices
        self.vertices = vertices
    }

    /// World-space metres, two-sided triangles, nonzero direction of any length.
    public func cast(from origin: Vector, direction: Vector) -> Hit? {
        guard let d = Self.unit(direction) else { return nil }
        return trace((origin-Vector(tree.origin))/Double(tree.cell),d)
    }

    static func unit(_ direction: Vector) -> Vector? {
        let length = abs(direction).max()
        guard length.isFinite, length > 0, direction.x.isFinite,direction.y.isFinite,direction.z.isFinite else { return nil }
        return simd_normalize(direction/length)
    }

    /// DDA in cell units. A rejected foreground leaf must not hide a later hit.
    func trace(_ p: Vector, _ d: Vector) -> Hit? {
        let side = 1 << tree.depth
        guard p.x.isFinite,p.y.isFinite,p.z.isFinite else { return nil }
        var enter = 0.0, leave = Double.infinity
        var step = SIMD3<Int>(repeating:0), pos = step
        var next = Vector(repeating:.infinity)
        for k in 0..<3 {
            if d[k] == 0 {
                if p[k] < 0 || p[k] >= Double(side) { return nil }
            } else {
                let a = -p[k]/d[k], b = (Double(side)-p[k])/d[k]
                enter = max(enter,min(a,b))
                leave = min(leave,max(a,b))
                step[k] = d[k]>0 ? 1 : -1
            }
        }
        guard enter < leave,leave.isFinite else { return nil }
        for k in 0..<3 {
            let q = max(0,min(Double(side),p[k]+enter*d[k]))
            let i = step[k] < 0 ? Int(ceil(q))-1 : Int(floor(q))
            pos[k] = min(side-1,max(0,i))
            if step[k] != 0 { next[k] = (Double(pos[k]+(step[k]>0 ? 1:0))-p[k])/d[k] }
        }
        // Shear onto the plane normal to the largest component. The same
        // shared edge uses the same two products in either winding.
        var z = 0
        if abs(d.y)>abs(d.x) { z = 1 }
        if abs(d.z)>abs(d[z]) { z = 2 }
        let x = (z+1)%3, y = (x+1)%3, sx = d[x]/d[z], sy = d[y]/d[z]
        func projected(_ v: V3) -> Vector {
            let a = Vector(v)-p
            return Vector(a[x]-sx*a[z],a[y]-sy*a[z],a[z]/d[z])
        }
        for _ in 0...3*side {
            let exit = min(leave,next.min())
            if let byte = tree.attribute(Grid.morton(pos.x,pos.y,pos.z)) {
                let leaf = (byte-tree.attributeStart)/8
                var best: Hit?
                for j in Int(offsets[leaf])..<Int(offsets[leaf+1]) {
                    let id = Int(indices[j])
                    let a = projected(vertices[3*id]), b = projected(vertices[3*id+1]), c = projected(vertices[3*id+2])
                    let edges = Vector(b.x*c.y-b.y*c.x,c.x*a.y-c.y*a.x,a.x*b.y-a.y*b.x)
                    if edges.min() < 0 && edges.max() > 0 { continue }
                    let area = edges.x+edges.y+edges.z
                    guard area != 0 else { continue }
                    let weights = edges/area
                    // Anchoring the interpolation preserves a constant depth exactly.
                    let t = a.z+weights.y*(b.z-a.z)+weights.z*(c.z-a.z)
                    // Roundoff guard applies only to boundaries between adjacent
                    // cells, never to the projected point-in-triangle test.
                    let epsilon = max(1,abs(t))*32*Double.ulpOfOne
                    let meters = t*Double(tree.cell)
                    guard t >= 0, t >= enter-epsilon, t <= exit+epsilon,
                          meters < (best?.distanceMeters ?? .infinity) else { continue }
                    best = Hit(distanceMeters:meters,triangle:id,barycentric:weights,attribute:leaf)
                }
                if let best { return best }
            }
            guard exit < leave else { return nil }
            enter = exit
            for k in 0..<3 where next[k] <= exit {
                pos[k] += step[k]
                if pos[k] < 0 || pos[k] >= side { return nil }
                next[k] = (Double(pos[k]+(step[k]>0 ? 1:0))-p[k])/d[k]
            }
        }
        return nil
    }
}

extension RefinedScene {
    public init(directory: URL) throws {
        guard directory.isFileURL else { throw StudioError("Choose a local refinement folder.") }
        func read(_ name: String, limit: Int) throws -> Data {
            let url = directory.appendingPathComponent(name)
            let info = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, let n = info.fileSize, n <= limit else {
                throw StudioError("Invalid or oversized refinement file.")
            }
            return try Data(contentsOf:url)
        }
        try self.init(snapshot:read("Scene.svo",limit:256<<20),refinement:read("Scene.svorefine",limit:76_000_036))
    }

    /// Publish a fully validated pair under a new folder without modifying an existing snapshot.
    /// A partitioned project bakes one block at a time and streams the snapshot.
    @discardableResult
    public static func export(_ project: Project, to url: URL) throws -> Self {
        guard url.isFileURL, !project.isOctree, !project.isTerrain, project.solid != true,
              (0.5...100).contains(project["cell"]), (0.001...4).contains(project["scale"]) else {
            throw StudioError("Refinement needs an original mesh surface or a combined terrain mesh.")
        }
        let files = FileManager.default
        func publish(_ body: (URL) throws -> Self) throws -> Self {
            guard !files.fileExists(atPath:url.path) else { throw StudioError("Choose a new folder for the ray data.") }
            let temp = url.deletingLastPathComponent().appendingPathComponent(".svor-"+UUID().uuidString)
            try files.createDirectory(at:temp,withIntermediateDirectories:false)
            defer { try? files.removeItem(at:temp) }
            let scene = try body(temp)
            try Task.checkCancellation()
            try files.moveItem(at:temp,to:url)
            return scene
        }
        if project.partitioned == true {
            return try publish { temp in
                let file = temp.appendingPathComponent("Scene.svo"), builder = Builder()
                let result = try PartitionedBake.writeValidated(project,to:file,exclusive:true,faces:builder)
                let tree = Octree(validated: result.file)
                let index = builder.encode(snapshot:tree.bytes)
                let scene = try Self(snapshot:tree.bytes,refinement:index,validated:tree)
                try index.write(to:temp.appendingPathComponent("Scene.svorefine"),options:.withoutOverwriting)
                return scene
            }
        }
        let source = try Triangle.scene(project)
        let scale = Float(project["scale"])
        let grid = try Grid(source,size:Float(project["cell"])/100,limit:1024,scale:scale,fit:project["fit"] > 0.5,
                            metal:project.metal == true,retainFaces:true)
        let tree = try Octree(data:Octree.encode(grid))
        let index = try encode(tree:tree,grid:grid,faces:source,scale:scale)
        let scene = try Self(snapshot:tree.bytes,refinement:index,validated:tree)
        return try publish { temp in
            try tree.bytes.write(to:temp.appendingPathComponent("Scene.svo"),options:.withoutOverwriting)
            try index.write(to:temp.appendingPathComponent("Scene.svorefine"),options:.withoutOverwriting)
            return scene
        }
    }
}
