import Foundation
import Observation
import SVOReader

/// One octree the viewer can open.
struct ViewerItem: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let name: String
    let bytes: Int
    let bundled: Bool
    /// "Version 2, depth 5, 9,261 cells", or why the file cannot be opened.
    let detail: String
    let readable: Bool
}

/// The bundled demos and the octrees copied into the app's Documents folder.
@MainActor
@Observable
final class ViewerLibrary {
    private(set) var demos: [ViewerItem] = []
    private(set) var files: [ViewerItem] = []
    var message: String?

    @ObservationIgnored let folder: URL
    static let demoNames = ["Aqueduct.svo", "CubeLive.gen1.svo", "CubeLive.gen2.svo", "CubeShell.svo"]
    static let maximumBytes = 1 << 30

    init(folder: URL = AppLaunch.documents.appendingPathComponent("Octrees", isDirectory: true)) {
        self.folder = folder
    }

    func refresh() {
        demos = Self.demoNames.compactMap { AppLaunch.fixture($0) }.map { Self.item($0, bundled: true) }
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        files = found.filter { $0.pathExtension.lowercased() == "svo" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { Self.item($0, bundled: false) }
    }

    static func item(_ url: URL, bundled: Bool) -> ViewerItem {
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
        let name = url.deletingPathExtension().lastPathComponent
        do {
            let summary = try OctreeSummary.read(from: url)
            let detail = "Version \(summary.version), depth \(summary.depth), \(summary.leafCount.formatted()) cells"
            return ViewerItem(url: url, name: name, bytes: bytes, bundled: bundled, detail: detail, readable: true)
        } catch {
            return ViewerItem(url: url, name: name, bytes: bytes, bundled: bundled, detail: error.localizedDescription, readable: false)
        }
    }

    /// Copies an octree into the library after reading it whole, so a damaged file never gets in.
    @discardableResult
    func importFile(from source: URL) -> ViewerItem? {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            let size = ((try FileManager.default.attributesOfItem(atPath: source.path))[.size] as? NSNumber)?.intValue ?? 0
            guard size <= Self.maximumBytes else {
                message = "\(source.lastPathComponent) is larger than 1 GiB."
                return nil
            }
            _ = try OctreeFile(contentsOf: source)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var destination = folder.appendingPathComponent(source.lastPathComponent)
            var copy = 2
            while FileManager.default.fileExists(atPath: destination.path) {
                destination = folder.appendingPathComponent("\(source.deletingPathExtension().lastPathComponent) \(copy).svo")
                copy += 1
            }
            try FileManager.default.copyItem(at: source, to: destination)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: destination.path)
            refresh()
            return files.first { $0.url.lastPathComponent == destination.lastPathComponent }
        } catch {
            message = "\(source.lastPathComponent) was not added. \(error.localizedDescription)"
            return nil
        }
    }

    func delete(_ item: ViewerItem) {
        guard !item.bundled else { return }
        do {
            try FileManager.default.removeItem(at: item.url)
        } catch {
            message = "\(item.name) was not deleted. \(error.localizedDescription)"
        }
        refresh()
    }

    func deleteAll() {
        try? FileManager.default.removeItem(at: folder)
        refresh()
    }
}
