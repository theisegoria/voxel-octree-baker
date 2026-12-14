import Foundation
import Metal
import Testing
@testable import StudioKit

private let projectFolder = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
private let impactCube = projectFolder.appendingPathComponent("Examples/Cube.obj")

private func fixture(_ size: Double = 5) throws -> Project {
    var p = Project()
    p.inputName = impactCube.lastPathComponent
    p.input = try Data(contentsOf:impactCube)
    p["cell"] = size
    p.solid = true
    let cut = try VolumeEdit.parse("cut,0.5,0.5,0.5,0.18")
    let paint = try VolumeEdit.parse("paint-box,0.5,0.5,0.5,0.19,slate")
    let shine = try VolumeEdit.parse("roughness-capsule,0.4,0.4,0.4,0.7,0.7,0.7,0.12,73")
    let brick = try Data(contentsOf:projectFolder.appendingPathComponent("Examples/Knob.i16"))
    p.edits = [cut, cut, try VolumeEdit.parse("add,0.5,0.5,0.5,0.09"), paint, paint, shine, shine,
               try VolumeEdit.parse("cut-brick,0.2,0.38,0.25,0.17",brick:brick)]
    return p
}

@Suite struct EditImpactTests {
    @Test func everyStepMatchesIndependentPrefixBakes() throws {
        let project = try fixture()
        let report = try Engine.editImpact(project)
        var p = project
        p.edits = []
        var previous = try Engine.grid(p,preview:false)
        #expect(previous.cells.count == report.initial)
        let edits = try #require(project.edits)
        #expect(edits.count == report.steps.count)
        for (edit,step) in zip(edits,report.steps) {
            p.edits?.append(edit)
            let grid = try Engine.grid(p,preview:false)
            let added = Set(grid.cells.keys).subtracting(previous.cells.keys)
            let removed = Set(previous.cells.keys).subtracting(grid.cells.keys)
            // Only compare stored colour and roughness. A cut also updates normals
            // on the adjacent faces, which are outside the lost material.
            let changed: Set<Int>
            if edit.operation.isPaint {
                changed = Set(grid.cells.compactMap { key, sample in
                    guard let old = previous.cells[key] else { return nil }
                    return sample.bytes.prefix(4) != old.bytes.prefix(4) ? key : nil
                })
            } else {
                changed = added.union(removed)
            }
            #expect(step.removed == removed.count && step.added == added.count)
            #expect(step.before == previous.cells.count && step.after == grid.cells.count)
            #expect(step.changed == changed.count)
            #expect(step.touched >= changed.count)
            let metres = Double(grid.voxelSize)
            let delta = Double(added.count-removed.count) * pow(metres,3)
            #expect(abs(step.volumeDeltaM3-delta) < 1e-12)
            if changed.isEmpty {
                #expect(step.minimumM == nil && step.maximumM == nil && step.centroidM == nil)
            } else {
                let origin = SIMD3<Double>(grid.origin)
                let lo = try #require(step.minimumM), hi = try #require(step.maximumM)
                let mean = try #require(step.centroidM)
                for axis in 0..<3 {
                    let coords = changed.map { Grid.position($0)[axis] }
                    let lower = try #require(coords.min()), upper = try #require(coords.max())
                    let average = Double(coords.reduce(0,+))/Double(coords.count) + 0.5
                    #expect(lo[axis] == origin[axis] + Double(lower)*metres)
                    #expect(hi[axis] == origin[axis] + Double(upper + 1)*metres)
                    #expect(abs(mean[axis] - origin[axis] - average*metres) < 1e-12)
                }
            }
            previous = grid
        }
        #expect(report.final == previous.cells.count)
        #expect(report.steps[1].touched == 0 && report.steps[1].changed == 0)
        for i in [4,6] {
            #expect(report.steps[i].touched > 0 && report.steps[i].changed == 0)
        }
    }

    @Test func largeBrushCountsEachPartitionOwnerOnce() throws {
        let single = try fixture(2)
        var tiled = single
        tiled.partitioned = true
        let one = try Engine.preview(single,mode:4,time:0)
        let two = try Engine.preview(tiled,mode:4,time:0)
        #expect(try one.editImpact(for:single) == two.editImpact(for:tiled))
        #expect(one.octree == two.octree)
        #expect(try two.editImpact(for:single) == nil)
        let report = try Engine.editImpact(tiled)
        #expect(try JSONDecoder().decode(EditImpactReport.self,from:report.encoded()) == report)
    }

    @Test func incrementalPaintingMatchesFullReplayAndStaleReportsAreRejected() throws {
        var p = try fixture()
        p.edits?.removeLast()
        var base = p
        base.edits = Array((p.edits ?? []).prefix(3))
        let prior = try Engine.preview(base,mode:4,time:0)
        let fast = try Engine.preview(p,mode:4,time:0,previous:prior)
        #expect(fast.solidPaint?.work != nil)
        #expect(try fast.editImpact(for:p) == Engine.editImpact(p))
        #expect(try prior.editImpact(for:p) == nil)
        #expect(try fast.editImpact(for:base) == nil)
        #expect(try fast.octree == Engine.baked(p).bytes)
    }

    @Test func cliAcceptsOrderedRecipesAndRejectsSurfaceInputs() throws {
        let args = ["edit-impact",impactCube.path,"--cell-cm","4","--solid","--edit","cut,0.5,0.5,0.5,0.18",
                    "--edit","cut,0.5,0.5,0.5,0.18","--json"]
        let json = try Engine.run(args)
        let report = try JSONDecoder().decode(EditImpactReport.self,from:Data(json.utf8))
        #expect(report.steps.map(\.removed) == [624,0])
        #expect(report.final == 16_952)
        #expect(try Engine.run(args + ["--partitioned"]) == json)
        #expect(throws:StudioError.self) { try Engine.run(["edit-impact",impactCube.path]) }
        #expect(throws:StudioError.self) { try Engine.run(args + ["--bogus"]) }
    }
}

@Test(.enabled(if:MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func impactReportIgnoresCoveragePathAndMatchesTheBundledExample() throws {
    let path = projectFolder.appendingPathComponent("Examples/StrokeReview.svoproject")
    var p = try Project.read(Data(contentsOf:path))
    let expected = try Engine.editImpact(p)
    #expect(expected.steps.map(\.changed) == [624,0,136,136,0,136])
    #expect(expected.steps.map(\.after) == [16952,16952,17088,17088,17088,17088])
    let snapshot = try Engine.baked(p).bytes
    for (gpu,split) in [(true,false),(false,true),(true,true)] {
        p.metal = gpu
        p.partitioned = split
        let view = try Engine.preview(p,mode:4,time:0)
        let measured = try view.editImpact(for:p)
        let report = try #require(measured)
        #expect(try report.encoded() == expected.encoded())
        #expect(view.octree == snapshot)
    }
}

@Test func impactReportFollowsEditsWhenMovingAndRemovingStrokes() throws {
    var p = try fixture()
    p.edits = nil
    let base = try Engine.editImpact(p)
    #expect(base.steps.isEmpty && base.initial == base.final)
    let cut = try VolumeEdit.parse("cut-box,0.5,0.5,0.5,0.1")
    let add = try VolumeEdit.parse("add-box,0.5,0.5,0.5,0.1,slate")
    p.edits = [cut,add]
    let replaced = try Engine.editImpact(p)
    #expect(replaced.steps[0].removed > 0)
    #expect(replaced.steps[0].removed == replaced.steps[1].added)
    #expect(replaced.initial == replaced.final)
    p.edits = [add,cut]
    let swapped = try Engine.editImpact(p)
    #expect(swapped.steps[0].changed == 0)
    #expect(swapped.final == replaced.steps[0].after)
    p.edits = [cut]
    let remaining = try Engine.editImpact(p)
    #expect(remaining.final == swapped.final && remaining.steps[0].sequence == 1)
}
