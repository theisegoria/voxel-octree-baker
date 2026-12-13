import Foundation

extension StudioBench {
    static func measure(_ gate: String) throws -> ([BenchMetric],Int) {
        guard ["cpu","gpu"].contains(gate) else {
            throw StudioError("Available benchmark gates for this build: cpu, gpu.")
        }
        func elapsed(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds-start)/1e6 }
        var rows = [BenchMetric]()

        var p = Project()
        p.metal = gate == "gpu"
        let start = DispatchTime.now().uptimeNanoseconds
        let grid = try Engine.grid(p,preview:false)
        rows.append(BenchMetric("voxel.aqueduct.surface",elapsed(start),"ms"))
        let octree = try Octree(data:Octree.encode(grid))
        rows.append(.bytes("voxel.aqueduct.file",octree.bytes))
        rows.append(BenchMetric("voxel.aqueduct.resident",Double(octree.bytes.count)/Double(octree.leaves),"bytes/cell"))
        let stats = try DepthComparison.run(p,width:128)
        for key in ["missed_triangle_hits","extra_voxel_hits","mean_absolute_depth_m","p95_absolute_depth_m"] {
            if let number = stats[key] as? NSNumber {
                rows.append(BenchMetric("voxel.aqueduct."+key,number.doubleValue,key.hasSuffix("_m") ? "m" : "rays",
                                        threshold:key == "missed_triangle_hits" ? 0 : nil))
            }
        }
        if gate == "cpu" {
            // Half-centimetre cells give a depth-eight tree with separate chunks.
            var fine = Project()
            fine["cell"] = 0.5
            let single = try Octree.encode(Engine.grid(fine,preview:false))
            fine.partitioned = true
            let began = DispatchTime.now().uptimeNanoseconds
            let split = try PartitionedBake.data(fine).0
            rows.append(BenchMetric("voxel.aqueduct5mm.partitioned",elapsed(began),"ms"))
            rows.append(BenchMetric("voxel.aqueduct5mm.partitioned_mismatch",split == single ? 0 : 1,"files",threshold:0))
        }
        return (rows,0)
    }
}
