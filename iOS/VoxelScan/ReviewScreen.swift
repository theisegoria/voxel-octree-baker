import CompanionFormat
import SwiftUI

/// Screen 4: the coloured mesh on a turntable, its palette and figures, the class filter, and Export.
struct ReviewScreen: View {
    let session: ScanSession
    @Environment(CaptureStore.self) private var store
    @State private var yaw = 0.6
    @State private var exporting = false

    var body: some View {
        @Bindable var store = store
        List {
            if let scan = session.prepared {
                Section {
                    Turntable(scan: scan, yaw: yaw)
                        .frame(maxWidth: .infinity)
                        .aspectRatio(1, contentMode: .fit)
                        .listRowInsets(EdgeInsets())
                    Slider(value: $yaw, in: 0...(2 * .pi)) { Text("Turn") }
                        .accessibilityIdentifier("review.turn")
                }
                Section("Scan") {
                    row("Triangles", scan.studio.triangleCount.formatted(), id: "review.triangles")
                    if let before = scan.studio.decimatedFrom {
                        LabeledContent("Before thinning", value: before.formatted())
                    }
                    LabeledContent("Size", value: Self.size(scan.studio.boundsM))
                    row("Suggested cell", "\(scan.studio.suggestedCellCm) cm", id: "review.cell")
                    LabeledContent("Closed surface", value: scan.studio.closed ? "Yes" : "No")
                    if scan.unseen > 0 {
                        LabeledContent("Triangles no keyframe saw", value: scan.unseen.formatted())
                    }
                }
                Section("Colours") {
                    row("Palette", "\(scan.studio.paletteSize) colours", id: "review.palette")
                    LabeledContent("Colour error", value: "mean \(Self.error(scan.studio.colorErrorMean)), 95% \(Self.error(scan.studio.colorError95))")
                    Swatches(palette: scan.palette)
                }
                if !session.classCounts.isEmpty {
                    Section {
                        ForEach(session.classCounts.keys.sorted(), id: \.self) { value in
                            Toggle(isOn: Binding(get: { !session.droppedClasses.contains(value) }, set: { keep in
                                if keep { session.droppedClasses.remove(value) } else { session.droppedClasses.insert(value) }
                                Task { await session.prepare() }
                            })) {
                                LabeledContent(MeshClassName.name(value), value: (session.classCounts[value] ?? 0).formatted())
                            }
                            .accessibilityIdentifier("review.class.\(value)")
                        }
                    } header: {
                        Text("Keep")
                    } footer: {
                        Text("Turn a kind of surface off to leave it out of the export. A room without its ceiling is easier to look into.")
                    }
                }
                Section {
                    if let url = session.exported {
                        Label("Saved as \(url.deletingPathExtension().lastPathComponent)", systemImage: "checkmark.circle")
                            .accessibilityIdentifier("review.saved")
                        ShareLink("Send", item: url).accessibilityIdentifier("review.send")
                    } else {
                        Button {
                            exporting = true
                            Task {
                                await session.export(to: store)
                                exporting = false
                            }
                        } label: {
                            if exporting { ProgressView() } else { Text("Export") }
                        }
                        .disabled(exporting)
                        .accessibilityIdentifier("review.export")
                    }
                } footer: {
                    Text("Export saves a .voxelscan bundle on this iPhone. Send shares it, for example by AirDrop to your Mac. No camera pictures are in the bundle.")
                }
            }
        }
        .alert("Could not save", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") { store.message = nil }
        } message: {
            Text(store.message ?? "")
        }
    }

    /// A titled figure that reads as one element with a value.
    private func row(_ title: String, _ value: String, id: String) -> some View {
        LabeledContent(title, value: value)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(value)
            .accessibilityIdentifier(id)
    }

    static func size(_ bounds: VoxelScan.Bounds) -> String {
        (0..<3).map { (bounds.max[$0] - bounds.min[$0]).formatted(.number.precision(.fractionLength(2))) }.joined(separator: " × ") + " m"
    }

    static func error(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(3))) }
}

private struct Turntable: View {
    let scan: VoxelScan.Prepared
    let yaw: Double

    var body: some View {
        let size = 320
        let pixels = MeshPreview.render(scan.mesh, palette: scan.palette, assignment: scan.assignment, yaw: Float(yaw), width: size, height: size)
        if let image = PixelImage.opaque(rgba: pixels, width: size, height: size) {
            Image(decorative: image, scale: 1).resizable().interpolation(.medium)
                .accessibilityLabel("The scanned mesh in its colours").accessibilityIdentifier("review.mesh")
        }
    }
}

private struct Swatches: View {
    let palette: [SIMD3<UInt8>]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 22), spacing: 4)], spacing: 4) {
            ForEach(palette.indices, id: \.self) { index in
                let colour = palette[index]
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(.sRGB, red: Double(colour.x) / 255, green: Double(colour.y) / 255, blue: Double(colour.z) / 255))
                    .frame(height: 22)
                    .accessibilityLabel("Red \(colour.x), green \(colour.y), blue \(colour.z)")
            }
        }
        .accessibilityIdentifier("review.swatches")
    }
}
