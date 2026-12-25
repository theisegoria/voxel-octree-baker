import Foundation
import Testing
@testable import StudioKit

/// Deterministic numbers for the view comparison scenes.
private struct ViewSeed {
    var state: UInt64
    mutating func next() -> Double {
        state = 6364136223846793005 &* state &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
    mutating func range(_ low: Double, _ high: Double) -> Double { low + (high - low) * next() }
}

/// Random faces and closed boxes as OBJ text. Boxes may be turned about Y.
private func viewScene(_ seed: inout ViewSeed, solid: Bool) -> Data {
    var vertices = [String](), faces = [String]()
    func vertex(_ x: Double, _ y: Double, _ z: Double) -> Int {
        vertices.append("v \(x) \(y) \(z)")
        return vertices.count
    }
    let boxes = solid ? 2 + Int(seed.next() * 3) : Int(seed.next() * 2)
    for _ in 0..<boxes {
        let centre = (seed.range(0.3,1.2), seed.range(0.3,1.2), seed.range(0.3,1.2))
        let half = (seed.range(0.05,0.4), seed.range(0.05,0.4), seed.range(0.05,0.4))
        let turn = seed.next() < 0.5 ? 0 : seed.range(0,Double.pi)
        var corner = [Int]()
        for i in 0..<8 {
            let x = (i & 1 == 0 ? -1 : 1) * half.0, y = (i & 2 == 0 ? -1 : 1) * half.1, z = (i & 4 == 0 ? -1 : 1) * half.2
            corner.append(vertex(centre.0 + x * cos(turn) - z * sin(turn), centre.1 + y, centre.2 + x * sin(turn) + z * cos(turn)))
        }
        for quad in [[0,2,3,1],[4,5,7,6],[0,1,5,4],[2,6,7,3],[0,4,6,2],[1,3,7,5]] {
            let q = quad.map { corner[$0] }
            faces.append("f \(q[0]) \(q[1]) \(q[2])")
            faces.append("f \(q[0]) \(q[2]) \(q[3])")
        }
    }
    if !solid {
        for index in 0..<(6 + Int(seed.next() * 20)) {
            // Mostly small faces, some large, some slivers and one axis-aligned sheet.
            let size = index % 5 == 0 ? 1.2 : seed.range(0.02,0.4)
            let a = (seed.range(0,1.4), seed.range(0,1.4), seed.range(0,1.4))
            var b = (a.0 + seed.range(-size,size), a.1 + seed.range(-size,size), a.2 + seed.range(-size,size))
            var c = (a.0 + seed.range(-size,size), a.1 + seed.range(-size,size), a.2 + seed.range(-size,size))
            if index % 7 == 3 { b = (a.0 + size, a.1 + size * 0.001, a.2); c = (a.0 + size * 0.5, a.1, a.2 + 0.0005) }
            if index % 11 == 4 { b.2 = a.2; c.2 = a.2 }
            faces.append("f \(vertex(a.0,a.1,a.2)) \(vertex(b.0,b.1,b.2)) \(vertex(c.0,c.1,c.2))")
        }
    }
    return Data((vertices + faces).joined(separator:"\n").utf8)
}

private func viewList(_ seed: inout ViewSeed) -> [ComparisonView] {
    var views = ComparisonView.axes
    for _ in 0..<3 {
        var d = SIMD3(seed.range(-1,1), seed.range(-1,1), seed.range(-1,1))
        if seed.next() < 0.3 { d[Int(seed.next() * 3)] = 0 }
        if d == .zero { d = [1,1,1] }
        views.append(.orthographic(d))
    }
    for index in 0..<3 {
        let target = SIMD3(seed.range(0.4,1), seed.range(0.4,1), seed.range(0.4,1))
        // The last camera sits inside the scene bounds.
        let eye = index == 2 ? SIMD3(seed.range(0.2,1.2), seed.range(0.2,1.2), seed.range(0.2,1.2))
                             : target + SIMD3(seed.range(-4,4), seed.range(-4,4), seed.range(-4,4))
        views.append(.perspective(eye:eye,target:eye == target ? target + 1 : target,fieldOfView:seed.range(20,110)))
    }
    return views
}

private func viewRows(_ result: [String:Any]) throws -> [[String:Any]] {
    try #require(result["views"] as? [[String:Any]])
}

/// At 25 cm per cell and 8 × 8 pixels, +Z samples world (x/4, y/4) from z = -0.375.
/// Two small foreground triangles occupy cells (1,2,0) and (2,1,0) without crossing
/// either centre ray. Both rays hit the large background triangle instead.
private func worstDepthScene(backZ: Double) -> Data {
    Data("""
    v 0.28125 0.53125 0
    v 0.34375 0.53125 0
    v 0.28125 0.59375 0
    v 0.53125 0.28125 0
    v 0.59375 0.28125 0
    v 0.53125 0.34375 0
    v 0 0 \(backZ)
    v 1.5 0 \(backZ)
    v 0 1.5 \(backZ)
    f 1 2 3
    f 4 5 6
    f 7 8 9
    """.utf8)
}

@Test(arguments: [false, true])
func worstDepthReportsTheFirstTiedPixelAndItsRefinedHit(partitioned: Bool) throws {
    let data = worstDepthScene(backZ: 1)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".obj")
    try data.write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    var project = try Engine.importing(data, named: "depth.obj", into: Project())
    project["cell"] = 25
    let tree = try Engine.baked(project)
    let offset = try #require(tree.attribute(Grid.morton(2,1,0)))
    let args = ["compare",url.path,"--width","8","--cell-cm","25","--view","+z","--view","+x",
                "--cpu","--refine","--json"] + (partitioned ? ["--partitioned"] : [])
    let output = try Engine.run(args)
    let report = try #require(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String:Any])
    #expect(report["surface_path"] as? String == (partitioned ? "cpu-partitioned" : "cpu"))
    let rows = try viewRows(report)
    try #require(rows.count == 2)
    let front = rows[0], edge = rows[1]
    #expect(front["view"] as? String == "+Z")
    #expect(front["depth_errors_over_two_cells"] as? Int == 2)
    #expect(front["max_absolute_depth_m"] as? Double == 1.125)
    let ray = try #require(front["worst_depth_ray"] as? [String:Any])
    // Row-major order picks (2,1) before (1,2), regardless of source face order.
    #expect(ray["pixel_x"] as? Int == 2)
    #expect(ray["pixel_y"] as? Int == 1)
    #expect(ray["triangle_index"] as? Int == 2)
    #expect(ray["voxel_attribute_offset"] as? Int == offset)
    #expect(ray["triangle_m"] as? Double == 1.375)
    #expect(ray["voxel_m"] as? Double == 0.25)
    #expect(ray["signed_error_m"] as? Double == -1.125)
    #expect(ray["refined_hit"] as? Bool == true)
    #expect(ray["refined_m"] as? Double == 1.375)
    #expect(ray["refined_triangle_index"] as? Int == 2)

    // All faces are parallel to +X. Occupancy alone cannot produce a depth error.
    #expect(edge["view"] as? String == "+X")
    #expect(edge["matched_hits"] as? Int == 0)
    #expect((edge["extra_voxel_hits"] as? Int ?? 0) > 0)
    #expect(edge["depth_errors_over_two_cells"] as? Int == 0)
    #expect(edge["worst_depth_ray"] == nil)
}

@Test func worstDepthExactlyTwoCellsDoesNotExceedTheThreshold() throws {
    var project = try Engine.importing(worstDepthScene(backZ: 0.375), named: "depth.obj", into: Project())
    project["cell"] = 25
    let result = try DepthComparison.run(project, width: 8, views: [.axis(2,positive:true)])
    let row = try #require(viewRows(result).first)
    #expect(row["depth_errors_over_two_cells"] as? Int == 0)
    #expect(row["max_absolute_depth_m"] as? Double == 0.5)
    let ray = try #require(row["worst_depth_ray"] as? [String:Any])
    #expect(ray["signed_error_m"] as? Double == -0.5)
    #expect(ray["refined_hit"] == nil)
    #expect(ray["refined_m"] == nil)
    #expect(ray["refined_triangle_index"] == nil)
}

@Test func eyePlaneCrossingsOutsideTheFrustumDoNotScanEveryPixel() throws {
    let camera = try ComparisonCamera(.perspective(eye:.zero,target:[0,0,1],fieldOfView:90),
                                      side:64,gridOrigin:.zero,cell:1,width:512)
    for side in [camera.right, -camera.right, camera.up, -camera.up] {
        // One vertex is behind the eye and on the other side of the centre
        // line. All three are still outside the same slanted frustum plane.
        let a = side * -0.25 - camera.forward
        let b = side * 0.5 + camera.forward * 0.25
        let c = side * 1.5 + camera.forward + (camera.right + camera.up) * 0.125
        #expect(camera.footprint(a,b,c) == nil)
    }
}

@Test func perspectiveFootprintsKeepEveryExhaustiveTriangleHit() throws {
    let width = 17
    var seed = ViewSeed(state: 7357)
    var hits = 0, rejected = 0, missing = 0
    for fov in [1.0,35,90,170] {
        let view = ComparisonView.perspective(eye:[2,3,4],target:[3,5,7],fieldOfView:fov)
        let camera = try ComparisonCamera(view,side:64,gridOrigin:[-4,-5,-6],cell:0.25,width:width)
        func point(_ depth: Double) -> SIMD3<Double> {
            let u = seed.range(-3,3) * camera.step, v = seed.range(-3,3) * camera.step
            return camera.origin + camera.forward * depth + camera.right * u + camera.up * v
        }
        for i in 0..<512 {
            let a = point(i.isMultiple(of: 4) ? 0.1 : -1)
            let b = point([0.0,1e-8,-0.5,0.5,1.5][i % 5])
            let c = point(2)
            let area = camera.footprint(a,b,c)
            if area == nil { rejected += 1 }
            for y in 0..<width {
                for x in 0..<width {
                    let ray = camera.ray(x,y)
                    if ViewComparison.intersect(ray.origin,ray.direction,a,b-a,c-a) != nil {
                        hits += 1
                        if area?.x.contains(x) != true || area?.y.contains(y) != true { missing += 1 }
                    }
                }
            }
        }
    }
    #expect(hits > 10_000)
    #expect(rejected > 100)
    #expect(missing == 0)
}

@Test func viewsAlongAxesAndCamerasNeverMissTriangleSamples() throws {
    var rays = 0, matched = 0, extra = 0, missed = 0, scenes = 0, views = 0
    for index in 0..<36 {
        var seed = ViewSeed(state:UInt64(index) &* 0x9E3779B97F4A7C15 &+ 77)
        let solid = index % 3 == 2
        var project = try Engine.importing(viewScene(&seed,solid:solid),named:"views.obj",into:Project())
        project["cell"] = [5, 3, 2, 1.5][index % 4]
        if solid { project.solid = true }
        if index % 5 == 1 { project["scale"] = 1.7 }
        let list = viewList(&seed)
        let result = try DepthComparison.run(project,width:[24, 32, 40][index % 3],views:list)
        let rows = try viewRows(result)
        #expect(rows.count == list.count)
        for (row,view) in zip(rows,list) {
            #expect(row["view"] as? String == view.name)
            #expect(row["missed_triangle_hits"] as? Int == 0, "scene \(index) view \(view.name)")
            matched += row["matched_hits"] as? Int ?? 0
            extra += row["extra_voxel_hits"] as? Int ?? 0
            missed += row["missed_triangle_hits"] as? Int ?? 0
            rays += row["rays"] as? Int ?? 0
        }
        #expect(result["missed_triangle_hits"] as? Int == 0)
        #expect(result["rays"] as? Int == rows.reduce(0) { $0 + ($1["rays"] as? Int ?? 0) })
        scenes += 1
        views += rows.count
    }
    print("View comparison: \(scenes) scenes, \(views) views, \(rays) rays, \(matched) matched, \(missed) missed, \(extra) extra")
    #expect(matched > 10_000)
    #expect(missed == 0)
}

@Test func positiveZViewReproducesTheOriginalCounts() throws {
    var projects = [Project()]
    for index in 0..<6 {
        var seed = ViewSeed(state:UInt64(index) &+ 901)
        var project = try Engine.importing(viewScene(&seed,solid:index % 2 == 1),named:"z.obj",into:Project())
        project["cell"] = 3
        project.solid = index % 2 == 1 ? true : nil
        projects.append(project)
    }
    for project in projects {
        let original = try DepthComparison.run(project,width:48)
        let viewed = try DepthComparison.run(project,width:48,views:[.axis(2,positive:true)])
        let row = try #require(viewRows(viewed).first)
        #expect(original["axis"] as? String == "+Z" && original["views"] == nil && viewed["axis"] == nil)
        for key in ["rays","matched_hits","missed_triangle_hits","extra_voxel_hits"] {
            #expect(original[key] as? Int == row[key] as? Int, "\(key)")
            #expect(viewed[key] as? Int == row[key] as? Int, "\(key)")
        }
        let p95 = try #require(original["p95_absolute_depth_m"] as? Float)
        #expect(abs(Double(p95) - (row["p95_absolute_depth_m"] as? Double ?? -1)) < 1e-5)
    }
}

@Test func partitionedAndRefinedViewsAgreeWithTheSinglePass() throws {
    var seed = ViewSeed(state:4242)
    var project = try Engine.importing(viewScene(&seed,solid:true),named:"p.obj",into:Project())
    project["cell"] = 2
    project.solid = true
    let list = viewList(&seed)
    let single = try viewRows(DepthComparison.run(project,width:32,views:list))
    var split = project
    split.partitioned = true
    let partitioned = try viewRows(DepthComparison.run(split,width:32,views:list))
    for (a,b) in zip(single,partitioned) {
        for key in ["matched_hits","missed_triangle_hits","extra_voxel_hits"] { #expect(a[key] as? Int == b[key] as? Int) }
    }
    var surface = try Engine.importing(Data(contentsOf:URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Examples/Grazing.obj").standardizedFileURL),named:"Grazing.obj",into:Project())
    surface["cell"] = 25
    let refined = try viewRows(DepthComparison.run(surface,width:48,refine:true,views:ComparisonView.axes))
    for row in refined {
        #expect(row["missed_triangle_hits"] as? Int == 0)
        #expect(row["refined_missed_triangle_hits"] as? Int == 0)
        #expect(row["refined_extra_hits"] as? Int == 0)
        if row["refined_matched_hits"] as? Int != 0 { #expect((row["refined_max_absolute_depth_m"] as? Double ?? 1) < 1e-4) }
    }
    // The screens are parallel to X, so only the Y and Z views see them.
    #expect(refined.map { ($0["refined_matched_hits"] as? Int ?? -1) > 0 } == [false,false,true,true,true,true])
}

@Test func viewOptionsParseAndReject() throws {
    #expect(try ComparisonView.parse("axes").count == 6)
    #expect(try ComparisonView.parse("-Y") == [.axis(1,positive:false)])
    #expect(try ComparisonView.parse("ortho:1,0,0") == [.orthographic([1,0,0])])
    #expect(try ComparisonView.parse("persp:0,0,5,0,0,0,60").first?.name == "persp:0,0,5,0,0,0,60")
    for bad in ["y", "+w", "ortho:0,0,0", "ortho:1,2", "persp:1,1,1,1,1,1,60", "persp:0,0,5,0,0,0,180", "ortho:1,nan,0", "side:1,2,3"] {
        #expect(throws:StudioError.self, "\(bad)") { try ComparisonView.parse(bad) }
    }
    let output = try Engine.run(["compare","--width","16","--view","+x","--view","persp:3,3,3,0,0,0,40","--json"])
    let result = try #require(JSONSerialization.jsonObject(with:Data(output.utf8)) as? [String:Any])
    #expect(try viewRows(result).map { $0["view"] as? String } == ["+X","persp:3,3,3,0,0,0,40"])
    #expect(result["rays"] as? Int == 512)
    #expect(throws:StudioError.self) { try Engine.run(["compare","--view","sideways"]) }
    #expect(throws:StudioError.self) { try Engine.run(["compare","--view"]) }
    #expect(throws:StudioError.self) { try Engine.run(["compare","--view","persp:1e30,0,0,1,1,1,50"]) }
    let crater = URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("../../Examples/Crater.terrain").standardizedFileURL
    #expect(throws:StudioError.self) { try Engine.run(["compare",crater.path,"--view","+z"]) }
}

@Test func partitionedPreciseComparisonRetainsEveryViewAndReference() throws {
    let base = ["compare","--view","axes","--view","persp:0,0.5,0,3,0.5,0,90",
                "--width","32","--refine","--json"]
    func report(_ options: [String]) throws -> [String:Any] {
        let output = try Engine.run(base + options)
        return try #require(JSONSerialization.jsonObject(with:Data(output.utf8)) as? [String:Any])
    }
    let direct = try report([]), split = try report(["--partitioned"])
    #expect(split["surface_path"] as? String == "cpu-partitioned")
    for field in ["svor_references","svor_bytes","svob_bytes","refined_matched_hits"] {
        let original = try #require(direct[field] as? Int)
        #expect(original > 0 && split[field] as? Int == original)
    }
    let first = try JSONSerialization.data(withJSONObject:viewRows(direct),options:.sortedKeys)
    let second = try JSONSerialization.data(withJSONObject:viewRows(split),options:.sortedKeys)
    #expect(first == second)
}

@Test func mappedPartitionedBakesMatchTheResidentBytes() throws {
    var seed = ViewSeed(state:99)
    var project = try Engine.importing(viewScene(&seed,solid:true),named:"m.obj",into:Project())
    project["cell"] = 2
    project.solid = true
    project.partitioned = true
    let resident = try PartitionedBake.data(project)
    let mapped = try MappedBake.project(project)
    #expect(mapped.0.bytes == resident.0)
    #expect(mapped.1 == resident.1)
    // The ray preview, replay and edit-log checksums read the same bytes from the file.
    #expect(try Engine.baked(project).bytes == resident.0)
    project.edits = [try VolumeEdit.parse("cut,0.7,0.7,0.7,0.2",brick:nil)]
    let log = try EditLog(project:project)
    #expect(log.targetCRC == EditLog.checksum(resident.0))
    #expect(log.targetBytes == UInt64(resident.0.count))
}

@Test(arguments: [false, true])
func viewerDepthMapAlignsBothSurfacesWithJSON(partitioned: Bool) async throws {
    var project = try Engine.importing(worstDepthScene(backZ: 1), named: "depth.obj", into: Project())
    project["cell"] = 25
    project.partitioned = partitioned
    let report = try await ViewerComparison.run(project, width: 8, precise: true, camera: nil)
    let front = try #require(report.rows.first { $0.id == "+Z" })
    let map = front.map
    #expect(map.precise)
    #expect(map.samples.count == 64)
    #expect(map.worst == 10 && map.initialIndex == 10)
    #expect(map.index(u: 2.5 / 8, v: 6.5 / 8) == 10)
    #expect(map.index(u: 0, v: 0) == 56 && map.index(u: 1, v: 1) == 7)
    #expect(map.index(u: .nan, v: 1) == nil && map.index(u: 0.1, v: -1) == nil)
    let hit = map.samples[10]
    #expect(hit.triangleIndex == 2 && hit.sourceMetres == 1.375)
    #expect(hit.distance(precise: false) == 0.25 && hit.signedError(precise: false) == -1.125)
    #expect(hit.distance(precise: true) == 1.375 && hit.signedError(precise: true) == 0)
    #expect(hit.voxelMatch == .overTwoCells && hit.preciseMatch == .withinOneCell)
    #expect(map.samples[17].voxelMatch == .overTwoCells)
    #expect(front.voxelOutliers == 2)
    for row in report.rows {
        let samples = row.map.samples
        #expect(samples.count { $0.preciseMatch == .extra } == row.extra)
        #expect(samples.count { $0.preciseMatch == .missed } == row.missed)
        #expect(samples.count { $0.signedError(precise: true) != nil } == row.matched)
        #expect(samples.count { $0.voxelMatch == .overTwoCells } == row.voxelOutliers)
    }
    let edge = try #require(report.rows.first { $0.id == "+X" }?.map)
    #expect(edge.worst == nil)
    let extra = edge.samples[edge.initialIndex]
    #expect(extra.voxelMatch == .extra && extra.preciseMatch == .empty)
    #expect(extra.triangleIndex == nil && extra.sourceMetres == nil)
    #expect(extra.distance(precise: false) != nil && extra.signedError(precise: false) == nil)
}

@Test func viewerDepthMapKeepsExactBandsAndMissingDepths() {
    let edge = ViewerComparison.Sample(triangle: 0, depth: 4, voxel: 2, refined: 1.25, cell: 0.25)
    #expect(edge.voxelMatch == .withinTwoCells && edge.preciseMatch == .withinOneCell)
    let near = ViewerComparison.Sample(triangle: 0, depth: 1_000_000.0001, voxel: 999_998, refined: nil, cell: 0.25)
    #expect(near.voxelMatch == .overTwoCells && near.preciseMatch == .missed)
    #expect(near.distance(precise: true) == nil && near.signedError(precise: true) == nil)
    let zero = ViewerComparison.Sample(triangle: 1, depth: 0, voxel: nil, refined: 0, cell: 0.25)
    #expect(zero.voxelMatch == .missed && zero.distance(precise: false) == nil)
    #expect(zero.preciseMatch == .withinOneCell && zero.signedError(precise: true) == 0)
}
