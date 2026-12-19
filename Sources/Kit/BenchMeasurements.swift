import Foundation
import Metal

extension StudioBench {
    // Compiled into the standalone tool so bench does not depend on the checkout.
    static func editCube() -> Project {
        var p = Project()
        p.inputName = "Cube.obj"
        p.input = Data("""
        v 0 0 0
        v 1 0 0
        v 1 1 0
        v 0 1 0
        v 0 0 1
        v 1 0 1
        v 1 1 1
        v 0 1 1
        f 4 3 2 1
        f 5 6 7 8
        f 1 2 6 5
        f 2 3 7 6
        f 3 4 8 7
        f 4 1 5 8
        """.utf8)
        p["cell"] = 1.25
        p.solid = true
        return p
    }

    static func editMetrics() throws -> [BenchMetric] {
        let session = try SolidPublication(editCube())
        let base = session.stream
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let path = folder.appendingPathComponent("edit.svo")
        defer { try? FileManager.default.removeItem(at: folder) }
        var rows = [BenchMetric]()
        let name = "voxel.solidcube.edit."
        for (radius, label) in [(0.5,"0_5"), (1.0,"1"), (2.0,"2")] {
            // Constant penetration at the centre of the near face. A centred
            // sphere of either larger radius would erase the entire fixture.
            let edits = [VolumeEdit(operation:.cut, center:SIMD3(0.5,0.5,0.2-radius), radius:radius)]
            try base.bytes.write(to:path, options:.atomic)
            let start = DispatchTime.now().uptimeNanoseconds
            let next = try session.appending(edits).stream
            try next.bytes.write(to:path, options:.atomic)
            let ms = Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
            guard next.generation == base.generation + 1 else { throw StudioError("The benchmark cut removed no cells.") }
            rows.append(BenchMetric(name+"sphere_\(label)m.ms",ms,"ms"))
            if radius == 1 {
                let subtrees = next.entries.dropFirst()
                let rewritten = subtrees.filter { !$0.isEmpty && $0.version == next.generation }.count
                rows.append(BenchMetric(name+"chunks_rewritten",Double(rewritten),"chunks"))
                rows.append(BenchMetric(name+"chunks_total",Double(subtrees.count),"chunks"))
            }
        }
        return rows
    }

    static func cellMismatch(_ a: Grid, _ b: Grid) -> Int {
        var mismatches = 0
        for (key, sample) in a.cells where b.cells[key]?.packed != sample.packed { mismatches += 1 }
        for key in b.cells.keys where a.cells[key] == nil { mismatches += 1 }
        return mismatches
    }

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
        rows.append(BenchMetric("voxel.aqueduct.nodes",Double(octree.nodes),"nodes"))
        rows.append(BenchMetric("voxel.aqueduct.chunks",Double(octree.chunks),"chunks"))
        if gate == "gpu" {
            let cpu = try Engine.grid(Project(),preview:false)
            guard let queue = MTLCreateSystemDefaultDevice()?.makeCommandQueue() else {
                throw StudioError("Metal is required for the GPU gate.")
            }
            let cache = try ViewerUpload(queue:queue)
            let base = try SolidPublication(editCube())
            _ = try cache.upload(base)
            let cut = try base.appending([VolumeEdit(operation:.cut,center:SIMD3(0.5,0.5,-0.8),radius:1)])
            let uploadStart = DispatchTime.now().uptimeNanoseconds
            _ = try cache.upload(cut)
            rows.append(BenchMetric("voxel.solidcube.edit.upload.ms",elapsed(uploadStart),"ms"))
            rows.append(BenchMetric("voxel.solidcube.edit.upload.bytes",Double(cache.payloadBytes),"bytes"))
            rows.append(BenchMetric("voxel.solidcube.edit.upload.control_bytes",Double(cache.controlBytes),"bytes"))
            rows.append(BenchMetric("voxel.aqueduct.gpu_parity.cell_mismatch",
                                    Double(cellMismatch(grid,cpu)),"cells",threshold:0))
        }
        let stats = try DepthComparison.run(p,width:128)
        for key in ["missed_triangle_hits","extra_voxel_hits","mean_absolute_depth_m","p95_absolute_depth_m"] {
            if let number = stats[key] as? NSNumber {
                rows.append(BenchMetric("voxel.aqueduct."+key,number.doubleValue,key.hasSuffix("_m") ? "m" : "rays",
                                        threshold:key == "missed_triangle_hits" ? 0 : nil))
            }
        }
        if gate == "cpu" {
            rows += try editMetrics()
            var boxProject = editCube()
            boxProject["cell"] = 5
            let boxFile = try Engine.streamed(boxProject).bytes
            let source = try EngineExports.Source(boxFile,reference:boxProject)
            let cover = try EngineExports.occluders(source)
            let covered = cover.reduce(0) { $0+$1.volume }
            rows.append(BenchMetric("voxel.solidcube.occluders.boxes",Double(cover.count),"boxes"))
            rows.append(BenchMetric("voxel.solidcube.occluders.coverage",Double(covered)/Double(source.occupied.count),"fraction",better:"higher"))
            let voxelSource = try EngineExports.Source(boxFile)
            let densityStart = DispatchTime.now().uptimeNanoseconds
            let distances = try EngineExports.density(voxelSource,factor:4,occupancy:false)
            rows.append(BenchMetric("voxel.solidcube.density.ms",elapsed(densityStart),"ms"))
            rows.append(.bytes("voxel.solidcube.density.file",distances))
            rows.append(.bytes("voxel.solidcube.density.occupancy",try EngineExports.density(voxelSource,factor:4,occupancy:true)))
            let far = try EngineExports.farfield(voxelSource,level:3,merged:false)
            rows.append(BenchMetric("voxel.solidcube.farfield.boxes",Double(far.boxes.count),"boxes"))
            rows.append(BenchMetric("voxel.solidcube.farfield.triangles",Double(EngineExports.word(boxFile,56)),"triangles"))
            rows.append(.bytes("voxel.solidcube.farfield.file",try EngineExports.encodeBoxes(voxelSource,far.boxes,
                                                                                         magic:"SFAR",factor:far.factor)))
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
