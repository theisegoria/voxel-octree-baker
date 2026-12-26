import CryptoKit
import Foundation
import Testing
@testable import StudioKit

private let examples = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Examples")
private let knobURL = examples.appendingPathComponent("Knob.i16")

private func cube(_ cm: Double = 5) throws -> Project {
    var p = Project()
    p.solid = true
    p.inputName = "Cube.obj"
    p.input = try Data(contentsOf:examples.appendingPathComponent("Cube.obj"))
    p["cell"] = cm
    return p
}

private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("svo-brick-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
    return url
}

/// A ball of radius 2.5 brick cells about the brick centre, in the brush encoding.
private func ballBrush() -> Data {
    var data = Data()
    for i in 0..<512 {
        let p = SIMD3(Double(i & 7),Double((i>>3) & 7),Double(i>>6))-SIMD3(repeating:3.5)
        let code = Int16((max(-3,min(3,(p*p).sum().squareRoot()-2.5))*8192).rounded())
        withUnsafeBytes(of:code.littleEndian) { data.append(contentsOf:$0) }
    }
    return data
}

/// Eight weighted corners, written without the baker's row-by-row lerp.
private func field(_ brick: Data, _ q: SIMD3<Double>) -> Double? {
    guard q.min() >= 0, q.max() <= 7 else { return nil }
    func code(_ x: Int, _ y: Int, _ z: Int) -> Double {
        let i = 2*(x+8*y+64*z)
        return Double(Int16(bitPattern:UInt16(brick[i]) | UInt16(brick[i+1]) << 8))
    }
    let base = SIMD3(min(6,Int(q.x)),min(6,Int(q.y)),min(6,Int(q.z)))
    let t = q-SIMD3(Double(base.x),Double(base.y),Double(base.z))
    var sum = 0.0
    for k in 0..<8 {
        let d = SIMD3(k & 1,(k>>1) & 1,k>>2)
        let w = (d.x == 1 ? t.x : 1-t.x)*(d.y == 1 ? t.y : 1-t.y)*(d.z == 1 ? t.z : 1-t.z)
        sum += w*code(base.x+d.x,base.y+d.y,base.z+d.z)
    }
    return sum
}

private func occupancy(_ tree: Octree) -> Set<Int> {
    let side = 1 << tree.depth
    return Set((0..<(side*side*side)).filter { tree.attribute($0) != nil })
}

/// Replay brick edits over a baked occupancy by the documented rule only.
private func expected(_ base: Octree, _ edits: [VolumeEdit]) -> Set<Int> {
    var cells = occupancy(base)
    let side = 1 << base.depth
    for edit in edits {
        guard let brick = edit.brick else { continue }
        for key in 0..<(side*side*side) {
            let p = Grid.position(key)
            let world = SIMD3<Double>(base.origin)+SIMD3(Double(p.x)+0.5,Double(p.y)+0.5,Double(p.z)+0.5)*Double(base.cell)
            let q = (world-edit.center+SIMD3(repeating:edit.radius))*(3.5/edit.radius)
            guard let value = field(brick,q), value <= 0 else { continue }
            if edit.operation == .addBrick { cells.insert(key) } else { cells.remove(key) }
        }
    }
    return cells
}

@Test func brickBrushStampsMatchIndependentTrilinearEvaluation() throws {
    let knob = try Data(contentsOf:knobURL)
    // The checked-in brush is dense brick [2, 1, 1] of the exporter-written fixture.
    let bricks = try BrickBrush.bundle(examples.appendingPathComponent("Hollow.terrain"))
    #expect(bricks.count == 15)
    #expect(bricks.first { $0.index == SIMD3(2,1,1) }?.samples == knob)
    var recipe = try cube()
    let base = try Engine.baked(recipe)
    #expect(base.leaves == 9261)
    let ball = ballBrush()
    let edits = [VolumeEdit(operation:.addBrick,center:SIMD3(0.5,1.2,0.5),radius:0.35,material:.slate,brick:ball),
                 VolumeEdit(operation:.cutBrick,center:SIMD3(0.5,0.75,0.5),radius:0.3,brick:ball),
                 VolumeEdit(operation:.addBrick,center:SIMD3(0.2,1.31,0.2),radius:0.3,brick:knob),
                 VolumeEdit(operation:.cutBrick,center:SIMD3(0.8,0.2,1.0),radius:0.28,brick:knob)]
    recipe.edits = edits
    let scene = try Engine.grid(recipe,preview:false)
    let tree = try Engine.baked(recipe)
    #expect(tree.origin == base.origin && tree.depth == base.depth)
    let want = expected(base,edits), got = occupancy(tree)
    #expect(got == want)
    #expect(got != occupancy(base))
    let stats = try #require(scene.solidStats)
    #expect(stats.added > 400 && stats.removed > 300)
    #expect(tree.leaves == base.leaves+stats.added-stats.removed)

    // Against the analytic ball: the brush spacing is 0.1 m, so its radius is 0.25 m.
    recipe.edits = [edits[0]]
    let stamped = occupancy(try Engine.baked(recipe)).subtracting(occupancy(base))
    let side = 1 << base.depth
    var outside = 0, lost = 0
    for key in 0..<(side*side*side) {
        let p = Grid.position(key)
        let world = SIMD3<Double>(base.origin)+SIMD3(Double(p.x)+0.5,Double(p.y)+0.5,Double(p.z)+0.5)*Double(base.cell)
        let d = world-SIMD3(0.5,1.2,0.5), distance = (d*d).sum().squareRoot()
        if stamped.contains(key) && distance > 0.26 { outside += 1 }
        if !stamped.contains(key) && distance < 0.24 && base.attribute(key) == nil { lost += 1 }
    }
    #expect(outside == 0 && lost == 0)
    #expect(stamped.count > 300)
}

@Test func brickBrushWritesMaterialAndGradientNormals() throws {
    var recipe = try cube()
    let ball = ballBrush()
    // Cell centres sit on multiples of 5 cm here. The 0.25 m ball rests on the cube.
    recipe.edits = [VolumeEdit(operation:.addBrick,center:SIMD3(0.5,1.25,0.5),radius:0.35,material:.slate,brick:ball)]
    var tree = try Engine.baked(recipe)
    #expect(tree.origin == V3(repeating:-0.025))
    func leaf(_ x: Double, _ y: Double, _ z: Double) -> [UInt8]? {
        let p = (SIMD3(x,y,z)-SIMD3<Double>(tree.origin))/Double(tree.cell)
        return tree.attribute(Grid.morton(Int(p.x),Int(p.y),Int(p.z))).map { Array(tree.bytes[$0..<($0+8)]) }
    }
    let slate = Array(Surface(color:VolumeEdit.Material.slate.color,normal:V3(0,1,0)).bytes.prefix(3))
    // Octahedral bytes 4 and 5 carry X and Y. Top faces up, the east side faces +X.
    let top = try #require(leaf(0.5,1.45,0.5)), east = try #require(leaf(0.7,1.25,0.5))
    #expect(Array(top.prefix(3)) == slate && Array(east.prefix(3)) == slate)
    #expect(top[5] > 235 && abs(Int(top[4])-128) < 24)
    #expect(east[4] > 235 && abs(Int(east[5])-128) < 24)
    #expect(leaf(0.5,1.25,0.5) != nil)
    #expect(leaf(0.2,1.5,0.2) == nil && leaf(0.8,1.25,0.5) == nil && leaf(0.5,1.55,0.5) == nil)

    // A cut exposes the floor of its cavity with a normal into the opening.
    recipe.edits = [VolumeEdit(operation:.cutBrick,center:SIMD3(0.5,1.0,0.5),radius:0.35,brick:ball)]
    tree = try Engine.baked(recipe)
    #expect(leaf(0.5,0.9,0.5) == nil)
    let floor = try #require(leaf(0.5,0.75,0.5))
    #expect(floor[5] > 235)

    // Stamping a brush and cutting the same brush away restores the occupancy.
    let base = try Engine.baked(try cube())
    recipe.edits = [VolumeEdit(operation:.addBrick,center:SIMD3(0.5,1.3,0.5),radius:0.35,brick:ball),
                    VolumeEdit(operation:.cutBrick,center:SIMD3(0.5,1.3,0.5),radius:0.35,brick:ball)]
    #expect(occupancy(try Engine.baked(recipe)) == occupancy(base))
}

@Test func brickBrushRejectsMalformedBricksAndMisplacedFields() throws {
    let ball = ballBrush()
    #expect(throws:StudioError.self) { try BrickBrush.codes(ball.dropLast()) }
    #expect(throws:StudioError.self) { try BrickBrush.codes(ball+Data([0,0])) }
    var air = Data()
    for _ in 0..<512 { air.append(contentsOf:[0x00,0x60]) }
    #expect(throws:StudioError.self) { try BrickBrush.codes(air) }
    var wide = ball
    wide[1] = 0x7f
    #expect(throws:StudioError.self) { try BrickBrush.codes(wide) }
    let bad = [VolumeEdit(operation:.addBrick,center:.zero,radius:1),
               VolumeEdit(operation:.add,center:.zero,radius:1,brick:ball),
               VolumeEdit(operation:.cutBrick,center:.zero,radius:1,material:.slate,brick:ball),
               VolumeEdit(operation:.addBrick,center:.zero,radius:1,brick:air),
               VolumeEdit(operation:.addBrick,center:.zero,radius:0,brick:ball)]
    for edit in bad { #expect(throws:StudioError.self) { try VolumeEdit.validate([edit]) } }
    #expect(throws:StudioError.self) { try VolumeEdit.parse("add-brick,0,0,0,1") }
    #expect(throws:StudioError.self) { try VolumeEdit.parse("add-brick,0,0,0,1,2,3,4",brick:ball) }
    #expect(try VolumeEdit.parse("cut,0,0,0,1",brick:ball).brick == nil)
    let parsed = try VolumeEdit.parse("add-brick,0.5,1,0.5,0.25,chalk",brick:ball)
    #expect(parsed.brick == ball && parsed.material == .chalk && parsed.radius == 0.25)
    // The project stores the samples only for brick edits, and an edit round-trips.
    var recipe = try cube()
    #expect(!String(decoding:try recipe.encoded(),as:UTF8.self).contains("brick"))
    recipe.edits = [try VolumeEdit.parse("cut,0.5,0.5,0.5,0.2")]
    #expect(!String(decoding:try recipe.encoded(),as:UTF8.self).contains("brick"))
    recipe.edits?.append(parsed)
    #expect(try Project.read(recipe.encoded()) == recipe)
    var surface = recipe
    surface.solid = nil
    #expect(throws:StudioError.self) { try EditLog(project:surface) }
}

private func relinked(_ bytes: Data, from first: Int = 0) -> Data {
    var data = bytes
    func put(_ value: UInt32, _ at: Int) {
        data.replaceSubrange(at..<(at+4),with:withUnsafeBytes(of:value.littleEndian) { Data($0) })
    }
    put(EditLog.checksum(data.prefix(20)),20)
    var previous = EditLog.checksum(data.prefix(20))
    for index in first..<((data.count-24)/56) {
        let at = 24+index*56
        if index > first || first == 0 { put(previous,at+48) }
        previous = EditLog.checksum(data[at..<(at+52)])
        put(previous,at+52)
    }
    return data
}

@Test func brickEditLogsUseVersionTwoAndLeaveVersionOneBytesAlone() throws {
    let ball = ballBrush(), knob = try Data(contentsOf:knobURL)
    var recipe = try cube()
    // Written by the release before brick brushes, for the same recipe and edits.
    recipe.edits = [try VolumeEdit.parse("cut,0,0,0,0.3"),try VolumeEdit.parse("add-box,0.6,0,0,0.2")]
    let plain = try EditLog(project:recipe)
    #expect(plain.version == 1 && plain.bytes.count == 24+2*56)
    #expect(SHA256.hash(data:plain.bytes).map { String(format:"%02x",$0) }.joined()
            == "f92c363035f60a0a46babd3c00b874ab8d17aee5e2807cf1955dd5247d5e40fe")

    let edits = [try VolumeEdit.parse("cut,0.5,0.5,0.5,0.2"),
                 VolumeEdit(operation:.addBrick,center:SIMD3(0.5,1.2,0.5),radius:0.35,material:.chalk,brick:ball),
                 try VolumeEdit.parse("add-capsule,0.2,1.1,0.2,0.8,1.1,0.2,0.06,slate"),
                 VolumeEdit(operation:.cutBrick,center:SIMD3(0.5,0.75,0.5),radius:0.3,brick:knob)]
    recipe.edits = edits
    let log = try EditLog(project:recipe)
    #expect(log.version == 2)
    #expect(log.bytes.count == 24+56*(1+33+2+33))
    #expect(Array(log.bytes[4..<8]) == [2,0,0,0])
    #expect(log.bytes.count <= EditLog.maxBrickBytes)
    let decoded = try EditLog(log.bytes)
    #expect(decoded.edits == edits && decoded.version == 2)
    #expect(try Engine.validateEditLog(log.bytes) == 4)
    var base = recipe
    base.edits = nil
    let replayed = try decoded.checkedProject(base,expected:4)
    #expect(try Engine.baked(replayed).bytes == Engine.baked(recipe).bytes)
    #expect(try Engine.validateEditLog(log.bytes,against:Engine.baked(base).bytes,expectedCount:4) == 4)

    // Every single-bit change and every truncation is caught.
    for i in stride(from:0,to:log.bytes.count,by:7) {
        var bad = log.bytes
        bad[i] ^= 4
        #expect(throws:StudioError.self) { try EditLog(bad) }
    }
    // A file cut inside a brick or capsule is incomplete, and one cut before
    // its first brush is no version 2 log. Complete prefixes that keep a brush
    // are earlier revisions, as in version 1.
    for records in [1,2,17,33,35,37,68] {
        #expect(throws:StudioError.self) { try EditLog(log.bytes.prefix(24+56*records)) }
    }
    #expect(try EditLog(log.bytes.prefix(24+56*34)).edits == Array(edits.prefix(2)))
    #expect(try EditLog(log.bytes.prefix(24+56*36)).edits == Array(edits.prefix(3)))
    // The first operation record of a brush sits after the plain cut.
    let brush = 24+56
    #expect(log.bytes[brush+8] == 15 && log.bytes[brush+56+8] == 16)
    // Forgeries with a rebuilt checksum chain: swapped sample order, a sample
    // beyond the band, a brush declared as version 1 and a version 2 file without one.
    var swapped = log.bytes
    swapped[brush+56+10] = 1
    swapped[brush+112+10] = 0
    #expect(throws:StudioError.self) { try EditLog(relinked(swapped)) }
    var loud = log.bytes
    loud[brush+56+17] = 0x7f
    #expect(throws:StudioError.self) { try EditLog(relinked(loud)) }
    var old = log.bytes
    old[4] = 1
    #expect(throws:StudioError.self) { try EditLog(relinked(old)) }
    var empty = plain.bytes
    empty[4] = 2
    #expect(throws:StudioError.self) { try EditLog(relinked(empty)) }
    #expect((try? EditLog(relinked(log.bytes)))?.edits == edits)
    var future = log.bytes
    future[4] = 3
    #expect(throws:StudioError.self) { try EditLog(relinked(future)) }
    // Version 1 keeps its original size limit.
    #expect(throws:StudioError.self) { try EditLog(Data(count:EditLog.maxBrickBytes+56)) }
}

@Test func brickBrushCommandsLogAppendReplayStreamAndPack() throws {
    let work = try folder()
    defer { try? FileManager.default.removeItem(at:work) }
    func path(_ name: String) -> String { work.appendingPathComponent(name).path }
    func bytes(_ name: String) throws -> Data { try Data(contentsOf:work.appendingPathComponent(name)) }
    let listing = try Engine.run(["brick",examples.appendingPathComponent("Hollow.terrain").path,"--json"])
    let list = try #require(JSONSerialization.jsonObject(with:Data(listing.utf8)) as? [String:Any])
    #expect(list["dense_bricks"] as? Int == 15)
    #expect((list["brushes"] as? [[String:Any]])?.count == 12)
    let terrain = examples.appendingPathComponent("Hollow.terrain").path
    try FileManager.default.copyItem(atPath:terrain,toPath:path("Copy.terrain"))
    let inside = path("Copy.terrain/knob.i16")
    #expect(throws:StudioError.self) { try Engine.run(["brick",path("Copy.terrain"),"--at","2,1,1","--out",inside]) }
    #expect(!FileManager.default.fileExists(atPath:inside))
    _ = try Engine.run(["brick",terrain,"--at","2,1,1","--out",path("knob.i16")])
    #expect(try bytes("knob.i16") == Data(contentsOf:knobURL))
    #expect(throws:StudioError.self) { try Engine.run(["brick",terrain,"--at","2,1,1","--out",path("knob.i16")]) }
    #expect(throws:StudioError.self) { try Engine.run(["brick",terrain,"--at","9,9,9","--out",path("none.i16")]) }
    #expect(throws:StudioError.self) { try Engine.run(["brick",terrain,"--at","2,1,1","--out",path("knob.bin")]) }
    #expect(throws:(any Error).self) { try Engine.run(["brick",examples.appendingPathComponent("Crater.terrain").path]) }

    let brush = path("knob.i16")
    let stamp = ["--edit","add-brick,0.5,1.31,0.5,0.3,slate","--edit","cut-brick,0.8,0.2,1.0,0.28","--brick",brush]
    _ = try Engine.run(["recipe",examples.appendingPathComponent("Cube.obj").path,"--solid","--cell-cm","5","--out",path("base.svoproject")])
    _ = try Engine.run(["bake",path("base.svoproject")]+stamp+["--out",path("direct.svo")])
    _ = try Engine.run(["recipe",path("base.svoproject")]+stamp+["--out",path("edited.svoproject")])
    _ = try Engine.run(["bake",path("edited.svoproject"),"--out",path("saved.svo")])
    #expect(try bytes("direct.svo") == bytes("saved.svo"))
    _ = try Engine.run(["bake",path("base.svoproject"),"--out",path("plain.svo")])
    #expect(try bytes("direct.svo") != bytes("plain.svo"))

    // A version 1 log stays version 1 and refuses a brush. A version 2 log appends both kinds.
    _ = try Engine.run(["edit-log",path("base.svoproject"),"--edit","cut,0.5,0.5,0.5,0.2","--out",path("one.svoedits")])
    let one = try bytes("one.svoedits")
    #expect(throws:StudioError.self) { try Engine.run(["append",path("base.svoproject"),path("one.svoedits")]+stamp) }
    #expect(try bytes("one.svoedits") == one)
    _ = try Engine.run(["edit-log",path("base.svoproject"),"--edit","add-brick,0.5,1.31,0.5,0.3,slate","--brick",brush,"--out",path("two.svoedits")])
    let first = try bytes("two.svoedits")
    #expect(first.count == 24+56*33)
    #expect(try Engine.run(["append",path("base.svoproject"),path("two.svoedits"),"--expect-count","1",
                            "--edit","cut-brick,0.8,0.2,1.0,0.28","--edit","paint,0.5,1,0.5,0.2,chalk","--brick",brush]).hasPrefix("3 edits"))
    let second = try bytes("two.svoedits")
    #expect(second.starts(with:first) && second.count == 24+56*67)
    #expect(throws:StudioError.self) { try Engine.run(["replay",path("base.svoproject"),path("two.svoedits"),"--expect-count","2","--out",path("no.svo")]) }
    _ = try Engine.run(["replay",path("base.svoproject"),path("two.svoedits"),"--expect-count","3","--out",path("replay.svo")])
    _ = try Engine.run(["bake",path("base.svoproject")]+stamp+["--edit","paint,0.5,1,0.5,0.2,chalk","--out",path("painted.svo")])
    #expect(try bytes("replay.svo") == bytes("painted.svo"))
    let inspection = try Engine.run(["inspect",path("two.svoedits"),"--json"])
    let summary = try #require(JSONSerialization.jsonObject(with:Data(inspection.utf8)) as? [String:Any])
    #expect(summary["version"] as? Int == 2 && summary["edit_count"] as? Int == 3)
    let old = try #require(JSONSerialization.jsonObject(with:Data(try Engine.run(["inspect",path("one.svoedits"),"--json"]).utf8)) as? [String:Any])
    #expect(old["version"] as? Int == 1)

    // Option errors leave nothing behind.
    for arguments in [["bake",path("base.svoproject"),"--edit","add-brick,0.5,1.3,0.5,0.3","--out",path("x.svo")],
                      ["bake",path("base.svoproject"),"--edit","cut,0.5,0.5,0.5,0.2","--brick",brush,"--out",path("x.svo")],
                      ["bake",path("base.svoproject"),"--edit","add-brick,0.5,1.3,0.5,0.3","--brick",path("one.svoedits"),"--out",path("x.svo")],
                      ["repaint",path("base.svoproject"),"--edit","add-brick,0.5,1.3,0.5,0.3","--out",path("x.svo")]] {
        #expect(throws:StudioError.self) { try Engine.run(arguments) }
    }
    #expect(!FileManager.default.fileExists(atPath:path("x.svo")))

    // The optional stream republishes only the chunks a stamp touches.
    // At 1.25 cm the cube has separate depth-five chunks.
    _ = try Engine.run(["recipe",examples.appendingPathComponent("Cube.obj").path,"--solid","--cell-cm","1.25","--out",path("fine.svoproject")])
    _ = try Engine.run(["stream",path("fine.svoproject"),"--out",path("s1.svo")])
    let report = try Engine.run(["stream",path("fine.svoproject"),"--previous",path("s1.svo"),"--json","--out",path("s2.svo")]+stamp)
    let stream = try #require(JSONSerialization.jsonObject(with:Data(report.utf8)) as? [String:Any])
    #expect(stream["generation"] as? Int == 2)
    let touched = stream["chunks_at_generation"] as? Int ?? 0, all = stream["chunks"] as? Int ?? 0
    #expect(touched > 0 && touched < all)
    _ = try Engine.run(["flatten",path("s2.svo"),"--out",path("flat.svo")])
    _ = try Engine.run(["bake",path("fine.svoproject")]+stamp+["--out",path("fine.svo")])
    #expect(try bytes("flat.svo") == bytes("fine.svo"))

    // A portable recipe carries the samples and bakes the same file.
    try FileManager.default.copyItem(at:examples.appendingPathComponent("Cube.obj"),to:work.appendingPathComponent("Cube.obj"))
    _ = try Engine.run(["pack",path("Cube.obj"),"--cell-cm","5","--solid"]+stamp+["--out",path("cube.svobake")])
    _ = try Engine.run(["bake",path("cube.svobake"),"--out",path("portable.svo")])
    #expect(try bytes("portable.svo") == bytes("direct.svo"))
}
