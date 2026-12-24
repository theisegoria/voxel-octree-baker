import CompanionFormat
import SVOReader
import SwiftUI
import UniformTypeIdentifiers
import simd

struct BakedScan: Transferable {
    let file: OctreeFile
    let name: String
    static let type = UTType(importedAs: "io.github.theisegoria.voxeloctreebaker.svo", conformingTo: .data)

    var data: Data { file.withBytes { Data($0) } }
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: type) { $0.data }
            .suggestedFileName { $0.name + ".svo" }
    }
}

struct PhoneBakeScreen: View {
    let scan: VoxelScan.Prepared
    @State private var millimetres: Int
    @State private var result: BakedScan?
    @State private var failure: String?
    @State private var exporting = false
    @State private var savedName: String?
    @State private var exportError: String?
    @State private var inside = true

    init(scan: VoxelScan.Prepared) {
        self.scan = scan
        _millimetres = State(initialValue: scan.studio.suggestedCellCm * 10)
    }

    private var choices: [Int] {
        (scan.studio.mode == .object ? [2, 5] : []) + ScanGeometry.cellChoicesCm.map { $0 * 10 }
    }

    var body: some View {
        List {
            Section {
                Picker("Cell size", selection: $millimetres) {
                    ForEach(choices, id: \.self) { size in
                        Text("\(size)").tag(size)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("bake.size")
            } header: {
                Text("Cell size in millimetres")
            } footer: {
                Text("Smaller cells show finer detail and take longer to bake. Only the scanned surfaces are filled.")
            }
            if let result, result.file.cellSize == Float(millimetres) / 1000 {
                let room = scan.studio.mode == .room && (result.file.occupiedMaximum &- result.file.occupiedMinimum).min() >= 6
                Section {
                    VoxelThumbnail(file: result.file, inside: room && inside)
                        .id(ObjectIdentifier(result.file))
                        .aspectRatio(1, contentMode: .fit)
                        .listRowInsets(EdgeInsets())
                    if room {
                        Picker("Preview", selection: $inside) {
                            Text("Inside").tag(true)
                            Text("Outside").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("bake.viewpoint")
                    }
                    LabeledContent("Occupied cells", value: result.file.leafCount.formatted())
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Occupied cells")
                        .accessibilityValue(result.file.leafCount.formatted())
                        .accessibilityIdentifier("bake.count")
                    LabeledContent("File size", value: Int64(result.file.byteCount).formatted(.byteCount(style: .file)))
                }
                Section {
                    Button("Save to Files", systemImage: "folder") { exporting = true }
                        .accessibilityIdentifier("bake.save")
                    ShareLink(item: result, preview: SharePreview(result.name, image: Image(systemName: "cube"))) {
                        Label("Share octree", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("bake.share")
                    if let savedName { Label("Saved \(savedName)", systemImage: "checkmark.circle") }
                    if let exportError { Text(exportError).foregroundStyle(.red) }
                } footer: {
                    Text("Open the .svo file in Voxel View or the Mac baker. It contains the shape and colours of your scan.")
                }
            } else if let failure {
                ContentUnavailableView("Couldn’t voxelise", systemImage: "cube", description: Text(failure))
            } else {
                ProgressView("Voxelising on this iPhone…")
                    .frame(maxWidth: .infinity)
                    .padding()
            }
        }
        .navigationTitle("Voxelise")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: millimetres) { await bake(size: millimetres) }
        .fileExporter(isPresented: $exporting, item: result, contentTypes: [BakedScan.type], defaultFilename: result?.name) { outcome in
            savedName = nil
            exportError = nil
            switch outcome {
            case .success(let url): savedName = url.lastPathComponent
            case .failure(let error): exportError = error.localizedDescription
            }
        }
    }

    private func bake(size: Int) async {
        guard result?.file.cellSize != Float(size) / 1000 else { return }
        result = nil
        failure = nil
        savedName = nil
        exportError = nil
        do {
            let file = try await PhoneBake.make(scan, millimetres: size)
            try Task.checkCancellation()
            result = BakedScan(file: file, name: "\(scan.studio.mode.rawValue.capitalized) \(size)mm")
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private struct VoxelThumbnail: View {
    let file: OctreeFile
    let inside: Bool
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(image, scale: 1, label: Text("Voxelised surface"))
                    .resizable().interpolation(.none)
                    .accessibilityIdentifier("bake.preview")
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: inside) {
            image = nil
            let rendered = await Self.render(file, inside: inside)
            if !Task.isCancelled { image = rendered }
        }
    }

    @concurrent private static func render(_ file: OctreeFile, inside: Bool) async -> CGImage? {
        var camera = OrbitCamera.framing(file)
        if inside {
            // Aim from an upper corner at the lower centre. Only the camera
            // moves, so the ceiling and near walls remain in the exported file.
            let low = SIMD3<Float>(file.occupiedMinimum)
            let extent = SIMD3<Float>(file.occupiedMaximum) + 1 - low
            let eye = low + extent * SIMD3(0.82, 0.84, 0.84)
            let target = low + extent * SIMD3(0.5, 0.3, 0.5)
            let offset = eye - target
            camera = OrbitCamera(target: target, distance: simd_length(offset),
                                 yaw: atan2(offset.x, offset.z), pitch: atan2(offset.y, hypot(offset.x, offset.z)),
                                 verticalFieldOfView: .pi * 0.47)
        } else {
            camera.distance *= 0.5 // The standard viewer fits a portrait screen. This frame is square.
        }
        let size = 224
        let pixels = OctreeRenderer.image(of: file, camera: camera, width: size, height: size)
        return PixelImage.opaque(rgba: pixels, width: size, height: size)
    }
}
