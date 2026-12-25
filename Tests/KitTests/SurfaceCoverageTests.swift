import Foundation
import Metal
import Testing
@testable import StudioKit

/// Three reduced witnesses from the deep-grid contact corpus. In order, a
/// triangle passes through the interior of a cell near a corner, touches a
/// corner on its face, and touches a corner at an edge midpoint. Coordinates
/// are dyadic so the ground truth is independent of decimal text conversion.
private func contacts() -> [Triangle] {
    let color = V3(0.4,0.6,0.8)
    func face(_ a: V3, _ b: V3, _ c: V3) -> Triangle { Triangle(a/16,b/16,c/16,color) }
    return [
        face(V3(repeating:0.5),V3(1.5,1.5,0.5),V3(1.5,0.5,1.5)),
        face(V3(959.2978515625,706.6025390625,609.8623046875),
             V3(958.345703125,712.427734375,609.31640625),V3(950.3564453125,707.9697265625,616.82135009765625)),
        face(V3(705.740234375,696.6552734375,620.4462890625),
             V3(702.8349609375,695.4921875,623.8310546875),V3(706.4248046875,701.8525390625,618.72265625)),
        face(V3(747.6455078125,638.125,605.51171875),
             V3(736.3544921875,631.875,620.48828125),V3(742.71875,634.4609375,612.8203125))
    ]
}

@Test func coveragePreservesDeepCornerContacts() throws {
    let source = contacts()
    let grid = try Grid(source,size:1/16,limit:1024)
    #expect(grid.depth == 10 && grid.origin == .zero)
    #expect(grid.cells[Grid.morton(956,709,612)] != nil)
    for p in [SIMD3(705,698,621),SIMD3(742,635,613)] {
        for z in (p.z-1)...p.z { for y in (p.y-1)...p.y { for x in (p.x-1)...p.x {
            #expect(grid.cells[Grid.morton(x,y,z)] != nil)
        } } }
    }
    #expect(try PartitionedBake.data(source,size:1/16).0 == Octree.encode(grid))
    var p = Project()
    p.inputName = "contacts.obj"
    var lines = [String]()
    for (i,face) in source.enumerated() {
        for v in [face.a,face.b,face.c] { lines.append("v \(v.x) \(v.y) \(v.z)") }
        lines.append("f \(3*i+1) \(3*i+2) \(3*i+3)")
    }
    p.input = Data(lines.joined(separator:"\n").utf8)
    p["cell"] = 6.25
    let report = try SurfaceCoverage.inspect(p).report
    #expect(report.passed && report.missingCells == 0)
}

@Test func coverageKeepsBothDistantPanelsInTheStoredGrid() throws {
    // The old Float origin rounded up to 350000, placing the first panel
    // 0.596 cells outside the grid and silently baking only the second.
    var p = Project()
    p.inputName = "panels.obj"
    p.input = Data("""
    v 500000 0 0
    v 500000 1 0
    v 500000 0 1
    v 500001 0 0
    v 500001 1 0
    v 500001 0 1
    f 1 2 3
    f 4 5 6
    """.utf8)
    p["cell"] = 1
    p["scale"] = 0.7
    let source = try Triangle.scene(p)
    let grid = try Grid(source,size:0.01,limit:1024,scale:0.7,retainFaces:true)
    #expect(grid.origin == V3(Float(350_000).nextDown,-0.005,-0.005))
    #expect(Set(grid.cells.keys.map { Grid.position($0).x }) == Set([2,72]))
    let coarse = try Engine.grid(p,preview:true)
    #expect(!coarse.fittedOriginGap)
    #expect(Set(coarse.cells.keys.map { Grid.position($0).x }) == Set([1,39]))
    let bytes = Octree.encode(grid)
    #expect(try PartitionedBake.data(p).0 == bytes)
    let report = try SurfaceCoverage.inspect(p).report
    #expect(report.passed && report.matchedCells > 4_800)
    // The refinement reader checks that all stored corners are in range.
    let tree = try Octree(data:bytes)
    let index = try RefinedScene.encode(tree:tree,grid:grid,faces:source,scale:0.7)
    let scene = try RefinedScene(snapshot:bytes,refinement:index)
    let first = try #require(scene.cast(from:[349999,0.1,0.1],direction:[1,0,0]))
    let last = try #require(scene.cast(from:[350001,0.1,0.1],direction:[-1,0,0]))
    #expect(first.triangle == 0 && last.triangle == 1)
    #expect(abs(first.distanceMeters - (500000 * Double(Float(0.7)) - 349999)) < 1e-6)
}

@Test func coverageGrowsTheGridWhenOnlyTheFarPanelWouldBeClipped() throws {
    let positions: [Float] = [1_000_000,1_000_000.5]
    let panels = positions.map { x in
        Triangle(V3(x,0,0),V3(x,0.125,0),V3(x,0,0.125),V3(repeating:1))
    }
    // The span alone takes 30 cells, but the nearest usable origin places
    // the faces at 2.384 and 32.384. They cannot both fit in a 32-cell cube.
    let grid = try Grid(panels,size:0.005,limit:1024,scale:0.3)
    #expect(grid.depth == 6 && grid.voxelSize == 0.005)
    #expect(Set(grid.cells.keys.map { Grid.position($0).x }) == Set([2,32]))
    #expect(throws:StudioError.self) { try Grid(panels,size:0.005,limit:32,scale:0.3) }
}

@Test func coverageFitsPreviewOriginGapWithoutChangingFixedExport() throws {
    var settings = Project()
    settings["cell"] = 10
    settings["scale"] = 0.7
    settings["clip"] = 0.5
    // The nearest usable origin is ~52.079 metres before the panel. That
    // fits the export but used to prevent opening it in the 40-cell preview.
    for axis in [0,2] {
        let vertices = axis == 0 ? "v 1000000000 0 0\nv 1000000000 1 0\nv 1000000000 0 1"
                                 : "v 0 0 1000000000\nv 1 0 1000000000\nv 0 1 1000000000"
        let p = try Engine.importing(Data((vertices + "\nf 1 2 3\n").utf8),named:"distant.obj",into:settings)
        #expect(p["cell"] == 10 && p["fit"] == 0)
        let coarse = try Engine.grid(p,preview:true)
        #expect(coarse.fittedOriginGap && coarse.voxelSize > 1.3 && coarse.voxelSize < 1.4)
        #expect(coarse.cells.count == 1 && coarse.depth == 6)
        #expect(Set(coarse.cells.keys.map { Grid.position($0)[axis] }) == Set([39]))
        let view = try Engine.preview(p,mode:3,time:0)
        #expect(view.curves == [[1]] && view.mesh.vertices.count == 36)
        let positions = view.mesh.vertices.map { $0.position[axis] }
        #expect(positions.min() == -1.05 && positions.max() == 1.05)
        let full = try Engine.grid(p,preview:false)
        #expect(!full.fittedOriginGap && full.voxelSize == 0.1 && full.depth == 10)
        #expect(Set(full.cells.keys.map { Grid.position($0)[axis] }) == Set([520]))
        let bytes = Octree.encode(full)
        #expect(try PartitionedBake.data(p).0 == bytes)
        var fitted = p
        fitted["fit"] = 1
        #expect(try Engine.baked(fitted).bytes == bytes)
    }
}

@Test func coverageFitAccountsForAnUnrepresentableOriginAtTheGridLimit() throws {
    let x: Float = 1_000_000_000
    let face = Triangle(V3(x,0,0),V3(x,1,0),V3(x,0,1),V3(repeating:1))
    let grid = try Grid([face],size:0.01,limit:1024,scale:0.7,fit:true)
    #expect(grid.fittedOriginGap && grid.depth == 10)
    #expect(grid.voxelSize > 0.05 && grid.voxelSize < 0.051)
    #expect(Set(grid.cells.keys.map { Grid.position($0).x }) == Set([1023]))
    #expect(try PartitionedBake.data([face],size:0.01,scale:0.7,fit:true).0 == Octree.encode(grid))
    for value: Float in [0,-1,.infinity,.nan] {
        #expect(throws:StudioError.self) { try GridFrame([face],size:value,limit:40,scale:0.7,fit:true) }
        #expect(throws:StudioError.self) { try GridFrame([face],size:0.1,limit:40,scale:value,fit:true) }
    }
}

@Test func coverageRefusesUnrepresentablePlacementBeforeBaking() throws {
    let x: Float = 1_000_000_000
    let face = Triangle(V3(x,0,0),V3(x,1,0),V3(x,0,1),V3(repeating:1))
    // The gap to the preceding Float origin exceeds 52 metres at this scale.
    #expect(throws:StudioError.self) { try GridFrame([face],size:0.01,limit:1024,scale:0.7,fit:false) }
    #expect(throws:StudioError.self) { try PartitionedBake.data([face],size:0.01,scale:0.7) }
    let coarse = try Grid([face],size:1,limit:1024,scale:0.7)
    #expect(Set(coarse.cells.keys.map { Grid.position($0).x }) == Set([52]))
}

@Test(.enabled(if:MTLCreateSystemDefaultDevice() != nil,"Requires a Metal device"))
func coverageMetalRechecksDeepCornersAgainstDoubleIntervals() throws {
    let source = contacts()
    let reference = try Octree.encode(Grid(source,size:1/16,limit:1024))
    let single = try Grid(source,size:1/16,limit:1024,metal:true)
    let (bytes,report) = try PartitionedBake.data(source,size:1/16,metal:.automatic)
    #expect((report.gpuRechecks ?? 0) > 0)
    #expect(Octree.encode(single) == reference && bytes == reference)
}

private struct CoverageFixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    let cube = URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("../../Examples/Cube.obj")
    func project(inside z: Double? = nil) throws -> Project {
        var obj = try String(contentsOf:cube,encoding:.utf8)
        if let z {
            obj += "\nv 0.2 0.2 \(z)\nv 0.8 0.2 \(z)\nv 0.2 0.8 \(z)\nf 9 10 11\n"
        }
        var p = Project()
        p.input = Data(obj.utf8)
        p.inputName = "enclosure.obj"
        p["cell"] = 10
        return p
    }
}

@Test func coverageAllSurfacesAndProjectionAxes() throws {
    let fixture = CoverageFixture()
    let p = try fixture.project()
    let inspection = try SurfaceCoverage.inspect(p)
    let r = inspection.report
    #expect(r.passed && r.backend == "cpu")
    #expect(r.bakedCells == 602 && r.exactCells == 602 && r.matchedCells == 602)
    #expect(r.missingCells == 0 && r.boundaryCells == 0 && r.outsideCells == 0)
    #expect(r.side == 16 && r.depth == 4 && r.triangles == 12)
    for axis in SurfaceCoverage.Axis.allCases {
        let view = inspection.projection(axis)
        #expect(view.count == 256 && view.filter { $0 == 1 }.count == 121)
        #expect(inspection.cell(axis,column:13,row:7) == nil)
        #expect(inspection.cell(axis,column:5,row:-1) == nil)
        #expect(inspection.cell(axis,column:16,row:7) == nil)
    }
    #expect(inspection.cell(.x,column:4,row:8) == SIMD3(10,7,4))
    #expect(inspection.cell(.y,column:4,row:8) == SIMD3(4,10,8))
    #expect(inspection.cell(.z,column:4,row:8) == SIMD3(4,7,10))
    let json = try #require(JSONSerialization.jsonObject(with:inspection.encoded()) as? [String:Any])
    #expect(json["passed"] as? Bool == true)
}

@Test func coverageFindsInvisibleMissingAndExtraCellsInBothVersions() throws {
    let fixture = CoverageFixture()
    try FileManager.default.createDirectory(at:fixture.folder,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:fixture.folder) }
    let original = try fixture.project(inside:0.2)
    let changed = try fixture.project(inside:0.8)
    let mesh = fixture.folder.appendingPathComponent("changed.obj")
    try changed.input?.write(to:mesh)
    for version in 1...2 {
        let out = fixture.folder.appendingPathComponent("surface-\(version).svo")
        if version == 1 { try Engine.export(original,to:out) }
        else { try Engine.exportStream(original,to:out) }
        let good = try SurfaceCoverage.inspect(original,against:out)
        #expect(good.report.passed && good.report.backend == "snapshot-v\(version)")
        let issue = try SurfaceCoverage.inspect(changed,against:out)
        let r = issue.report
        #expect(!r.passed && r.missingCells > 0 && r.outsideCells > 0)
        #expect(r.missingExamples.count == 16 && r.outsideExamples.count == 16)
        #expect(r.missingExamples.allSatisfy { $0.z == 8 })
        #expect(r.outsideExamples.allSatisfy { $0.z == 2 })
        #expect(r.matchedCells+r.missingCells == r.exactCells)
        #expect(r.matchedCells+r.outsideCells+r.boundaryCells == r.bakedCells)
        // A front orthographic image sees an unchanged cube in both cases.
        // Projection severity must pick the missing face through the walls.
        #expect(issue.cell(.z,column:3,row:12) == SIMD3(3,3,8))
        #expect(issue.projection(.z)[12*16+3] == 4)
        #expect(issue.projection(.x)[12*16+2] == 3)
        let cmd = ["coverage",mesh.path,"--against",out.path,"--cell-cm","10","--json"]
        let expected = String(decoding:try issue.encoded(),as:UTF8.self)
        #expect(try Engine.run(cmd) == expected)
        let failure = #expect(throws:StudioError.self) { try Engine.run(cmd+["--require-pass"]) }
        #expect(failure?.report == expected)
        #expect(throws:StudioError.self) { try Engine.run(cmd+["--cpu"]) }
        #expect(throws:StudioError.self) { try Engine.run(cmd+["--cell-cm","20"]) }
        var wrong = changed
        wrong["cell"] = 20
        #expect(throws:StudioError.self) { try SurfaceCoverage.inspect(wrong,against:out) }
    }
}

@Test func coverageDistinguishesPaddingFromLeaksAndReportsDegenerates() throws {
    let fixture = CoverageFixture()
    var p = try fixture.project(inside:0.25)
    p.input?.append(Data("f 1 1 2\n".utf8))
    let result = try SurfaceCoverage.inspect(p)
    #expect(result.report.passed)
    #expect(result.report.boundaryCells > 0 && result.report.degenerateTriangles == 1)
    #expect(result.projection(.x).contains(2))
    p.solid = true
    #expect(throws:StudioError.self) { try SurfaceCoverage.inspect(p) }
}

@Test func coverageWalksSlabsAndPartialRowsAcrossBothWriters() throws {
    let fixture = CoverageFixture()
    var p = try fixture.project()
    for (edge,cells) in [(2.0,50),(1.25,80),(1.0,100)] {
        p["cell"] = edge
        p.partitioned = nil
        let one = try SurfaceCoverage.inspect(p)
        p.partitioned = true
        let many = try SurfaceCoverage.inspect(p)
        #expect(many.report.passed && one.report.passed)
        #expect(many.report.backend == "cpu-partitioned")
        #expect(many.report.exactCells == 6*cells*cells+2)
        #expect(many.report.bakedCells == one.report.bakedCells)
        for axis in SurfaceCoverage.Axis.allCases {
            #expect(many.projection(axis) == one.projection(axis))
        }
    }
}

@Test func coverageChecksDeepSparseEdgesAndCancellation() async throws {
    var p = Project()
    p.inputName = "sparse.obj"
    p.input = Data("v 0 0 0\nv 0.01 0 0\nv 0 0.01 0\nv 5 5 5\nv 5 4.99 5\nv 4.99 5 5\nf 1 2 3\nf 4 5 6\n".utf8)
    p["cell"] = 0.5
    p.partitioned = true
    let inspection = try SurfaceCoverage.inspect(p)
    #expect(inspection.report.passed && inspection.report.side == 1024)
    #expect(inspection.cell(.z,column:1000,row:23) == SIMD3(1000,1000,1000))
    let request = p
    let stopped = try await Task.detached {
        withUnsafeCurrentTask { $0?.cancel() }
        do { _ = try SurfaceCoverage.inspect(request); return false }
        catch is CancellationError { return true }
    }.value
    #expect(stopped)
}
