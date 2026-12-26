import SVOReader
import SwiftUI

/// Screen 3: the octree drawn along the camera path, with the stats strip.
struct ViewScreen: View {
    let item: ViewerItem
    @State private var model: ViewerModel?
    @State private var failure: String?
    @AppStorage(AppLaunch.preference("renderScale")) private var renderScale = 0.5
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let model {
                if verticalSizeClass == .compact {
                    HStack(spacing: 0) {
                        ReplayViewport(model: model)
                        ScrollView { StatsStrip(model: model) }.frame(maxWidth: 360)
                    }
                } else {
                    VStack(spacing: 0) {
                        ReplayViewport(model: model)
                        StatsStrip(model: model)
                    }
                }
            } else if let failure {
                ContentUnavailableView("Could not open", systemImage: "exclamationmark.triangle", description: Text(failure))
            } else {
                ProgressView()
            }
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let model {
                Button(model.paused ? "Resume" : "Pause", systemImage: model.paused ? "play" : "pause") {
                    model.paused.toggle()
                }.accessibilityIdentifier("view.pause")
            }
            Menu("Render scale", systemImage: "square.resize") {
                Picker("Render scale", selection: $renderScale) {
                    ForEach(ViewerModel.renderScales, id: \.self) { Text($0.formatted(.percent)).tag($0) }
                }
            }
        }
        .onChange(of: renderScale) { _, scale in model?.renderScale = scale }
        .onChange(of: scenePhase) { _, phase in model?.suspended = phase != .active }
        .task(id: item) { await open() }
        .onDisappear { model?.stop() }
    }

    private func open() async {
        model?.stop()
        model = nil
        failure = nil
        let reader = ViewerCopy()
        let job = Task.detached(priority: .userInitiated) { [item] in try item.open(using: reader) }
        do {
            let file = try await withTaskCancellationHandler {
                try await job.value
            } onCancel: { job.cancel(); reader.cancel() }
            try Task.checkCancellation()
            let speed = Double(AppLaunch.value(after: "--replay-speed") ?? "") ?? 1
            let model = ViewerModel(file: file, name: item.name, speed: speed, renderScale: renderScale)
            model.suspended = scenePhase != .active
            self.model = model
            model.start()
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private struct ReplayViewport: View {
    let model: ViewerModel
    @Environment(\.displayScale) private var displayScale
    @State private var previousMagnification = 1.0
    @State private var previousRotation = 0.0

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                if let renderer = model.renderer, let scene = model.scene {
                    MetalSurface(model: model, renderer: renderer, scene: scene,
                                 displayScale: displayScale, scale: model.renderScale)
                } else if let image = model.image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.none)
                        .accessibilityLabel("Octree \(model.name)")
                        .accessibilityIdentifier("view.image")
                } else {
                    ProgressView().tint(.white)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { point in
                model.place(u: Float(2 * point.x / proxy.size.width - 1),
                            v: Float(1 - 2 * point.y / proxy.size.height))
            }
            .simultaneousGesture(MagnifyGesture().onChanged { value in
                model.placement.resize(by: Float(value.magnification / previousMagnification))
                previousMagnification = value.magnification
            }.onEnded { _ in previousMagnification = 1 })
            .simultaneousGesture(RotateGesture().onChanged { value in
                model.placement.turn(by: Float(value.rotation.radians - previousRotation))
                previousRotation = value.rotation.radians
            }.onEnded { _ in previousRotation = 0 })
        }
        .aspectRatio(0.75, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
    }
}

/// Frame time, render size, cells, bytes and generation.
struct StatsStrip: View {
    let model: ViewerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Replay · \(model.renderer == nil ? "CPU" : "Metal")")
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("view.backend")
                Spacer()
                Text(model.timing)
            }
            Text(model.hint ?? "Tap the floor to place. Pinch to scale and twist to rotate.")
                .foregroundStyle(.secondary)
            HStack {
                Text(String(format: "%.3g×", model.placement.scale))
                    .accessibilityIdentifier("view.scale")
                Spacer()
                Button("1:1") { model.placement.trueSize() }.accessibilityIdentifier("view.trueSize")
                Button("Fit to table") { model.placement.fitToTable() }.accessibilityIdentifier("view.fit")
                Button("Reset") { model.placement.reset() }.accessibilityIdentifier("view.reset")
                Button("Wall", systemImage: model.showWall ? "square.lefthalf.filled" : "square") {
                    model.showWall.toggle()
                }.labelStyle(.iconOnly)
                    .accessibilityIdentifier("view.wall")
                    .accessibilityValue(model.showWall ? "On" : "Off")
                    .accessibilityHint("Toggle a simulated foreground wall over the left half.")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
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
