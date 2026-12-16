import Foundation
import Testing
@testable import StudioKit

@Suite struct TerrainRouteTests {
    private typealias Point = TerrainRoutePlan.Point
    private let crater = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Crater.terrain")

    private func cut(_ depth: Int, edge: Int) throws -> Project {
        var project = try Engine.importing(crater, into: Project())
        project["cell"] = Double(edge)
        project.terrainDigs = [TerrainDig(x: 2, z: 0, depthCM: depth), TerrainDig(x: 2, z: 4, depthCM: depth)]
        return project
    }

    @Test func shallowCutsBlockTheExactRouteButDisappearInMetreVoxels() throws {
        let project = try cut(40, edge: 100)
        let review = try TerrainRoutePlan(project).review(from: Point(x: 0, z: 0), to: Point(x: 4, z: 0))
        let s = review.summary
        #expect(s.source.steps == "EEEE" && s.source.distanceM == 4)
        #expect(s.excavated.status == .disconnected && s.excavated.steps == nil)
        #expect(s.voxel.steps == s.source.steps)
        #expect(s.excavationChange.outcome == .closed && s.voxelChange.outcome == .opened)
        #expect(s.excavationChange.after?.point == Point(x: 1, z: 0))
        #expect(s.excavationChange.after?.barrier == .grade)
        #expect(s.excavationChange.after?.gradePercent == 40)
        #expect(s.voxelChange.after?.gradePercent == 0)
        #expect(s.voxelChange.gainedCells == s.excavationChange.lostCells)
        #expect(review.mask(.source) == review.mask(.voxel))
        #expect(!s.waterSnapshot && s.waterTick == nil)
        #expect(try Engine.baked(project).leaves == 24)
    }

    @Test func roundingCanCloseARouteAndSmallerCellsRestoreIt() throws {
        let start = Point(x: 0, z: 0), end = Point(x: 4, z: 0)
        let coarse = try TerrainRoutePlan(cut(30, edge: 50)).review(from: start, to: end)
        let fine = try TerrainRoutePlan(cut(30, edge: 10)).review(from: start, to: end)
        #expect(coarse.summary.excavated.steps == "EEEE")
        #expect(coarse.summary.excavated.ascentCM == 30 && coarse.summary.excavated.descentCM == 30)
        #expect(coarse.summary.voxel.status == .disconnected)
        #expect(coarse.summary.voxelChange.outcome == .closed)
        #expect(coarse.summary.voxelChange.before?.gradePercent == 30)
        #expect(coarse.summary.voxelChange.after?.gradePercent == 50)
        #expect(coarse.summary.excavated.requirements?.gradePercent == 30)
        #expect(coarse.summary.voxelChange.previousPathRequirements?.gradePercent == 50)
        #expect(coarse.summary.voxelChange.previousPathRequirements?.canTest == true)
        #expect(fine.summary.voxel.steps == "EEEE")
        #expect(fine.summary.voxelChange.outcome == .unchanged)
        #expect(fine.mask(.voxel) == fine.mask(.excavated))
        #expect(try coarse.overviewRGBA(.voxel).count == 25 * 4)
        let same = try TerrainRoutePlan(cut(30, edge: 50)).review(from: start, to: end, maxGradePercent: 50)
        #expect(same.summary.voxel.status == .connected)
    }

    @Test func emptyVoxelHasNoSupportEvenAtPermissiveGrade() throws {
        let project = try Engine.importing(crater, into: Project())
        let plan = try TerrainRoutePlan(project)
        let start = Point(x: 0, z: 2), end = Point(x: 4, z: 2)
        let review = try plan.review(from: start, to: end, maxGradePercent: 100)
        #expect(review.summary.source.steps == "EEEE")
        #expect(review.summary.voxel.distanceM == 6)
        #expect(review.summary.voxelChange.outcome == .rerouted)
        #expect(review.summary.voxelChange.after?.barrier == .noSupport)
        #expect(review.summary.voxelChange.previousPathRequirements?.unsupportedCells == 1)
        #expect(review.summary.voxelChange.previousPathRequirements?.canTest == false)
        #expect(review.summary.voxelChange.after?.point == Point(x: 2, z: 2))
        #expect(review.summary.voxel.passableCount == 24)
        #expect(review.sample(Point(x: -1, z: 0), stage: .voxel) == nil)
        let narrow = try plan.review(from: start, to: end)
        #expect(narrow.summary.source.steps == "NNEEEESS")
        #expect(narrow.summary.source.passableCount == 20)
        let selfRoute = try plan.review(from: start, to: start)
        #expect(selfRoute.summary.voxel.distanceM == 0 && selfRoute.summary.voxel.steps == "")
        let centre = Point(x: 2, z: 2)
        #expect(try plan.review(from: centre, to: start).summary.voxel.status == .startBlocked)
        #expect(try plan.review(from: start, to: centre).summary.voxel.status == .endBlocked)
        #expect(try plan.review(from: centre, to: centre).summary.voxel.status == .bothBlocked)
    }

    @Test func waterSnapshotDrainsOnceAndReopensACroppedCrossing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".terrain")
        try FileManager.default.copyItem(at: crater, to: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = root.appendingPathComponent("manifest.json")
        var info = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        let depths = (0..<25).map { UInt16($0 % 5 == 2 ? 451 : 450).littleEndian }.withUnsafeBytes { Data($0) }
        info.merge(["versionMinor": 1, "water_bytes": depths.count, "water_crc32": EditLog.checksum(depths),
                    "water_ticks": 9, "water_step_s": 0.05, "water_unit_m": 0.001]) { _, v in v }
        try JSONSerialization.data(withJSONObject: info).write(to: manifest)
        try depths.write(to: root.appendingPathComponent("water_depth.u16"))
        var p = try Engine.importing(root, into: Project(), region: .init(x: 1, z: 0, width: 3))
        p.terrainDigs = [.init(x: 2, z: 0, depthCM: 1), .init(x: 2, z: 0, depthCM: 1)]
        let plan = try TerrainRoutePlan(p)
        let a = Point(x: 1, z: 0), b = Point(x: 3, z: 0)
        let s = try plan.review(from: a, to: b).summary
        #expect(s.waterTick == 9 && s.waterSnapshot)
        #expect(s.source.status == .disconnected && s.excavated.steps == "EE")
        #expect(s.excavationChange.outcome == .opened)
        #expect(s.excavationChange.before?.barrier == .water)
        #expect(s.excavationChange.before?.depthMM == 451 && s.excavationChange.after?.depthMM == 0)
        #expect(s.excavationChange.before?.point == Point(x: 2, z: 0))
        #expect(s.excavationChange.after?.heightCM == 98)
        #expect(s.voxel.steps == "EE")
        #expect(s.voxel.requirements?.depthMM == 450)
        #expect(try plan.review(from: a, to: b, maxDepthMM: 451).summary.source.steps == "EE")
        #expect(throws: StudioError.self) { try plan.review(from: Point(x: 0, z: 0), to: b) }
    }

    @Test func routeCommandExportsCheckedMasksWithoutOverwriting() throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: output) }
        let args = ["route", crater.path, "--from", "0,0", "--to", "4,0", "--cell-cm", "50",
                    "--dig", "2,0,30", "--dig", "2,4,30", "--json", "--out", output.path]
        let json = try Engine.run(args)
        let review = try TerrainRoutePlan(cut(30, edge: 50)).review(from: Point(x: 0, z: 0), to: Point(x: 4, z: 0))
        #expect(Data(json.utf8) == (try review.summary.json()))
        #expect(try Data(contentsOf: output.appendingPathComponent("route.json")) == Data(json.utf8))
        for stage in TerrainRoutePlan.Stage.allCases {
            let bytes = try Data(contentsOf: output.appendingPathComponent(stage.rawValue + ".u8"))
            #expect(bytes == review.mask(stage))
            #expect(EditLog.checksum(bytes) == review.summary.route(stage).maskCRC32)
        }
        #expect(throws: StudioError.self) { try Engine.run(args) }
        #expect(try Data(contentsOf: output.appendingPathComponent("route.json")) == Data(json.utf8))
        #expect(try Engine.run(["route", crater.path]).contains("Grade only"))
        for invalid in [["--max-grade-pct", "1001"], ["--max-depth-mm", "-1"], ["--from", "1,2"],
                        ["--from", "1,2,3", "--to", "0,0"], ["--from", "5,0", "--to", "0,0"],
                        ["--out", crater.appendingPathComponent("route").path], ["--max-depth-mm", "NaN"]] {
            #expect(throws: StudioError.self) { try Engine.run(["route", crater.path] + invalid) }
        }
        #expect(throws: StudioError.self) { try Engine.run(["route"]) }
        #expect(throws: StudioError.self) { try TerrainRoutePlan(Project()) }
    }
}
