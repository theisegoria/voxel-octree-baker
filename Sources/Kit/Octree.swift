import Foundation
import simd

private extension Data {
    mutating func u32(_ n: Int) {
        var word = UInt32(n).littleEndian
        Swift.withUnsafeBytes(of: &word) { append(contentsOf: $0) }
    }
    func word(_ offset: Int) -> Int {
        withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
    }
}

/// Sparse tree. The first six node levels stay together. Lower levels occupy
/// consecutive subtrees, each grouped by its depth-five Morton prefix.
struct Octree: Sendable {
    private(set) var bytes: Data
    let depth: Int
    let nodes: Int
    let leaves: Int
    let chunks: Int
    let levelCounts: [Int]
    let cell: Float
    let origin: V3
    var attributeStart: Int { 128 + nodes * 8 }

    static func encode(_ grid: Grid) -> Data {
        let keys = grid.cells.keys.sorted()
        var nodes = Data(), attributes = Data(), directory = Data()
        struct Work {
            let prefix: Int
            let level: Int
            let range: Range<Int>
            let index: Int
        }
        var deferred = [Work]()
        func allocate() -> Int {
            let slot = nodes.count / 8
            nodes.append(contentsOf: repeatElement(UInt8(0), count: 8))
            return slot
        }
        func populate(_ item: Work, top: Bool) {
            if top && item.level == 5 && grid.depth > 6 {
                deferred.append(item)
                return
            }
            let leaf = item.level == grid.depth - 1
            let start = (leaf ? attributes.count : nodes.count) / 8
            let shift = (grid.depth - item.level - 1) * 3
            var cursor = item.range.lowerBound
            var mask: UInt8 = 0
            var children = [Work]()
            while cursor < item.range.upperBound {
                let first = cursor
                let prefix = keys[cursor] >> shift
                mask |= 1 << (prefix & 7)
                repeat { cursor += 1 } while cursor < item.range.upperBound && keys[cursor] >> shift == prefix
                if leaf {
                    if let sample = grid.cells[keys[first]] { attributes.append(contentsOf: sample.bytes) }
                } else {
                    children.append(Work(prefix: prefix, level: item.level + 1, range: first..<cursor, index: allocate()))
                }
            }
            let at = item.index * 8
            nodes[at] = mask
            nodes[at + 1] = leaf ? mask : 0
            for b in 0..<4 { nodes[at + 4 + b] = UInt8(truncatingIfNeeded: start >> (b * 8)) }
            for child in children { populate(child, top: top) }
        }
        func record(_ prefix: Int, _ level: Int, _ nodeStart: Int, _ leafStart: Int) {
            for v in [prefix, level, nodeStart, nodes.count / 8 - nodeStart, leafStart, attributes.count / 8 - leafStart] {
                directory.u32(v)
            }
        }
        populate(Work(prefix: 0, level: 0, range: keys.indices, index: allocate()), top: true)
        record(0, 0, 0, 0)
        for item in deferred {
            let start = nodes.count / 8, first = attributes.count / 8
            populate(item, top: false)
            record(item.prefix, item.level, start, first)
        }
        var bytes = Data("SVOB".utf8)
        for v in [1,128,grid.depth,nodes.count / 8,keys.count,directory.count / 24] { bytes.u32(v) }
        for f in [grid.voxelSize,grid.origin.x,grid.origin.y,grid.origin.z] { bytes.u32(Int(f.bitPattern)) }
        for v in [128,128 + nodes.count,128 + nodes.count + attributes.count,grid.triangles] { bytes.u32(v) }
        bytes.append(contentsOf: repeatElement(UInt8(0), count: 128 - bytes.count))
        bytes.append(nodes)
        bytes.append(attributes)
        bytes.append(directory)
        return bytes
    }

    init(data: Data) throws {
        let invalid = StudioError("Invalid or unsupported SVOB file.")
        guard data.count >= 128, data.starts(with: "SVOB".utf8), data.word(4) == 1, data.word(8) == 128 else { throw invalid }
        let depth = data.word(12), nodes = data.word(16), leaves = data.word(20), chunks = data.word(24)
        let directory = 128 + (nodes + leaves) * 8
        guard (1...10).contains(depth), nodes > 0, leaves > 0, chunks > 0,
              data.word(44) == 128, data.word(48) == 128 + nodes * 8, data.word(52) == directory,
              data.count == directory + chunks * 24 else { throw invalid }
        func scalar(_ offset: Int) -> Float { Float(bitPattern: UInt32(data.word(offset))) }
        let cell = scalar(28), origin = V3(scalar(32),scalar(36),scalar(40))
        guard cell.isFinite, cell > 0, origin.x.isFinite, origin.y.isFinite, origin.z.isFinite else { throw invalid }
        var n = 0, l = 0
        for index in 0..<chunks {
            let at = directory + index * 24
            guard data.word(at + 4) == (index == 0 ? 0 : 5),
                  data.word(at + 8) == n, data.word(at + 16) == l else { throw invalid }
            n += data.word(at + 12)
            l += data.word(at + 20)
        }
        guard n == nodes, l == leaves else { throw invalid }
        var counts = [Int](repeating:0,count:depth)
        var seen = [Bool](repeating: false, count: nodes)
        var used = [Bool](repeating: false, count: leaves)
        func validate(_ node: Int, _ level: Int) throws {
            guard !seen[node] else { throw invalid }
            seen[node] = true
            counts[level] += 1
            let at = 128 + node * 8
            let mask = data[at], leaf = level == depth - 1
            let first = data.word(at + 4), end = first + mask.nonzeroBitCount
            guard mask != 0, data[at + 1] == (leaf ? mask : 0), end <= (leaf ? leaves : nodes) else { throw invalid }
            for i in first..<end {
                if leaf {
                    guard !used[i] else { throw invalid }
                    used[i] = true
                } else { try validate(i, level + 1) }
            }
        }
        try validate(0, 0)
        guard !seen.contains(false), !used.contains(false) else { throw invalid }
        self.levelCounts = counts
        self.depth = depth
        self.nodes = nodes
        self.leaves = leaves
        self.chunks = chunks
        self.bytes = data
        self.origin = origin
        self.cell = cell
    }

    /// Walk each occupied cell exactly once, carrying the physical attribute
    /// index through chunk boundaries. A validated tree is at most ten levels deep.
    func visitLeaves(_ visit: (Int, Int) throws -> Void) rethrows {
        try bytes.withUnsafeBytes { raw in
            func walk(_ node: Int, _ prefix: Int, _ level: Int) throws {
                let offset = 128 + node * 8
                let mask = raw[offset]
                var index = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)))
                for child in 0..<8 where mask & (1 << child) != 0 {
                    let key = (prefix << 3) | child
                    if level == depth - 1 { try visit(key, index) }
                    else { try walk(index, key, level + 1) }
                    index += 1
                }
            }
            try walk(0, 0, 0)
        }
    }

    /// Pass just the leaf byte span. The node and chunk tables are immutable.
    func copyingAttributes(_ update: (UnsafeMutableRawBufferPointer) throws -> Void) rethrows -> Self {
        var copy = self
        let range = attributeStart..<(attributeStart+leaves*8)
        try copy.bytes.withUnsafeMutableBytes { (all: UnsafeMutableRawBufferPointer) in
            try update(UnsafeMutableRawBufferPointer(rebasing:all[range]))
        }
        return copy
    }

    func attribute(_ key: Int) -> Int? {
        var index = 0
        for d in (0..<depth).reversed() {
            let bit: UInt8 = 1 << ((key >> (3 * d)) & 7)
            let at = 128 + 8 * index
            let mask = bytes[at]
            if mask & bit == 0 { return nil }
            index = bytes.word(at + 4) + (mask & (bit - 1)).nonzeroBitCount
        }
        return attributeStart + index * 8
    }

    /// Orthographic DDA in grid coordinates. Entry distance is retained for depth comparisons.
    func cast(from p: V3, direction d: V3) -> (offset: Int, distance: Float)? {
        let side = 1 << depth
        var near: Float = 0, far: Float = .infinity
        var delta = V3(repeating: .infinity), next = delta
        var step = SIMD3<Int>(repeating: 0)
        for k in 0..<3 {
            if d[k] == 0 {
                if p[k] < 0 || p[k] >= Float(side) { return nil }
            } else {
                let t0 = -p[k] / d[k], t1 = (Float(side) - p[k]) / d[k]
                near = max(near, min(t0,t1))
                far = min(far, max(t0,t1))
                delta[k] = abs(1 / d[k])
                step[k] = d[k] > 0 ? 1 : -1
            }
        }
        guard near < far, near.isFinite else { return nil }
        let entry = p + (near + 0.0001) * d
        var voxel = SIMD3<Int>(repeating: 0)
        for k in 0..<3 {
            voxel[k] = min(side - 1, max(0, Int(floor(entry[k]))))
            if step[k] != 0 { next[k] = (Float(voxel[k] + (step[k] > 0 ? 1 : 0)) - p[k]) / d[k] }
        }
        for _ in 0..<(3 * side + 1) {
            if let offset = attribute(Grid.morton(voxel.x,voxel.y,voxel.z)) { return (offset,near) }
            near = simd_reduce_min(next)
            if near >= far { break }
            for k in 0..<3 where next[k] <= near {
                voxel[k] += step[k]
                if voxel[k] < 0 || voxel[k] >= side { return nil }
                next[k] += delta[k]
            }
        }
        return nil
    }

    /// The regular render and lighting diagnostic use identical camera rays.
    func traceImage(width: Int, row: () throws -> Void,
                    pixel: (Int, Int, (offset: Int, distance: Float)?) -> Void) rethrows {
        let side = Float(1 << depth)
        let forward = simd_normalize(V3(-0.45,-0.34,-1))
        let right = simd_normalize(simd_cross(forward,V3(0,1,0)))
        let up = simd_cross(right,forward)
        for y in 0..<width {
            try row()
            for x in 0..<width {
                let u = (Float(x) + 0.5) / Float(width) - 0.5
                let v = 0.5 - (Float(y) + 0.5) / Float(width)
                let origin = V3(repeating: side * 0.5) + (right * u + up * v) * (1.58 * side) - forward * (2 * side)
                pixel(x,y,cast(from: origin, direction: forward))
            }
        }
    }

    func render(width: Int) -> Data {
        var data = Data("P6\n\(width) \(width)\n255\n".utf8)
        let side = Float(1 << depth)
        traceImage(width: width, row: {}) { _,_,hit in
            if let hit {
                let shade = min(1, max(0.35, 1.48 - hit.distance / (3.5 * side)))
                for k in 0..<3 { data.append(UInt8(Float(bytes[hit.offset + k]) * shade)) }
            } else { data.append(contentsOf: [22,29,40]) }
        }
        return data
    }
}
