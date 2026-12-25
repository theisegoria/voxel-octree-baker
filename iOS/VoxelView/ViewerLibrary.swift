import Darwin
import Foundation
import Observation
import SVOReader

/// A Files document can change independently of its row and even keep its old
/// name and length. Keep the inode and both nanosecond clocks from the listing.
private struct ViewerRevision: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t
    let bytes: Int
    let modified, changed: Int
    let modifiedNanos, changedNanos: Int

    init(_ url: URL) throws {
        var info = stat()
        guard url.isFileURL, lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw OctreeError.unreadable("Select a regular .svo file.")
        }
        device = info.st_dev
        inode = info.st_ino
        bytes = Int(info.st_size)
        modified = info.st_mtimespec.tv_sec
        modifiedNanos = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec
        changedNanos = info.st_ctimespec.tv_nsec
    }
}

/// One octree the viewer can open.
struct ViewerItem: Identifiable, Hashable, Sendable {
    var id: URL { url }
    let url: URL
    let name: String
    let bytes: Int
    let bundled: Bool
    let detail: String
    let readable: Bool
    fileprivate let revision: ViewerRevision

    /// Keep a mapping independent of subsequent edits or truncation in Files.
    func open(using reader: ViewerCopy = ViewerCopy()) throws -> OctreeFile {
        if bundled { return try OctreeFile(contentsOf: url) }
        return try reader.withSnapshot(of: url, expected: revision) { try OctreeFile(contentsOf: $0) }
    }
}

/// One coordinated read per job. Only cancel() crosses threads, as permitted
/// by NSFileCoordinator. The worker owns every other operation.
final class ViewerCopy: @unchecked Sendable {
    private let coordinator = NSFileCoordinator()
    func cancel() { coordinator.cancel() }

    static let maximumBytes = 1 << 30

    static func checkFolder(_ folder: URL) throws {
        guard try FileManager.default.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw OctreeError.unreadable("The Octrees folder has changed. Check it in Files.")
        }
    }

    /// Validate only the copy that will be published or mapped. A private,
    /// single-file staging directory also keeps partial imports out of Files.
    fileprivate func withSnapshot<T>(of source: URL, expected: ViewerRevision? = nil,
                                _ use: (URL) throws -> T) throws -> T {
        guard source.isFileURL, source.pathExtension.lowercased() == "svo" else {
            throw OctreeError.unreadable("Select an .svo file.")
        }
        try Task.checkCancellation()
        guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw OctreeError.unreadable("Choose the original octree instead of a symbolic link.")
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Viewer-" + UUID().uuidString, isDirectory: true)
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.complete
        #endif
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: attributes)
        defer { try? fm.removeItem(at: root) }
        let stage = root.appendingPathComponent("Octree.svo")
        var error: NSError?
        var result: Result<Void, Error>?
        coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &error) { url in
            result = Result {
                try Task.checkCancellation()
                let before = try ViewerRevision(url)
                guard expected == nil || expected == before else {
                    throw OctreeError.unreadable("This octree changed. Reopen it from the list.")
                }
                guard before.bytes <= Self.maximumBytes else { throw OctreeError.unreadable("This octree is larger than 1 GiB.") }
                try Task.checkCancellation()
                attributes[.posixPermissions] = 0o600
                guard fm.createFile(atPath: stage.path, contents: nil, attributes: attributes) else {
                    throw OctreeError.unreadable("Could not create the temporary copy.")
                }
                let input = try FileHandle(forReadingFrom: url)
                defer { try? input.close() }
                let output = try FileHandle(forWritingTo: stage)
                do {
                    var remaining = before.bytes
                    while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                        try Task.checkCancellation()
                        guard chunk.count <= remaining else {
                            throw OctreeError.unreadable("The octree grew during copying.")
                        }
                        try output.write(contentsOf: chunk)
                        remaining -= chunk.count
                    }
                    try output.close()
                } catch {
                    try? output.close()
                    throw error
                }
                guard try ViewerRevision(url) == before, try ViewerRevision(stage).bytes == before.bytes else {
                    throw OctreeError.unreadable("The octree changed during copying. Try again.")
                }
            }
        }
        if let error { throw error }
        guard let result else { throw OctreeError.unreadable("The octree was not available.") }
        try result.get()
        try Task.checkCancellation()
        return try use(stage)
    }

    func install(_ source: URL, in folder: URL) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        return try withSnapshot(of: source) { stage in
            _ = try OctreeFile(contentsOf: stage)
            try Task.checkCancellation()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Self.checkFolder(folder)
            var destination = folder.appendingPathComponent(source.lastPathComponent)
            var copy = 2
            while fm.fileExists(atPath: destination.path) {
                try Task.checkCancellation()
                destination = folder.appendingPathComponent("\(source.deletingPathExtension().lastPathComponent) \(copy).svo")
                copy += 1
            }
            try Task.checkCancellation()
            try fm.moveItem(at: stage, to: destination)
            return destination
        }
    }
}

/// The bundled demos and the octrees copied into the app's Documents folder.
@MainActor
@Observable
final class ViewerLibrary {
    private(set) var demos: [ViewerItem] = []
    private(set) var files: [ViewerItem] = []
    private(set) var adding = false
    var message: String?

    @ObservationIgnored let folder: URL
    static let demoNames = ["Aqueduct.svo", "CubeLive.gen1.svo", "CubeLive.gen2.svo", "CubeShell.svo"]

    init(folder: URL = AppLaunch.documents.appendingPathComponent("Octrees", isDirectory: true)) {
        self.folder = folder
    }

    func refresh() {
        demos = Self.demoNames.compactMap { AppLaunch.fixture($0) }.compactMap { Self.item($0, bundled: true) }
        guard (try? ViewerCopy.checkFolder(folder)) != nil else { files = []; return }
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        files = found.filter { $0.pathExtension.lowercased() == "svo" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap { Self.item($0, bundled: false) }
    }

    private static func item(_ url: URL, bundled: Bool) -> ViewerItem? {
        guard let version = try? ViewerRevision(url) else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        do {
            guard version.bytes <= ViewerCopy.maximumBytes else { throw OctreeError.unreadable("This octree is larger than 1 GiB.") }
            let summary = try OctreeSummary.read(from: url)
            let detail = "Version \(summary.version), depth \(summary.depth), \(summary.leafCount.formatted()) cells"
            return ViewerItem(url: url, name: name, bytes: version.bytes, bundled: bundled, detail: detail, readable: true, revision: version)
        } catch {
            return ViewerItem(url: url, name: name, bytes: version.bytes, bundled: bundled, detail: error.localizedDescription, readable: false, revision: version)
        }
    }

    @discardableResult
    func importFile(from source: URL) async -> ViewerItem? {
        guard !adding else { return nil }
        adding = true
        message = nil
        defer { adding = false }
        let reader = ViewerCopy()
        let job = Task.detached(priority: .userInitiated) { [folder] in try reader.install(source, in: folder) }
        do {
            let destination = try await withTaskCancellationHandler {
                try await job.value
            } onCancel: { job.cancel(); reader.cancel() }
            refresh()
            return files.first { $0.url.lastPathComponent == destination.lastPathComponent }
        } catch {
            if !Task.isCancelled { message = "\(source.lastPathComponent) was not added. \(error.localizedDescription)" }
            return nil
        }
    }

    func delete(_ item: ViewerItem) {
        guard !item.bundled, files.contains(item) else { return }
        defer { refresh() }
        do {
            var error: NSError?
            var result: Result<Void, Error>?
            NSFileCoordinator().coordinate(writingItemAt: item.url, options: .forDeleting, error: &error) { url in
                result = Result {
                    try ViewerCopy.checkFolder(folder)
                    guard url.lastPathComponent == item.url.lastPathComponent,
                          url.deletingLastPathComponent().resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path,
                          try ViewerRevision(url) == item.revision else {
                        throw OctreeError.unreadable("The file changed. Review the updated list.")
                    }
                    // unlink never recursively removes a directory, even if a
                    // non-coordinating writer replaces the file just now.
                    guard unlink(url.path) == 0 else { throw OctreeError.unreadable(String(cString: strerror(errno))) }
                }
            }
            if let error { throw error }
            guard let result else { throw OctreeError.unreadable("The file was unavailable.") }
            try result.get()
        } catch {
            message = "\(item.name) was not deleted. \(error.localizedDescription)"
        }
    }

    func deleteAll() {
        refresh()
        for item in files { delete(item) }
    }
}
