import StudioKit
import SwiftUI

struct TerrainImport: Identifiable, Sendable {
    let id = UUID()
    let source: Project
    let map: TerrainColumnMap
    let relief: CGImage

    @concurrent static func prepare(_ url: URL, source: Project) async throws -> TerrainImport {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let map = try TerrainColumnMap(contentsOf: url)
        let side = min(768, map.width)
        let rgba = try map.overviewRGBA(side: side)
        guard let provider = CGDataProvider(data: rgba as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: side*4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw StudioError(String(localized: "Could not display the terrain overview.")) }
        return TerrainImport(source: source, map: map, relief: image)
    }

    @concurrent func measure(_ region: TerrainRegion, cellCM: Int) async throws -> TerrainColumnMap.Estimate {
        try await Task.sleep(for: .milliseconds(65))
        return try map.estimate(region,cellCM:cellCM)
    }

    @concurrent func load(_ estimate: TerrainColumnMap.Estimate) async throws -> Project {
        var next = try map.importing(into: source, region: estimate.region)
        next["cell"] = Double(estimate.cellCM)
        next.partitioned = estimate.needsPartitioning ? true : nil
        return next
    }
}

struct TerrainRegionSheet: View {
    let input: TerrainImport
    let apply: (Project) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var x: String
    @State private var z: String
    @State private var size: String
    @State private var preferredCell = 100
    @State private var estimate: TerrainColumnMap.Estimate?
    @State private var importing = false
    @State private var issue: String?

    init(input: TerrainImport, apply: @escaping (Project) throws -> Void) {
        self.input = input
        self.apply = apply
        // A new sheet owns one initial selection. Start large maps with a
        // manageable centre tile and leave smaller maps completely selected.
        let width = input.map.width
        let edge = width > 513 ? 256 : width
        _x = State(initialValue: String((width-edge)/2))
        _z = State(initialValue: String((width-edge)/2))
        _size = State(initialValue: String(edge))
    }

    private var selection: TerrainRegion? {
        guard let x = Int(x), let z = Int(z), let edge = Int(size) else { return nil }
        let region = TerrainRegion(x: x, z: z, width: edge)
        return region.fits(in: input.map.width) ? region : nil
    }

    private struct Request: Equatable {
        let selection: TerrainRegion?
        let cell: Int
    }

    private var cellSizes: [Int] { selection?.cellSizesCM ?? [100] }
    private var cell: Int { cellSizes.contains(preferredCell) ? preferredCell : 100 }

    private var current: TerrainColumnMap.Estimate? {
        estimate?.region == selection && estimate?.cellCM == cell ? estimate : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("Import Terrain Region").font(.title2.bold())
                Spacer()
                Text(verbatim: input.map.name).lineLimit(1).truncationMode(.middle)
                Text(verbatim: "\(input.map.width) × \(input.map.width)").foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 20) {
                overview
                VStack(alignment: .leading, spacing: 12) {
                    Text("Source coordinates").font(.headline)
                    Text("Click or drag to centre the square. X increases to the right and Z increases downwards.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        entry("Start X", value: $x)
                        entry("Start Z", value: $z)
                        entry("Width (m)", value: $size)
                    }
                    HStack {
                        ForEach([64,128,256].filter { $0 < input.map.width }, id: \.self) { width in
                            Button("\(width) m") { resize(to: width) }
                        }
                        if input.map.width <= 1024 {
                            Button("Full map") { resize(to: input.map.width) }
                        } else {
                            Button("Centre") { centre(x: input.map.width/2, z: input.map.width/2) }
                        }
                    }.controlSize(.small)
                    Divider()
                    Picker("Voxel edge",selection:Binding(get:{ cell },set:{ preferredCell = $0 })) {
                        ForEach(cellSizes,id: \.self) { edge in
                            Text(verbatim: "\(edge) cm").tag(edge)
                        }
                    }
                    figures
                }.frame(width: 278, alignment: .leading).font(.callout)
            }.disabled(importing)
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(importing)
                Spacer()
                if importing { ProgressView().controlSize(.small) }
                Button("Import Region") { load() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(importing || current?.canImport != true)
            }
        }
        .padding(22)
        .frame(width: 710)
        .interactiveDismissDisabled(importing)
        .task(id: Request(selection: selection, cell: cell)) {
            issue = nil
            guard let selection else { estimate = nil; return }
            do {
                let value = try await input.measure(selection,cellCM:cell)
                try Task.checkCancellation()
                estimate = value
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func entry(_ title: LocalizedStringKey, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption)
            TextField(title, text: value).labelsHidden().textFieldStyle(.roundedBorder)
                .monospacedDigit().onSubmit { if current != nil { load() } }
        }
    }

    private var overview: some View {
        let side: CGFloat = 368
        let scale = side / CGFloat(input.map.width)
        return ZStack(alignment: .topLeading) {
            Image(decorative: input.relief, scale: 1)
                .resizable().interpolation(.none).frame(width: side,height: side)
            if let selection {
                let box = CGRect(x: CGFloat(selection.x)*scale, y: CGFloat(selection.z)*scale,
                                 width: CGFloat(selection.width)*scale, height: CGFloat(selection.width)*scale)
                Path { path in
                    path.addRect(CGRect(x:0,y:0,width:side,height:side))
                    path.addRect(box)
                }.fill(.black.opacity(0.27), style: FillStyle(eoFill:true))
                Rectangle().strokeBorder(.black.opacity(0.55),lineWidth:4)
                    .overlay(Rectangle().strokeBorder(.white,lineWidth:2))
                    .frame(width: max(2,box.width),height:max(2,box.height))
                    .offset(x:box.minX,y:box.minY)
            }
        }
        .frame(width:side,height:side)
        .clipShape(RoundedRectangle(cornerRadius:Theme.Radius.selection))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance:0).onChanged { event in
            centre(x: Int(event.location.x/scale),z: Int(event.location.y/scale))
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Terrain region overview")
        .accessibilityValue("X \(x), Z \(z), \(size) metres")
    }

    @ViewBuilder private var figures: some View {
        if let current {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Occupied cells", value: current.occupiedCells.formatted())
                LabeledContent("Height range", value: "\(metres(current.minimumCM)) – \(metres(current.maximumCM)) m")
                LabeledContent("Protected columns", value: current.protectedColumns.formatted())
                if let litres = current.initialWaterLitres {
                    LabeledContent("Initial water", value: "\(litres.formatted()) L")
                    Text("Blue marks water. The octree stores solid ground only.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if current.exceedsHeightLimit {
                    Text("The ground exceeds 1,024 cells vertically. Choose a larger voxel edge.").foregroundStyle(.orange)
                } else if current.exceedsFileLimit {
                    Text("Select a smaller area to fit the 4 GiB file limit.").foregroundStyle(.orange)
                } else if current.occupiedCells == 0 {
                    Text("No solid cells at this resolution. Move or enlarge the square.").foregroundStyle(.orange)
                } else if current.needsPartitioning {
                    Label("Partitioned bake enabled",systemImage:"square.grid.3x3")
                }
            }.monospacedDigit().fixedSize(horizontal:false, vertical:true)
        } else if selection == nil {
            Text("Keep the square inside the map. Use a width of 1 to 1,024 metres.")
                .foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func metres(_ cm: Int) -> String {
        (Double(cm)/100).formatted(.number.precision(.fractionLength(0...2)))
    }

    private func resize(to width: Int) {
        let previous = selection
        size = String(width)
        centre(x: previous.map { $0.x + $0.width/2 } ?? input.map.width/2,
               z: previous.map { $0.z + $0.width/2 } ?? input.map.width/2)
    }

    private func centre(x: Int, z: Int) {
        guard let width = Int(size), (1...min(1024,input.map.width)).contains(width) else { return }
        let maximum = input.map.width - width
        self.x = String(min(maximum,max(0,x - width/2)))
        self.z = String(min(maximum,max(0,z - width/2)))
    }

    private func load() {
        guard !importing, let current, current.canImport else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                let next = try await input.load(current)
                try apply(next)
                dismiss()
            } catch { issue = error.localizedDescription }
        }
    }
}
