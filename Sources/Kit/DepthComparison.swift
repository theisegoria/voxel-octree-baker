import Foundation

/// Independent projected triangle reference for the same orthographic +Z rays.
struct DepthComparison {
    static func run(_ project: Project, width: Int, refine: Bool = false) throws -> [String:Any] {
        guard !project.isOctree else { throw StudioError("Compare requires the original triangle scene or project.") }
        let source = try Triangle.scene(project)
        let grid = try Grid(source,size:Float(project["cell"]) / 100,limit:1024,scale:Float(project["scale"]),fit:project["fit"] > 0.5,
                            solid:project.solid == true, edits:project.edits ?? [], metal:project.metal == true,
                            retainFaces:refine)
        let tree = try Octree(data:Octree.encode(grid))
        let side = Float(1 << tree.depth)
        let step = side / Float(width)
        var reference = [Float](repeating:.infinity,count:width * width)
        let scale = Float(project["scale"])
        let companion = refine ? try RefinedScene.encode(tree:tree,grid:grid,faces:source,scale:scale) : nil
        let precise = try companion.map { try RefinedScene(snapshot:tree.bytes,refinement:$0) }
        func projected(_ p: V3) -> V3 {
            let q = (p * scale - grid.origin) / grid.voxelSize
            return V3(q.x / step - 0.5,q.y / step - 0.5,q.z)
        }
        for face in source {
            let a = projected(face.a), b = projected(face.b), c = projected(face.c)
            let ab = b - a, ac = c - a
            let det = ab.x * ac.y - ab.y * ac.x
            guard abs(det) > 1e-10 else { continue }
            let minX = max(0,Int(ceil(min(a.x,b.x,c.x)))), maxX = min(width-1,Int(floor(max(a.x,b.x,c.x))))
            let minY = max(0,Int(ceil(min(a.y,b.y,c.y)))), maxY = min(width-1,Int(floor(max(a.y,b.y,c.y))))
            guard minX <= maxX && minY <= maxY else { continue }
            for y in minY...maxY {
                for x in minX...maxX {
                    let dx = Float(x) - a.x, dy = Float(y) - a.y
                    let u = (dx * ac.y - dy * ac.x) / det
                    let v = (dy * ab.x - dx * ab.y) / det
                    if u >= -1e-6, v >= -1e-6, u + v <= 1.000001 {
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
                let p = V3((Float(x)+0.5)*step,(Float(y)+0.5)*step,-1)
                let depth = reference[y * width + x]
                if let hit = tree.cast(from:p,direction:V3(0,0,1)) {
                    if depth.isFinite {
                        common += 1
                        errors.append(abs(hit.distance - 1 - depth) * tree.cell)
                    } else { extra += 1 }
                } else if depth.isFinite { misses += 1 }
                if let precise {
                    if let hit = precise.trace(SIMD3<Double>(p),[0,0,1]) {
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
                                   "extra_voxel_hits":extra,"cell_m":tree.cell,"axis":"+Z"]
        result["surface_path"] = grid.gpuRechecks == nil ? "cpu" : "metal"
        result["surface_candidates"] = grid.candidates
        if let precise, let companion {
            result["refined_matched_hits"] = surfaceErrors.count
            result["refined_missed_triangle_hits"] = surfaceMisses
            result["refined_extra_hits"] = surfaceExtra
            result["svor_references"] = precise.referenceCount
            result["svor_bytes"] = companion.count
            result["svob_bytes"] = tree.bytes.count
            if !surfaceErrors.isEmpty {
                surfaceErrors.sort()
                result["refined_mean_absolute_depth_m"] = surfaceErrors.reduce(0,+)/Double(surfaceErrors.count)
                result["refined_p95_absolute_depth_m"] = surfaceErrors[Int(Double(surfaceErrors.count-1)*0.95)]
                result["refined_max_absolute_depth_m"] = surfaceErrors.last
            }
        }
        if let checked = grid.gpuRechecks {
            result["metal_library"] = try MetalVoxelizer().startup.library
            result["metal_batches"] = grid.gpuBatches
            result["cpu_boundary_checks"] = checked
        }
        if let stats = grid.solidStats {
            result["reference"] = "original_triangles"
            result["surface_cells"] = stats.shell
            result["interior_cells"] = stats.filled
            result["removed_cells"] = stats.removed
            result["added_cells"] = stats.added
            result["painted_cells"] = stats.painted
            result["occupied_cells"] = grid.cells.count
        }
        if !errors.isEmpty {
            result["mean_absolute_depth_m"] = errors.reduce(0,+) / Float(errors.count)
            result["p95_absolute_depth_m"] = errors[Int(Double(errors.count-1)*0.95)]
        }
        return result
    }
}
