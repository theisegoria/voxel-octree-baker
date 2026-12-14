import Foundation
import Metal
import Testing
import simd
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

@Suite struct RemovedCellExportTests {
    private func check(_ project: Project, step: Int) throws -> RemovedCells {
        let result = try Engine.removedCells(project,step:step)
        let report = try Engine.editImpact(project)
        let removed = report.steps[step-1]
        #expect(result.count == removed.removed)
        #expect(result.volumeM3 == -removed.volumeDeltaM3)
        let edits = try #require(project.edits)
        var prefix = project
        prefix.edits = Array(edits.prefix(step-1))
        let prior = try Engine.grid(prefix,preview:false)
        prefix.edits?.append(edits[step-1])
        let next = try Engine.grid(prefix,preview:false)
        let keys = Set(prior.cells.keys).subtracting(next.cells.keys).sorted()
        let headerEnd = try #require(result.ply.range(of:Data("end_header\n".utf8))?.upperBound)
        let header = String(decoding:result.ply.prefix(headerEnd),as:UTF8.self)
        #expect(header.hasPrefix("ply\nformat binary_little_endian 1.0\n"))
        #expect(header.contains("comment sequence \(step)\n"))
        #expect(header.contains("element vertex \(keys.count)\nproperty double x\n"))
        try #require(result.ply.count == headerEnd + keys.count*32 && keys.count == result.count)
        var sum = SIMD3<Double>.zero
        let accurate = result.ply.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) in
            for (i, key) in keys.enumerated() {
                let base = headerEnd + i*32
                let code = bytes.loadUnaligned(fromByteOffset:base+28,as:UInt32.self)
                guard UInt32(littleEndian:code) == key else { return false }
                let material = prior.cells[key]!.bytes
                for k in 0..<4 where bytes[base+24+k] != material[k] { return false }
                let cell = Grid.position(key)
                for axis in 0..<3 {
                    let bits = bytes.loadUnaligned(fromByteOffset:base+8*axis,as:UInt64.self)
                    let centre = Double(bitPattern:UInt64(littleEndian:bits))
                    guard centre == Double(prior.origin[axis]) + (Double(cell[axis])+0.5)*Double(prior.voxelSize) else { return false }
                    sum[axis] += centre
                }
            }
            return true
        }
        #expect(accurate)
        if let centre = removed.centroidM {
            #expect(simd_distance(sum / Double(result.count),centre) < 1e-9)
        }
        return result
    }

    @Test func repeatedCutAndBrickIdentifyOnlyRemovedCells() throws {
        let p = try fixture()
        for step in [1,2,8] {
            let result = try check(p,step:step)
            #expect((result.count == 0) == (step == 2))
            var other = p
            other.partitioned = true
            #expect(try Engine.removedCells(other,step:step).ply == result.ply)
        }
    }

    @Test func attributesComeFromEarlierStrokesAcrossPartitionBoundaries() throws {
        var p = try fixture(1.5)
        p.edits = try ["paint-box,0.5,0.5,0.5,0.29,slate", "roughness-box,0.5,0.5,0.5,0.27,37",
                       "cut-capsule,0.26,0.48,0.5,0.71,0.53,0.5,0.07",
                       "add-capsule,0.26,0.48,0.5,0.71,0.53,0.5,0.07,amber",
                       "cut-box,0.5,0.5,0.5,0.1"].map { try VolumeEdit.parse($0) }
        for step in [3,5] {
            let points = try check(p,step:step)
            #expect(points.count > 1_000)
            var partitioned = p
            partitioned.partitioned = true
            let partitionedResult = try Engine.removedCells(partitioned,step:step)
            #expect(partitionedResult.ply == points.ply)
        }
    }

    @Test func cloudExportChecksSelectionAndNeverOverwrites() throws {
        let p = try fixture()
        for step in [Int.min,0,3,4,Int.max] {
            #expect(throws:StudioError.self) { try Engine.removedCells(p,step:step) }
        }
        let collection = RemovalCollector(index:0,limit:1)
        let material = Surface(color:V3(1,0,0),normal:V3(0,0,1))
        try collection.include(key:0,surface:material)
        #expect(throws:StudioError.self) { try collection.include(key:1,surface:material) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".ply")
        defer { try? FileManager.default.removeItem(at:file) }
        let source = projectFolder.appendingPathComponent("Examples/StrokeReview.svoproject")
        let args = ["removed-cells",source.path,"--out",file.path,"--json"]
        #expect(throws:StudioError.self) { try Engine.run(args+["--step","0"]) }
        #expect(throws:StudioError.self) { try Engine.run(args+["--step","1","--step","2"]) }
        #expect(!FileManager.default.fileExists(atPath:file.path))
        let json = try Engine.run(args+["--step","1"])
        let info = try #require(try JSONSerialization.jsonObject(with:Data(json.utf8)) as? [String:Any])
        #expect(info["removed_cells"] as? Int == 624)
        let expected = try Data(contentsOf:file)
        #expect(throws:StudioError.self) { try Engine.run(args+["--step","2"]) }
        #expect(try Data(contentsOf:file) == expected)
    }

    @Test(.enabled(if:MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
    func removedCellsAgreeOnMetal() throws {
        var p = try fixture(1.5)
        let reference = try Engine.removedCells(p,step:1)
        p.metal = true
        #expect(try Engine.removedCells(p,step:1).ply == reference.ply)
        p.partitioned = true
        #expect(try Engine.removedCells(p,step:1).ply == reference.ply)
    }
}
