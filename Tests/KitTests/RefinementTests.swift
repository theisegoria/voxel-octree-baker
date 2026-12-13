import Foundation
import Testing
import simd
@testable import StudioKit

private let sheetURL = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Examples/Grazing.obj")

private func fixture() throws -> (Project,Data,Data) {
    var p = Project()
    p["cell"] = 25
    p.input = try Data(contentsOf:sheetURL)
    p.inputName = sheetURL.lastPathComponent
    let triangles = try Triangle.scene(p)
    let grid = try Grid(triangles,size:0.25,limit:1024,retainFaces:true)
    let tree = try Octree(data:Octree.encode(grid))
    return (p,tree.bytes,try RefinedScene.encode(tree:tree,grid:grid,faces:triangles,scale:1))
}

@Test func refinedHitCanRejectAndContinueToLaterSheets() throws {
    let (project,bytes,index) = try fixture()
    #expect(try Engine.baked(project).bytes == bytes)
    let scene = try RefinedScene(snapshot:bytes,refinement:index)
    let front = try #require(scene.cast(from:[0.5,0.5,-1],direction:[0,0,1]))
    #expect(front.distanceMeters == 1)
    let behind = try #require(scene.cast(from:[0.55,0.1,-1],direction:[0,0,10]))
    #expect(behind.distanceMeters == 9)
    #expect(behind.triangle >= 4)
    let ramp = try #require(scene.cast(from:[0.55,0.26,-1],direction:[0,0,1]))
    #expect(abs(ramp.distanceMeters-2.96)<1e-11)
    #expect(abs(ramp.barycentric.sum()-1) < 1e-12)
    #expect((2...3).contains(ramp.triangle))
    #expect(scene.cast(from:[1.05,0.5,-1],direction:[0,0,1]) == nil)
    #expect(scene.cast(from:[0.5,0.5,-1],direction:.zero) == nil)
    #expect(scene.cast(from:[.infinity,0,0],direction:[1,0,0]) == nil)
    #expect(scene.cast(from:.zero,direction:[.nan,0,1]) == nil)
    let reverse = try #require(scene.cast(from:[0.75,0.28125,7],direction:[0,0,-1]))
    #expect(reverse.distanceMeters == 3)
    let edge = try #require(scene.cast(from:[1,1,8],direction:[0,0,-1]))
    #expect(edge.distanceMeters == 0)
}

@Test func refinedSeededSlopesAndTangencies() throws {
    let (_,bytes,index) = try fixture()
    let scene = try RefinedScene(snapshot:bytes,refinement:index)
    typealias V = SIMD3<Double>
    func exact(_ p:V,_ d:V) -> Double {
        var t = Double.infinity
        if d.z != 0 {
            for z in [0.0,8.0] {
                let u = (z-p.z)/d.z
                let x = p.x+u*d.x, y = p.y+u*d.y
                if u>=0 && x>=0 && x <= (z==0 ? 0.5:1) && y>=0 && y<=1 { t = min(t,u) }
            }
        }
        let denominator = d.z-96*d.y
        if denominator != 0 {
            let u = (96*p.y-p.z-23)/denominator
            let x = p.x+u*d.x, z = p.z+u*d.z
            if u>=0 && x>=0.5 && x<=1 && z>=1 && z<=7 { t = min(t,u) }
        }
        return t*simd_length(d)
    }
    var state: UInt32 = 0x2b6ef13
    func unit() -> Double {
        state = 1664525 &* state &+ 1013904223
        return (Double(state)+0.5)/4294967296.0
    }
    let count = ProcessInfo.processInfo.environment["SVO_REFINED_LONG"] == "1" ? 100_000:3_000
    var worst = 0.0, matched = 0, mismatch = 0
    for i in 0..<count {
        var p = V(unit()*1.5-0.25,unit()*1.5-0.25,-1), d = V(0,0,1)
        switch i%5 {
        case 1: p.z = 9; d = V(0.2*unit()-0.1,0.03*unit()-0.015,-1)
        case 2: p.z = unit()*8; d = V(unit()-0.5,unit()-0.5,unit()-0.5)
        case 3:
            p.x = 0.5+unit()*0.5
            p.y = 0.25-2.0/96.0+(unit()-0.5)*1e-6
            d = V(0,1.0/96.0+(unit()-0.5)*1e-6,1)
        case 4: p.x = 0.5+(unit()-0.5)*1e-7; d.z = 0.1+100*unit()
        default: break
        }
        let reference = exact(p,d), hit = scene.cast(from:p,direction:d)
        if let hit,reference.isFinite {
            matched += 1
            worst = max(worst,abs(reference-hit.distanceMeters))
        } else if (hit != nil) != reference.isFinite { mismatch += 1 }
    }
    print("SVOR analytic sheets · \(count) rays · \(matched) hits · \(mismatch) coverage errors · max \(worst) m")
    #expect(matched > count*4/10 && mismatch == 0 && worst <= 1e-7)
    if count == 100_000 { #expect(matched == 54_211) }
}

@Test func refinedRejectsInvalidBindingAndOutOfRangePayloads() throws {
    let (_,bytes,index) = try fixture()
    var wrong = bytes
    wrong[wrong.count-1] ^= 1
    #expect(throws:StudioError.self) { try RefinedScene(snapshot:wrong,refinement:index) }
    #expect(throws:StudioError.self) { try RefinedScene(snapshot:bytes,refinement:index.dropLast()) }
    #expect(throws:StudioError.self) { try RefinedScene(snapshot:bytes,refinement:index.prefix(24)) }
    var damaged = index
    damaged[damaged.count-1] ^= 1
    #expect(throws:StudioError.self) { try RefinedScene(snapshot:bytes,refinement:damaged) }
    let leaves = try Octree(data:bytes).leaves
    for offset in [16,20,24,32,36,32+4*(leaves+1),index.count-4] {
        var malformed = index
        for i in 0..<4 { malformed[offset+i] = 255 }
        let crc = EditLog.checksum(malformed.dropFirst(32))
        for i in 0..<4 { malformed[28+i] = UInt8(truncatingIfNeeded:crc>>(8*i)) }
        #expect(throws:StudioError.self) { try RefinedScene(snapshot:bytes,refinement:malformed) }
    }
}

@Test func refinedCommandRetainsCoverageAndPreservesOutputs() throws {
    let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:out) }
    let args = ["refine",sheetURL.path,"--cell-cm","25","--out",out.path]
    _ = try Engine.run(args)
    let pair = try RefinedScene(directory:out)
    #expect(pair.triangleCount == 6 && pair.referenceCount == 162)
    #expect(throws:StudioError.self) { try Engine.run(args) }
    #expect(try RefinedScene(directory:out).tree.bytes == pair.tree.bytes)
    let ray = ["cast",out.path,"--ray","0.55,0.1,-1,0,0,1","--json"]
    let output = try Engine.run(ray)
    let sample = try #require(JSONSerialization.jsonObject(with:Data(output.utf8)) as? [String:Any])
    #expect(sample["distance_m"] as? Double == 9)
    #expect(throws:StudioError.self) { try Engine.run(["cast",out.path,"--ray","0,0,0,0,0,0"]) }
    let command = ["compare",sheetURL.path,"--cell-cm","25","--width","128","--json"]
    func results(_ command:[String]) throws -> [String:Any] {
        let result = try Engine.run(command)
        return try #require(JSONSerialization.jsonObject(with:Data(result.utf8)) as? [String:Any])
    }
    let plain = try results(command), both = try results(command+["--refine"])
    #expect(plain["refined_matched_hits"] == nil)
    #expect((plain["extra_voxel_hits"] as? Int ?? 0)>0)
    #expect(plain["matched_hits"] as? Int == both["refined_matched_hits"] as? Int)
    #expect(plain["p95_absolute_depth_m"] as? Double == both["p95_absolute_depth_m"] as? Double)
    #expect(both["refined_missed_triangle_hits"] as? Int == 0 && both["refined_extra_hits"] as? Int == 0)
    #expect((both["refined_max_absolute_depth_m"] as? Double ?? 1)<1e-8)
    #expect(throws:StudioError.self) { try Engine.run(command+["--solid","--refine"]) }
    #expect(throws:StudioError.self) { try Engine.run(command+["--gpu","--refine"]) }
}
