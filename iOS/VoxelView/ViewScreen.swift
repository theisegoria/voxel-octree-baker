import SVOReader
import SwiftUI

/// Screen 3: the octree drawn along the camera path, with the stats strip.
struct ViewScreen: View {
    let item: ViewerItem
    @State private var model: ViewerModel?
    @State private var failure: String?
    @AppStorage("renderScale") private var renderScale = 1.0

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if let image = model?.image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.none)
                        .aspectRatio(contentMode: .fit)
                        .accessibilityLabel("Octree \(item.name)")
                        .accessibilityIdentifier("view.image")
                } else if let failure {
                    ContentUnavailableView("Could not open", systemImage: "exclamationmark.triangle", description: Text(failure))
                } else {
                    ProgressView()
                }
            }
            if let model {
                StatsStrip(model: model)
            }
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu("Render scale", systemImage: "square.resize") {
                Picker("Render scale", selection: $renderScale) {
                    ForEach(ViewerModel.renderScales, id: \.self) { Text($0.formatted(.percent)).tag($0) }
                }
            }
        }
        .onChange(of: renderScale) { _, scale in model?.renderScale = scale }
        .task(id: item.url) { await open() }
        .onDisappear { model?.stop() }
    }

    private func open() async {
        model?.stop()
        let url = item.url
        do {
            let file = try await Task.detached(priority: .userInitiated) { try OctreeFile(contentsOf: url) }.value
            let speed = Double(AppLaunch.value(after: "--replay-speed") ?? "") ?? 1
            let model = ViewerModel(file: file, name: item.name, speed: speed, renderScale: renderScale)
            self.model = model
            model.start()
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// Frame time, render size, cells, bytes and generation.
struct StatsStrip: View {
    let model: ViewerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.isReplay {
                Label("Recorded camera path over a made-up room. Placing the octree in your own room is not in this version.", systemImage: "play.rectangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 2) {
                GridRow {
                    stat("Frame", "\(model.stats.frameMilliseconds.formatted(.number.precision(.fractionLength(1)))) ms", id: "frame-time")
                    stat("Size", "\(model.stats.width) × \(model.stats.height)", id: "size")
                    stat("Frames", "\(model.stats.frames)", id: "frames")
                }
                GridRow {
                    stat("Cells", model.cells.formatted(), id: "cells")
                    stat("Resident", model.bytesResident.formatted(.byteCount(style: .memory)), id: "bytes")
                    stat("Generation", model.generation.map { "\($0)" } ?? "None", id: "generation")
                }
            }
        }
        .font(.footnote.monospacedDigit())
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }

    private func stat(_ title: String, _ value: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).foregroundStyle(.secondary)
            Text(value)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityIdentifier("view.stats.\(id)")
    }
}
