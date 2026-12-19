import CryptoKit
import Foundation
import Testing
@testable import StudioKit

private let examples = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Examples")
private let hollow = examples.appendingPathComponent("Hollow.terrain")

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("svo-volume-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
    return url
}

/// The bundle contract written out again from the files, in metres and
/// floating point. It shares no code with the baker's integer lattice.
private struct BundleField {
    let width: Int
    let cellM: Double
    let heights: [Double]
    let sdf, material: Data
    var bricks = [[Int]:(first: Int?, constant: Double, slot: UInt8)]()

    init(_ folder: URL) throws {
        let manifest = try JSONSerialization.jsonObject(with:Data(contentsOf:folder.appendingPathComponent("manifest.json"))) as? [String:Any]
        let index = try JSONSerialization.jsonObject(with:Data(contentsOf:folder.appendingPathComponent("volume/bricks.json"))) as? [String:Any]
        width = manifest?["width"] as? Int ?? 0
        cellM = index?["cellM"] as? Double ?? 0
        let raw = try Data(contentsOf:folder.appendingPathComponent("height.u16"))
        heights = (0..<width*width).map { Double(UInt16(raw[2*$0]) | UInt16(raw[2*$0+1]) << 8)/100 }
        sdf = try Data(contentsOf:folder.appendingPathComponent("volume/sdf.i16"))
        material = try Data(contentsOf:folder.appendingPathComponent("volume/material.u8"))
        for brick in index?["bricks"] as? [[String:Any]] ?? [] {
            guard let key = brick["index"] as? [Int] else { continue }
            bricks[key] = (brick["firstSample"] as? Int,Double(brick["constant"] as? Int ?? 0),
                           UInt8(brick["material"] as? Int ?? 0))
        }
    }

    func groundM(_ x: Double, _ z: Double) -> Double {
        let cx = min(Double(width-1),max(0,x)), cz = min(Double(width-1),max(0,z))
        let x0 = min(width-2,Int(cx)), z0 = min(width-2,Int(cz)), u = cx-Double(x0), v = cz-Double(z0)
        let a = heights[z0*width+x0]*(1-u)+heights[z0*width+x0+1]*u
        let b = heights[(z0+1)*width+x0]*(1-u)+heights[(z0+1)*width+x0+1]*u
        return a*(1-v)+b*v
    }

    /// Signed metres and slot at one lattice node.
    func node(_ x: Int, _ y: Int, _ z: Int) -> (Double,UInt8) {
        func down(_ v: Int) -> Int { Int((Double(v)/8).rounded(.down)) }
        if let brick = bricks[[down(x),down(y),down(z)]] {
            guard let first = brick.first else { return (brick.constant*cellM/8192,brick.slot) }
            let i = first+(x-8*down(x))+8*((y-8*down(y))+8*(z-8*down(z)))
            return (Double(Int16(bitPattern:UInt16(sdf[2*i]) | UInt16(sdf[2*i+1]) << 8))*cellM/8192,material[i])
        }
        let cells = max(-3,min(3,(Double(y)*cellM-groundM(Double(x)*cellM,Double(z)*cellM))/cellM))
        return ((cells*8192).rounded(.toNearestOrAwayFromZero)*cellM/8192,0)
    }

    /// Trilinear field in metres at a world position, clamped to the lattice in X, Z and below.
    func value(_ world: SIMD3<Double>, minimumY: Double = 0) -> Double {
        let last = Double(width-1)/cellM
        let p = SIMD3(min(last,max(0,world.x/cellM)),max(minimumY,world.y/cellM),min(last,max(0,world.z/cellM)))
        let x0 = min(Int(last)-1,Int(p.x)), y0 = Int(floor(p.y)), z0 = min(Int(last)-1,Int(p.z))
        let t = p-SIMD3(Double(x0),Double(y0),Double(z0))
        var sum = 0.0
        for k in 0..<8 {
            let dx = k & 1, dy = (k>>1) & 1, dz = k>>2
            let w = (dx == 1 ? t.x : 1-t.x)*(dy == 1 ? t.y : 1-t.y)*(dz == 1 ? t.z : 1-t.z)
            if w != 0 { sum += w*node(x0+dx,y0+dy,z0+dz).0 }
        }
        return sum
    }
}

private func centre(_ tree: Octree, _ x: Int, _ y: Int, _ z: Int) -> SIMD3<Double> {
    SIMD3<Double>(tree.origin)+SIMD3(Double(x)+0.5,Double(y)+0.5,Double(z)+0.5)*Double(tree.cell)
}

private func rgb(_ slot: UInt8) -> [UInt8] {
    Array(Surface(color:VolumeField.color(slot),normal:V3(0,1,0)).bytes.prefix(3))
}

@Test func distanceBricksMatchIndependentEvaluationOfExporterFixture() throws {
    let field = try BundleField(hollow)
    #expect(field.width == 65)
    #expect(field.cellM == 2)
    #expect(field.bricks.count == 15)
    var project = try Engine.importing(hollow,into:Project(),distanceBricks:true)
    #expect(project.isVolume && project.isTerrain && !project.isOctree)
    #expect(project.volumeCellSizes == [100,50,25])
    #expect(project["cell"] == 100)
    let manifest = try Data(contentsOf:hollow.appendingPathComponent("manifest.json"))
    let digest = SHA256.hash(data:manifest).map { String(format:"%02x",$0) }.joined()
    #expect(project.terrainManifestHash == digest)
    for (cm,leaves) in [(100.0,51255),(50.0,410111)] {
        project["cell"] = cm
        let tree = try Engine.baked(project)
        #expect(tree.leaves == leaves)
        #expect(tree.origin == V3(-1,-1,-1))
        #expect(Double(tree.cell) == cm/100)
        #expect(tree.terrainMetadata["manifest_sha256"] as? String == digest)
        #expect(tree.terrainMetadata["dense_brick_count"] as? Int == 15)
        #expect(tree.terrainMetadata["volume_cell_mm"] as? Int == 2000)
        let side = 1 << tree.depth, span = Int(66*100/cm)
        var extra = 0, missing = 0, solid = 0, wrongColour = 0
        // The fixture tops out below 24 m. Sample to 40 m. The leaf total
        // below then shows that nothing was baked above or beside that range.
        for z in 0..<span { for y in 0..<min(side,Int(4000/cm)) { for x in 0..<span {
            let offset = tree.attribute(Grid.morton(x,y,z))
            let expected = field.value(centre(tree,x,y,z)) <= 0
            if expected { solid += 1 }
            if expected && offset == nil { missing += 1 }
            if !expected && offset != nil { extra += 1 }
            if let offset, expected {
                let step = Int(200/cm)
                let slot = field.node(x/step,y/step,z/step).1
                if Array(tree.bytes[offset..<(offset+3)]) != rgb(slot) { wrongColour += 1 }
            }
        } } }
        #expect(extra == 0)
        #expect(missing == 0)
        #expect(solid == leaves)
        #expect(wrongColour == 0)
    }
}

@Test func distanceBricksKeepAuthoredCavesOverhangAndMaterials() throws {
    let project = try Engine.importing(hollow,into:Project(),distanceBricks:true)
    let tree = try Engine.baked(project)
    func leaf(_ x: Double, _ y: Double, _ z: Double) -> [UInt8]? {
        let p = (SIMD3(x,y,z)-SIMD3<Double>(tree.origin))/Double(tree.cell)
        return tree.attribute(Grid.morton(Int(p.x),Int(p.y),Int(p.z))).map { Array(tree.bytes[$0..<($0+3)]) }
    }
    // Examples/Hollow.json: outcrop sphere, box ledge, tunnel and chamber.
    #expect(leaf(41,9,25) == nil)
    #expect(leaf(33,8,25.5) == nil)
    #expect(leaf(44,10,28.5) == nil)
    #expect(leaf(40,18,24) == rgb(1))
    #expect(leaf(50,18,31) == rgb(3))
    #expect(leaf(50,13,31) == nil)
    #expect(leaf(10,1,10) == rgb(0))
    #expect(leaf(10,30,10) == nil)
    // The chamber keeps a roof and a floor, lined with the carving layer's slot.
    #expect(leaf(41,16,25) != nil)
    #expect(leaf(41,2,25) != nil)
    var counts = [[UInt8]:Int]()
    let side = 1 << tree.depth
    for key in 0..<(side*side*side) {
        if let offset = tree.attribute(key) { counts[Array(tree.bytes[offset..<(offset+3)]),default:0] += 1 }
    }
    #expect(counts.count == 4)
    #expect((0...3).allSatisfy { (counts[rgb(UInt8($0))] ?? 0) > 0 })
    #expect(counts.values.reduce(0,+) == tree.leaves)
}

/// The exporter's own surface is the second witness. Each voxel its mesh
/// touches must sit at a sign change of the directly baked field.
@Test func distanceBrickSurfaceAgreesWithCombinedMeshBake() throws {
    let direct = try Engine.baked(Engine.importing(hollow,into:Project(),distanceBricks:true))
    let mesh = try Engine.baked(Engine.importing(hollow,into:Project()))
    #expect(mesh.cell == direct.cell)
    let side = 1 << mesh.depth, limit = 1 << direct.depth
    var checked = 0, far = 0
    for key in 0..<(side*side*side) where mesh.attribute(key) != nil {
        let p = Grid.position(key)
        let q = (centre(mesh,p.x,p.y,p.z)-SIMD3<Double>(direct.origin))/Double(direct.cell)
        var solid = false, empty = false
        for dz in -2...2 { for dy in -2...2 { for dx in -2...2 {
            let x = Int(q.x)+dx, y = Int(q.y)+dy, z = Int(q.z)+dz
            if x < 0 || y < 0 || z < 0 || x >= limit || y >= limit || z >= limit { empty = true }
            else if direct.attribute(Grid.morton(x,y,z)) != nil { solid = true } else { empty = true }
        } } }
        checked += 1
        if !(solid && empty) { far += 1 }
    }
    #expect(checked == mesh.leaves)
    #expect(far == 0)
}

/// A hand-built bundle at a 1 m volume cell: flat ground at 4 m and a ball of
/// radius 10 m, with one saturated brick stored as a constant.
private func ballProject() throws -> Project {
    let width = 65, centre = SIMD3(27.5,27.5,27.5), radius = 10.0
    var height = Data()
    for _ in 0..<(width*width) { height.append(contentsOf:[0x90,0x01]) }
    var entries = [String](), sdf = Data(), material = Data(), dense = 0
    for bz in 1...5 { for by in 1...5 { for bx in 1...5 {
        var codes = [Int16](), slots = [UInt8]()
        for i in 0..<512 {
            let p = SIMD3(Double(bx*8+(i & 7)),Double(by*8+((i>>3) & 7)),Double(bz*8+(i>>6)))
            let base = p.y-4, ball = ((p-centre)*(p-centre)).sum().squareRoot()-radius
            codes.append(Int16((max(-3,min(3,min(base,ball)))*8192).rounded()))
            slots.append(ball < base ? 1 : 0)
        }
        if codes.allSatisfy({ $0 == 24576 }) && !slots.contains(1) { continue }
        if codes.allSatisfy({ $0 == -24576 }) {
            entries.append("{\"constant\":-24576,\"index\":[\(bx),\(by),\(bz)],\"material\":1}")
        } else {
            entries.append("{\"firstSample\":\(dense*512),\"index\":[\(bx),\(by),\(bz)]}")
            for code in codes { withUnsafeBytes(of:code.littleEndian) { sdf.append(contentsOf:$0) } }
            material.append(contentsOf:slots)
            dense += 1
        }
    } } }
    let index = Data(("{\"bandCells\":3,\"brickSide\":8,\"bricks\":["+entries.joined(separator:",")
        + "],\"cellM\":1,\"schemaVersion\":1,\"unitsPerCell\":8192}").utf8)
    func member(_ path: String, _ data: Data) -> String {
        "{\"bytes\":\(data.count),\"crc32\":\(EditLog.checksum(data)),\"path\":\"\(path)\"}"
    }
    let manifest = Data(("{\"byteOrder\":\"little\",\"format\":\"terrain\",\"height\":65,\"layout\":\"row-major-zx\","
        + "\"mesh\":\"scene.gltf\",\"meshStep\":1,\"spacingMeters\":1,\"version\":1,\"versionMinor\":3,"
        + "\"verticalMetersPerUnit\":0.01,\"volume\":{\"brickCount\":\(entries.count),\"brickSide\":8,\"cellM\":1,"
        + "\"denseBrickCount\":\(dense),\"heightCRC32\":\(EditLog.checksum(height)),\"members\":["
        + member("volume/bricks.json",index)+","+member("volume/sdf.i16",sdf)+","+member("volume/material.u8",material)
        + "],\"meshBytes\":1,\"meshCRC32\":0,\"schemaVersion\":1,\"triangles\":1,\"vertices\":1},\"width\":65}").utf8)
    var project = Project()
    project.name = "Ball"
    project.inputName = "Ball.terrain"
    project.input = manifest
    project["cell"] = 100
    project.volume = VolumeSource(width:width,cellM:1,digest:Data(SHA256.hash(data:manifest)),
                                  height:height,index:index,sdf:sdf,material:material)
    #expect(entries.count > dense)
    return project
}

@Test func distanceBricksReproduceAnalyticBallGroundAndConstantBrick() throws {
    var project = try ballProject()
    project = try Project.read(project.encoded())
    #expect(project.volumeCellSizes == [100,50,25,12.5])
    let centre = SIMD3(27.5,27.5,27.5)
    for cm in [100.0,50.0] {
        project["cell"] = cm
        let tree = try Engine.baked(project)
        #expect(tree.origin == V3(-0.5,-0.5,-0.5))
        let side = 1 << tree.depth, span = Int(6500/cm)
        var wrong = 0, tested = 0
        for z in 0..<side { for y in 0..<side { for x in 0..<side {
            let p = SIMD3<Double>(tree.origin)+SIMD3(Double(x)+0.5,Double(y)+0.5,Double(z)+0.5)*cm/100
            let ball = ((p-centre)*(p-centre)).sum().squareRoot()-10
            // One voxel per cell samples the nodes exactly. Interpolated
            // centres may differ from the true ball within a quarter cell.
            if abs(ball) < (cm == 100 ? 1e-3 : 0.25) { continue }
            let expected = x < span && z < span && (p.y <= 4 || ball < 0)
            tested += 1
            if (tree.attribute(Grid.morton(x,y,z)) != nil) != expected { wrong += 1 }
        } } }
        #expect(tested > side*side*side*9/10)
        #expect(wrong == 0)
    }
    // The saturated brick has no samples on disk and is still solid, in the layer's colour.
    project["cell"] = 100
    let tree = try Engine.baked(project)
    let inside = try #require(tree.attribute(Grid.morton(27,27,27)))
    #expect(Array(tree.bytes[inside..<(inside+3)]) == rgb(1))
    #expect(tree.terrainMetadata["brick_count"] as? Int ?? 0 > tree.terrainMetadata["dense_brick_count"] as? Int ?? 0)
}

@Test func distanceBrickProjectsRejectTamperingAndMeshOptions() throws {
    let project = try ballProject()
    let good = try project.encoded()
    #expect(try Project.read(good) == project)
    var object = try #require(JSONSerialization.jsonObject(with:good) as? [String:Any])
    var volume = try #require(object["volume"] as? [String:Any])
    var sdf = try #require(Data(base64Encoded:volume["sdf"] as? String ?? ""))
    sdf[40] ^= 1
    volume["sdf"] = sdf.base64EncodedString()
    object["volume"] = volume
    #expect(throws:StudioError.self) { try Project.read(JSONSerialization.data(withJSONObject:object)) }
    for change: (inout Project) -> Void in [{ $0.solid = true },{ $0.metal = true },
        { $0["scale"] = 2 },{ $0.terrainDigs = [TerrainDig(x:1,z:1,depthCM:5)] },
        { $0.edits = [VolumeEdit(operation:.add,center:.zero,radius:1)] },{ $0.inputName = "Ball.gltf" }] {
        var bad = project
        change(&bad)
        #expect(throws:(any Error).self) { try Project.read(JSONEncoder().encode(bad)) }
    }
    var coarse = project
    coarse["cell"] = 10
    #expect(throws:StudioError.self) { try Engine.baked(coarse) }
    // Without the volume block an older reader sees a terrain with no source.
    object["volume"] = nil
    #expect(throws:StudioError.self) { try Project.read(JSONSerialization.data(withJSONObject:object)) }
}

@Test func distanceBrickCommandsBakeReplayStreamAndKeepMeshImportByDefault() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    func path(_ name: String) -> String { folder.appendingPathComponent(name).path }
    _ = try Engine.run(["bake",hollow.path,"--sdf","--out",path("direct.svo")])
    _ = try Engine.run(["recipe",hollow.path,"--sdf","--out",path("caves.svoproject")])
    _ = try Engine.run(["bake",path("caves.svoproject"),"--out",path("replay.svo")])
    let direct = try Data(contentsOf:URL(fileURLWithPath:path("direct.svo")))
    #expect(direct == (try Data(contentsOf:URL(fileURLWithPath:path("replay.svo")))))
    #expect(SHA256.hash(data:direct).map { String(format:"%02x",$0) }.joined()
            == "b95228e58e31dd60ca0ce00d4b8e035bd4052ead4f5801a9958657fa5dc1a606")
    let report = try Engine.run(["compare",path("caves.svoproject"),"--json"])
    let metrics = try #require(JSONSerialization.jsonObject(with:Data(report.utf8)) as? [String:Any])
    #expect(metrics["occupied_cells"] as? Int == 51255)
    #expect(metrics["extra_cells"] as? Int == 0)
    #expect(metrics["missing_cells"] as? Int == 0)
    #expect((metrics["ground_cells"] as? Int ?? 0)+(metrics["layer_cells"] as? Int ?? 0) == 51255)
    _ = try Engine.run(["stream",path("caves.svoproject"),"--out",path("stream.svo")])
    _ = try Engine.run(["flatten",path("stream.svo"),"--out",path("flat.svo")])
    #expect(direct == (try Data(contentsOf:URL(fileURLWithPath:path("flat.svo")))))
    // The default import of the same bundle is still the combined mesh.
    _ = try Engine.run(["recipe",hollow.path,"--out",path("mesh.svoproject")])
    let mesh = try Project.read(Data(contentsOf:URL(fileURLWithPath:path("mesh.svoproject"))))
    #expect(!mesh.isVolume && !mesh.isTerrain && mesh.inputName == "Hollow.gltf")
    #expect(!String(decoding:try mesh.encoded(),as:UTF8.self).contains("\"volume\""))
    let crater = examples.appendingPathComponent("Crater.terrain").path
    for arguments in [["bake",crater,"--sdf","--out",path("a.svo")],
                      ["bake",hollow.path,"--sdf","--dig","1,1,5","--out",path("b.svo")],
                      ["bake",hollow.path,"--sdf","--solid","--out",path("c.svo")],
                      ["bake",hollow.path,"--sdf","--cell-cm","10","--out",path("d.svo")],
                      ["bake",examples.appendingPathComponent("Cube.obj").path,"--sdf","--out",path("e.svo")],
                      ["edit-log",path("caves.svoproject"),"--edit","cut,0,0,0,1","--out",path("f.svoedits")],
                      ["refine",path("caves.svoproject"),"--out",path("rays")]] {
        #expect(throws:(any Error).self) { try Engine.run(arguments) }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).sorted()
            == ["caves.svoproject","direct.svo","flat.svo","mesh.svoproject","replay.svo","stream.svo"])
}

@Test func partitionedDistanceBricksMatchSinglePassBytes() throws {
    let fixture = try Engine.importing(hollow,into:Project(),distanceBricks:true)
    var checked = 0, deepest = 0, blocks = 0
    for base in [fixture,try ballProject()] {
        for cm in [100.0,50.0,25.0] {
            var project = base
            project["cell"] = cm
            let single = try VolumeField(project).encode()
            project.partitioned = true
            let (bytes,report) = try PartitionedBake.data(project)
            #expect(bytes == single)
            #expect(report.leaves == (try Octree(data:single)).leaves && report.bytes == single.count)
            #expect(report.largestPartition <= max(32768,report.depth <= 6 ? report.leaves : 0))
            // The flag is saved with a distance brick project and takes the same route from there.
            let saved = try Project.read(project.encoded())
            #expect(saved == project && saved.partitioned == true)
            if cm == 50 { #expect(try Engine.baked(saved).bytes == single) }
            deepest = max(deepest,report.depth)
            blocks += report.partitions
            checked += 1
        }
    }
    print("Partitioned distance bricks: \(checked) bakes, deepest tree \(deepest), \(blocks) blocks")
    #expect(checked == 6 && deepest == 9 && blocks > 1000)
}

/// The ball at eight voxels per cell needs 106 million samples and more than
/// eight million leaves, past both single-pass budgets. Check the streamed
/// tree against the analytic ball and ground.
@Test func partitionedDistanceBricksExceedTheSinglePassBudgets() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    var project = try ballProject()
    project["cell"] = 12.5
    #expect(throws:StudioError.self) { try Engine.baked(project) }
    project.partitioned = true
    let out = folder.appendingPathComponent("ball.svo")
    try Engine.export(project,to:out)
    #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path) == ["ball.svo"])
    let tree = try Octree(data:Data(contentsOf:out,options:.alwaysMapped))
    #expect(tree.depth == 10 && tree.leaves > 8_000_000 && tree.origin == V3(-0.5,-0.5,-0.5))
    #expect(tree.terrainMetadata["subdivisions_per_volume_cell"] as? Int == 8)
    let middle = SIMD3(27.5,27.5,27.5)
    var seed: UInt64 = 0xBA11, wrong = 0, tested = 0, solid = 0, ball = 0
    func random(_ bound: Int) -> Int {
        seed = 6364136223846793005 &* seed &+ 1442695040888963407
        return Int(seed >> 33) % bound
    }
    for sample in 0..<90_000 {
        var v = SIMD3(random(540),random(420),random(540))
        if sample % 3 == 1 { v.y = 28+random(16) }
        if sample % 3 == 2 { v = SIMD3(140+random(170),140+random(170),140+random(170)) }
        let p = centre(tree,v.x,v.y,v.z)
        let distance = ((p-middle)*(p-middle)).sum().squareRoot()-10
        // Interpolated centres may differ from the true ball within a quarter cell.
        if abs(distance) < 0.25 { continue }
        let expected = v.x < 520 && v.z < 520 && (p.y <= 4 || distance < 0)
        let offset = tree.attribute(Grid.morton(v.x,v.y,v.z))
        tested += 1
        if (offset != nil) != expected { wrong += 1 }
        if let offset, expected {
            solid += 1
            if distance < -0.5, p.y > 5 {
                ball += 1
                if Array(tree.bytes[offset..<(offset+3)]) != rgb(1) { wrong += 1 }
            }
        }
    }
    print("Partitioned ball: \(tree.leaves) leaves, \(tested) samples, \(solid) solid, \(ball) inside the ball")
    #expect(wrong == 0 && tested > 80_000 && solid > 20_000 && ball > 3_000)
}

@Test func partitionedTerrainCommandsMatchSinglePassOutput() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    func path(_ name: String) -> String { folder.appendingPathComponent(name).path }
    func same(_ a: String, _ b: String) throws -> Bool {
        try Data(contentsOf:URL(fileURLWithPath:path(a))) == Data(contentsOf:URL(fileURLWithPath:path(b)))
    }
    let crater = examples.appendingPathComponent("Crater.terrain").path
    let columns = ["--cell-cm","2","--dig","3,2,100","--dig","1,1,37"], bricks = ["--sdf","--cell-cm","50"]
    _ = try Engine.run(["bake",crater]+columns+["--out",path("crater.svo")])
    _ = try Engine.run(["bake",crater,"--partitioned"]+columns+["--out",path("crater-split.svo")])
    #expect(try same("crater.svo","crater-split.svo"))
    _ = try Engine.run(["recipe",crater,"--partitioned"]+columns+["--out",path("crater.svoproject")])
    #expect(try Project.read(Data(contentsOf:URL(fileURLWithPath:path("crater.svoproject")))).partitioned == true)
    _ = try Engine.run(["bake",path("crater.svoproject"),"--out",path("crater-replay.svo")])
    #expect(try same("crater.svo","crater-replay.svo"))
    _ = try Engine.run(["bake",hollow.path]+bricks+["--out",path("hollow.svo")])
    _ = try Engine.run(["bake",hollow.path,"--partitioned"]+bricks+["--out",path("hollow-split.svo")])
    #expect(try same("hollow.svo","hollow-split.svo"))
    _ = try Engine.run(["recipe",hollow.path,"--partitioned"]+bricks+["--out",path("hollow.svoproject")])
    _ = try Engine.run(["stream",path("hollow.svoproject"),"--out",path("hollow-stream.svo")])
    _ = try Engine.run(["flatten",path("hollow-stream.svo"),"--out",path("hollow-flat.svo")])
    #expect(try same("hollow.svo","hollow-flat.svo"))
    func report(_ arguments: [String]) throws -> [String:Any] {
        try #require(JSONSerialization.jsonObject(with:Data(Engine.run(["compare"]+arguments+["--json"]).utf8)) as? [String:Any])
    }
    for input in [[crater]+columns,[hollow.path]+bricks] {
        let plain = try report(input), parts = try report(input+["--partitioned"])
        #expect(try #require(parts["partitions"] as? Int) > 1 && plain["partitions"] == nil)
        #expect(try #require(parts["largest_partition_cells"] as? Int) <= 32768)
        for key in ["occupied_cells","bedrock_cells","soil_cells","sediment_cells","removed_cells","ground_cells","layer_cells",
                    "extra_cells","missing_cells","tree_depth"] {
            #expect(parts[key] as? Int == plain[key] as? Int)
        }
    }
    #expect(throws:StudioError.self) { try Engine.run(["bake",path("crater.svo"),"--partitioned","--out",path("copy.svo")]) }
    #expect(throws:StudioError.self) { try Engine.run(["bake",crater,"--partitioned","--gpu","--out",path("gpu.svo")]) }
    #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).allSatisfy { !$0.hasPrefix(".") && $0 != "copy.svo" && $0 != "gpu.svo" })
}

@Test func distanceBrickCutsPreserveSurvivingMaterialsAndWorldCoordinates() throws {
    var project = try Engine.importing(hollow,into:Project(),distanceBricks:true)
    let sphere = VolumeEdit(operation:.cut,center:SIMD3(40,15,24),radius:2.25)
    let box = VolumeEdit(operation:.cutBox,center:SIMD3(47,18,30),radius:1.5)
    let tunnel = VolumeEdit(operation:.cutCapsule,center:SIMD3(32,12,28),radius:1.2,end:SIMD3(48,12,28))
    let original = try project.encoded()
    for cm in [100.0,50.0] {
        project["cell"] = cm
        project.edits = nil
        let base = try Engine.baked(project)
        project.edits = [sphere,box,tunnel,sphere]
        let carved = try Engine.baked(project)
        #expect(carved.origin == base.origin && carved.cell == base.cell)
        #expect(carved.terrainMetadata["manifest_sha256"] as? String == project.terrainManifestHash)
        #expect(carved.terrainMetadata["cut_count"] as? Int == 4)
        let half = Double(base.cell)/2
        var removed = 0, wrong = 0
        base.visitLeaves { key,index in
            let p = Grid.position(key)
            let world = centre(base,p.x,p.y,p.z)
            // Distance from a world-space point, box or horizontal segment
            // to the voxel's closed AABB, independent of the edit mask.
            func gap(_ offset: Double) -> Double { max(0,abs(offset)-half) }
            let a = world-sphere.center, b = world-box.center
            let ball = gap(a.x)*gap(a.x) + gap(a.y)*gap(a.y) + gap(a.z)*gap(a.z) <= 2.25*2.25
            let cube = max(abs(b.x),abs(b.y),abs(b.z)) <= 1.5+half
            let dx = gap(world.x-min(48,max(32,world.x)))
            let dy = gap(world.y-12), dz = gap(world.z-28)
            let corridor = dx*dx+dy*dy+dz*dz <= 1.2*1.2
            if ball || cube || corridor {
                removed += 1
                if carved.attribute(key) != nil { wrong += 1 }
            } else if let dst = carved.attribute(key) {
                let src = base.attributeStart+8*index
                if !base.bytes[src..<(src+4)].elementsEqual(carved.bytes[dst..<(dst+4)]) { wrong += 1 }
            } else { wrong += 1 }
        }
        #expect(wrong == 0 && removed > 0 && removed == base.leaves-carved.leaves)
        #expect(carved.terrainMetadata["removed_cells"] as? Int == removed)
        #expect(try PartitionedBake.data(project).0 == carved.bytes)
        #expect(try Project.read(project.encoded()) == project)
    }
    project.edits = nil
    project["cell"] = 100
    #expect(try project.encoded() == original)
}

@Test func distanceBrickCutsPreviewReplacementAndNewWallNormals() throws {
    var project = try ballProject()
    let cut = VolumeEdit(operation:.cutBox,center:SIMD3(27,27,27),radius:1)
    let plan = try VolumeCutPlan(project:project)
    let preview = try plan.preview(cut)
    #expect(preview.removed == 27 && preview.highlighted == 9 && preview.canApply)
    #expect(preview.rgba.count == plan.width*plan.width*4)
    let middle = 4*(27*plan.width+27)
    #expect(Array(preview.rgba[middle..<(middle+4)]) == [255,109,65,255])
    let tunnel = VolumeEdit(operation:.cutCapsule,center:SIMD3(27,27,27),radius:1,end:SIMD3(27,45,27))
    let start = try plan.preview(tunnel)
    let end = try plan.preview(tunnel,throughEnd:true)
    #expect(start.removed == end.removed && start.highlighted > 0 && end.highlighted == 0)
    project.edits = [cut]
    let tree = try Engine.baked(project)
    #expect(tree.terrainMetadata["removed_cells"] as? Int == preview.removed)
    let wall = try #require(tree.attribute(Grid.morton(25,27,27)))
    #expect(Array(tree.bytes[wall..<(wall+3)]) == rgb(1))
    #expect(Array(tree.bytes[(wall+4)..<(wall+6)]) == [255,128])
    let same = try VolumeCutPlan(project:project).preview(cut)
    #expect(!same.canApply && same.removed == 0)
    let replace = try VolumeCutPlan(project:project,replacing:0)
    #expect(replace.initial == cut)
    #expect(try replace.preview(cut).rgba == preview.rgba)
    let empty = VolumeEdit(operation:.cutBox,center:.zero,radius:200)
    #expect(try plan.preview(empty).emptiesScene)
    project.edits = [empty]
    #expect(throws:StudioError.self) { try Engine.baked(project) }
}

@Test func distanceBrickCutsRejectInvalidArchivesAndCommands() throws {
    let base = try Engine.importing(hollow,into:Project(),distanceBricks:true)
    let cut = VolumeEdit(operation:.cut,center:.zero,radius:2)
    for edits in [[VolumeEdit(operation:.paintBox,center:.zero,radius:1)],
                  [VolumeEdit(operation:.cutCapsule,center:.zero,radius:1)],
                  [VolumeEdit(operation:.cut,center:.zero,radius:0)],
                  Array(repeating:cut,count:129)] {
        var bad = base
        bad.edits = edits
        #expect(throws:StudioError.self) { try Project.read(JSONEncoder().encode(bad)) }
        #expect(throws:StudioError.self) { try bad.encoded() }
        #expect(throws:StudioError.self) { try Engine.baked(bad) }
    }
    for operation in ["add,1,2,3,2","paint,1,2,3,1","cut,0,0,0,-1","cut-box,nan,0,1,2"] {
        #expect(throws:StudioError.self) { _ = try Engine.run(["compare",hollow.path,"--sdf","--edit",operation]) }
    }
    #expect(throws:StudioError.self) {
        _ = try Engine.run(["compare",examples.appendingPathComponent("Crater.terrain").path,"--edit","cut,0,0,0,1"])
    }
}

@Test func distanceBrickCutsTravelThroughRecipeAndStream() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    func path(_ name: String) -> String { folder.appendingPathComponent(name).path }
    let edits = ["--edit","cut,40,14,24,2","--edit","cut-box,49,18,30,2",
                 "--edit","cut-capsule,33,13,29,49,18,31,1.2"]
    _ = try Engine.run(["recipe",hollow.path,"--sdf","--out",path("cut.svoproject")]+edits)
    _ = try Engine.run(["bake",hollow.path,"--sdf","--out",path("cut.svo")]+edits)
    _ = try Engine.run(["stream",path("cut.svoproject"),"--partitioned","--out",path("stream.svo")])
    _ = try Engine.run(["flatten",path("stream.svo"),"--out",path("flat.svo")])
    let direct = try Data(contentsOf:URL(fileURLWithPath:path("cut.svo")))
    #expect(try Data(contentsOf:URL(fileURLWithPath:path("flat.svo"))) == direct)
    let report = try Engine.run(["compare",path("cut.svoproject"),"--partitioned","--json"])
    let metrics = try #require(JSONSerialization.jsonObject(with:Data(report.utf8)) as? [String:Any])
    #expect(metrics["removed_cells"] as? Int == 295)
    #expect(metrics["missing_cells"] as? Int == 0 && metrics["extra_cells"] as? Int == 0)
    #expect(metrics["removed_cubic_metres"] as? Double == 295)
    let project = try Project.read(Data(contentsOf:URL(fileURLWithPath:path("cut.svoproject"))))
    #expect(project.isVolume && project.solid != true && project.edits?.count == 3)
    #expect(try Engine.preview(project,mode:4,time:0).octree == direct)
}


@Test func distanceBricksBelowZeroAreExplicitAndMatchBothReferences() throws {
    // Hollow is an exporter-authored fixture and already includes [1,-1,1].
    // Keep the old crop as the default; opting in extends the base ground too.
    let reference = try BundleField(hollow)
    var project = try Engine.importing(hollow,into:Project(),distanceBricks:true)
    for cm in [100.0,50.0] {
        project["cell"] = cm
        let legacy = try VolumeField(project).encode()
        #expect(try legacy == VolumeField(project,belowZero:false).encode())
        let field = try VolumeField(project,belowZero:true)
        let bytes = try field.encode()
        let tree = try Octree(data:bytes)
        #expect(field.minimumY == -8 && tree.origin == V3(-1,-17,-1))
        #expect(bytes != legacy)
        #expect(try field.encode() == bytes)
        var partitioned = Data()
        _ = try field.partitioned(spools:nil,leafLimit:nil,dry:false) { partitioned.append($0) }
        #expect(partitioned == bytes)
        var extra = 0, missing = 0, expectedCount = 0, below = 0
        for z in 0..<field.voxels.z { for y in 0..<field.voxels.y { for x in 0..<field.voxels.x {
            let world = centre(tree,x,y,z)
            let expected = reference.value(world,minimumY:-8) <= 0
            let actual = tree.attribute(Grid.morton(x,y,z)) != nil
            if expected { expectedCount += 1 }
            if actual && world.y < 0 { below += 1 }
            if actual && !expected { extra += 1 }
            if expected && !actual { missing += 1 }
        } } }
        #expect(extra == 0 && missing == 0 && expectedCount == tree.leaves && below > 0)
        let comparison = try field.comparison()
        #expect(comparison["extra_cells"] as? Int == 0)
        #expect(comparison["missing_cells"] as? Int == 0)
    }
}

@Test func belowZeroCLIKeepsDefaultBytesAndRefusesRecipePersistence() throws {
    let work = try scratch()
    defer { try? FileManager.default.removeItem(at:work) }
    let flags = [hollow.path,"--sdf","--sdf-below-zero","--cell-cm","100"]
    let out = work.appendingPathComponent("extended.svo")
    _ = try Engine.run(["bake"]+flags+["--out",out.path])
    let bytes = try Data(contentsOf:out)
    let mapped = work.appendingPathComponent("mapped.svo")
    _ = try Engine.run(["bake"]+flags+["--partitioned","--out",mapped.path])
    #expect(try Data(contentsOf:mapped) == bytes)
    _ = try Engine.run(["stream"]+flags+["--out",mapped.path])
    #expect(try StreamedOctree(data:Data(contentsOf:mapped)).flattened == bytes)
    #expect(throws:StudioError.self) {
        try Engine.run(["recipe"]+flags+["--out",work.appendingPathComponent("new.svoproject").path])
    }
    let p = try Engine.importing(hollow,into:Project(),distanceBricks:true)
    let hash = SHA256.hash(data:try VolumeField(p).encode()).map { String(format:"%02x",$0) }.joined()
    #expect(hash == "b95228e58e31dd60ca0ce00d4b8e035bd4052ead4f5801a9958657fa5dc1a606")
}
