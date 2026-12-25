import StudioKit
import SwiftUI
import UniformTypeIdentifiers

struct CompareViewsSheet: View {
    let project: Project
    let camera: ViewerComparisonCamera
    @Environment(\.dismiss) private var dismiss
    @State private var width = 64
    @State private var includeCamera = true
    @State private var precise = false
    @State private var showingMap = false
    @State private var selectedView: String?
    @State private var completed: Request?
    @State private var result: ViewerComparison?
    @State private var issue: String?

    private struct Request: Equatable {
        let project: Project
        let width: Int
        let camera: ViewerComparisonCamera?
        let precise: Bool
    }
    private var supportsPrecision: Bool { project.metal != true && project.solid != true }

    var body: some View {
        let request = Request(project:project,width:width,camera:includeCamera ? camera : nil,
                              precise:precise && supportsPrecision)
        let report = completed == request ? result : nil
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("Compare Views").font(.title2.bold())
                Spacer()
                Picker("Display", selection: $showingMap) {
                    Text("Summary").tag(false)
                    Text("Depth map").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            HStack(spacing:18) {
                Picker("Rays per side",selection:$width) {
                    ForEach([32,64,128,256,512],id:\.self) { count in Text(count,format:.number).tag(count) }
                }.fixedSize()
                Toggle("Include camera",isOn:$includeCamera)
                Toggle("Precise hits",isOn:$precise).disabled(!supportsPrecision)
            }
            if !supportsPrecision {
                Text("Precise hits require a CPU surface bake. Turn off Metal and Solid interiors.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Group {
                if let report {
                    if showingMap {
                        ComparisonMaps(report: report, selection: $selectedView)
                    } else {
                        ComparisonTable(report: report) { view in
                            selectedView = view
                            showingMap = true
                        }
                    }
                } else if let issue {
                    ContentUnavailableView("Comparison unavailable",systemImage:"exclamationmark.triangle",
                                           description:Text(issue))
                } else {
                    ProgressView("Comparing rays with triangles…")
                }
            }
            .frame(maxWidth:.infinity,minHeight:348)
            if includeCamera {
                switch camera {
                case .orbit:
                    Text("Camera uses the current direction and fits the full grid.")
                        .font(.callout).foregroundStyle(.secondary)
                case .flight:
                    Text("Camera uses a square sample from the current flight position, direction and zoom.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Text("Extra hits can occur at voxel boundaries. Depth errors use matched rays only. A dash means no match.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Button("Save JSON…",systemImage:"square.and.arrow.down") {
                    if let report { save(report.json) }
                }.disabled(report == nil)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(minWidth:800,idealWidth:840,minHeight:562)
        .task(id:request) {
            issue = nil
            result = nil
            completed = nil
            do {
                let validated = try await ViewerComparison.run(request.project,width:request.width,
                                                            precise:request.precise,camera:request.camera)
                try Task.checkCancellation()
                result = validated
                completed = request
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func save(_ data:Data) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = project.name + "-views.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try data.write(to:url,options:.atomic) }
        catch { NSAlert(error:error).runModal() }
    }
}

private struct ComparisonTable: View {
    let report: ViewerComparison
    let openMap: (String) -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:22) {
                LabeledContent("Rays") { Text(report.rays,format:.number) }.fixedSize()
                LabeledContent("Missed") { Text(report.rows.reduce(0) { $0 + $1.missed },format:.number) }.fixedSize()
                LabeledContent("Extra") { Text(report.rows.reduce(0) { $0 + $1.extra },format:.number) }.fixedSize()
            }.font(.callout).monospacedDigit()
            Table(report.rows) {
                TableColumn("View") { row in
                    Button { openMap(row.id) } label: {
                        if row.id.contains(":") { Text("Camera") }
                        else { Text(verbatim: row.id) }
                    }.buttonStyle(.link).help("Show depth map")
                }.width(min:64,ideal:76)
                TableColumn("Matched") { row in Text(row.matched,format:.number) }
                TableColumn("Missed") { row in
                    if row.missed > 0 {
                        Label(row.missed.formatted(),systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                    } else { Text(row.missed,format:.number) }
                }
                TableColumn("Extra") { row in Text(row.extra,format:.number) }
                TableColumn("Mean (mm)") { row in depth(row.meanMetres) }
                TableColumn("P95 (mm)") { row in depth(row.p95Metres) }
                TableColumn("Max (mm)") { row in depth(row.maximumMetres) }
            }.monospacedDigit()
        }
    }

    @ViewBuilder private func depth(_ metres: Double?) -> some View {
        if let metres {
            Text(metres * 1000,format:.number.precision(.fractionLength(0...3)))
        } else {
            Text(verbatim:"—").foregroundStyle(.secondary).accessibilityLabel("No matches")
        }
    }
}

private struct ComparisonMaps: View {
    let report: ViewerComparison
    @Binding var selection: String?

    var body: some View {
        let row = report.rows.first { $0.id == selection }
            ?? report.rows.max { $0.voxelOutliers < $1.voxelOutliers }
        if let row {
            VStack(spacing: 10) {
                HStack {
                    Picker("View", selection: Binding(get: { row.id }, set: { selection = $0 })) {
                        ForEach(report.rows) { item in
                            if item.id.contains(":") { Text("Camera").tag(item.id) }
                            else { Text(verbatim: item.id).tag(item.id) }
                        }
                    }.pickerStyle(.segmented).fixedSize()
                    Spacer()
                    LabeledContent("Voxel errors over 2 cells") {
                        Text(row.voxelOutliers, format: .number).monospacedDigit()
                    }.fixedSize()
                }
                DepthInspector(map: row.map).id(row.id)
                HStack(spacing: 18) {
                    swatch(.withinOneCell, "Up to 1 cell")
                    swatch(.withinTwoCells, "1–2 cells")
                    swatch(.overTwoCells, "Over 2 cells")
                    swatch(.extra, "Extra")
                    swatch(.missed, "Missed")
                    swatch(.empty, "Empty")
                }.font(.callout)
            }
        }
    }

    private func swatch(_ match: ViewerComparison.Match, _ label: LocalizedStringKey) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3)
                .fill(Theme.color(DepthImages.rgb(match))).frame(width: 12, height: 12)
            Text(label)
        }
    }
}

private nonisolated struct DepthImages {
    let voxel: CGImage
    let refined: CGImage?

    static func rgb(_ match: ViewerComparison.Match) -> UInt32 {
        switch match {
        case .empty: 0x101928
        case .withinOneCell: 0x32898D
        case .withinTwoCells: 0x87D5F2
        case .overTwoCells: 0xFFB838
        case .extra: 0xAE89FF
        case .missed: 0xFF566A
        }
    }

    @concurrent static func make(_ map: ViewerComparison.DepthMap) async throws -> Self {
        func render(precise: Bool) throws -> CGImage {
            var pixels = [UInt32]()
            pixels.reserveCapacity(map.samples.count)
            // CLI ray y increases upwards. Core Graphics image rows start at the top.
            for y in 0..<map.width {
                try Task.checkCancellation()
                for x in 0..<map.width {
                    let sample = map.samples[map.rasterIndex(column: x, row: y)]
                    let color = rgb(precise ? sample.preciseMatch : sample.voxelMatch)
                    pixels.append(((color << 8) | 255).bigEndian)
                }
            }
            let data = pixels.withUnsafeBytes { Data($0) }
            guard let provider = CGDataProvider(data: data as CFData),
                  let image = CGImage(width: map.width, height: map.width, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: map.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                    decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
                throw StudioError("Could not display the depth map.")
            }
            return image
        }
        return try Self(voxel: render(precise: false), refined: map.precise ? render(precise: true) : nil)
    }
}

private struct DepthInspector: View {
    let map: ViewerComparison.DepthMap
    @State private var selected: Int?
    @State private var magnified = false
    @State private var images: DepthImages?
    @State private var failed = false
    @FocusState private var focused: Bool?
    private var index: Int { selected ?? map.initialIndex }
    private var x: Int { index % map.width }
    private var y: Int { index / map.width }
    private var column: Int { map.displayColumn(x) }
    private var region: ViewerComparison.DepthMap.Crop { map.crop(around: index, magnified: magnified) }
    private let side: CGFloat = 232

    var body: some View {
        let sample = map.samples[index]
        HStack(spacing: 16) {
            if let images {
                plot(images.voxel, title: "Voxel", match: sample.voxelMatch, precise: false)
                if let refined = images.refined {
                    plot(refined, title: "Precise hits", match: sample.preciseMatch, precise: true)
                }
            } else if failed {
                Text("Could not display the depth map.")
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
            Divider().frame(height: 228)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Stepper(value: Binding(get: { x }, set: { selected = y * map.width + $0 }),
                            in: 0...(map.width - 1)) { Text("X  \(x)") }
                    Stepper(value: Binding(get: { y }, set: { selected = $0 * map.width + x }),
                            in: 0...(map.width - 1)) { Text("Y  \(y)") }
                    Button { magnified.toggle() } label: {
                        Image(systemName: magnified ? "minus.magnifyingglass" : "plus.magnifyingglass")
                    }
                    .accessibilityLabel(magnified ? Text("Show full map") : Text("Magnify selection"))
                    .help(magnified ? Text("Show full map") : Text("Magnify selection"))
                    .disabled(map.width <= 59)
                }
                LabeledContent("Source triangle") {
                    if let face = sample.triangleIndex { Text(face, format: .number.grouping(.never)) }
                    else { Text(verbatim: "—").accessibilityLabel("No matches") }
                }
                reading("Source depth", sample.sourceMetres)
                Divider()
                reading("Voxel depth", sample.distance(precise: false))
                reading("Voxel error", sample.signedError(precise: false))
                if map.precise {
                    Divider()
                    reading("Precise depth", sample.distance(precise: true))
                    reading("Precise error", sample.signedError(precise: true))
                }
                Spacer(minLength: 4)
                Button("Worst voxel error", systemImage: "scope") { selected = map.worst }
                    .disabled(map.worst == nil || map.worst == index)
            }.monospacedDigit().font(.callout).frame(width: 220, height: 234)
        }
        .frame(maxWidth: .infinity)
        .task {
            do {
                let value = try await DepthImages.make(map)
                try Task.checkCancellation()
                images = value
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private func reading(_ label: LocalizedStringKey, _ metres: Float?) -> some View {
        LabeledContent(label) {
            if let metres {
                // Match the summary table's micrometre precision without displaying “-0 mm”.
                let mm = Double(metres) * 1000
                Text("\(abs(mm) < 0.0005 ? 0 : mm, format: .number.precision(.fractionLength(0...3))) mm")
            } else { Text(verbatim: "—").accessibilityLabel("No matches") }
        }
    }

    private func plot(_ image: CGImage, title: LocalizedStringKey, match: ViewerComparison.Match, precise: Bool) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                Text(title).fontWeight(.semibold)
                Text(verbatim: "·")
                Text(status(match))
            }.font(.callout)
            let scale = side / CGFloat(region.size)
            Image(decorative: image, scale: 1).interpolation(.none).resizable()
                .frame(width: scale * CGFloat(map.width), height: scale * CGFloat(map.width))
                .offset(x: -CGFloat(region.left) * scale, y: -CGFloat(region.top) * scale)
                .frame(width: side, height: side, alignment: .topLeading)
                .clipped()
                .overlay {
                    Circle().stroke(.black, lineWidth: 4)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .frame(width: 13, height: 13)
                        .position(x: (CGFloat(column - region.left) + 0.5) * scale, y: (CGFloat(map.width - 1 - y - region.top) + 0.5) * scale)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .onTapGesture { point in
                    if let pixel = map.index(u: point.x / side, v: point.y / side, crop: region) {
                        selected = pixel
                        focused = precise
                    }
                }
        }
        .focusable()
        .focused($focused, equals: precise)
        .onMoveCommand { command in
            switch command {
            case .left where column > 0: selected = y * map.width + map.displayColumn(column - 1)
            case .right where column + 1 < map.width: selected = y * map.width + map.displayColumn(column + 1)
            case .up where y + 1 < map.width: selected = index + map.width
            case .down where y > 0: selected = index - map.width
            default: break
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(Text("\(Text(status(match))) (\(x), \(y))"))
        .accessibilityActions {
            if let worst = map.worst, worst != index {
                Button("Worst voxel error") { selected = worst }
            }
        }
        .help("Click a pixel or use the arrow keys to inspect a ray.")
    }

    private func status(_ match: ViewerComparison.Match) -> LocalizedStringKey {
        switch match {
        case .empty: "Empty"
        case .withinOneCell: "Up to 1 cell"
        case .withinTwoCells: "1–2 cells"
        case .overTwoCells: "Over 2 cells"
        case .extra: "Extra"
        case .missed: "Missed"
        }
    }
}
