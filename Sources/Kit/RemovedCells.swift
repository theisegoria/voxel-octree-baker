import Foundation

/// One selected cut. Keep only Morton keys and the four material bytes, so
/// neighboring cells whose normals have already changed do not affect output.
/// The synchronous bake owns its collector. Ordinary bakes have no collector.
final class RemovalCollector {
    static let maximumCells = 2_000_000
    let index: Int
    private let limit: Int
    private var keys: [UInt64] = []
    var origin = V3.zero
    var cell: Float = 0

    init(index: Int, limit: Int = maximumCells) {
        self.index = index
        self.limit = limit
    }

    func include(key: Int, surface: Surface) throws {
        guard keys.count < limit else {
            throw StudioError("This cut removes more than \(limit) cells. Split it into smaller cuts or increase the cell size.")
        }
        let bytes = surface.bytes
        let rgb = UInt64(bytes[0]) | UInt64(bytes[1]) << 8 | UInt64(bytes[2]) << 16
        keys.append((UInt64(key) << 32) | rgb | (UInt64(bytes[3]) << 24))
    }

    func encode(expected: Int) throws -> RemovedCells {
        guard cell > 0, cell.isFinite, expected == keys.count else {
            throw StudioError("Cut count and removed cell records disagree.")
        }
        try Task.checkCancellation()
        keys.sort()
        let base = SIMD3<Double>(origin), size = Double(cell)
        let header = """
        ply
        format binary_little_endian 1.0
        comment Voxel Octree Baker removed cells
        comment units metres
        comment sequence \(index+1)
        comment cell_m \(size)
        comment origin_m \(base.x) \(base.y) \(base.z)
        element vertex \(keys.count)
        property double x
        property double y
        property double z
        property uchar red
        property uchar green
        property uchar blue
        property uchar roughness
        property uint morton
        end_header

        """
        var data = Data(header.utf8)
        data.reserveCapacity(data.count + 32 * keys.count)
        var previous = -1
        for (offset,entry) in keys.enumerated() {
            if offset % 4096 == 0 { try Task.checkCancellation() }
            let key = Int(entry >> 32)
            guard key > previous else { throw StudioError("Duplicate removed cell in the same cut.") }
            previous = key
            let position = base + (SIMD3<Double>(Grid.position(key)) + SIMD3(repeating:0.5)) * size
            var tuple = (position.x.bitPattern.littleEndian, position.y.bitPattern.littleEndian,
                         position.z.bitPattern.littleEndian, entry.littleEndian)
            withUnsafeBytes(of: &tuple) { data.append(contentsOf:$0) }
        }
        return RemovedCells(sequence:index+1, count:keys.count, cellM:size, ply:data)
    }
}

public struct RemovedCells: Sendable {
    public let sequence: Int
    public let count: Int
    public let cellM: Double
    public let ply: Data
    public var volumeM3: Double { Double(count)*cellM*cellM*cellM }

    public func save(to url: URL) throws {
        guard url.pathExtension.lowercased() == "ply" else { throw StudioError("Choose a new .ply file.") }
        try EditLog.publish(ply,to:url)
    }
}

public extension Engine {
    /// List cells that existed immediately before this one-based cut, including
    /// the results of earlier material edits. Subsequent strokes do not change it.
    static func removedCells(_ project: Project, step: Int) throws -> RemovedCells {
        guard project.solid == true, !project.isTerrain, !project.isOctree,
              let edits = project.edits, step > 0, step <= edits.count, edits[step-1].operation.isCut else {
            throw StudioError("Choose the one-based number of a cut in a solid source recipe.")
        }
        let collector = RemovalCollector(index:step-1)
        let stats: SolidStats?
        if project.partitioned == true {
            stats = try PartitionedBake.validate(project, collecting:collector).solid
        } else {
            stats = try grid(project,preview:false,collecting:collector).solidStats
        }
        guard let impacts = stats?.impacts, impacts.indices.contains(step-1) else {
            throw StudioError("Missing solid edit statistics.")
        }
        return try collector.encode(expected:impacts[step-1].changed)
    }
}
