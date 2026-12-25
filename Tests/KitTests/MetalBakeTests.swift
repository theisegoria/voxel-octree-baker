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
    @Test func scalarMaterialBytesMatchCPUAcrossCoveragePaths() throws {
        let a = V3.zero, b = V3(1,0,0), c = V3(0,1,0)
        let faces = [Triangle(a,b,c,[1,0,0]), Triangle(a,c,b,material:.init([0,0,1],roughness:37,metalness:228))]
        let reference = try Grid(faces,size:1/64,limit:1024)
        #expect(reference.cells.values.allSatisfy { $0.roughness == 37 && $0.metalness == 228 })
        let bytes = Octree.encode(reference)
        let gpu = try Grid(faces,size:1/64,limit:1024,metal:true)
        #expect(Octree.encode(gpu) == bytes)
        #expect(try PartitionedBake.data(faces,size:1/64,metal:.automatic).0 == bytes)
    }

    @Test func interpolatedColourBytesMatchCPUAcrossCoveragePaths() throws {
        let paint = MeshPaint(base:[1,1,1], colors:[[1,0,0],[0,1,0],[0,0,1]], albedo:nil, finish:nil,
                              roughness:0.5, metalness:0.25)
        let faces = [Triangle([0,0,0],[1,0,0],[0,1,0], material:.varying(paint,0))]
        let reference = try Grid(faces,size:1/64,limit:1024)
        let bytes = Octree.encode(reference)
        let gpu = try Grid(faces,size:1/64,limit:1024,metal:true)
        #expect(Octree.encode(gpu) == bytes)
        #expect(try PartitionedBake.data(faces,size:1/64,metal:.automatic).0 == bytes)
    }

    @Test func texturedSolidCutAcrossPartitionMatchesMetal() throws {
        let box = try GLTF.read(GLTFColorTests().scene(5121,4,cube:true))
        let tile = MeshTexture(image:try paintTestRaster(), s:.mirror, t:.tile, nearest:false)
        let faces = box.map { t in
            let uv = [t.a,t.b,t.c].map { SIMD2<Float>($0.x * 4, ($0.y+$0.z) * 8) }
            let map = MeshPaint.Map(texture:tile,uv:uv)
            let paint = MeshPaint(base:[1,1,1],colors:[],albedo:map,finish:map,roughness:0.8,metalness:0.5)
            return Triangle(t.a,t.b,t.c,material:.varying(paint,0))
        }
        // The cut spans a block boundary, so the solid path needs a halo.
        let cuts = [VolumeEdit(operation:.cut,center:[0.5,0.0625,0.125],radius:0.05)]
        let reference = try Grid(faces,size:1/64,limit:1024,solid:true,edits:cuts)
        let gpu = try Grid(faces,size:1/64,limit:1024,solid:true,edits:cuts,metal:true)
        let split = try PartitionedBake.data(faces,size:1/64,solid:true,edits:cuts,metal:.automatic)
        let bytes = Octree.encode(reference)
        #expect(reference.cells[Grid.morton(32,4,5)] == nil)
        #expect(Set(reference.cells.values.map(\.roughness)).count > 8)
        #expect(Octree.encode(gpu) == bytes)
        #expect(split.1.partitions > 1 && split.0 == bytes)
    }

    @Test func coverageLibraryAndFreshProfile() throws {
        let actual = try MetalVoxelizer().startup
        #if SWIFT_PACKAGE
        #expect(actual.library == "source")
        #else
        #expect(actual.library == "embedded")
        #endif
        #expect(try MetalVoxelizer(.source).startup.library == "source")
        for flags in [[],["--source"]] {
            let text = try Engine.run(["profile-surface","--samples","3","--json"]+flags)
            let result = try #require(JSONSerialization.jsonObject(with:Data(text.utf8)) as? [String:Any])
            #expect(result["library"] as? String == (flags.isEmpty ? actual.library : "source"))
            #expect(result["sha256"] as? String == "9fa236ea2c73f1d788a3fe7c38521bbff6356bde35cd7204da515e6161bdc7a5")
            #expect(result["candidates"] as? Int == 47468)
            #expect(result["cells"] as? Int == 16198)
            let ms = try #require(result["warm_ms"] as? [Double])
            #expect(ms.count == 3 && ms.allSatisfy { $0.isFinite && $0 > 0 })
            #expect(result["warm_median_ms"] as? Double == ms.sorted()[1])
        }
        #expect(throws:StudioError.self) { try Engine.run(["profile-surface","--samples","0"]) }
        #expect(throws:StudioError.self) { try Engine.run(["profile-surface","--samples","102"]) }
    }

    @Test func coverageAtTouchingGridPlanes() throws {
        let c = V3(0.85,0.17,0.11)
        var totalChecks = 0
        for z in [Float(0.4921875).nextDown, 0.4921875, Float(0.4921875).nextUp] {
            // The lower triangle anchors grid zero so z lies on a cell boundary.
            let points = [V3(0,0,z), V3(1,0,z), V3(0,1,z)]
            let triangles = [Triangle([0,0,0],[1,0,0],[0,1,0],c),
                             Triangle(points[0],points[1],points[2],c),
                             Triangle(points[0],points[2],points[1],[0,1,0])]
            let reference = try Grid(triangles,size:1/64,limit:1024)
            let auto = try Grid(triangles,size:1/64,limit:1024,metal:true)
            let source = try Grid(triangles,size:1/64,limit:1024,metal:true,library:.source)
            #expect(auto.cells.keys == reference.cells.keys)
            #expect(Octree.encode(auto) == Octree.encode(reference))
            #expect(Octree.encode(source) == Octree.encode(reference))
            #expect(auto.gpuRechecks == source.gpuRechecks)
            totalChecks += try #require(auto.gpuRechecks)
        }
        print("Touching planes: \(totalChecks) CPU boundary checks")
        #expect(totalChecks>0)
    }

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
            #if !SWIFT_PACKAGE
            let fallback = try Grid(scene,size:size,limit:1024,metal:true,library:.source)
            try #require(Octree.encode(gpu) == Octree.encode(fallback), "Embedded/source mismatch in soup \(i)")
            try #require(gpu.gpuRechecks == fallback.gpuRechecks, "Boundary disagreement in soup \(i)")
            #endif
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
