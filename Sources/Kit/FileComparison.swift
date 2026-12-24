import Foundation
import SVOReader

/// Partitioned bakes for `compare`, the ray preview and the edit-log base checksum.
///
/// The snapshot streams to a temporary file, as an export does, and is then read
/// through a private mapping. The file is removed at once; the mapping keeps it
/// readable until the tree is released. Memory holds the validator's flags and the
/// pages a caller touches, which the system can drop, never the assembled tree.
enum MappedBake {
    /// Bake a partitioned mesh, terrain or volume project.
    static func project(_ project: Project, faces: RefinedScene.Builder? = nil) throws -> (Octree, PartitionedReport) {
        try temporary { file, _ in try PartitionedBake.writeValidated(project, to: file, faces: faces) }
    }

    /// Run a bake that emits the snapshot in order. `bake` receives the spool stem and the emitter.
    static func emitted(_ bake: (URL, (Data) throws -> Void) throws -> PartitionedReport) throws -> (Octree, PartitionedReport) {
        try temporary { file, stem in
            guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
                throw StudioError("Cannot create a temporary bake. Free some disk space.")
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            var pending = Data()
            let report = try bake(stem) { block in
                pending.append(block)
                if pending.count >= 1 << 20 {
                    try autoreleasepool { try handle.write(contentsOf: pending) }
                    pending.removeAll(keepingCapacity: true)
                }
            }
            try handle.write(contentsOf: pending)
            return (try OctreeFile(contentsOf: file), report)
        }
    }

    private static func temporary(_ body: (URL, URL) throws -> (OctreeFile, PartitionedReport)) throws -> (Octree, PartitionedReport) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("svob-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("bake.svo")
        let (reader, report) = try body(file, folder.appendingPathComponent("bake"))
        guard reader.version == 1, reader.leafCount == report.leaves,
              reader.nodeCount == report.nodes, reader.chunkCount == report.chunks else {
            throw StudioError("Invalid or unsupported SVOB file.")
        }
        return (Octree(validated: reader), report)
    }
}
