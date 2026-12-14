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
            Button("Import Capture…") { convertSource(.capture) }
                .disabled(importing)
            Button("Import Portable Recipe…") { convertSource(.recipe) }
                .disabled(importing)
        }
    }

    private enum Input: Sendable { case capture, recipe }

    private func convertSource(_ kind:Input) {
        let source = NSOpenPanel()
        source.treatsFilePackagesAsDirectories = false
        switch kind {
        case .capture:
            source.allowedContentTypes = [UTType(importedAs:Engine.scanType,conformingTo:.package)]
            source.message = String(localized:"Choose a Voxel Scan capture from iPhone.")
        case .recipe:
            source.allowedContentTypes = [UTType(exportedAs:Engine.recipeType,conformingTo:.json)]
            source.message = String(localized:"Choose a portable recipe with its original mesh nearby.")
        }
        guard source.runModal() == .OK, let file = source.url else { return }
        let output = NSSavePanel()
        output.directoryURL = file.deletingLastPathComponent()
        output.nameFieldStringValue = file.deletingPathExtension().lastPathComponent + "." + Studio.projectExtension
        output.allowedContentTypes = StudioDocument.readableContentTypes
        output.message = kind == .capture
            ? String(localized:"Save a new project beside the capture to keep its relative reference.")
            : String(localized:"The new project will include the checked mesh and bake settings.")
        guard output.runModal() == .OK, let destination = output.url else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                try await Self.convert(kind,file:file,to:destination)
                try await openDocument(at:destination)
            } catch { NSAlert(error:error).runModal() }
        }
    }

    @concurrent private static func convert(_ kind:Input,file:URL,to destination:URL) async throws {
        let reading = file.startAccessingSecurityScopedResource()
        let writing = destination.startAccessingSecurityScopedResource()
        defer {
            if reading { file.stopAccessingSecurityScopedResource() }
            if writing { destination.stopAccessingSecurityScopedResource() }
        }
        switch kind {
        case .capture: try Engine.importScan(file,to:destination)
        case .recipe: try Engine.importRecipe(file,to:destination)
        }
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
