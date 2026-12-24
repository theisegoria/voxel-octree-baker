import Foundation

/// SVOB v1, in the order expected by SVOReader and Voxel View. Siblings
/// occupy consecutive slots. Attributes follow the sorted Morton keys.
enum PhoneOctree {
    private struct Branch {
        let slot: Int
        let level: Int
        let keys: Range<Int>
    }

    static func encode(_ cells: [Int: UInt64], depth: Int, origin: SIMD3<Float>, cell: Float, triangles: Int) throws -> Data {
        let keys = cells.keys.sorted()
        var nodes: [UInt64] = [0]
        var chunks = [Branch]()
        var stack = [Branch]()

        func populate(_ root: Branch, resident: Bool) throws {
            stack.append(root)
            while let branch = stack.popLast() {
                if branch.slot.isMultiple(of: 1024) { try Task.checkCancellation() }
                if resident && depth > 6 && branch.level == 5 {
                    chunks.append(branch)
                    continue
                }
                let shift = 3 * (depth - branch.level - 1)
                let first = shift == 0 ? branch.keys.lowerBound : nodes.count
                let stackStart = stack.count
                var cursor = branch.keys.lowerBound, mask: UInt64 = 0
                while cursor < branch.keys.upperBound {
                    let start = cursor, prefix = keys[start] >> shift
                    mask |= 1 << (prefix & 7)
                    repeat { cursor += 1 } while cursor < branch.keys.upperBound && keys[cursor] >> shift == prefix
                    if shift != 0 {
                        stack.append(Branch(slot: nodes.count, level: branch.level + 1, keys: start..<cursor))
                        nodes.append(0)
                    }
                }
                nodes[branch.slot] = (UInt64(first) << 32 | (shift == 0 ? mask << 8 : 0) | mask).littleEndian
                // Pop octants in ascending order so the directory is also sorted.
                stack[stackStart...].reverse()
            }
        }

        try populate(Branch(slot: 0, level: 0, keys: keys.indices), resident: true)
        var directory: [UInt32] = [0, 0, 0, UInt32(nodes.count), 0, chunks.isEmpty ? UInt32(keys.count) : 0]
        for chunk in chunks {
            let start = nodes.count
            try populate(chunk, resident: false)
            let prefix = keys[chunk.keys.lowerBound] >> (3 * (depth - 5))
            directory += [UInt32(prefix), 5, UInt32(start), UInt32(nodes.count - start),
                          UInt32(chunk.keys.lowerBound), UInt32(chunk.keys.count)]
        }

        let attributes = 128 + nodes.count * 8, table = attributes + keys.count * 8
        var header: [UInt32] = [0x424f_5653, 1, 128, UInt32(depth), UInt32(nodes.count), UInt32(keys.count),
                                UInt32(directory.count / 6), cell.bitPattern, origin.x.bitPattern, origin.y.bitPattern,
                                origin.z.bitPattern, 128, UInt32(attributes), UInt32(table), UInt32(triangles)]
        header += repeatElement(0, count: 32 - header.count)
        var bytes = Data(capacity: table + directory.count * 4)
        header.map(\.littleEndian).withUnsafeBytes { bytes.append(contentsOf: $0) }
        nodes.withUnsafeBytes { bytes.append(contentsOf: $0) }
        var leaves = [UInt64]()
        leaves.reserveCapacity(keys.count)
        for (index, key) in keys.enumerated() {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard let attribute = cells[key] else { throw PhoneBake.Failure.invalidMesh }
            leaves.append(attribute.littleEndian)
        }
        leaves.withUnsafeBytes { bytes.append(contentsOf: $0) }
        directory.map(\.littleEndian).withUnsafeBytes { bytes.append(contentsOf: $0) }
        return bytes
    }
}
