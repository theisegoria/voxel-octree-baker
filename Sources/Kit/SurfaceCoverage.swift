import Foundation
import SVOReader

/// Compare every occupied cell with the source triangles, including geometry
/// hidden behind other surfaces. The reference uses double-precision polygon
/// clipping, independent of both bakers' separating-axis overlap tests.
public struct SurfaceCoverage: Sendable {
    public enum Axis: String, CaseIterable, Sendable { case x, y, z }

    public struct Report: Encodable, Sendable {
        public let triangles, degenerateTriangles, depth, side: Int
        public let bakedCells, exactCells, matchedCells, missingCells, boundaryCells, outsideCells: Int
        public let passed: Bool
        public let backend: String
        public let cellM, toleranceCells: Double
        public let originM: SIMD3<Double>
        /// Up to sixteen reproducible cell addresses per failure category.
        public let missingExamples, outsideExamples: [SIMD3<Int>]
    }

    public let report: Report
    // Each pixel holds the severity and a ten-bit coordinate along the
    // viewing axis. For equal severities show the largest hidden coordinate.
    let views: [[UInt16]]

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        return try encoder.encode(report)
    }

    /// Side × side, row-major from the top left. 0 empty, 1 matched, 2 within
    /// tolerance, 3 outside tolerance, 4 missing. A defect wins over any
    /// matching surface at the same pixel, even when the defect is hidden.
    public func projection(_ axis: Axis) -> [UInt8] {
        views[axis.index].map { UInt8($0 >> 10) }
    }

    /// X view looks across Z and up Y. Y view looks across X and down Z.
    /// Z view looks across X and up Y. Returns nil on background pixels.
    public func cell(_ axis: Axis, column: Int, row: Int) -> SIMD3<Int>? {
        let side = report.side
        guard (0..<side).contains(column), (0..<side).contains(row) else { return nil }
        let value = views[axis.index][row*side+column]
        guard value != 0 else { return nil }
        let d = Int(value & 1023)
        switch axis {
        case .x: return SIMD3(d,side-1-row,column)
        case .y: return SIMD3(column,d,row)
        case .z: return SIMD3(column,side-1-row,d)
        }
    }

    /// Compare a fresh full-resolution bake, or check a saved snapshot in
    /// place. The source recipe supplies placement and resolution in both cases.
    public static func inspect(_ project: Project, against file: URL? = nil) throws -> Self {
        try Task.checkCancellation()
        guard !project.isTerrain, !project.isVolume, !project.isOctree,
              project.solid != true, project.edits?.isEmpty != false else {
            throw StudioError("Coverage requires an original mesh surface. Turn off solid interiors and use a mesh without volume edits.")
        }
        let source = try Triangle.scene(project)
        let size = Float(project["cell"])/100, scale = Float(project["scale"]), fit = project["fit"] > 0.5
        guard size.isFinite && size > 0, scale.isFinite && scale > 0 else {
            throw StudioError("Choose a positive cell size and source scale.")
        }
        let frame = try GridFrame(source,size:size,limit:1024,scale:scale,fit:fit)
        let backend: String
        let tree: OctreeFile
        if let file {
            tree = try OctreeFile(contentsOf:file)
            backend = "snapshot-v\(tree.version)"
        } else if project.partitioned == true {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("coverage-\(UUID().uuidString)",isDirectory:true)
            try FileManager.default.createDirectory(at:tmp,withIntermediateDirectories:false)
            defer { try? FileManager.default.removeItem(at:tmp) }
            let output = tmp.appendingPathComponent("surface.svo")
            try PartitionedBake.write(project,to:output,exclusive:true)
            tree = try OctreeFile(contentsOf:output)
            backend = project.metal == true ? "metal-partitioned" : "cpu-partitioned"
        } else {
            let grid = try Grid(source,size:size,limit:1024,scale:scale,fit:fit,metal:project.metal == true)
            tree = try OctreeFile(data:Octree.encode(grid))
            backend = project.metal == true ? "metal" : "cpu"
        }
        guard case .mesh = tree.source, tree.depth == frame.depth,
              tree.origin == frame.base, tree.cellSize == frame.cell else {
            throw StudioError("The snapshot uses a different grid. Check the source mesh, scale, Fit and cell size.")
        }
        return try CoverageSlices(tree:tree,scale:Double(scale)).run(source,backend:backend)
    }
}

private extension SurfaceCoverage.Axis {
    var index: Int {
        switch self { case .x: 0; case .y: 1; case .z: 2 }
    }
}
