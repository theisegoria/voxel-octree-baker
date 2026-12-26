import Darwin
import Foundation
import Observation
import SVOReader

/// A Files document can change independently of its row and even keep its old
/// name and length. Keep the inode and both nanosecond clocks from the listing.
struct ViewerRevision: Hashable, Sendable {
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

/// One coordinated operation per job. Only cancel() crosses threads, as permitted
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

    func install(_ source: URL, in folder: URL) throws -> (url: URL, revision: ViewerRevision) {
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
            let staged = try ViewerRevision(stage)
            try fm.moveItem(at: stage, to: destination)
            let installed = try ViewerRevision(destination)
            // A move can change ctime. Identify the moved file by its inode,
            // then pin the full post-move revision for the upcoming listing.
            guard staged.device == installed.device, staged.inode == installed.inode,
                  staged.bytes == installed.bytes, staged.modified == installed.modified,
                  staged.modifiedNanos == installed.modifiedNanos else {
                throw OctreeError.unreadable("The file changed. Review the updated list.")
            }
            return (destination, installed)
        }
    }
}

/// The bundled demos and the octrees copied into the app's Documents folder.
@MainActor
@Observable
final class ViewerLibrary {
    typealias HeaderReader = @Sendable (URL) throws -> OctreeSummary

    private struct Listing: Sendable {
        let demos: [ViewerItem]
        let files: [ViewerItem]
    }

    private(set) var demos: [ViewerItem] = []
    private(set) var files: [ViewerItem] = []
    private(set) var adding = false
    private(set) var removing = false
    private(set) var loading = true
    var message: String?

    @ObservationIgnored let folder: URL
    @ObservationIgnored private let readHeader: HeaderReader
    @ObservationIgnored private var listing: Task<Listing?, Never>?
    static let demoNames = ["Aqueduct.svo", "CubeLive.gen1.svo", "CubeLive.gen2.svo", "CubeShell.svo"]

    init(folder: URL = AppLaunch.documents.appendingPathComponent("Octrees", isDirectory: true),
         readHeader: @escaping HeaderReader = OctreeSummary.read(from:)) {
        self.folder = folder
        self.readHeader = readHeader
    }

    func refresh() async {
        guard !adding, !removing else { return }
        await reload()
    }

    /// Only a newer listing supersedes this work. An import can be cancelled
    /// just after moveItem commits, in which case its row must still appear.
    private func reload() async {
        listing?.cancel()
        loading = true
        let names = Self.demoNames
        let task = Task.detached(priority: .userInitiated) { [folder, readHeader, files, demos] () -> Listing? in
            let samples = demos.count == names.count ? demos : names.compactMap { AppLaunch.fixture($0) }
                .compactMap { Self.item($0, bundled: true, readHeader: readHeader) }
            guard !Task.isCancelled else { return nil }
            guard (try? ViewerCopy.checkFolder(folder)) != nil else { return Listing(demos: samples, files: []) }
            let previous = Dictionary(uniqueKeysWithValues: files.map { ($0.url, $0) })
            let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            var rows: [ViewerItem] = []
            for url in found where url.pathExtension.lowercased() == "svo" {
                guard !Task.isCancelled else { return nil }
                if let row = Self.item(url, bundled: false, previous: previous[url], readHeader: readHeader) {
                    rows.append(row)
                }
            }
            rows.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return Listing(demos: samples, files: rows)
        }
        listing = task
        guard let result = await task.value, !task.isCancelled else { return }
        listing = nil
        demos = result.demos
        files = result.files
        loading = false
    }

    private nonisolated static func item(_ url: URL, bundled: Bool, previous: ViewerItem? = nil,
                                         readHeader: HeaderReader) -> ViewerItem? {
        guard let version = try? ViewerRevision(url) else { return nil }
        if let previous, previous.readable, previous.revision == version { return previous }
        let name = url.deletingPathExtension().lastPathComponent
        do {
            guard version.bytes <= ViewerCopy.maximumBytes else { throw OctreeError.unreadable("This octree is larger than 1 GiB.") }
            let summary = try readHeader(url)
            let detail = "Version \(summary.version), depth \(summary.depth), \(summary.leafCount.formatted()) cells"
            return ViewerItem(url: url, name: name, bytes: version.bytes, bundled: bundled, detail: detail, readable: true, revision: version)
        } catch {
            return ViewerItem(url: url, name: name, bytes: version.bytes, bundled: bundled, detail: error.localizedDescription, readable: false, revision: version)
        }
    }

    @discardableResult
    func importFile(from source: URL) async -> ViewerItem? {
        guard !adding, !removing else { return nil }
        adding = true
        message = nil
        defer { adding = false }
        let reader = ViewerCopy()
        let job = Task.detached(priority: .userInitiated) { [folder] in try reader.install(source, in: folder) }
        do {
            let destination = try await withTaskCancellationHandler {
                try await job.value
            } onCancel: { job.cancel(); reader.cancel() }
            await reload()
            guard let row = files.first(where: { $0.url.lastPathComponent == destination.url.lastPathComponent }),
                  row.revision == destination.revision, row.readable else {
                message = "The added file changed or became unavailable. Review the updated list."
                return nil
            }
            return row
        } catch {
            if !Task.isCancelled { message = "\(source.lastPathComponent) was not added. \(error.localizedDescription)" }
            // A cold launch from Files can skip the foreground refresh while adding.
            await reload()
            return nil
        }
    }

    func delete(_ item: ViewerItem) async {
        guard !adding, !removing, !item.bundled, files.contains(item) else { return }
        removing = true
        defer { removing = false }
        message = nil
        do {
            try await ViewerCopy().remove(item, from: folder)
        } catch {
            message = "\(item.name) was not deleted. \(error.localizedDescription)"
        }
        await reload()
    }
}

private extension ViewerCopy {
    @concurrent func remove(_ item: ViewerItem, from folder: URL) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            var error: NSError?
            var result: Result<Void, Error>?
            coordinator.coordinate(writingItemAt: item.url, options: .forDeleting, error: &error) { url in
                result = Result {
                    try Task.checkCancellation()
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
        } onCancel: { self.cancel() }
    }
}
