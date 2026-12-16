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
