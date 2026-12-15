import StudioKit
import SwiftUI
import UniformTypeIdentifiers

struct IrradianceSheet: View {
    let project: Project
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var referenceMode = false
    @State private var referenceName = ""
    @State private var field: VoxelLightField?
    @State private var name = ""
    @State private var gains = [Float]()
    @State private var layer = 0
    @State private var result: VoxelIrradiance?
    @State private var image: CGImage?
    @State private var worker: Task<Void,Never>?
    @State private var issue: String?
    @State private var saved: String?
    @State private var saving = false
    private static let resolution = 320

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Sample Light Field").font(.title2.bold())
                Spacer()
                Button("Choose Field…", systemImage: "folder") { referenceMode = false; choosing = true }
                    .disabled(worker != nil)
            }
            HStack(alignment: .top, spacing: 20) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Theme.viewportBackground)
                    if let image {
                        Image(decorative: image, scale: 1)
                            .resizable().interpolation(.none)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else if worker == nil {
                        Image(systemName: "cube.transparent").font(.system(size: 60)).foregroundStyle(.white.opacity(0.65))
                    }
                    if worker != nil {
                        ProgressView(saving ? "Writing files…" : referenceMode ? "Comparing samples…" : "Sampling cells…")
                            .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .frame(width: 288, height: 288)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Irradiance preview")
                VStack(alignment: .leading, spacing: 12) {
                    if let field {
                        Text(verbatim: name).lineLimit(1).truncationMode(.middle).font(.headline)
                        Text("NLGT v\(field.version) · \(field.layers) layers")
                            .font(.caption).foregroundStyle(.secondary)
                        if field.version == 3 {
                            Text("Uses the base geometry state.").font(.caption)
                        }
                        controls
                        if let report = result?.report {
                            Divider()
                            LabeledContent("Sampled cells", value: report.sampled.formatted())
                            LabeledContent("Outside field", value: report.outside.formatted())
                            LabeledContent("Peak channel", value: report.peak.formatted(.number.precision(.significantDigits(1...5))))
                            if report.outside > 0 {
                                Text("Stripes mark uncovered cells.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text("Choose a .nlight file from Neural Light Studio. Both scenes must use the same axes, origin and scale in metres.")
                        Text("The baker samples the centre and surface normal of each occupied voxel. Layer gains apply before export.")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .monospacedDigit()
            }
            Text("The preview compresses brightness for display. The saved file keeps linear RGB values and marks cells outside the field.")
                .fixedSize(horizontal: false, vertical: true).font(.callout).foregroundStyle(.secondary)
            if let result, result.report.fieldVersion < 3 {
                comparisonPanel(result.report.comparison)
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let saved {
                Label("Saved \(saved)", systemImage: "checkmark.circle").lineLimit(1).truncationMode(.middle)
            }
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Spacer()
                Button("Save Lit Octree…", systemImage: "square.and.arrow.down") { save() }
                    .disabled(result == nil || worker != nil)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 620).padding(22)
        .interactiveDismissDisabled(saving)
        .onDisappear { worker?.cancel() }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [UTType(filenameExtension: referenceMode ? "f32" : "nlight") ?? .data]) { selection in
            do {
                let url = try selection.get()
                if referenceMode { compare(url) } else { sample(url) }
            }
            catch { issue = error.localizedDescription }
        }
    }

    private func comparisonPanel(_ check: VoxelIrradiance.Comparison?) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("Compare Samples…", systemImage: "chart.bar") {
                        referenceMode = true
                        choosing = true
                    }.disabled(worker != nil)
                    if check != nil {
                        Text(verbatim: referenceName).lineLimit(1).truncationMode(.middle)
                    } else {
                        Text("Choose the full .f32 reference from the same static lighting project.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let check {
                    HStack(spacing: 22) {
                        LabeledContent("Matched receivers", value: "\(check.matched) / \(check.heldOut)")
                        LabeledContent("Field RMS", value: check.field.rmsRGBDistance.formatted(.number.precision(.significantDigits(1...4))))
                        LabeledContent("Voxel RMS", value: check.voxel.rmsRGBDistance.formatted(.number.precision(.significantDigits(1...4))))
                    }.monospacedDigit()
                    Text("Both errors use the same matched validation samples. Lighting.json includes the coverage and errors.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.font(.callout)
    }

    private func compare(_ url: URL) {
        guard worker == nil, let current = result else { return }
        issue = nil
        saved = nil
        worker = Task {
            defer { worker = nil }
            do {
                let task = Task.detached(priority: .userInitiated) {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    return try current.comparing(to: url)
                }
                let checked = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: { task.cancel() }
                try Task.checkCancellation()
                result = checked
                referenceName = url.lastPathComponent
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        if gains.indices.contains(layer) {
            Group {
                Picker("Layer", selection: $layer) {
                    ForEach(gains.indices, id: \.self) { i in
                        Text("Layer \(i+1)").tag(i)
                    }
                }
                HStack {
                    Slider(value: Binding(get: { gains.indices.contains(layer) ? gains[layer] : 1 }, set: { value in
                        guard gains.indices.contains(layer) else { return }
                        gains[layer] = value
                        invalidate()
                    }), in: 0...3, step: 0.05) { Text("Gain") }
                    Text(gains[layer], format: .number.precision(.fractionLength(2)))
                }
                HStack {
                    Button("Reset Gains") {
                        gains = Array(repeating: 1, count: gains.count)
                        invalidate()
                    }
                    Button("Resample") { sample(nil) }
                }
            }.disabled(worker != nil)
        }
    }

    private func invalidate() {
        result = nil
        image = nil
        saved = nil
        issue = nil
    }

    private func sample(_ url: URL?) {
        guard worker == nil else { return }
        referenceMode = false
        invalidate()
        if url != nil {
            field = nil
            gains = []
            layer = 0
        }
        let source = field, weights = gains, width = Self.resolution, scene = project
        worker = Task {
            defer { worker = nil }
            do {
                let task = Task.detached(priority: .userInitiated) {
                    let lighting: VoxelLightField
                    if let url {
                        let accessed = url.startAccessingSecurityScopedResource()
                        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                        lighting = try VoxelLightField(contentsOf: url)
                    } else if let source {
                        lighting = source
                    } else { throw CancellationError() }
                    let baked = try VoxelIrradiance(project: scene, field: lighting, gains: url == nil ? weights : nil)
                    return (lighting, baked, try baked.preview(width: width))
                }
                let (loaded, baked, rgba) = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: { task.cancel() }
                try Task.checkCancellation()
                guard let provider = CGDataProvider(data: rgba as CFData),
                      let view = CGImage(width: width, height: width, bitsPerComponent: 8, bitsPerPixel: 32,
                                         bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
                else { throw StudioError("Could not display the irradiance preview.") }
                if let url { name = url.lastPathComponent }
                field = loaded
                gains = baked.report.gains
                result = baked
                image = view
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func save() {
        guard worker == nil, let result else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = project.name + "-Lighting"
        panel.message = String(localized: "Choose a new folder for Scene.svo, Scene.svolight and Lighting.json.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        issue = nil
        saved = nil
        saving = true
        worker = Task {
            defer { worker = nil; saving = false }
            do {
                let task = Task.detached(priority: .userInitiated) { try result.write(to: url) }
                try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                saved = url.lastPathComponent
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
}
