import CryptoKit
import Foundation
import Metal
import simd
import Testing
@testable import StudioKit

private struct Shapes {
    var seed: UInt64
    mutating func random() -> Float {
        seed = 6364136223846793005 &* seed &+ 1442695040888963407
        return Float(seed >> 40) / 16777216
    }
    mutating func vertex() -> V3 { V3(random(),random(),random()) }
    /// Small faces, thin faces across many blocks, a coincident reversed face,
    /// a face on cell boundaries and a degenerate face.
    mutating func soup() -> [Triangle] {
        var result = [Triangle(V3(0,0,0),V3(1,0,0.02),V3(0,1,0),vertex()),
                      Triangle(V3(0.25,0.25,0.5),V3(0.75,0.25,0.5),V3(0.25,0.75,0.5),vertex())]
        for _ in 0..<10 {
            let a = vertex()
            result.append(Triangle(a,a + (vertex() - V3(repeating:0.5)) * 0.2,a + (vertex() - V3(repeating:0.5)) * 0.2,vertex()))
        }
        for axis in 0..<3 {
            var corners = [vertex(),vertex(),vertex()]
            let level = random()
            for i in 0..<3 { corners[i][axis] = level + 0.03 * random() }
            result.append(Triangle(corners[0],corners[1],corners[2],vertex()))
        }
        let first = result[4]
        result.append(Triangle(first.a,first.c,first.b,vertex()))
        result.append(Triangle(first.a,first.a,first.b,vertex()))
        return result
    }
    mutating func box(_ center: V3, _ size: V3, turned: Bool) -> [Triangle] {
        var u = V3(1,0,0), v = V3(0,1,0), w = V3(0,0,1)
        if turned {
            u = simd_normalize(vertex() - V3(0.5,0.5,0.47))
            v = simd_normalize(simd_cross(u,vertex() - V3(0.52,0.5,0.5)))
            w = simd_cross(u,v)
        }
        let corners = (0..<8).map { i in
            center + (u * (i & 1 == 0 ? -size.x : size.x) + v * (i & 2 == 0 ? -size.y : size.y)
                      + w * (i & 4 == 0 ? -size.z : size.z)) * 0.5
        }
        let color = vertex()
        return [(0,2,3,1),(4,5,7,6),(0,1,5,4),(2,6,7,3),(0,4,6,2),(1,3,7,5)].flatMap { a,b,c,d in
            [Triangle(corners[a],corners[b],corners[c],color),Triangle(corners[a],corners[c],corners[d],color)]
        }
    }
}

private func digest(_ data: Data) -> String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }

/// GPU parity for partitioned bakes. Metal decides coverage per block, the CPU
/// decides cells near an interval limit, and every file must match the CPU bytes.
@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
struct PartitionedMetalTests {
    @Test func partitionedMetalMatchesPartitionedCPUBytes() throws {
        var checked = 0, deepest = 0, rechecks = 0, single = 0
        for seed in 0..<48 {
            var shapes = Shapes(seed:UInt64(seed) &* 0x9E3779B97F4A7C15 &+ 23)
            let triangles = shapes.soup()
            let size: Float = [1.0/40, 1.0/90, 1.0/200, 1.0/310, 1.0/700][seed % 5]
            let scale: Float = seed % 6 == 0 && seed % 5 != 4 ? 1.4 : 1, fit = seed % 7 == 0
            let (cpu,cpuReport) = try PartitionedBake.data(triangles,size:size,scale:scale,fit:fit)
            let library: MetalVoxelizer.Library = seed % 4 == 3 ? .source : .automatic
            let (gpu,gpuReport) = try PartitionedBake.data(triangles,size:size,scale:scale,fit:fit,metal:library)
            #expect(gpu == cpu)
            #expect(gpuReport.candidates == cpuReport.candidates && gpuReport.leaves == cpuReport.leaves)
            #expect(gpuReport.gpuRechecks != nil && cpuReport.gpuRechecks == nil)
            if cpuReport.leaves <= 2_000_000, let grid = try? Grid(triangles,size:size,limit:1024,scale:scale,fit:fit,metal:true) {
                #expect(Octree.encode(grid) == gpu)
                single += 1
            }
            rechecks += gpuReport.gpuRechecks ?? 0
            deepest = max(deepest,gpuReport.depth)
            checked += 1
        }
        print("Partitioned Metal parity: \(checked) scenes, \(single) single-pass Metal matches, deepest tree \(deepest), \(rechecks) CPU rechecks")
        #expect(checked == 48 && deepest == 10 && single > 24)
    }

    @Test func partitionedMetalSolidsAndEditsMatchCPU() throws {
        let brick = try Data(contentsOf:URL(fileURLWithPath:#filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Examples/Knob.i16"))
        typealias D = SIMD3<Double>
        let log: [VolumeEdit] = [
            VolumeEdit(operation:.cut,center:D(0.5,0.5,0.5),radius:0.18,material:nil,end:nil,roughness:nil,brick:nil),
            VolumeEdit(operation:.addBox,center:D(0.8,0.2,0.8),radius:0.08,material:.slate,end:nil,roughness:nil,brick:nil),
            VolumeEdit(operation:.paintCapsule,center:D(0.2,0.2,0.2),radius:0.05,material:.chalk,end:D(0.8,0.8,0.8),roughness:nil,brick:nil),
            VolumeEdit(operation:.roughness,center:D(0.6,0.4,0.5),radius:0.2,material:nil,end:nil,roughness:40,brick:nil),
            VolumeEdit(operation:.cutCapsule,center:D(0.1,0.5,0.5),radius:0.04,material:nil,end:D(0.9,0.5,0.5),roughness:nil,brick:nil),
            VolumeEdit(operation:.cutBrick,center:D(0.3,0.3,0.7),radius:0.1,material:nil,end:nil,roughness:nil,brick:brick),
        ]
        try VolumeEdit.validate(log)
        var checked = 0
        for seed in 0..<16 {
            var shapes = Shapes(seed:UInt64(seed) &+ 0xB0C5)
            var triangles = shapes.box(V3(0.5,0.5,0.5),V3(repeating:0.5),turned:false)
            triangles += shapes.box(V3(0.5,0.5,0.5),V3(repeating:0.2),turned:true)
            triangles += shapes.box(V3(0.3,0.7,0.4),V3(0.2,0.1,0.3),turned:seed % 2 == 0)
            let edits = Array(log.prefix(seed % 7))
            let size: Float = [1.0/60, 1.0/130, 1.0/260, 1.0/400][seed % 4]
            let cpu = try PartitionedBake.data(triangles,size:size,solid:true,edits:edits)
            let gpu = try PartitionedBake.data(triangles,size:size,solid:true,edits:edits,metal:.automatic)
            #expect(gpu.0 == cpu.0)
            #expect(gpu.1.solid == cpu.1.solid)
            checked += 1
        }
        #expect(checked == 16)
    }

    /// Fill each queue limit exactly inside block zero. The winning face is
    /// the first job in the next batch, followed by a distant Morton prefix.
    @Test func coincidentWinnerSurvivesBothBatchLimitsAndEmptyPrefixes() throws {
        let a = V3.zero, far = V3(repeating: 800)
        let marker = Triangle(far, far + V3(0.25,0,0), far + V3(0,0.25,0), V3(0,1,0))
        for (span, copies) in [(Float(0.25), 8192), (Float(31), 32)] {
            let b = V3(span,0,span), c = V3(0,span,span)
            let first = Triangle(a,b,c,V3(1,0,0))
            let winner = Triangle(a,c,b,V3(0,0,1))
            let triangles = Array(repeating: first, count: copies) + [winner,marker]
            let reference = try Grid(triangles,size:1,limit:1024)
            #expect(reference.cells[0]?.color == winner.color)
            let (cpu,report) = try PartitionedBake.data(triangles,size:1)
            let (gpu,metal) = try PartitionedBake.data(triangles,size:1,metal:.automatic)
            #expect(cpu == gpu)
            #expect(gpu == Octree.encode(reference))
            #expect(metal.partitions == 2 && metal.gpuBatches == 2)
            #expect(metal.candidates == report.candidates)
            #expect(metal.references == copies + 2)
        }
    }

    /// One block that fills a GPU batch alone, groups of many blocks, and more
    /// than 8,192 queued faces in one group.
    @Test func partitionedMetalGroupBoundaries() throws {
        var shapes = Shapes(seed:0x6A0B)
        var triangles = [Triangle]()
        // Sixty coincident layers over a corner block: about 3.9 million candidates in one block.
        for i in 0..<60 {
            let color = shapes.vertex()
            triangles.append(Triangle(V3(0,0,0.02),V3(0.3,0.01,0.03),V3(0.01,0.3,0.05),color))
            if i % 2 == 0 { triangles.append(Triangle(V3(0,0,0.02),V3(0.01,0.3,0.05),V3(0.3,0.01,0.03),color)) }
        }
        // Twenty thousand tiny faces spread across the grid.
        for _ in 0..<20_000 {
            let a = shapes.vertex()
            triangles.append(Triangle(a,a + (shapes.vertex() - V3(repeating:0.5)) * 0.01,a + (shapes.vertex() - V3(repeating:0.5)) * 0.01,shapes.vertex()))
        }
        triangles.append(Triangle(V3(1,1,1),V3(0.9,1,0.95),V3(1,0.9,0.9),shapes.vertex()))
        let size: Float = 1.0/1000
        let (cpu,report) = try PartitionedBake.data(triangles,size:size)
        let (gpu,gpuReport) = try PartitionedBake.data(triangles,size:size,metal:.automatic)
        #expect(gpu == cpu)
        #expect(report.depth == 10 && report.candidates > MetalVoxelizer.batchSize * 3)
        #expect(gpuReport.gpuBatches > 3)
        print("Partitioned Metal groups: \(report.partitions) blocks, \(gpuReport.gpuBatches) batches, \(gpuReport.gpuRechecks ?? 0) rechecks")
    }

    /// Commands and files: the GPU file equals the CPU file, including past the
    /// two-million-cell single-pass limit.
    @Test func partitionedMetalCommandsMatchCPUFiles() throws {
        let compare = ["compare","--partitioned","--width","16","--view","axes","--json"]
        func report(_ path: String) throws -> [String:Any] {
            let result = try Engine.run(compare + [path])
            return try #require(JSONSerialization.jsonObject(with:Data(result.utf8)) as? [String:Any])
        }
        let cpu = try report("--cpu"), gpu = try report("--gpu")
        #expect(gpu["surface_path"] as? String == "metal-partitioned")
        #expect((gpu["metal_batches"] as? Int ?? 0) > 0)
        #expect(gpu["cpu_boundary_checks"] != nil)
        let cpuViews = try #require(cpu["views"] as? [[String:Any]])
        let gpuViews = try #require(gpu["views"] as? [[String:Any]])
        let first = try JSONSerialization.data(withJSONObject:cpuViews,options:.sortedKeys)
        let second = try JSONSerialization.data(withJSONObject:gpuViews,options:.sortedKeys)
        #expect(first == second)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("partitioned-metal-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:folder) }
        let cube = URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("../../Examples/Cube.obj").path
        func path(_ name: String) -> String { folder.appendingPathComponent(name).path }
        for (name,flags) in [("surface",["--cell-cm","0.5"]),("large",["--cell-cm","0.625","--scale","4"]),
                             ("carved",["--cell-cm","0.625","--solid","--edit","cut,0.5,0.5,0.5,0.3"])] {
            _ = try Engine.run(["bake",cube]+flags+["--partitioned","--out",path(name+"-cpu.svo")])
            _ = try Engine.run(["bake",cube]+flags+["--partitioned","--gpu","--out",path(name+"-gpu.svo")])
            #expect(try digest(Data(contentsOf:URL(fileURLWithPath:path(name+"-gpu.svo"))))
                    == digest(Data(contentsOf:URL(fileURLWithPath:path(name+"-cpu.svo")))))
        }
        #expect(try Octree(data:Data(contentsOf:URL(fileURLWithPath:path("large-gpu.svo")),options:.alwaysMapped)).leaves > 2_000_000)
        _ = try Engine.run(["demo","--partitioned","--gpu","--out",path("demo-gpu.svo")])
        _ = try Engine.run(["demo","--out",path("demo.svo")])
        #expect(try Data(contentsOf:URL(fileURLWithPath:path("demo-gpu.svo"))) == Data(contentsOf:URL(fileURLWithPath:path("demo.svo"))))
        _ = try Engine.run(["recipe",cube,"--cell-cm","1","--partitioned","--gpu","--out",path("cube.svoproject")])
        let project = try Project.read(Data(contentsOf:URL(fileURLWithPath:path("cube.svoproject"))))
        #expect(project.metal == true && project.partitioned == true)
        let report = try PartitionedBake.write(project,to:folder.appendingPathComponent("project.svo"))
        #expect(report.gpuRechecks != nil)
        _ = try Engine.run(["bake",cube,"--cell-cm","1","--out",path("single.svo")])
        #expect(try Data(contentsOf:folder.appendingPathComponent("project.svo")) == Data(contentsOf:URL(fileURLWithPath:path("single.svo"))))
    }
}
