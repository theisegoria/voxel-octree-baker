import Foundation
import simd

/// A ray hit: the attribute index of the cell and the ray parameter where the ray enters it.
public struct OctreeHit: Equatable, Sendable {
    public let attribute: UInt32
    /// In cells for a unit direction.
    public let distance: Float

    public init(attribute: UInt32, distance: Float) {
        self.attribute = attribute
        self.distance = distance
    }
}

/// A Swift ray caster over a validated octree, independent of the portable C++ reader.
///
/// `uniform` repeats the reader's cell-by-cell walk with the same arithmetic. `skipping` steps over
/// whole empty octants; the Metal viewer uses the same steps. Rays are in grid coordinates.
public struct OctreeRayCaster: Sendable {
    public enum Traversal: Sendable {
        case uniform
        case skipping
    }

    public let file: OctreeFile
    private let side: Int32
    private let depth: Int

    public init(_ file: OctreeFile) {
        self.file = file
        side = Int32(file.side)
        depth = file.depth
    }

    /// Attribute index of a cell, or the bit level at which the descent met an empty octant.
    /// An empty octant found at level `k` is a cube of `1 << k` cells.
    @inline(__always)
    func descend(_ p: SIMD3<Int32>) -> (index: UInt32?, level: Int) {
        let data = file.storage
        var index = 0
        var k = depth - 1
        while k >= 0 {
            let at = 128 + index * 8
            let shift = Int32(k)
            let child = Int((p.x >> shift) & 1) | Int((p.y >> shift) & 1) << 1 | Int((p.z >> shift) & 1) << 2
            let bit = UInt8(1) << UInt8(child)
            let mask = data.byte(at)
            if mask & bit == 0 { return (nil, k) }
            index = data.word(at + 4) + (mask & (bit &- 1)).nonzeroBitCount
            k -= 1
        }
        return (UInt32(index), 0)
    }

    /// Attribute index of an occupied cell.
    public func leafIndex(x: Int, y: Int, z: Int) -> UInt32? {
        guard x >= 0, y >= 0, z >= 0, x < Int(side), y < Int(side), z < Int(side) else { return nil }
        return descend(SIMD3(Int32(x), Int32(y), Int32(z))).index
    }

    /// First occupied cell along a ray.
    public func cast(origin p: SIMD3<Float>, direction d: SIMD3<Float>, traversal: Traversal = .skipping) -> OctreeHit? {
        let extent = Float(side)
        var enter: Float = 0, leave = Float.infinity
        var next = SIMD3<Float>(repeating: .infinity), delta = next
        var position = SIMD3<Int32>.zero, step = SIMD3<Int32>.zero
        for k in 0..<3 {
            guard p[k].isFinite, d[k].isFinite else { return nil }
            if d[k] == 0 {
                if p[k] < 0 || p[k] >= extent { return nil }
                continue
            }
            let a = -p[k] / d[k], b = (extent - p[k]) / d[k]
            enter = max(enter, min(a, b))
            leave = min(leave, max(a, b))
            step[k] = d[k] > 0 ? 1 : -1
            delta[k] = abs(1 / d[k])
        }
        guard enter < leave, leave.isFinite else { return nil }
        for k in 0..<3 {
            // One fused multiply-add, as the C++ reader compiles this expression.
            let x = p[k].addingProduct(enter + 0.0001, d[k])
            guard x.isFinite else { return nil }
            position[k] = Int32(min(max(x, 0), extent - 1))
            if step[k] != 0 { next[k] = (Float(position[k] + (step[k] > 0 ? 1 : 0)) - p[k]) / d[k] }
        }
        switch traversal {
        case .uniform:
            // An empty octant stays empty until one of its high coordinate bits
            // changes. Keep every cell crossing in the portable reader's order
            // (including ties), but descend only when entering a different cube.
            // Jumping directly to the far face would change Float rounding.
            var remaining = 3 * Int(side) + 1
            var x = position.x, y = position.y, z = position.z
            var tx = next.x, ty = next.y, tz = next.z
            while remaining > 0 {
                let found = descend(SIMD3(x, y, z))
                if let index = found.index { return OctreeHit(attribute: index, distance: enter) }
                let size = Int32(1) << found.level
                let bx = x, by = y, bz = z
                repeat {
                    enter = min(tx, min(ty, tz))
                    if enter >= leave { return nil }
                    if tx <= enter { x &+= step.x; tx += delta.x }
                    if ty <= enter { y &+= step.y; ty += delta.y }
                    if tz <= enter { z &+= step.z; tz += delta.z }
                    remaining -= 1
                } while remaining > 0 && UInt32(bitPattern: (x ^ bx) | (y ^ by) | (z ^ bz)) < UInt32(size)
                // Both the empty cube and the root have power-of-two sides.
                if UInt32(bitPattern: x | y | z) >= UInt32(side) { return nil }
            }
            return nil
        case .skipping:
            for _ in 0...(3 * Int(side)) {
                let found = descend(position)
                if let index = found.index { return OctreeHit(attribute: index, distance: enter) }
                // Leave the empty cube of 1 << level cells through its nearest far face.
                let level = Int32(found.level), size = Int32(1) << level
                let low = (position &>> level) &<< level
                var exit = SIMD3<Float>(repeating: .infinity)
                for k in 0..<3 where step[k] != 0 {
                    exit[k] = (Float(step[k] > 0 ? low[k] + size : low[k]) - p[k]) / d[k]
                }
                let out = min(exit.x, min(exit.y, exit.z))
                if out >= leave { return nil }
                for k in 0..<3 {
                    if step[k] != 0 && exit[k] <= out {
                        position[k] = step[k] > 0 ? low[k] + size : low[k] - 1
                        if position[k] < 0 || position[k] >= side { return nil }
                    } else {
                        let x = (p[k] + out * d[k]).rounded(.down)
                        position[k] = Int32(min(max(x, Float(low[k])), Float(low[k] + size - 1)))
                    }
                }
                enter = out
            }
            return nil
        }
    }
}
