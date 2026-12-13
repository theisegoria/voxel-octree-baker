import Foundation
import Metal
import Testing
@testable import StudioKit

private struct Soup {
    var seed: UInt64
    mutating func random() -> Float {
        seed = 6364136223846793005 &* seed &+ 1442695040888963407
        return Float(seed >> 40) / 16777216
    }
    mutating func vertex() -> V3 { V3(random(),random(),random()) }
    mutating func generate() -> [Triangle] {
        var result: [Triangle] = []
        for _ in 0..<8 {
            result.append(Triangle(vertex(),vertex(),vertex(),vertex()))
        }
        // Coincident surfaces with different attributes must resolve in source order.
        let first = result[0]
        result.append(Triangle(first.a,first.c,first.b,vertex()))
        return result
    }
}

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
struct MetalBakeTests {
    @Test func triangleBatchesProduceCanonicalBytes() throws {
        let limit = ProcessInfo.processInfo.environment["SVO_EXTENDED_METAL"] == "1" ? 1000 : 12
        var generator = Soup(seed: 0x6d53)
        var candidates = 0, checks = 0, total = 0
        for i in 0..<limit {
            let scene = generator.generate()
            let size = Float(1) / Float(7 + i%10)
            let cpu = try Grid(scene,size:size,limit:1024)
            let gpu = try Grid(scene,size:size,limit:1024,metal:true)
            try #require(cpu.cells.keys == gpu.cells.keys, "Occupancy mismatch in soup \(i)")
            try #require(Octree.encode(cpu) == Octree.encode(gpu), "Attribute or ordering mismatch in soup \(i)")
            total += cpu.cells.count
            candidates += gpu.candidates
            checks += try #require(gpu.gpuRechecks)
        }
        print("Metal occupancy and bytes: \(limit) soups, \(candidates) candidates, \(checks) reference checks, \(total) occupied cells")
    }

    @Test func crossesBatchBoundaryAndPreservesWinner() throws {
        let points = [V3(0,0,0),V3(1,0,1),V3(0,1,1)]
        let red = Triangle(points[0],points[1],points[2],V3(1,0,0))
        let blue = Triangle(points[0],points[1],points[2],V3(0,0,1))
        let cpu = try Grid([red,blue],size:0.009,limit:1024)
        let gpu = try Grid([red,blue],size:0.009,limit:1024,metal:true)
        #expect(gpu.gpuBatches > 2)
        #expect(Octree.encode(cpu) == Octree.encode(gpu))
        #expect(gpu.cells.values.allSatisfy { $0.color == V3(0,0,1) })
    }

    @Test func recipeAndCLICanOverrideTheSurfacePath() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let mesh = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Cube.obj")
        let recipe = dir.appendingPathComponent("metal.svoproject")
        _ = try Engine.run(["recipe",mesh.path,"--gpu","--solid","--cell-cm","8","--edit","cut,0.5,0.5,0.5,0.2","--out",recipe.path])
        let project = try Project.read(Data(contentsOf:recipe))
        #expect(project.metal == true)
        let result = try Engine.run(["compare",recipe.path,"--width","16","--json"])
        let stats = try JSONSerialization.jsonObject(with:Data(result.utf8)) as? [String:Any]
        #expect(stats?["surface_path"] as? String == "metal")
        let reference = dir.appendingPathComponent("cpu.svo")
        _ = try Engine.run(["bake",recipe.path,"--cpu","--out",reference.path])
        #expect(try Engine.baked(project).bytes == Data(contentsOf:reference))
        #expect(throws: StudioError.self) { try Engine.run(["compare","--gpu","--cpu"]) }
        #expect(throws: StudioError.self) { try Engine.run(["compare","--gpu","--gpu"]) }
    }

    @Test func aqueductAndRoomTimings() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let cube = try Triangle.obj(Data(contentsOf: root.appendingPathComponent("Examples/Cube.obj")))
        let extended = ProcessInfo.processInfo.environment["SVO_EXTENDED_METAL"] == "1"
        for (name,mesh,cell) in [("aqueduct",Triangle.demo(),Float(0.02)), ("room",cube,extended ? Float(0.005) : 0.04)] {
            let warm = try Grid(mesh,size:cell,limit:1024,metal:true)
            let bytes = Octree.encode(warm)
            var times: [[Double]] = [[],[]]
            for iteration in 0..<(extended ? 9 : 1) {
                for path in (iteration.isMultiple(of:2) ? [0,1] : [1,0]) {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let grid = try Grid(mesh,size:cell,limit:1024,metal:path==1)
                    times[path].append(Double(DispatchTime.now().uptimeNanoseconds - start)/1e6)
                    try #require(Octree.encode(grid) == bytes)
                }
            }
            let medians = times.map { $0.sorted()[$0.count/2] }
            print("Surface timing \(name), \(warm.candidates) candidates, \(warm.cells.count) cells, CPU \(medians[0]) ms, Metal \(medians[1]) ms, speedup \(medians[0]/medians[1])")
        }
    }
}
