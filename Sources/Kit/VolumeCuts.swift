import Foundation
import simd

/// A bit per *removed solid*, allocated only in touched 8×8×8 tiles.
/// An edit through existing cave air never counts as lost material.
struct VolumeCuts {
    typealias I = SIMD3<Int>
    private(set) var shapes: [EditShape] = []
    private(set) var removed = 0
    private(set) var candidates = 0
    private var size = I.zero
    private var blocks = I.zero
    private var offsets = [UInt32]()
    private var words = [UInt64]()

    private func block(_ p: I) -> Int {
        (p.x >> 3) + blocks.x * ((p.y >> 3) + blocks.y * (p.z >> 3))
    }

    private func bit(_ p: I) -> UInt64 {
        UInt64(1) << ((p.x & 7) + 8 * (p.y & 7))
    }

    private mutating func mark(_ p: I) {
        let index = block(p)
        if offsets[index] == 0 {
            offsets[index] = UInt32(words.count + 1)
            words.append(contentsOf: repeatElement(0, count: 8))
        }
        let word = Int(offsets[index])-1 + (p.z & 7)
        let mask = bit(p)
        if words[word] & mask == 0 {
            words[word] |= mask
            removed += 1
        }
    }

    func contains(_ p: I) -> Bool {
        guard removed > 0, p.x >= 0, p.y >= 0, p.z >= 0, p.x < size.x, p.y < size.y, p.z < size.z else { return false }
        let address = offsets[block(p)]
        return address != 0 && words[Int(address)-1 + (p.z & 7)] & bit(p) != 0
    }

    /// Point the newly exposed material towards the cavity. Leave original
    /// normals untouched if no face was exposed or opposite faces cancel.
    func wallNormal(_ p: I) -> V3? {
        var normal = V3.zero
        for axis in 0..<3 {
            var low = p, high = p
            low[axis] -= 1
            high[axis] += 1
            if contains(low) { normal[axis] -= 1 }
            if contains(high) { normal[axis] += 1 }
        }
        return normal == .zero ? nil : normal
    }

    /// Comparison revisits the geometry, independent of the baked bit map.
    func reference(_ p: I) -> Bool {
        shapes.contains { shape in
            shape.zs.contains(p.z) && shape.ys.contains(p.y) && shape.xs.contains(p.x) &&
                shape.intersects(SIMD3<Double>(p) + SIMD3(repeating:0.5))
        }
    }

    mutating func append(_ edit: VolumeEdit, field: VolumeField, priorCandidates: Int = 0,
                         row: (Range<Int>,Int,Int,(Int) -> Void) -> Void) throws {
        size = field.voxels
        let shape = EditShape(edit,origin:field.origin,cell:field.cell,side:max(size.x,size.y,size.z))
        func clip(_ r: ClosedRange<Int>, _ count: Int) -> Range<Int> {
            min(count,r.lowerBound)..<min(count,r.upperBound+1)
        }
        let xs = clip(shape.xs,size.x), ys = clip(shape.ys,size.y), zs = clip(shape.zs,size.z)
        candidates += xs.count * ys.count * zs.count
        guard candidates + priorCandidates <= 75_000_000 else {
            throw StudioError("Cuts exceed 75 million candidate cells. Reduce the brush size or use larger voxels.")
        }
        shapes.append(shape)
        if offsets.isEmpty {
            blocks = (size &+ 7) / I(repeating:8)
            offsets = [UInt32](repeating:0, count:blocks.x * blocks.y * blocks.z)
        }
        for z in zs {
            try Task.checkCancellation()
            for y in ys {
                row(xs,y,z) { x in
                    let p = I(x,y,z)
                    if shape.intersects(SIMD3<Double>(p) + SIMD3(repeating:0.5)) { mark(p) }
                }
            }
        }
    }
}
