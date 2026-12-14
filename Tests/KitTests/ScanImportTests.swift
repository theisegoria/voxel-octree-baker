import CompanionFormat
import CryptoKit
import Foundation
import Testing
@testable import StudioKit

@Suite struct ScanImportTests {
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
