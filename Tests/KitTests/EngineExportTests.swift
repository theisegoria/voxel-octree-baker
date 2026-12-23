import CryptoKit
import Foundation
import Testing
import simd
@testable import StudioKit

@Suite struct EngineExportTests {
    typealias Export = EngineExports
    typealias D = SIMD3<Double>

    struct Seed {
        var value: UInt64 = 0x5eed452
        mutating func unit() -> Double {
            value = value &* 6364136223846793005 &+ 1442695040888963407
            return Double(value >> 11) / 9007199254740992.0
        }
    }

    func cube(_ cm: Double = 5) -> Project {
        var p = StudioBench.editCube()
        p["cell"] = cm
        return p
    }

    func checkFile(_ file: Data, _ repeatFile: Data) throws {
        #expect(SHA256.hash(data:file) == SHA256.hash(data:repeatFile))
        try Export.validate(file)
        var bad = file
        bad[48] = 1
        var crc = Data()
        Export.append(EditLog.checksum(bad.prefix(60)),to:&crc)
        bad.replaceSubrange(60..<64,with:crc)
        #expect(throws:StudioError.self) { try Export.validate(bad) }
        var changed = file
        changed[changed.count-1] ^= 1
        #expect(throws:StudioError.self) { try Export.validate(changed) }
        #expect(throws:StudioError.self) { try Export.validate(file.dropLast()) }
        #expect(throws:StudioError.self) { try Export.validate(file+Data([0])) }
    }

    /// Independent double-precision Möller-Trumbore intersection.
    func hit(_ o: D, _ d: D, _ triangles: [Triangle]) -> Double {
        var best = Double.infinity
        for t in triangles {
            let a = D(t.a), u = D(t.b)-a, v = D(t.c)-a
            let p = simd_cross(d,v), det = simd_dot(u,p)
            if abs(det) < 1e-14 { continue }
            let w = o-a, s = simd_dot(w,p)/det
            if s < 0 || s > 1 { continue }
            let q = simd_cross(w,u), b = simd_dot(d,q)/det
            if b < 0 || b+s > 1 { continue }
            let distance = simd_dot(v,q)/det
            if distance >= 0 { best = min(best,distance) }
        }
        return best
    }

    func intersection(_ box: Export.Box, source: Export.Source, eye: D, direction: D) -> (Double,Double)? {
        let a = (source.origin+D(box.low)*source.cell-eye)/direction
        let b = (source.origin+D(box.high)*source.cell-eye)/direction
        let near = simd_reduce_max(simd_min(a,b)), far = simd_reduce_min(simd_max(a,b))
        return far >= max(near,0) ? (near,far) : nil
    }

    @Test func occludersStayInsideTheSource() throws {
        var aqueduct = Project()
        aqueduct.solid = true
        for project in [cube(),aqueduct] {
            let bytes = try Engine.streamed(project).bytes
            let source = try Export.Source(bytes,reference:project)
            let triangles = try Triangle.scene(project)
            let boxes = try Export.occluders(source)
            try #require(!boxes.isEmpty)
            let repeatBoxes = try Export.occluders(source)
            try checkFile(Export.encodeBoxes(source,boxes),Export.encodeBoxes(source,repeatBoxes))
            let gltf = try Export.gltf(source,boxes), second = try Export.gltf(source,repeatBoxes)
            #expect(SHA256.hash(data:gltf) == SHA256.hash(data:second))
            #expect(try GLTF.read(gltf).count == 12*boxes.count)
            var random = Seed(), blocked = 0, falseHits = 0
            let width = Double(source.side)*source.cell
            for _ in 0..<10_000 {
                let target = source.origin+D(random.unit(),random.unit(),random.unit())*width
                let eye = source.origin+D(random.unit(),random.unit(),-1)*width
                let d = simd_normalize(target-eye)
                var last = Double.infinity
                for box in boxes {
                    if let (_,far) = intersection(box,source:source,eye:eye,direction:d) { last = min(last,far) }
                }
                if last.isFinite {
                    blocked += 1
                    if hit(eye,d,triangles) > last { falseHits += 1 }
                }
            }
            print("Occlusion triangles \(triangles.count), boxes \(boxes.count), coverage \(boxes.reduce(0) { $0+$1.volume })/\(source.tree.leaves), blocked \(blocked), false \(falseHits)")
            #expect(blocked > 0 && falseHits == 0)
            #expect(try Export.occluders(source,cap:1).count == 1)
        }
    }

    @Test func rejectSurfacesUnidentifiedSnapshotsAndSourceMismatch() throws {
        let project = cube()
        #expect(throws:StudioError.self) { try Export.Source(Engine.streamed(Project()).bytes) }
        #expect(throws:StudioError.self) { try Export.Source(Engine.baked(project).bytes) }
        #expect(throws:StudioError.self) { try Export.Source(Engine.streamed(project).bytes,reference:Project()) }
    }

    @Test func densitySignsAndDistancesAtCellCentres() throws {
        let scene = try Engine.streamed(cube())
        let source = try Export.Source(scene.bytes)
        let occupancy = try Export.density(source,factor:4,occupancy:true)
        try checkFile(occupancy,Export.density(source,factor:4,occupancy:true))
        for i in 0..<512 {
            let p = Export.position(i,8)
            let occupied = occupancy[64+i/8] & (1 << (i%8)) != 0
            #expect(occupied == (max(p.x,p.y,p.z) <= 5))
        }
        #expect(throws:StudioError.self) { try Export.density(source,factor:3,occupancy:false) }
        let file = try Export.density(source,factor:1,occupancy:false)
        try checkFile(file,Export.density(source,factor:1,occupancy:false))
        var worst = 0.0
        for index in 0..<(32*32*32) {
            let p = D(Export.position(index,32))+D(repeating:0.5)
            let q = simd_abs(p-D(repeating:10.5))-D(repeating:10.5)
            let signed = simd_length(simd_max(q,.zero))+min(0,simd_reduce_max(q))
            let stored = Double(Float(bitPattern:Export.word(file,64+index*4)))
            worst = max(worst,abs(stored-signed*source.cell))
        }
        #expect(worst < 1e-6)
    }

    @Test func distancesMatchAnExhaustiveSearchAcrossCellBoundaries() throws {
        // The first solid fills the root. The second has a cavity and an
        // isolated addition. Include face, edge and corner ties at coarse factors.
        var hollow = cube(20)
        hollow.edits = try ["cut,0.4,0.4,0.4,0.18","add,1.4,1.4,1.4,0.04"].map(VolumeEdit.parse)
        for project in [cube(14.5),hollow] {
            let source = try Export.Source(Engine.streamed(project).bytes)
            let side = source.side
            try #require(side == 8)
            var filled = Set<Int>()
            source.tree.visitLeaves { key,_ in filled.insert(Export.linear(Grid.position(key),side)) }
            if project.edits == nil { #expect(filled.count == side*side*side) }
            let cells = (0..<(side*side*side)).map { (D(Export.position($0,side)),filled.contains($0)) }
            for factor in [1,2,4,8] {
                let data = try Export.density(source,factor:factor,occupancy:false)
                let n = side/factor
                var errors = 0
                for i in 0..<(n*n*n) {
                    let p = (D(Export.position(i,n))+D(repeating:0.5))*Double(factor)
                    let inside = filled.contains(Export.linear(SIMD3(Int(p.x),Int(p.y),Int(p.z)),side))
                    var distance = inside ? min(simd_reduce_min(p),Double(side)-simd_reduce_max(p)) : Double.infinity
                    for (low,occupied) in cells where occupied != inside {
                        let nearest = simd_clamp(p,low,low+D(repeating:1))
                        distance = min(distance,simd_distance(p,nearest))
                    }
                    let exact = Float((inside ? -distance : distance)*source.cell)
                    if Export.word(data,64+4*i) != exact.bitPattern { errors += 1 }
                }
                #expect(errors == 0)
            }
        }
    }

    @Test func coarseExportsMatchLeafReductionThroughEveryLevel() throws {
        var p = cube(10)
        p.edits = [try VolumeEdit.parse("cut,0.5,0.5,0.5,0.23")]
        let source = try Export.Source(Engine.streamed(p).bytes)
        for level in 0...source.tree.depth {
            let n = 1 << level, factor = source.side/n
            var expected = Set<Int>()
            source.tree.visitLeaves { key,_ in
                expected.insert(Export.linear(Grid.position(key) / SIMD3(repeating:factor),n))
            }
            let bits = try Export.density(source,factor:factor,occupancy:true)
            var payload = Data(count:(n*n*n+7)/8)
            for id in expected { payload[id/8] |= 1 << (id%8) }
            #expect(bits.dropFirst(64) == payload)
            let regular = try Export.farfield(source,level:level,merged:false)
            let merged = try Export.farfield(source,level:level,merged:true)
            let boxes = expected.sorted().map { id -> Export.Box in
                let low = Export.position(id,n) &* factor
                return Export.Box(low:low,high:low &+ SIMD3(repeating:factor))
            }
            #expect(regular.boxes == boxes)
            let joined = try Export.merge(expected,side:n,tile:n,cap:Int.max)
            #expect(merged.boxes == joined.map { Export.Box(low:$0.low &* factor,high:$0.high &* factor) })
        }
    }

    @Test func boxRecordsRequireAlignedNonemptyBoundsEvenWithValidChecksums() throws {
        let source = try Export.Source(Engine.streamed(cube(20)).bytes)
        func file(_ bounds: [UInt32]) throws -> Data {
            var payload = Data()
            for value in bounds { Export.append(value,to:&payload) }
            return try Export.envelope(source,magic:"SFAR",count:1,stride:24,factor:2,payload:payload)
        }
        let valid = try file([0,2,4,2,6,8])
        let box = Export.Box(low:.init(0,2,4),high:.init(2,6,8))
        #expect(try Export.encodeBoxes(source,[box],magic:"SFAR",factor:2) == valid)
        #expect(throws:StudioError.self) { try file([1,2,4,2,6,8]) }
        #expect(throws:StudioError.self) { try file([0,2,4,2,2,8]) }
        #expect(throws:StudioError.self) { try file([0,2,4,2,6,10]) }
        #expect(throws:StudioError.self) { try file([0,2,4,2,6]) }
        #expect(try Export.encodeBoxes(source,[]).count == 64)
    }

    @Test func triangleDensityMatchesTheClosedCubeNearItsSurface() throws {
        let project = cube(2)
        let source = try Export.Source(Engine.streamed(project).bytes,reference:project)
        let file = try Export.density(source,factor:1,occupancy:false)
        try checkFile(file,Export.density(source,factor:1,occupancy:false))
        // The twelve source triangles form [0,1]^3. The analytic formula is
        // independent of both the triangle projection and the column scan.
        func exact(_ p: D) -> Double {
            let delta = simd_abs(p-D(repeating:0.5))-D(repeating:0.5)
            return simd_length(simd_max(delta,.zero))+min(0,simd_reduce_max(delta))
        }
        func at(_ i: SIMD3<Int>) -> Double {
            let index = Export.linear(i,source.side)
            return Double(Float(bitPattern:Export.word(file,64+4*index)))
        }
        var wrongSign = 0, worst = 0.0, random = Seed()
        for i in 0..<(source.side*source.side*source.side) {
            let key = Export.position(i,source.side)
            let distance = exact(source.origin+(D(key)+D(repeating:0.5))*source.cell)
            if abs(distance) > source.cell && (at(key) < 0) != (distance < 0) { wrongSign += 1 }
        }
        for i in 0..<100_000 {
            var p = D(random.unit(),random.unit(),random.unit())
            let offset = 2*source.cell*random.unit()
            p[i%3] = i%2 == 0 ? offset : 1+offset-source.cell
            let q = (p-source.origin)/source.cell-D(repeating:0.5)
            let low = SIMD3<Int>(Int(q.x),Int(q.y),Int(q.z))
            let f = q-D(low)
            var interpolated = 0.0
            for j in 0..<8 {
                let bit = SIMD3<Int>(j&1,(j>>1)&1,j>>2)
                let weight = (0..<3).reduce(1.0) { $0*(bit[$1] == 0 ? 1-f[$1] : f[$1]) }
                interpolated += weight*at(low &+ bit)
            }
            worst = max(worst,abs(interpolated-exact(p)))
        }
        print("Triangle density 100000 points, worst \(worst) m, wrong signs \(wrongSign)")
        #expect(worst <= source.cell/2)
        #expect(wrongSign == 0)
    }
    private func subdividedCube(_ subdivisions: Int) -> [Triangle] {
        var faces = [Triangle]()
        for axis in 0..<3 { for side: Float in [0,1] {
            func position(_ x: Int, _ y: Int) -> V3 {
                var p = V3.zero
                p[axis] = side
                p[(axis+1)%3] = Float(x)/Float(subdivisions)
                p[(axis+2)%3] = Float(y)/Float(subdivisions)
                return p
            }
            for y in 0..<subdivisions { for x in 0..<subdivisions {
                let a = position(x,y), b = position(x+1,y), c = position(x+1,y+1), d = position(x,y+1)
                let colour = V3(repeating:0.75)
                faces.append(Triangle(a,b,c,colour))
                faces.append(Triangle(a,c,d,colour))
            } }
        } }
        return faces
    }

    @Test func farfieldBandsAgainstSubdividedTriangleSource() throws {
        let faces = subdividedCube(75)
        try #require(faces.count > 65_536)
        let grid = try Grid(faces,size:0.025,limit:1024)
        let source = try Export.Source(Octree.encode(grid),requireSolid:false)
        let plain = try Export.farfield(source,level:4,merged:false)
        let merged = try Export.farfield(source,level:4,merged:true)
        for option in [false,true] {
            func generate() throws -> Data {
                let result = try Export.farfield(source,level:4,merged:option)
                return try Export.encodeBoxes(source,result.boxes,magic:"SFAR",factor:result.factor)
            }
            try checkFile(generate(),generate())
        }
        #expect(plain.boxes.count < faces.count && merged.boxes.count < plain.boxes.count)
        #expect(plain.boxes.reduce(0) { $0+$1.volume } == merged.boxes.reduce(0) { $0+$1.volume })
        print("Source \(faces.count) triangles, coarse \(plain.boxes.count), merged \(merged.boxes.count)")
        var random = Seed()
        for distance: Double in [25,125,350] {
            var errors = [Double]()
            for _ in 0..<64 {
                let eye = D(random.unit()*4-1.5,random.unit()*4-1.5,-distance)
                let target = D(0.1+random.unit()*0.8,0.1+random.unit()*0.8,0)
                let direction = simd_normalize(target-eye)
                let exact = hit(eye,direction,faces)
                func first(_ boxes: [Export.Box]) -> Double {
                    boxes.compactMap { intersection($0,source:source,eye:eye,direction:direction)?.0 }.min() ?? .infinity
                }
                let proxy = first(merged.boxes)
                try #require(exact.isFinite && proxy.isFinite)
                #expect(first(plain.boxes) == proxy)
                errors.append(abs(proxy-exact))
            }
            print("Distance \(distance) m, shared \(errors.count), mean \(errors.reduce(0,+)/Double(errors.count)) m, max \(errors.max()!) m")
        }
    }

    @Test func mappedExportRejectsOversizedHeadersAndDamagedStreams() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".svo")
        defer { try? FileManager.default.removeItem(at:url) }
        let stream = try Engine.streamed(cube(20))
        try stream.bytes.write(to:url)
        let mapped = try Export.Source(contentsOf:url)
        #expect(mapped.tree.bytes == stream.flattened)

        var corrupt = stream.bytes
        corrupt[corrupt.endIndex-1] ^= 1
        try corrupt.write(to:url,options:.atomic)
        #expect(throws:StudioError.self) { try Export.Source(contentsOf:url) }
        #expect(throws:StudioError.self) { try Export.Source(contentsOf:url,requireSolid:false) }

        var header = Data(stream.flattened.prefix(128))
        var count = Data()
        Export.append(UInt32(Export.cellLimit+1),to:&count)
        header.replaceSubrange(20..<24,with:count)
        try header.write(to:url,options:.atomic)
        do {
            _ = try Export.Source(contentsOf:url,requireSolid:false)
            Issue.record("Oversized input accepted")
        } catch let error as StudioError {
            #expect(error.message == "Engine exports support eight million occupied cells. Use a coarser bake.")
        }
    }

    @Test func exportPlansCheckLimitsWithoutBuildingLargeOutputs() throws {
        // Reach depth ten with a few tiny triangles in opposite corners.
        let a = Triangle(.zero,V3(0.001,0,0),V3(0,0.001,0),V3(repeating:1))
        let b = Triangle(V3(1,1,1),V3(0.999,1,1),V3(1,0.999,1),V3(repeating:1))
        let grid = try Grid(Array(repeating:a,count:15)+[b],size:0.001,limit:1024)
        let tree = try Octree(data:Octree.encode(grid))
        try #require(tree.depth == 10)
        let fine = try DensityPlan(tree:tree,factor:1,occupancy:false,useMesh:false)
        #expect(fine.side == 1024 && fine.bytes == 4_294_967_360 && !fine.fitsSampleLimit)
        #expect(fine.fitsTriangleLimit) // Voxel distances never evaluate triangles.
        let bits = try DensityPlan(tree:tree,factor:2,occupancy:true,useMesh:false)
        #expect(bits.side == 512 && bits.fitsSampleLimit && bits.bytes == 16_777_280)
        let exact = try DensityPlan(tree:tree,factor:4,occupancy:false,useMesh:true)
        #expect(exact.fitsSampleLimit && !exact.fitsTriangleLimit)
        #expect(try DensityPlan(tree:tree,factor:8,occupancy:false,useMesh:true).fitsTriangleLimit)
        #expect(throws:StudioError.self) { try DensityPlan(tree:tree,factor:0,occupancy:true,useMesh:false) }
        #expect(throws:StudioError.self) { try FarFieldPlan(tree:tree,level:-1) }
        #expect(throws:StudioError.self) { try FarFieldPlan(tree:tree,level:11) }
        let source = try Export.Source(tree:tree,verifiedReference:nil)
        #expect(throws:StudioError.self) { try Export.density(source,factor:1,occupancy:false) }
        for level in [0,4,5,6,9,10] {
            let plan = try FarFieldPlan(tree:tree,level:level)
            let output = try Export.farfield(source,level:level,merged:false)
            #expect(plan.boxes == output.boxes.count && plan.bytes == 64+output.boxes.count*24)
            if level == 10 {
                // Sparse boxes fit, but even one bit per cell exceeds the dense limit.
                #expect(throws:StudioError.self) { try Export.density(source,factor:output.factor,occupancy:true) }
                continue
            }
            let packed = try Export.density(source,factor:output.factor,occupancy:true)
            for box in output.boxes {
                let id = Export.linear(box.low / SIMD3(repeating:output.factor),1 << level)
                #expect(packed[64+id/8] & (1 << (id%8)) != 0)
            }
        }
    }

    @Test func exportSheetKnowsWhenSeveralShellsRequireVoxelDistances() throws {
        var project = Project()
        project.solid = true
        for split in [false,true] {
            project.partitioned = split
            let snapshot = try #require(Engine.preview(project,mode:4,time:0).engineSnapshot)
            #expect(snapshot.canUseMesh && snapshot.multipleShells)
        }
    }

    @Test func cancelledEngineExportsLeaveNoFiles() async throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:work,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:work) }
        let snapshot = try #require(Engine.preview(cube(20),mode:4,time:0).engineSnapshot)
        for output in [EngineOutput.occluders(cap:10),.density(factor:1,occupancy:false),.farfield(level:2,merged:false)] {
            let url = work.appendingPathComponent("data."+output.fileExtension)
            let result = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try snapshot.export(output,to:url)
            }
            await #expect(throws:CancellationError.self) { try await result.value }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath:work.path).isEmpty)
    }

    @Test func inspectorUsesTheValidatedBakeAndMatchesTheCLI() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:work,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:work) }
        let project = cube()
        let mesh = work.appendingPathComponent("source.svoproject")
        let input = work.appendingPathComponent("scene.svo")
        try project.encoded().write(to:mesh)
        let stream = try Engine.streamed(project)
        try stream.bytes.write(to:input)
        func snapshot(_ p: Project) throws -> EngineExportSnapshot {
            try #require(Engine.preview(p,mode:4,time:0).engineSnapshot)
        }
        let authored = try snapshot(project)
        let imported = try snapshot(Engine.importing(stream.bytes,named:"scene.svo",into:Project()))
        let plain = try snapshot(Engine.importing(stream.flattened,named:"scene.svo",into:Project()))
        #expect(authored.canUseMesh && authored.matches(project) && !authored.matches(cube(2)))
        #expect(authored.fitsCellLimit && !authored.multipleShells)
        #expect(imported.solid && !imported.canUseMesh && !plain.solid)
        let cases: [(EngineOutput,String,[String])] = [
            (.occluders(cap:64),"occluders",["--cap","64","--source",mesh.path]),
            (.density(factor:2,occupancy:false),"density",["--factor","2","--source",mesh.path]),
            (.density(factor:4,occupancy:true),"density",["--factor","4","--occupancy"]),
            (.density(factor:4,occupancy:false),"density",[]),
            (.farfield(level:3,merged:false),"farfield",["--level","3"]),
            (.farfield(level:3,merged:true),"farfield",["--level","3","--merge"])
        ]
        for (output,command,options) in cases {
            let useMesh = options.contains("--source")
            let file = work.appendingPathComponent(UUID().uuidString+"."+output.fileExtension)
            let reference = work.appendingPathComponent(UUID().uuidString+"."+output.fileExtension)
            let source = useMesh ? authored : (command == "farfield" ? plain : imported)
            try source.export(output,to:file,useMesh:useMesh)
            _ = try Engine.run([command,input.path,"--out",reference.path]+options)
            let data = try Data(contentsOf:reference)
            try checkFile(Data(contentsOf:file),data)
            switch output {
            case let .density(factor,bits):
                let plan = try source.densityPlan(factor:factor,occupancy:bits,useMesh:useMesh)
                #expect(plan.bytes == data.count && plan.samples == Int(Export.word(data,8)))
                #expect(plan.sampleMetres == Double(Float(bitPattern:Export.word(data,28)))*Double(factor))
            case .farfield(let level,false):
                #expect(try source.farFieldPlan(level:level).bytes == data.count)
            default: break
            }
            if command == "occluders" {
                let left = try Data(contentsOf:file.deletingPathExtension().appendingPathExtension("gltf"))
                let right = try Data(contentsOf:reference.deletingPathExtension().appendingPathExtension("gltf"))
                #expect(left == right)
            }
            #expect(throws:(any Error).self) { try source.export(output,to:file,useMesh:useMesh) }
            #expect(try Data(contentsOf:file) == data)
        }
        let rejected = work.appendingPathComponent("refused.svoocc")
        var cut = project
        cut.edits = [try VolumeEdit.parse("cut,0.5,0.5,0.5,0.2")]
        for p in [plain,imported,try snapshot(cut),try snapshot(Project())] {
            #expect(throws:StudioError.self) { try p.export(.occluders(cap:256),to:rejected,useMesh:true) }
        }
        #expect(throws:StudioError.self) { try plain.export(.occluders(cap:256),to:rejected) }
        #expect(!FileManager.default.fileExists(atPath:rejected.path))
    }

    @Test func engineSidecarCommandsAreRepeatableAndProtectExistingFiles() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:work,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:work) }
        let project = cube()
        let mesh = work.appendingPathComponent("source.svoproject")
        let input = work.appendingPathComponent("scene.svo")
        try project.encoded().write(to:mesh)
        let bytes = try Engine.streamed(project).bytes
        try bytes.write(to:input)
        for (command,ext,options) in [("occluders","svoocc",["--source",mesh.path]),
                                      ("farfield","svofar",["--level","3","--merge"]),
                                      ("density","svodensity",["--factor","4"]),
                                      ("density","svodensity",["--factor","2","--occupancy"])] {
            var runs = [Data]()
            for _ in 0..<2 {
                let url = work.appendingPathComponent(UUID().uuidString+"."+ext)
                let args = [command,input.path,"--out",url.path,"--json"]+options
                let reply = try Engine.run(args)
                #expect(try JSONSerialization.jsonObject(with:Data(reply.utf8)) is [String:Any])
                let data = try Data(contentsOf:url)
                #expect(throws:(any Error).self) { try Engine.run(args) }
                #expect(try Data(contentsOf:url) == data)
                runs.append(data)
            }
            try checkFile(runs[0],runs[1])
        }
        #expect(try Data(contentsOf:input) == bytes)
    }
}
