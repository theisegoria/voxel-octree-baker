import CompanionFormat
import CryptoKit
import Foundation
import Testing
@testable import StudioKit

@Suite struct ScanImportTests {
    /// Each pair shares the diagonal of a 6-cell square. The two faces
    /// must be able to carry unrelated colours without splitting vertices.
    private func swatches(_ pairs: Int) -> ScanMesh {
        var mesh = ScanMesh()
        for i in 0..<pairs {
            let x = Float(i % 16) / 2, y = Float(i / 16) / 2, edge: Float = 6 / 16
            let j = UInt32(mesh.positions.count)
            mesh.positions += [[x,y,0], [x+edge,y,0], [x,y+edge,0], [x+edge,y+edge,0]]
            mesh.indices += [j,j+1,j+2, j+1,j+3,j+2]
            mesh.classes += [UInt8(2*i % 8), UInt8((2*i+1) % 8)]
        }
        return mesh
    }

    @Test func scanRGB8SurvivesOneColourPaletteAndDetachedProjectRebake() throws {
        let mesh = swatches(256)
        var colours = [SIMD3<UInt8>]()
        for code in UInt8.min...UInt8.max {
            colours.append(SIMD3(repeating:code))
            colours.append([code, 255-code, code ^ 0x5a])
        }
        #expect(Set(colours).count == 512)
        let scan = try VoxelScan.prepare(mesh,colours:colours,options:.init(paletteLimit:1))
        #expect(scan.palette.count == 1 && scan.studio.paletteSize == 1)
        #expect(scan.faceColours == colours)
        #expect(scan.classes == Data(mesh.classes))
        #expect(scan.mesh.indices == mesh.indices && scan.mesh.positions.count == 1024)

        // Verify the stored bytes directly, independently of the Mac decoder.
        let json = try #require(try JSONSerialization.jsonObject(with:scan.gltf) as? [String:Any])
        let meshes = try #require(json["meshes"] as? [[String:Any]])
        let extras = try #require(meshes.first?["extras"] as? [String:Any])
        let tag = try #require(extras["voxelScanFaceColours"] as? [String:Int])
        #expect(tag["version"] == 1 && tag["count"] == colours.count)
        let views = try #require(json["bufferViews"] as? [[String:Int]])
        let index = try #require(tag["bufferView"])
        try #require(views.indices.contains(index))
        let start = try #require(views[index]["byteOffset"])
        let length = try #require(views[index]["byteLength"])
        #expect(views[index]["buffer"] == 0 && length == 3 * colours.count)
        let buffers = try #require(json["buffers"] as? [[String:Any]])
        let uri = try #require(buffers.first?["uri"] as? String)
        let payload = try #require(uri.split(separator:",").last)
        let bytes = try #require(Data(base64Encoded:String(payload)))
        try #require(start >= 0 && length >= 0 && start <= bytes.count - length)
        let packed = Data(colours.flatMap { [$0.x,$0.y,$0.z] })
        #expect(bytes.subdata(in:start..<(start+length)) == packed)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let bundle = root.appendingPathComponent("Tiles.voxelscan")
        let out = root.appendingPathComponent("Tiles.svoproject")
        try VoxelScan.write(scan,app:.init(name:"Voxel Scan",version:"1.0",build:"1"),
                            device:.init(model:"Test",systemVersion:"27.0",capabilities:["mesh"]),to:bundle)
        #expect(try VoxelScan.read(bundle).classes == Data(mesh.classes))
        _ = try Engine.run(["import-scan",bundle.path,"--cell-cm","6.25","--partitioned","--out",out.path])
        try FileManager.default.removeItem(at:bundle)
        var reopened = try Project.read(Data(contentsOf:out))
        #expect(reopened.input == scan.gltf && reopened.partitioned == true)
        let split = try Engine.baked(reopened)
        #expect(split.depth > 6 && split.chunks > 1)
        reopened.partitioned = nil
        let grid = try Engine.grid(reopened,preview:false)
        #expect(Octree.encode(grid) == split.bytes)
        for (i,c) in colours.enumerated() {
            let tile = i / 2, offset = i.isMultiple(of:2) ? 1 : 5
            let key = Grid.morton(8 * (tile % 16) + offset, 8 * (tile / 16) + offset, 0)
            let cell = try #require(grid.cells[key])
            #expect(cell.bytes == [c.x,c.y,c.z,184,128,128,0,0])
        }
    }

    @Test func scanRGB8FollowsPrimitiveOrderAndExactPaletteNeedsNoSideData() throws {
        let mesh = swatches(2)
        let colours: [SIMD3<UInt8>] = [[0,0,0],[255,255,255],[250,250,250],[2,2,2]]
        // The two dark faces come first in the clustered scene. Each group
        // must consume its own range of colours, including at shared edges.
        let grouped = try VoxelScan.prepare(mesh,colours:colours,options:.init(paletteLimit:2))
        #expect(grouped.classes == Data([0,3,1,2]))
        #expect(grouped.faceColours == [colours[0],colours[3],colours[1],colours[2]])
        let exact = try VoxelScan.prepare(mesh,colours:colours)
        #expect(exact.faceColours == nil && exact.palette.count == colours.count)
        #expect(!String(decoding:exact.gltf,as:UTF8.self).contains("voxelScanFaceColours"))
        for prepared in [grouped,exact] {
            let faces = try GLTF.read(prepared.gltf)
            try #require(faces.count == colours.count && prepared.mesh.classes.count == colours.count)
            for (i,face) in faces.enumerated() {
                let source = Int(prepared.mesh.classes[i])
                try #require(colours.indices.contains(source))
                let c = colours[source]
                let (a,b,d) = prepared.mesh.corners(i)
                #expect(face.a == a && face.b == b && face.c == d)
                let sample = face.material.surface(normal:[0,0,1])
                #expect(sample.bytes == [c.x,c.y,c.z,184,128,128,0,0])
            }
        }
    }

    @Test func scanGLTFExportsConventionalVertexColoursWithoutReplacingFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let colours: [SIMD3<UInt8>] = [[0,1,2],[255,254,253],[3,1,0],[5,127,249]]
        // Both the legacy palette-only scene and the enhanced scene must
        // travel through standard vertex colours with no companion metadata.
        for limit in [1,4] {
            let scan = try VoxelScan.prepare(swatches(2),colours:colours,options:.init(paletteLimit:limit))
            let bundle = root.appendingPathComponent("Scan\(limit).voxelscan")
            let out = root.appendingPathComponent("Export\(limit).gltf")
            try VoxelScan.write(scan,app:.init(name:"Voxel Scan",version:"1.0",build:"1"),
                                device:.init(model:"Test",systemVersion:"27.0",capabilities:["mesh"]),
                                notes:"Private scan note",to:bundle)
            let before = try VoxelScan.read(bundle)
            let inside = bundle.appendingPathComponent("Export.gltf")
            #expect(throws:StudioError.self) { try Engine.run(["scan-gltf",bundle.path,"--out",inside.path]) }
            #expect(!FileManager.default.fileExists(atPath:inside.path))
            let link = root.appendingPathComponent("Link\(limit)")
            try FileManager.default.createSymbolicLink(at:link,withDestinationURL:bundle)
            let indirect = link.appendingPathComponent("Export.gltf")
            #expect(throws:StudioError.self) { try Engine.run(["scan-gltf",bundle.path,"--out",indirect.path]) }
            #expect(!FileManager.default.fileExists(atPath:inside.path))
            let command = ["scan-gltf",bundle.path,"--out",out.path]
            _ = try Engine.run(command)
            let data = try Data(contentsOf:out)
            let json = String(decoding:data,as:UTF8.self)
            #expect(json.contains("COLOR_0") && !json.contains("voxelScanFaceColours"))
            #expect(!json.contains("Private scan note") && !json.contains("classes.u8"))
            let faces = try GLTF.read(data)
            try #require(faces.count == colours.count)
            for (i,face) in faces.enumerated() {
                let (a,b,c) = scan.mesh.corners(i)
                #expect(face.a == a && face.b == b && face.c == c)
                let rgb = colours[Int(scan.mesh.classes[i])]
                let sample = face.material.surface(normal:[0,0,1])
                #expect(sample.bytes == [rgb.x,rgb.y,rgb.z,184,128,128,0,0])
            }
            let sentinel = Data("Keep this export".utf8)
            try sentinel.write(to:out)
            #expect(throws:(any Error).self) { try Engine.run(command) }
            #expect(try Data(contentsOf:out) == sentinel)
            #expect(try VoxelScan.read(bundle) == before)
        }
    }

    @Test func malformedScanColourTablesFailBeforeBakingOrSharing() throws {
        typealias Object = [String:Any]
        let mesh = swatches(1)
        let colours: [SIMD3<UInt8>] = [[0,1,255],[229,99,14]]
        let scan = try VoxelScan.prepare(mesh,colours:colours,options:.init(paletteLimit:1))
        let original = try #require(try JSONSerialization.jsonObject(with:scan.gltf) as? Object)
        let views = try #require(original["bufferViews"] as? [Object])
        let meshes = try #require(original["meshes"] as? [Object])
        let buffers = try #require(original["buffers"] as? [Object])
        let tag: Object = ["version":1,"bufferView":2,"count":2]

        func changed(_ info: Any, view: Object = [:]) throws -> Data {
            var object = original, mv = meshes, bv = views
            mv[0]["extras"] = ["voxelScanFaceColours":info]
            bv[2].merge(view) { _, new in new }
            object["meshes"] = mv
            object["bufferViews"] = bv
            return try JSONSerialization.data(withJSONObject:object)
        }
        func reject(_ data: Data) {
            #expect(throws:CaptureError.self) { try PaletteGLTF.summary(of:data) }
            #expect(throws:(any Error).self) { try GLTF.read(data) }
        }
        for patch: Object in [["version":2],["bufferView":0],["bufferView":3],["bufferView":-1],
                              ["count":0],["count":1],["count":3],["count":Int.max],["count":"2"]] {
            try reject(changed(tag.merging(patch) { _, new in new }))
        }
        for patch: Object in [["byteLength":7],["byteLength":5],["byteOffset":0],["byteOffset":Int.max],
                              ["byteOffset":-1],["buffer":1],["byteStride":4]] {
            try reject(changed(tag,view:patch))
        }
        try reject(changed(NSNull()))
        try reject(changed([String:Any]()))
        var overlap = original, aliased = views
        aliased[1]["byteLength"] = 25
        overlap["bufferViews"] = aliased
        try reject(JSONSerialization.data(withJSONObject:overlap))
        #expect(throws:CaptureError.self) {
            try PaletteGLTF.write(mesh,palette:scan.palette,assignment:scan.assignment,faceColours:[colours[0]])
        }

        // A large phone-library entry reads only the JSON header and tail.
        // Account for the omitted encoded data without allocating an image.
        var shortened = original, inline = buffers
        let prefix = "data:application/octet-stream;base64,"
        let uri = try #require(inline[0]["uri"] as? String)
        let bytes = uri.utf8.count - prefix.utf8.count
        inline[0]["uri"] = prefix
        shortened["buffers"] = inline
        let header = try JSONSerialization.data(withJSONObject:shortened)
        #expect(try PaletteGLTF.inspect(header,omittedBase64Bytes:bytes).hasFaceColours)
        #expect(throws:CaptureError.self) { try PaletteGLTF.inspect(header,omittedBase64Bytes:bytes-4) }
        #expect(throws:CaptureError.self) { try PaletteGLTF.inspect(header,omittedBase64Bytes:Int.max) }
        reject(header)
    }

    @Test func unknownExtrasKeepLegacyPaletteAcrossMirroredNodes() throws {
        let rgb: [SIMD3<UInt8>] = [[127,1,98],[250,223,4]]
        let scan = try VoxelScan.prepare(swatches(1),colours:rgb,options:.init(paletteLimit:1))
        var scene = try #require(try JSONSerialization.jsonObject(with:scan.gltf) as? [String:Any])
        var meshes = try #require(scene["meshes"] as? [[String:Any]])
        scene["nodes"] = [["mesh":0],["mesh":0,"scale":[-1,1,1]]]
        scene["scenes"] = [["nodes":[0,1]]]
        let both = try GLTF.read(JSONSerialization.data(withJSONObject:scene))
        #expect(both.count == 4)
        for (i,face) in both.enumerated() {
            #expect(face.color == V3(rgb[i % 2]) / 255)
        }
        for other: Any in ["a third party note", [1,2,3], ["unrelated":4]] {
            meshes[0]["extras"] = other
            scene["meshes"] = meshes
            let data = try JSONSerialization.data(withJSONObject:scene)
            #expect(try !PaletteGLTF.inspect(data).hasFaceColours)
            let fallback = try GLTF.read(data)
            let expected = scan.palette[0]
            let bytes = [expected.x,expected.y,expected.z]
            for face in fallback {
                #expect(Array(face.material.surface(normal:[0,0,1]).bytes.prefix(3)) == bytes)
            }
        }
    }


    private func fixture() throws -> (URL,URL,URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("voxel-import-"+UUID().uuidString)
        let folder = root.appendingPathComponent("Source")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let original = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Examples/Block.voxelscan").standardizedFileURL
        let copy = folder.appendingPathComponent("Block.voxelscan")
        try FileManager.default.copyItem(at:original,to:copy)
        return (root,copy,root.appendingPathComponent("Block.svoproject"))
    }

    @Test func preservesSourceAndPinsManifestWithoutOverwriting() throws {
        let (root,bundle,out) = try fixture()
        defer { try? FileManager.default.removeItem(at:root) }
        let capture = try VoxelScan.read(bundle)
        let manifest = try Data(contentsOf:bundle.appendingPathComponent("manifest.json"))
        let digest = SHA256.hash(data:manifest).map { String(format:"%02x",$0) }.joined()
        _ = try Engine.run(["import-scan",bundle.path,"--out",out.path])
        let data = try Data(contentsOf:out)
        let history = try HistoryTimeline(data:data,tool:Studio.cli)
        try history.verify()
        #expect(history.references.count == 1)
        let pin = try #require(history.references.first)
        #expect(pin.kind == "capture" && pin.role == "scan" && pin.path == "Source/Block.voxelscan")
        #expect(pin.sha256 == digest && pin.status(relativeTo:out) == "current")
        #expect(!String(decoding:data,as:UTF8.self).contains(root.path))
        let document = try Project.read(history.current)
        #expect(document.input == capture.scene && document.inputName == "scene.gltf")
        #expect(document["cell"] == Double(capture.manifest.studio.suggestedCellCm))
        #expect(document.solid == nil && document.partitioned == nil)
        #expect(throws:StudioError.self) { try Engine.importScan(bundle,to:out,cellCM:9) }
        #expect(try Data(contentsOf:out) == data)
        let before = try Engine.baked(document).bytes
        try FileManager.default.moveItem(at:bundle,to:root.appendingPathComponent("Moved.voxelscan"))
        #expect(pin.status(relativeTo:out) == "missing")
        #expect(try Engine.baked(Project.read(data)).bytes == before)
    }

    @Test func closedCaptureSupportsPartitionedSolidAndMatchesDirectBake() throws {
        let (root,bundle,out) = try fixture()
        defer { try? FileManager.default.removeItem(at:root) }
        _ = try Engine.run(["import-scan",bundle.path,"--cell-cm","5","--partitioned","--solid","--out",out.path])
        let project = try Project.read(Data(contentsOf:out))
        #expect(project["cell"] == 5 && project.partitioned == true && project.solid == true)
        let direct = root.appendingPathComponent("direct.svo")
        _ = try Engine.run(["bake",bundle.appendingPathComponent("scene.gltf").path,"--cell-cm","5","--solid","--out",direct.path])
        #expect(try Engine.baked(project).bytes == Data(contentsOf:direct))
    }

    @Test func rejectsTamperingInvalidDestinationsAndBadFlags() throws {
        let (root,bundle,out) = try fixture()
        defer { try? FileManager.default.removeItem(at:root) }
        for flags in [["--cell-cm","0"],["--cell-cm","101"],["--cell-cm","nan"],["--cell-cm","x"],
                      ["--gpu"],["--cell-cm","2","--cell-cm","4"],["--solid","--solid"]] {
            #expect(throws:StudioError.self) { try Engine.run(["import-scan",bundle.path,"--out",out.path] + flags) }
        }
        #expect(throws:StudioError.self) { try Engine.importScan(bundle,to:out.appendingPathExtension("svo")) }
        #expect(throws:HistoryError.self) { try Engine.importScan(bundle,to:bundle.appendingPathComponent("Inner.svoproject")) }
        let path = bundle.appendingPathComponent("scene.gltf")
        var data = try Data(contentsOf:path)
        data[0] ^= 1
        try data.write(to:path)
        #expect(throws:CaptureError.self) { try Engine.importScan(bundle,to:out) }
        #expect(!FileManager.default.fileExists(atPath:out.path))
    }

    @Test func validatesPayloadBoundsAndIntermediateFolders() throws {
        let (root,bundle,out) = try fixture()
        defer { try? FileManager.default.removeItem(at:root) }
        let file = bundle.appendingPathComponent("manifest.json")
        var manifest = try JSONDecoder().decode(VoxelScan.Manifest.self,from:Data(contentsOf:file))
        var extra = try #require(manifest.files.first)
        extra.role = "extra"
        extra.path = "other/scene.gltf"
        extra.bytes = .max
        manifest.files.append(extra)
        try JSONEncoder().encode(manifest).write(to:file)
        #expect(throws:CaptureError.self) { try Engine.importScan(bundle,to:out) }
        manifest.files[1].bytes = manifest.files[0].bytes
        try JSONEncoder().encode(manifest).write(to:file)
        let folder = root.appendingPathComponent("Shared")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        try FileManager.default.copyItem(at:bundle.appendingPathComponent("scene.gltf"),to:folder.appendingPathComponent("scene.gltf"))
        try FileManager.default.createSymbolicLink(at:bundle.appendingPathComponent("other"),withDestinationURL:folder)
        #expect(throws:CaptureError.self) { try Engine.importScan(bundle,to:out) }
        #expect(!FileManager.default.fileExists(atPath:out.path))
    }
}
