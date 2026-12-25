import CompanionFormat
import Foundation
import Observation

/// One `.voxelscan` bundle in the app's Documents folder.
struct StoredScan: Identifiable, Hashable, Sendable {
    var id: URL { url }
    let url: URL
    let name: String
    let createdAt: String
    let triangleCount: Int
    let paletteSize: Int
    let hasFaceColours: Bool
    let suggestedCellCm: Int
    let problem: String?

    // The bytes in Files can change while a confirmation dialog is open. Include
    // the actual hashes of damaged payloads too, so their owner can remove them.
    fileprivate struct Revision: Hashable, Sendable {
        let directoryID: UInt64
        let hashes: [String: String]
    }
    fileprivate let revision: Revision?
    var canDelete: Bool { revision != nil }
}

/// Keep the private copy alive for the lifetime of the system transfer.
final class ScanTransfer: Identifiable, Sendable {
    let url: URL
    fileprivate init(_ scan: StoredScan) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        url = root.appendingPathComponent(scan.url.lastPathComponent, isDirectory: true)
    }
    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

/// Scans are personal data: a scan of a room is a map of a home. They are kept in Documents with complete file protection
/// and leave the phone only when the owner shares one.
@MainActor
@Observable
final class CaptureStore {
    private(set) var scans: [StoredScan] = []
    var message: String?
    @ObservationIgnored let folder: URL

    init(folder: URL = AppLaunch.documents.appendingPathComponent("Scans", isDirectory: true)) {
        self.folder = folder
    }

    @ObservationIgnored private var generation = 0
    private(set) var loading = false

    func refresh() async {
        generation += 1
        let request = generation
        loading = true
        defer { if request == generation { loading = false } }
        let found = await Self.list(folder)
        if request == generation && !Task.isCancelled { scans = found }
    }

    func record(_ scan: StoredScan) {
        generation += 1
        loading = false
        scans.removeAll { $0.url == scan.url }
        scans.insert(scan, at: 0)
    }

    @concurrent private static func list(_ folder: URL) async -> [StoredScan] {
        guard (try? directoryID(folder)) != nil,
              let found = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        var entries = [StoredScan]()
        for url in found.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending })
            where url.pathExtension.lowercased() == VoxelScan.fileExtension {
            if Task.isCancelled { break }
            do {
                entries.append(try inspect(url))
            } catch {
                entries.append(StoredScan(url: url, name: url.deletingPathExtension().lastPathComponent, createdAt: "",
                                          triangleCount: 0, paletteSize: 0, hasFaceColours: false, suggestedCellCm: 0, problem: error.localizedDescription, revision: nil))
            }
        }
        return entries
    }

    private nonisolated static func directoryID(_ url: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              let number = attributes[.systemFileNumber] as? NSNumber else {
            throw CaptureError("A scan folder cannot be a symbolic link.")
        }
        return number.uint64Value
    }

    /// Palette writer v1 puts all scene metadata (at most 256 materials) before
    /// the final inline buffer. Keep that metadata bounded and omit only the
    /// base64 body, whose bytes were already checked against the manifest.
    private nonisolated static func checkScene(_ url: URL, studio: VoxelScan.Studio) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = 256 * 1024
        var header = try handle.read(upToCount: limit) ?? Data()
        let length = try handle.seekToEnd()
        var omitted = 0
        if length > header.count {
            let marker = Data(#""uri":"data:application/octet-stream;base64,"#.utf8)
            let suffix = Data("\"}]}\n".utf8)
            guard let body = header.range(of: marker), length >= suffix.count else {
                throw CaptureError("scene.gltf is not a palette scene.")
            }
            try handle.seek(toOffset: length - UInt64(suffix.count))
            guard try handle.read(upToCount: suffix.count) == suffix else {
                throw CaptureError("scene.gltf is not a palette scene.")
            }
            guard length <= UInt64(CaptureBundle.maximumBytes) else {
                throw CaptureError("The scan file is too large.")
            }
            omitted = Int(length) - body.upperBound - suffix.count
            header.removeSubrange(body.upperBound...)
            header.append(suffix)
        }
        let summary = try PaletteGLTF.inspect(header, omittedBase64Bytes: omitted)
        guard summary.triangles == studio.triangleCount, summary.materials == studio.paletteSize else {
            throw CaptureError("The scan's manifest lists \(studio.triangleCount) triangles and \(studio.paletteSize) colours. Its scene has \(summary.triangles) and \(summary.materials).")
        }
        return summary.hasFaceColours
    }

    /// Admit only the flat files the Voxel Scan writer produces. Check hidden files
    /// too. An unidentified folder must be managed in Files, never removed here.
    private nonisolated static func inspect(_ url: URL, expecting saved: VoxelScan.Manifest? = nil) throws -> StoredScan {
        let fm = FileManager.default, id = try directoryID(url)
        let roles = [VoxelScan.scenePath: "scene", VoxelScan.classesPath: "classification", VoxelScan.previewPath: "image"]
        let names = Set(try fm.contentsOfDirectory(atPath: url.path))
        guard names.contains(CaptureBundle.manifestName), names.contains(VoxelScan.scenePath),
              names.isSubset(of: Set(roles.keys).union([CaptureBundle.manifestName])) else {
            throw CaptureError("This folder contains unexpected or missing files. Check it in Files.")
        }
        var total = 0
        for name in names {
            let attributes = try fm.attributesOfItem(atPath: url.appendingPathComponent(name).path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = (attributes[.size] as? NSNumber)?.intValue, size <= CaptureBundle.maximumBytes - total,
                  name != CaptureBundle.manifestName || size <= 1 << 20 else {
                throw CaptureError("A scan file is linked, missing or too large. Check it in Files.")
            }
            total += size
        }
        let handle = try FileHandle(forReadingFrom: url.appendingPathComponent(CaptureBundle.manifestName))
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: (1 << 20) + 1), data.count <= 1 << 20 else {
            throw CaptureError("The capture manifest is too large.")
        }
        let manifest = try JSONDecoder().decode(VoxelScan.Manifest.self, from: data)
        guard manifest.format == VoxelScan.format, manifest.formatVersion == VoxelScan.formatVersion,
              UUID(uuidString: manifest.captureId) != nil, manifest.files.count + 1 == names.count,
              Set(manifest.files.map(\.path)) == names.subtracting([CaptureBundle.manifestName]),
              manifest.files.allSatisfy({ roles[$0.path] == $0.role }), saved == nil || saved == manifest else {
            throw CaptureError("This folder does not match a saved Voxel Scan. Check it in Files.")
        }
        // Verify the actual bytes in bounded chunks. The large embedded glTF
        // buffer is never decoded into the library's memory.
        var hashes = [CaptureBundle.manifestName: CaptureBundle.sha256(data)]
        var problem: String?
        for file in manifest.files {
            let actual = try CaptureBundle.sha256(of: url.appendingPathComponent(file.path)) { size in
                try Task.checkCancellation()
                guard size <= CaptureBundle.maximumBytes else { throw CaptureError("The scan file is too large.") }
            }
            hashes[file.path] = actual.digest
            if actual.bytes != file.bytes {
                problem = CaptureError("\(file.path) has \(actual.bytes) bytes. The manifest lists \(file.bytes).").message
            } else if actual.digest != file.sha256 {
                problem = CaptureError("\(file.path) does not match its SHA-256 in the manifest.").message
            }
        }
        let studio = manifest.studio
        if !(1...PaletteGLTF.maximumTriangles).contains(studio.triangleCount) || !(1...256).contains(studio.paletteSize)
            || studio.worldFromScene.count != 16 || studio.boundsM.min.count != 3 || studio.boundsM.max.count != 3
            || !ScanGeometry.cellChoicesCm.contains(studio.suggestedCellCm) || studio.colorErrorMean < 0 || studio.colorError95 < 0
            || manifest.file(role: "classification").map({ $0.bytes != studio.triangleCount }) == true {
            problem = CaptureError("The scan's manifest has a studio field outside its range.").message
        }
        var hasFaceColours = false
        if problem == nil {
            do { hasFaceColours = try checkScene(url.appendingPathComponent(VoxelScan.scenePath), studio: studio) }
            catch let error as CaptureError { problem = error.message }
        }
        // Catch files added or a folder exchanged during a long hash pass.
        guard try directoryID(url) == id, try Set(fm.contentsOfDirectory(atPath: url.path)) == names else {
            throw CaptureError("This scan changed. Check it in Library.")
        }
        return StoredScan(url: url, name: url.deletingPathExtension().lastPathComponent, createdAt: manifest.createdAt,
                          triangleCount: studio.triangleCount, paletteSize: studio.paletteSize, hasFaceColours: hasFaceColours, suggestedCellCm: studio.suggestedCellCm,
                          problem: problem, revision: .init(directoryID: id, hashes: hashes))
    }

    nonisolated static var app: VoxelScan.Manifest.App {
        let info = Bundle.main.infoDictionary
        return .init(name: "Voxel Scan", version: info?["CFBundleShortVersionString"] as? String ?? "0", build: info?["CFBundleVersion"] as? String ?? "0")
    }

    /// The hardware identifier, such as "iPhone18,1". It names the model, not the person.
    nonisolated static var model: String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        var bytes = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.machine", &bytes, &size, nil, 0)
        let name = String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return name.isEmpty ? "iPhone" : name
    }

    /// Writes the bundle under a name made from the mode and the time, then protects every file in it.
    nonisolated static func write(_ scan: VoxelScan.Prepared, preview: Data?, capabilities: [String], systemVersion: String,
                                  createdAt: Date = Date(), into folder: URL) throws -> StoredScan {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        _ = try directoryID(folder)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = .current
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = "\(scan.studio.mode.rawValue.capitalized) \(stamp.string(from: createdAt))"
        var url = folder.appendingPathComponent("\(base).\(VoxelScan.fileExtension)")
        var copy = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(copy).\(VoxelScan.fileExtension)")
            copy += 1
        }
        let saved = try VoxelScan.write(scan, preview: preview, createdAt: createdAt, app: app,
                            device: .init(model: model, systemVersion: systemVersion, capabilities: capabilities), to: url)
        let item = try inspect(url, expecting: saved)
        if let problem = item.problem { throw CaptureError(verbatim: problem) }
        try protect(url, files: saved.files.map(\.path))
        return item
    }

    /// Complete protection: the files cannot be read while the phone is locked.
    private nonisolated static func protect(_ bundle: URL, files: [String]) throws {
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        try FileManager.default.setAttributes(attributes, ofItemAtPath: bundle.path)
        for name in files + [CaptureBundle.manifestName] {
            try FileManager.default.setAttributes(attributes, ofItemAtPath: bundle.appendingPathComponent(name).path)
        }
    }

    private nonisolated static func checkLocation(_ scan: StoredScan, in folder: URL) throws {
        guard scan.url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
              scan.revision != nil else { throw CaptureError("Check this folder in Files.") }
        _ = try directoryID(folder)
    }

    /// Load only the selected scan. Navigation holds the exact revision that
    /// was displayed, even if Files later replaces a bundle at the same URL.
    @concurrent static func reopen(_ scan: StoredScan, in folder: URL) async throws -> VoxelScan.Prepared {
        try Task.checkCancellation()
        try checkLocation(scan, in: folder)
        guard scan.problem == nil, let reviewed = scan.revision else { throw CaptureError("Check the scan in Library.") }
        let changed = CaptureError("This scan changed. Check it in Library.")
        var failure: NSError?, result: Result<(Data, Data?, VoxelScan.Studio), Error>?
        NSFileCoordinator().coordinate(readingItemAt: scan.url, options: .withoutChanges, error: &failure) { url in
            result = Result {
                guard url.path == scan.url.path, try inspect(url).revision == reviewed else { throw changed }
                func read(_ name: String, limit: Int) throws -> Data {
                    try Task.checkCancellation()
                    let file = url.appendingPathComponent(name)
                    let info = try FileManager.default.attributesOfItem(atPath: file.path)
                    guard info[.type] as? FileAttributeType == .typeRegular,
                          let size = (info[.size] as? NSNumber)?.intValue, (1...limit).contains(size) else { throw changed }
                    let handle = try FileHandle(forReadingFrom: file)
                    defer { try? handle.close() }
                    guard let bytes = try handle.read(upToCount: size + 1), bytes.count == size,
                          CaptureBundle.sha256(bytes) == reviewed.hashes[name] else { throw changed }
                    return bytes
                }
                let meta = try read(CaptureBundle.manifestName, limit: 1 << 20)
                let manifest = try JSONDecoder().decode(VoxelScan.Manifest.self, from: meta)
                let scene = try read(VoxelScan.scenePath, limit: PaletteGLTF.maximumSceneBytes)
                let classes = reviewed.hashes[VoxelScan.classesPath] == nil ? nil :
                    try read(VoxelScan.classesPath, limit: manifest.studio.triangleCount)
                guard try directoryID(url) == reviewed.directoryID else { throw changed }
                return (scene, classes, manifest.studio)
            }
        }
        if let failure { throw failure }
        guard let result else { throw CaptureError("The scan is unavailable.") }
        let (scene, classes, studio) = try result.get()
        return try PaletteGLTF.restore(scene, classes: classes, studio: studio)
    }

    /// Do not give the activity controller a mutable Documents URL.
    @concurrent static func prepareTransfer(_ scan: StoredScan, in folder: URL) async throws -> ScanTransfer {
        try checkLocation(scan, in: folder)
        guard scan.problem == nil, let reviewed = scan.revision else { throw CaptureError("Check the scan in Library.") }
        let transfer = try ScanTransfer(scan)
        let files = reviewed.hashes.keys.filter { $0 != CaptureBundle.manifestName }
        var failure: NSError?, result: Result<Void, Error>?
        NSFileCoordinator().coordinate(readingItemAt: scan.url, options: .withoutChanges, error: &failure) { url in
            result = Result {
                guard url.path == scan.url.path, try inspect(url).revision == reviewed else {
                    throw CaptureError("This scan changed. Check it in Library before sending.")
                }
                try CaptureBundle.copy(url, files: files, to: transfer.url) { _, _ in try Task.checkCancellation() }
            }
        }
        if let failure { throw failure }
        guard let result else { throw CaptureError("The scan is unavailable.") }
        try result.get()
        guard try inspect(transfer.url).revision?.hashes == reviewed.hashes else {
            throw CaptureError("The scan changed during the copy. Check it in Library.")
        }
        try protect(transfer.url, files: files)
        return transfer
    }

    func delete(_ scan: StoredScan) async {
        message = nil
        do {
            try await Self.remove(scan, from: folder)
        } catch {
            message = String(localized:"\(scan.name) was not deleted. \(error.localizedDescription)")
        }
        await refresh()
    }

    @concurrent private static func remove(_ scan: StoredScan, from folder: URL) async throws {
        try checkLocation(scan, in: folder)
        var failure: NSError?, result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: scan.url, options: .forDeleting, error: &failure) { url in
            result = Result {
                guard url.path == scan.url.path, try inspect(url).revision == scan.revision else {
                    throw CaptureError("This scan changed. Check the updated Library before deleting it.")
                }
                try FileManager.default.removeItem(at: url)
            }
        }
        if let failure { throw failure }
        guard let result else { throw CaptureError("The scan is unavailable.") }
        try result.get()
    }

    func deleteAll() {
        try? FileManager.default.removeItem(at: folder)
        generation += 1
        loading = false
        scans = []
    }
}
