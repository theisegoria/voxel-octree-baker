import Foundation

/// Independent projected triangle reference for the same orthographic +Z rays.
struct DepthComparison {
    /// With no `views`, the original positive-Z comparison and its output.
    static func run(_ project: Project, width: Int, refine: Bool = false, views: [ComparisonView] = [],
                    camera: ViewerComparisonCamera? = nil,
                    onMap: ((ViewerComparison.DepthMap) -> Void)? = nil) throws -> [String:Any] {
        guard (8...512).contains(width) else { throw StudioError("Choose a comparison width of 8–512 pixels.") }
        guard !project.isOctree else { throw StudioError("Compare requires the original triangle scene or project.") }
        guard !project.isTerrain else { throw StudioError("Views apply to triangle meshes. Terrain comparison walks the whole tree.") }
        if refine && (project.metal == true || project.solid == true) {
            throw StudioError("Triangle refinement requires a CPU surface bake. Use --cpu and turn off solid interiors.")
        }
        let source = try Triangle.scene(project)
        // A partitioned tree is read from a temporary file, so it has no in-memory leaf limit.
        let builder = project.partitioned == true && refine ? RefinedScene.Builder() : nil
        let partitioned = project.partitioned == true ? try MappedBake.project(project, faces:builder) : nil
        let grid = partitioned == nil ? try Grid(source,size:Float(project["cell"]) / 100,limit:1024,scale:Float(project["scale"]),fit:project["fit"] > 0.5,
                            solid:project.solid == true, shellParity:project.shellParity == true,
                            edits:project.edits ?? [], metal:project.metal == true,
                            retainFaces:refine) : nil
        let tree = try partitioned?.0 ?? Octree(data:grid.map(Octree.encode) ?? Data())
        let scale = Float(project["scale"])
        let companion = try builder?.encode(snapshot:tree.bytes)
            ?? grid.flatMap { refine ? try RefinedScene.encode(tree:tree,grid:$0,faces:source,scale:scale) : nil }
        let precise = try companion.map { try RefinedScene(snapshot:tree.bytes,refinement:$0) }
        var selected = views
        if let camera { selected.append(try camera.view(in:tree)) }
        var result = selected.isEmpty
            ? try positiveZ(tree:tree,source:source,scale:scale,width:width,precise:precise)
            : try ViewComparison.run(tree:tree,source:source,scale:scale,width:width,views:selected,precise:precise,onMap:onMap)
        result["cell_m"] = tree.cell
        if project.shellParity == true { result["shell_parity"] = true }
        let rechecks = partitioned?.1.gpuRechecks ?? grid?.gpuRechecks
        result["surface_path"] = (rechecks == nil ? "cpu" : "metal") + (partitioned == nil ? "" : "-partitioned")
        result["surface_candidates"] = partitioned?.1.candidates ?? grid?.candidates ?? 0
        if let report = partitioned?.1 {
            result["partitions"] = report.partitions
            result["partition_references"] = report.references
            result["largest_partition_cells"] = report.largestPartition
            result["occupied_cells"] = report.leaves
            result["svob_bytes"] = report.bytes
        }
        if let precise, let companion {
            result["svor_references"] = precise.referenceCount
            result["svor_bytes"] = companion.count
            result["svob_bytes"] = tree.bytes.count
        }
        if let checked = rechecks {
            result["metal_library"] = try MetalVoxelizer().startup.library
            result["metal_batches"] = partitioned?.1.gpuBatches ?? grid?.gpuBatches ?? 0
            result["cpu_boundary_checks"] = checked
        }
        if let stats = partitioned?.1.solid ?? grid?.solidStats {
            result["reference"] = "original_triangles"
            result["surface_cells"] = stats.shell
            result["interior_cells"] = stats.filled
            result["removed_cells"] = stats.removed
            result["added_cells"] = stats.added
            result["painted_cells"] = stats.painted
            result["occupied_cells"] = tree.leaves
        }
        return result
    }

    /// A square grid of +Z rays against an independently projected triangle
    /// raster. Keep the projection in Double through the barycentric test.
    private static func positiveZ(tree: Octree, source: [Triangle], scale: Float, width: Int,
                                  precise: RefinedScene?) throws -> [String:Any] {
        typealias D = SIMD3<Double>
        let side = Double(1 << tree.depth)
        let step = side / Double(width)
        var reference = [Double](repeating:.infinity,count:width * width)
        func projected(_ p: V3) -> D {
            let q = GridFrame.point(p,scale:scale,origin:tree.origin,cell:tree.cell)
            return D(q.x / step - 0.5,q.y / step - 0.5,q.z)
        }
        for face in source {
            let a = projected(face.a), b = projected(face.b), c = projected(face.c)
            let ab = b - a, ac = c - a
            let det = ab.x * ac.y - ab.y * ac.x
            let ulen = sqrt(ab.x*ab.x+ab.y*ab.y+(ab.z/step)*(ab.z/step))
            let vlen = sqrt(ac.x*ac.x+ac.y*ac.y+(ac.z/step)*(ac.z/step))
            guard abs(det) > 1e-12 * ulen * vlen else { continue }
            let minX = max(0,Int(floor(min(a.x,b.x,c.x)))), maxX = min(width-1,Int(ceil(max(a.x,b.x,c.x))))
            let minY = max(0,Int(floor(min(a.y,b.y,c.y)))), maxY = min(width-1,Int(ceil(max(a.y,b.y,c.y))))
            guard minX <= maxX && minY <= maxY else { continue }
            for y in minY...maxY {
                for x in minX...maxX {
                    let dx = Double(x) - a.x, dy = Double(y) - a.y
                    let u = (dx * ac.y - dy * ac.x) / det
                    let v = (dy * ab.x - dx * ab.y) / det
                    if u >= -1e-9, u <= 1+1e-9, v >= -1e-9, u + v <= 1+1e-9 {
                        let i = y * width + x
                        reference[i] = min(reference[i],a.z + ab.z*u + ac.z*v)
                    }
                }
            }
        }
        var common = 0, misses = 0, extra = 0, errors = [Float]()
        var surfaceMisses = 0, surfaceExtra = 0, surfaceErrors = [Double]()
        for y in 0..<width {
            try Task.checkCancellation()
            for x in 0..<width {
                let p = D((Double(x)+0.5)*step,(Double(y)+0.5)*step,-1)
                let depth = reference[y * width + x]
                if let hit = tree.cast(from:V3(p),direction:V3(0,0,1)) {
                    if depth.isFinite {
                        common += 1
                        errors.append(Float(abs(Double(hit.distance)-1-depth) * Double(tree.cell)))
                    } else { extra += 1 }
                } else if depth.isFinite { misses += 1 }
                if let precise {
                    if let hit = precise.trace(p,[0,0,1]) {
                        if depth.isFinite {
                            let referenceMeters = (Double(depth)+1)*Double(tree.cell)
                            surfaceErrors.append(abs(hit.distanceMeters-referenceMeters))
                        } else { surfaceExtra += 1 }
                    } else if depth.isFinite { surfaceMisses += 1 }
                }
            }
        }
        errors.sort()
        var result: [String:Any] = ["rays":width*width,"matched_hits":common,"missed_triangle_hits":misses,
                                   "extra_voxel_hits":extra,"axis":"+Z"]
        if precise != nil {
            result["refined_matched_hits"] = surfaceErrors.count
            result["refined_missed_triangle_hits"] = surfaceMisses
            result["refined_extra_hits"] = surfaceExtra
            if !surfaceErrors.isEmpty {
                surfaceErrors.sort()
                result["refined_mean_absolute_depth_m"] = surfaceErrors.reduce(0,+)/Double(surfaceErrors.count)
                result["refined_p95_absolute_depth_m"] = surfaceErrors[Int(Double(surfaceErrors.count-1)*0.95)]
                result["refined_max_absolute_depth_m"] = surfaceErrors.last
            }
        }
        if !errors.isEmpty {
            result["mean_absolute_depth_m"] = errors.reduce(0,+) / Float(errors.count)
            result["p95_absolute_depth_m"] = errors[Int(Double(errors.count-1)*0.95)]
        }
        return result
    }
}
