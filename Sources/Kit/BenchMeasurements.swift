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
        return (rows,0)
    }
}
