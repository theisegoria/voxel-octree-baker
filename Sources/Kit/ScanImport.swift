import CompanionFormat
import CryptoKit
import Foundation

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
        let capture = try VoxelScan.read(bundle)
        let studio = capture.manifest.studio
        guard !(solid || shellParity) || studio.closed else {
            throw StudioError("This scan has open edges or duplicate faces. Import a surface instead of a solid.")
        }
        // Recheck the exact bytes being embedded, including when a capture was
        // replaced between the bundle validator's file hash and its scene read.
        let digest = SHA256.hash(data:capture.scene).map { String(format:"%02x",$0) }.joined()
        guard capture.manifest.file(role:"scene")?.sha256 == digest else {
            throw StudioError("The captured mesh changed during import. Try again.")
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
}
