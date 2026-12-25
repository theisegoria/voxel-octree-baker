import Foundation
import Testing
@testable import StudioKit

@Suite struct ViewerComparisonTests {
    private func checkReplay(_ report: ViewerComparison, options:[String]) throws {
        let camera = try #require(report.rows.last?.id)
        let command = ["compare","--width","32","--view","axes","--view",camera,"--json"] + options
        let cli = try Engine.run(command)
        #expect(report.rows.count == 7 && report.rays == 7 * 32 * 32)
        #expect(report.rows.prefix(6).map(\.id) == ["+X","-X","+Y","-Y","+Z","-Z"])
        #expect(report.json == Data(cli.utf8))
    }

    @Test func orbitResultCanBeReplayedExactlyByTheCLI() async throws {
        let angle = ViewerComparisonCamera.orbit(forward:[0.36517143,-0.22977586,-0.5536111])
        let report = try await ViewerComparison.run(Project(),width:32,precise:false,camera:angle)
        try checkReplay(report,options:[])
        #expect(report.rows.allSatisfy { $0.missed == 0 && $0.matched > 0 })
        #expect(report.rows.contains { $0.extra > 0 && ($0.maximumMetres ?? 0) > 0 })
        #expect(report.rows.allSatisfy { $0.meanMetres != nil && $0.p95Metres != nil })
    }

    @Test func flyCameraUsesGridOriginZoomAndDirectionAndReplaysPreciseHits() async throws {
        var project = Project()
        project.partitioned = true
        let tree = try Engine.baked(project)
        let eye = SIMD3<Float>(0.5,0.5,1.9)
        let camera = ViewerComparisonCamera.flight(eye:eye,forward:[0,0,-1],zoom:1.75)
        guard case let .perspective(origin,target,fov) = try camera.view(in:tree) else {
            Issue.record("Expected a perspective camera")
            return
        }
        let length = Double(tree.cell) * Double(1 << tree.depth)
        #expect(origin == SIMD3<Double>(tree.origin) + SIMD3<Double>(eye) * length)
        #expect(target.x == origin.x && target.y == origin.y && target.z < origin.z)
        #expect(abs(tan(fov * .pi / 360) - 0.3) < 1e-12)
        let report = try await ViewerComparison.run(project,width:32,precise:true,camera:camera)
        try checkReplay(report,options:["--partitioned","--refine"])
        let raw = try #require(JSONSerialization.jsonObject(with:report.json) as? [String:Any])
        #expect(raw["refined_matched_hits"] as? Int == report.rows.reduce(0) { $0 + $1.matched })
        #expect(raw["refined_missed_triangle_hits"] as? Int == report.rows.reduce(0) { $0 + $1.missed })
        #expect(raw["refined_extra_hits"] as? Int == report.rows.reduce(0) { $0 + $1.extra })
    }

    @Test func axesOnlyKeepAbsentDepthDistinctFromZero() async throws {
        let path = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Examples/Grazing.obj").standardizedFileURL
        var project = try Engine.importing(Data(contentsOf:path),named:"Grazing.obj",into:Project())
        project["cell"] = 25
        let report = try await ViewerComparison.run(project,width:48,precise:true,camera:nil)
        #expect(report.rows.count == 6 && report.rays == 6 * 48 * 48)
        #expect(report.rows.prefix(2).allSatisfy { $0.matched == 0 && $0.meanMetres == nil
            && $0.p95Metres == nil && $0.maximumMetres == nil })
        #expect(report.rows.dropFirst(2).allSatisfy { $0.matched > 0 && $0.maximumMetres != nil })
    }

    @Test func invalidCameraAndUnsupportedModesFailBeforeRendering() async throws {
        var solid = Project()
        solid.solid = true
        let view = ViewerComparisonCamera.flight(eye:[0,0,0],forward:[0,0,-1],zoom:0)
        await #expect(throws:StudioError.self) { try await ViewerComparison.run(Project(),width:32,precise:false,camera:view) }
        await #expect(throws:StudioError.self) { try await ViewerComparison.run(solid,width:32,precise:true,camera:nil) }
        await #expect(throws:StudioError.self) { try await ViewerComparison.run(Project(),width:513,precise:false,camera:nil) }
    }
}

extension ViewerComparisonTests {
    @Test func cameraMapFollowsTheMetalViewportAndPreservesCLIIndices() async throws {
        // The right edge in the viewport points toward (cos yaw, 0, sin yaw)
        // even at the steepest pitch allowed by the editor.
        for pitch in [-1.55, 0.0, 1.55] {
            let yaw = 0.71
            let d = SIMD3(sin(yaw)*cos(pitch), -sin(pitch), -cos(yaw)*cos(pitch))
            for view in [ComparisonView.orthographic(d), .perspective(eye:.zero,target:d,fieldOfView:45)] {
                let camera = try ComparisonCamera(view, side:8, gridOrigin:.zero, cell:0.25, width:128)
                #expect(abs(camera.right.x + cos(yaw)) < 1e-9)
                #expect(abs(camera.right.z + sin(yaw)) < 1e-9)
                #expect(camera.up.y > 0)
            }
        }
        let report = try await ViewerComparison.run(Project(), width: 128, precise:false,
                                                      camera: .orbit(forward:[0,0,-1]))
        let axis = try #require(report.rows.first { $0.id == "-Z" }?.map)
        let map = try #require(report.rows.last?.map)
        #expect(axis.index(u: 0, v: 1) == 0)
        #expect(map.index(u: 0, v: 1) == 127)
        #expect(map.index(u: 1, v: 0) == 127 * 128)
        for i in [0, 127, 2500, 8175, 16383] {
            let crop = map.crop(around: i, magnified: true)
            let u = (Double(127 - i % 128 - crop.left) + 0.5) / Double(crop.size)
            let v = (Double(127 - i / 128 - crop.top) + 0.5) / Double(crop.size)
            #expect(crop.size == 59 && map.index(u: u, v: v, crop: crop) == i)
            #expect(axis.samples[i].triangleIndex == map.samples[i].triangleIndex)
        }
    }
}
