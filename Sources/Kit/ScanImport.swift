import CompanionFormat
import CryptoKit
import Foundation
import simd

extension Engine {
    public static let scanType = VoxelScan.format

    /// Write a new source document with a relative manifest pin. The embedded
    /// glTF keeps the project usable if its capture is archived or moved later.
    public static func importScan(_ bundle: URL, to destination: URL, cellCM: Double? = nil,
                                  solid: Bool = false, partitioned: Bool = false, shellParity: Bool = false) throws {
        guard bundle.isFileURL, bundle.pathExtension.lowercased() == VoxelScan.fileExtension,
              destination.isFileURL, destination.pathExtension.lowercased() == Studio.projectExtension else {
            throw StudioError("Choose a .voxelscan capture and a new .svoproject document.")
        }
        guard !FileManager.default.fileExists(atPath:destination.path) else {
            throw StudioError("Choose a new destination. Existing files are preserved.")
        }
        if let cellCM, !(0.5...100).contains(cellCM) {
            throw StudioError("Choose a cell size between 0.5 and 100 cm.")
        }
        let reference = try HistoryReference.make(file:bundle,relativeTo:destination,kind:"capture",role:"scan")
        let capture = try verifiedScan(bundle)
        let studio = capture.manifest.studio
        guard !(solid || shellParity) || studio.closed else {
            throw StudioError("This scan has open edges or duplicate faces. Import a surface instead of a solid.")
        }
        var project = try importing(capture.scene,named:VoxelScan.scenePath,into:Project())
        project.name = bundle.deletingPathExtension().lastPathComponent
        project["cell"] = cellCM ?? Double(studio.suggestedCellCm)
        project.partitioned = partitioned ? true : nil
        project.solid = solid ? true : nil
        if shellParity { project.setShellParity(true) }
        if project.solid == true { try checkBake(project) }
        var history = try HistoryTimeline(data:project.encoded(),tool:Studio.cli)
        history.enable()
        try history.link(reference)
        let document = try history.encoded()
        guard reference.status(relativeTo:destination) == "current" else {
            throw StudioError("The capture manifest changed during import. Try again.")
        }
        try EditLog.publish(document,to:destination)
    }

    private static func verifiedScan(_ bundle: URL) throws -> VoxelScan.Capture {
        let capture = try VoxelScan.read(bundle)
        // Recheck the exact bytes being embedded, including when a capture was
        // replaced between the bundle validator's file hash and its scene read.
        let digest = SHA256.hash(data:capture.scene).map { String(format:"%02x",$0) }.joined()
        guard capture.manifest.file(role:"scene")?.sha256 == digest else {
            throw StudioError("The captured mesh changed during import. Try again.")
        }
        return capture
    }

    /// A portable, standard glTF for other editors. Leave the original bundle
    /// intact and omit capture identity, classifications and camera transforms.
    public static func exportScanGLTF(_ bundle: URL, to destination: URL) throws {
        guard bundle.isFileURL, bundle.pathExtension.lowercased() == VoxelScan.fileExtension,
              destination.isFileURL, destination.pathExtension.lowercased() == "gltf" else {
            throw StudioError("Choose a .voxelscan capture and a new .gltf file.")
        }
        guard !FileManager.default.fileExists(atPath:destination.path) else {
            throw StudioError("Choose a new destination. Existing files are preserved.")
        }
        let folder = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        var relation = FileManager.URLRelationship.other
        try FileManager.default.getRelationship(&relation,ofDirectoryAt:bundle.resolvingSymlinksInPath(),toItemAt:folder)
        guard relation == .other else { throw StudioError("Save the glTF file outside the capture bundle.") }

        let capture = try verifiedScan(bundle)
        let faces = try GLTF.read(capture.scene)
        guard faces.count == capture.manifest.studio.triangleCount else {
            throw StudioError("Check the Voxel Scan triangle count and scene.")
        }
        try EditLog.publish(portableScan(faces),to:destination)
    }

    /// One vertex per corner preserves hard colour seams without building a
    /// multi-million-entry dictionary. RGB is linear Float32 so even 1/255
    /// in the original scan survives the baker's inverse display transfer.
    private static func portableScan(_ faces: [Triangle]) throws -> Data {
        let linear = (0...255).map { Float(PaletteGLTF.factor(UInt8($0))) }
        let count = 3 * faces.count
        var low = V3(repeating:.infinity), high = -low
        var payload = Data(count:24 * count)
        try payload.withUnsafeMutableBytes { (raw:UnsafeMutableRawBufferPointer) in
            func write(_ v: Float, _ offset: Int) {
                raw.storeBytes(of:v.bitPattern.littleEndian,toByteOffset:offset,as:UInt32.self)
            }
            for (i,face) in faces.enumerated() {
                if i.isMultiple(of:4096) { try Task.checkCancellation() }
                guard case .constant(let red,let green,let blue,184,0) = face.material else {
                    throw StudioError("Choose an original Voxel Scan with unmodified surface materials.")
                }
                func value(_ channel: Float) -> Float { linear[Int((channel*255).rounded())] }
                let colour = V3(value(red),value(green),value(blue))
                for corner in 0..<3 {
                    let p = corner == 0 ? face.a : (corner == 1 ? face.b : face.c)
                    guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { throw StudioError("Check the Voxel Scan triangle count and scene.") }
                    low = simd_min(low,p)
                    high = simd_max(high,p)
                    let at = 24 * (3*i+corner)
                    for k in 0..<3 {
                        write(p[k],at + k*4)
                        write(colour[k],at + 12 + k*4)
                    }
                }
            }
        }
        func xyz(_ p: V3) -> String { "[\(p.x),\(p.y),\(p.z)]" }
        let header = """
        {"asset":{"version":"2.0","generator":"Voxel Octree Baker"},"scene":0,"scenes":[{"nodes":[0]}],
        "nodes":[{"mesh":0}],"meshes":[{"primitives":[{"attributes":{"POSITION":0,"COLOR_0":1},"material":0,"mode":4}]}],
        "materials":[{"pbrMetallicRoughness":{"baseColorFactor":[1,1,1,1],"metallicFactor":0,"roughnessFactor":0.72}}],
        "accessors":[{"bufferView":0,"byteOffset":0,"componentType":5126,"count":\(count),"type":"VEC3","min":\(xyz(low)),"max":\(xyz(high))},
        {"bufferView":0,"byteOffset":12,"componentType":5126,"count":\(count),"type":"VEC3"}],
        "bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":\(payload.count),"byteStride":24,"target":34962}],
        "buffers":[{"byteLength":\(payload.count),"uri":"data:application/octet-stream;base64,
        """
        try Task.checkCancellation()
        var result = Data(header.utf8)
        result.reserveCapacity(result.count + payload.count / 3 * 4 + 5)
        result.append(payload.base64EncodedData())
        result.append(contentsOf:"\"}]}\n".utf8)
        return result
    }
}
