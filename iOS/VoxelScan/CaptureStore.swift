import CompanionFormat
import Foundation
import Observation
import UIKit

/// One `.voxelscan` bundle in the app's Documents folder.
struct StoredScan: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let name: String
    let createdAt: String
    let triangleCount: Int
    let paletteSize: Int
    let suggestedCellCm: Int
    /// Nil when the bundle passes every check, otherwise what is wrong with it.
    let problem: String?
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

    func refresh() {
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        scans = found.filter { $0.pathExtension.lowercased() == VoxelScan.fileExtension }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
            .map(Self.describe)
    }

    nonisolated static func describe(_ url: URL) -> StoredScan {
        let name = url.deletingPathExtension().lastPathComponent
        do {
            let capture = try VoxelScan.read(url)
            return StoredScan(url: url, name: name, createdAt: capture.manifest.createdAt, triangleCount: capture.manifest.studio.triangleCount,
                              paletteSize: capture.manifest.studio.paletteSize, suggestedCellCm: capture.manifest.studio.suggestedCellCm, problem: nil)
        } catch {
            return StoredScan(url: url, name: name, createdAt: "", triangleCount: 0, paletteSize: 0, suggestedCellCm: 0, problem: error.localizedDescription)
        }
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
                                  createdAt: Date = Date(), into folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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
        try VoxelScan.write(scan, preview: preview, createdAt: createdAt, app: app,
                            device: .init(model: model, systemVersion: systemVersion, capabilities: capabilities), to: url)
        try protect(url)
        return url
    }

    /// Complete protection: the files cannot be read while the phone is locked.
    nonisolated static func protect(_ bundle: URL) throws {
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        try FileManager.default.setAttributes(attributes, ofItemAtPath: bundle.path)
        for name in try FileManager.default.subpathsOfDirectory(atPath: bundle.path) {
            try FileManager.default.setAttributes(attributes, ofItemAtPath: bundle.appendingPathComponent(name).path)
        }
    }

    func delete(_ scan: StoredScan) {
        do {
            try FileManager.default.removeItem(at: scan.url)
        } catch {
            message = "\(scan.name) was not deleted. \(error.localizedDescription)"
        }
        refresh()
    }

    func deleteAll() {
        try? FileManager.default.removeItem(at: folder)
        refresh()
    }
}
