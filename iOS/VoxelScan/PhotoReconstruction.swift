import CompanionFormat
import CoreTransferable
import ImageIO
import PhotosUI
import RealityKit
import SwiftUI
import UniformTypeIdentifiers

/// Import a single original at a time, keeping camera metadata for reconstruction.
struct ObjectPhoto: Transferable {
    let bytes: Data
    let suffix: String
    private static let invalid = CaptureError("Choose still photos in HEIC, JPEG or PNG format, up to 32 MB each.")

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .heic) { try ObjectPhoto(url: $0.file) }
        FileRepresentation(importedContentType: .jpeg) { try ObjectPhoto(url: $0.file) }
        FileRepresentation(importedContentType: .png) { try ObjectPhoto(url: $0.file) }
        FileRepresentation(importedContentType: .image) { try ObjectPhoto(url: $0.file) }
    }

    init(url: URL) throws {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...32_000_000).contains(size) else { throw Self.invalid }
        bytes = try Data(contentsOf: url)
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let id = CGImageSourceGetType(source), let type = UTType(id as String),
              let attributes = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = attributes[kCGImagePropertyPixelWidth] as? Int,
              let height = attributes[kCGImagePropertyPixelHeight] as? Int,
              (1...16_384).contains(width), (1...16_384).contains(height), width * height <= 64_000_000
        else { throw Self.invalid }
        if type.conforms(to: .heic) { suffix = "heic" }
        else if type.conforms(to: .jpeg) { suffix = "jpg" }
        else if type.conforms(to: .png) { suffix = "png" }
        else { throw Self.invalid }
    }
}

/// Each job owns a private temporary folder and one RealityKit session.
actor PhotoReconstruction {
    struct Status: Sendable {
        var message = "Preparing photos…"
        var fraction: Double?
    }
    typealias Report = @MainActor @Sendable (Status) -> Void
    private var session: PhotogrammetrySession?
    static let minimum = 6
    static var supported: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        PhotogrammetrySession.isSupported
        #endif
    }
    static var maximum: Int {
        supported ? min(80, PhotogrammetrySession.limits.maximumNumberOfInputImages) : 80
    }

    private func checkConditions() throws {
        try Task.checkCancellation()
        if ProcessInfo.processInfo.thermalState == .critical {
            throw CaptureError("This iPhone is too hot to reconstruct the object. Let it cool down before trying again.")
        }
    }

    func build(_ items: [PhotosPickerItem], longestSideCM: Double?, report: @escaping Report) async throws -> VoxelScan.Prepared {
        guard items.count >= Self.minimum, items.count <= Self.maximum else {
            throw CaptureError("Select at least six overlapping photos of the same object.")
        }
        guard Self.supported else { throw CaptureError("This iPhone cannot build 3D models from photos.") }
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appending(path: "Object-\(UUID().uuidString)", directoryHint: .isDirectory)
        let images = folder.appending(path: "Photos", directoryHint: .isDirectory)
        let output = folder.appending(path: "Object.usdz")
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: protection)
        defer { try? manager.removeItem(at: folder) }
        try manager.createDirectory(at: images, withIntermediateDirectories: false, attributes: protection)
        var remaining = 600_000_000
        for (i, item) in items.enumerated() {
            try checkConditions()
            await report(Status(message: "Preparing photo \(i + 1) of \(items.count)", fraction: Double(i) / Double(items.count)))
            guard let photo = try await item.loadTransferable(type: ObjectPhoto.self) else {
                throw CaptureError("A selected photo could not be loaded. Check that the originals are available in Photos.")
            }
            try Task.checkCancellation()
            remaining -= photo.bytes.count
            guard remaining >= 0 else { throw CaptureError("The selection exceeds 600 MB. Try fewer photos.") }
            let url = images.appending(path: String(format: "%03d", i) + "." + photo.suffix)
            try photo.bytes.write(to: url, options: [.completeFileProtection, .withoutOverwriting])
        }
        try checkConditions()
        await report(Status(message: "Matching camera angles…"))
        try await withTaskCancellationHandler {
            try await reconstruct(images: images, output: output, report: report)
        } onCancel: {
            Task { await self.cancelSession() }
        }
        try checkConditions()
        try manager.removeItem(at: images)
        await report(Status(message: "Preparing the coloured mesh…"))
        return try PhotoModel.read(output, longestSideCM: longestSideCM)
    }

    private func cancelSession() { session?.cancel() }

    private func reconstruct(images: URL, output: URL, report: Report) async throws {
        var configuration = PhotogrammetrySession.Configuration()
        configuration.isObjectMaskingEnabled = true
        let active = try PhotogrammetrySession(input: images, configuration: configuration)
        session = active
        defer {
            if active.isProcessing { active.cancel() }
            session = nil
        }
        try Task.checkCancellation()
        try active.process(requests: [.modelFile(url: output, detail: .reduced)])
        var completed = false
        for try await event in active.outputs {
            try checkConditions()
            switch event {
            case .requestProgress(_, let fraction):
                await report(Status(message: "Building the 3D model…", fraction: fraction))
            case .requestError(_, let error): throw error
            case .requestComplete(_, .modelFile): completed = true
            case .processingComplete:
                guard completed, FileManager.default.fileExists(atPath: output.path) else {
                    throw CaptureError("No model was produced. Try more overlapping views in even light.")
                }
                return
            case .processingCancelled: throw CancellationError()
            default: break
            }
        }
        throw CaptureError("Reconstruction stopped before the model was complete.")
    }
}
