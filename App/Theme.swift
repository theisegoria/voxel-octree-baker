import SwiftUI
import UniformTypeIdentifiers
import StudioKit

extension Notification.Name {
    static let studioWorkspace = Notification.Name(Studio.identifier + ".workspace")
}

enum Theme {
    static let accent = Color.studio
    static let accentDark = color(StudioPalette.dark)
    static let accentLight = color(StudioPalette.light)
    static let accentTint = color(StudioPalette.tint)
    static let ink = Color.primary
    static let ink2 = Color.secondary
    static let ink3 = Color(nsColor: .tertiaryLabelColor)
    static let separator = Color(nsColor: .separatorColor)
    static let panel = Color(nsColor: .controlBackgroundColor)
    static let viewportBackground = color(0x17181D)
    static let viewportPanel = color(0x1B1C21)
    static let hudFill = color(0x2A2B33)
    static let hudText = color(0xF4F4F6)
    static let hudSecondary = color(0xE8E8EE)
    static let gridLine = Color.white.opacity(0.08)
    static let actionFill = StudioPalette.lightOnDark ? accentDark : accent
    static let actionLabel = StudioPalette.lightOnDark ? Color.white : color(0x1D1D22)
    enum Spacing {
        static let content: CGFloat = 8
        static let inspector: CGFloat = 14
        static let row: CGFloat = 36
        static let section: CGFloat = 40
    }
    enum Size {
        static let sidebar: CGFloat = 170
        static let inspector: CGFloat = 230
        static let hud: CGFloat = 20
        static let chip: CGFloat = 19
    }
    enum Radius {
        static let viewportPanel: CGFloat = 10
        static let card: CGFloat = 10
        static let selection: CGFloat = 8
    }
    static func color(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

struct StudioCommands: Commands {
    @Environment(\.newDocument) private var makeDocument
    @Environment(\.openDocument) private var openDocument
    @State private var importing = false
    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Open Demo") { makeDocument(StudioDocument()) }
                .keyboardShortcut("d", modifiers: [.option,.command])
        }
        CommandGroup(after:.importExport) {
            Button("Import Capture…") { importCapture() }
                .disabled(importing)
        }
    }

    private func importCapture() {
        let source = NSOpenPanel()
        source.allowedContentTypes = [UTType(importedAs:Engine.scanType,conformingTo:.package)]
        source.treatsFilePackagesAsDirectories = false
        source.message = String(localized:"Choose a Voxel Scan capture from iPhone.")
        guard source.runModal() == .OK, let capture = source.url else { return }
        let output = NSSavePanel()
        output.directoryURL = capture.deletingLastPathComponent()
        output.nameFieldStringValue = capture.deletingPathExtension().lastPathComponent + "." + Studio.projectExtension
        output.allowedContentTypes = StudioDocument.readableContentTypes
        output.message = String(localized:"Save a new project beside the capture to keep its relative reference.")
        guard output.runModal() == .OK, let destination = output.url else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                try await Self.convert(capture,to:destination)
                try await openDocument(at:destination)
            } catch { NSAlert(error:error).runModal() }
        }
    }

    @concurrent private static func convert(_ capture:URL,to destination:URL) async throws {
        let reading = capture.startAccessingSecurityScopedResource()
        let writing = destination.startAccessingSecurityScopedResource()
        defer {
            if reading { capture.stopAccessingSecurityScopedResource() }
            if writing { destination.stopAccessingSecurityScopedResource() }
        }
        try Engine.importScan(capture,to:destination)
    }
}

extension View {
    func primaryStudioAction() -> some View {
        self.buttonStyle(.borderedProminent).tint(Theme.actionFill).foregroundStyle(Theme.actionLabel)
    }
}

struct StudioHUD: View {
    let text: String
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        Text(text).font(.caption.weight(.medium)).foregroundStyle(Theme.hudText)
            .padding(.horizontal, 8).frame(minHeight: Theme.Size.hud)
            .background(Theme.hudFill, in: Capsule())
            .overlay(Capsule().stroke(Theme.hudText.opacity(contrast == .increased ? 0.8 : 0.12)))
    }
}
