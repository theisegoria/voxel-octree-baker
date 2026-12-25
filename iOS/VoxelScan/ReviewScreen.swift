import CompanionFormat
import SwiftUI

/// Screen 4: the coloured mesh on a turntable, its palette and figures, the class filter, and Export.
struct ReviewScreen: View {
    private let session: ScanSession?
    private let object: VoxelScan.Prepared?
    @Environment(CaptureStore.self) private var store
    @State private var yaw = 0.6
    @State private var exporting = false
    @State private var savedObject: StoredScan?

    init(session: ScanSession) {
        self.session = session
        object = nil
    }

    init(object: VoxelScan.Prepared, saved: StoredScan? = nil) {
        session = nil
        self.object = object
        _savedObject = State(initialValue: saved)
    }

    var body: some View {
        @Bindable var store = store
        List {
            if let scan = session?.prepared ?? object {
                Section {
                    Turntable(scan: scan, yaw: yaw)
                        .id(scan.studio.droppedClasses)
                        .frame(maxWidth: .infinity)
                        .aspectRatio(1, contentMode: .fit)
                        .listRowInsets(EdgeInsets())
                    Slider(value: $yaw, in: 0...(2 * .pi)) { Text("Turn") }
                        .accessibilityIdentifier("review.turn")
                    NavigationLink {
                        PhoneBakeScreen(scan: scan)
                    } label: {
                        Label("Voxelise on iPhone", systemImage: "cube.fill")
                    }
                    .disabled(session?.filtering == true)
                    .accessibilityIdentifier("review.voxelise")
                }
                Section("Scan") {
                    row("Triangles", scan.studio.triangleCount.formatted(), id: "review.triangles")
                    if let before = scan.studio.decimatedFrom {
                        LabeledContent("Before thinning", value: before.formatted())
                    }
                    LabeledContent(scan.studio.mode == .object ? String(localized:"Estimated size") : String(localized:"Size"), value: Self.size(scan.studio.boundsM))
                    row("Suggested cell", String(localized:"\(scan.studio.suggestedCellCm) cm"), id: "review.cell")
                    LabeledContent("Closed surface", value: scan.studio.closed ? String(localized:"Yes") : String(localized:"No"))
                    if scan.unseen > 0 {
                        LabeledContent("Triangles no keyframe saw", value: scan.unseen.formatted())
                    }
                }
                Section("Colours") {
                    if scan.faceColours != nil {
                        Text("The preview, iPhone bake and export keep each triangle’s original colour. The swatches and error below describe the fallback palette.")
                            .font(.callout)
                            .accessibilityIdentifier("review.faceColours")
                    }
                    row("Palette", String(localized:"\(scan.studio.paletteSize) colours"), id: "review.palette")
                    LabeledContent("Colour error", value: String(localized:"mean \(Self.error(scan.studio.colorErrorMean)), 95% \(Self.error(scan.studio.colorError95))"))
                    Swatches(palette: scan.palette)
                }
                if let session, !session.classCounts.isEmpty {
                    Section {
                        ForEach(session.classCounts.keys.sorted(), id: \.self) { value in
                            Toggle(isOn: Binding(get: { !session.droppedClasses.contains(value) }, set: { keep in
                                Task { await session.setClass(value, kept: keep) }
                            })) {
                                LabeledContent(MeshClassName.name(value), value: (session.classCounts[value] ?? 0).formatted())
                            }
                            .disabled(exporting || !session.canToggleClass(value))
                            .accessibilityIdentifier("review.class.\(value)")
                        }
                    } header: {
                        Text("Keep")
                    } footer: {
                        if session.filtering {
                            ProgressView("Updating surfaces…")
                        } else if let message = session.filterError {
                            Text(message).foregroundStyle(.red)
                        } else {
                            Text("Keep at least one surface type. Turn off a type to leave it out of the export.")
                        }
                    }
                }
                Section {
                    if let item = session?.savedScan ?? savedObject {
                        Label("Saved as \(item.name)", systemImage: "checkmark.circle")
                            .accessibilityIdentifier("review.saved")
                        ScanShareButton(scan: item).accessibilityIdentifier("review.send")
                    } else {
                        Button {
                            exporting = true
                            Task {
                                if let session {
                                    await session.export(to: store)
                                } else {
                                    savedObject = await ScanSession.export(scan, capabilities: ["photogrammetry"], to: store)
                                }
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
                .disabled(session?.filtering == true)
            }
        }
        .alert("Could not save", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") { store.message = nil }
        } message: {
            Text(store.message ?? "")
        }
    }

    /// A titled figure that reads as one element with a value.
    private func row(_ title: LocalizedStringKey, _ value: String, id: String) -> some View {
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
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(image, scale: 1, label: Text("The scanned mesh in its colours"))
                    .resizable().interpolation(.medium).accessibilityIdentifier("review.mesh")
            } else {
                ProgressView()
            }
        }
        .task(id: yaw) {
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled else { return }
            let frame = await Self.render(scan, yaw: Float(yaw))
            if !Task.isCancelled { image = frame }
        }
    }

    @concurrent private static func render(_ scan: VoxelScan.Prepared, yaw: Float) async -> CGImage? {
        let size = 320
        let pixels = MeshPreview.render(scan, yaw: yaw, width: size, height: size)
        return PixelImage.opaque(rgba: pixels, width: size, height: size)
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
