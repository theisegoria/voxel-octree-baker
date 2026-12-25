import ScanCore
import SwiftUI

/// Screen 2: the camera, the coverage map, the triangle count against the budget, and the warnings.
struct ScanScreen: View {
    let session: ScanSession

    var body: some View {
        Group {
            switch session.phase {
            case .processing:
                ProgressView("Colouring the mesh").accessibilityIdentifier("scan.processing")
            case .review:
                ReviewScreen(session: session)
            case .partial(let message):
                ContentUnavailableView {
                    Label("The camera stopped", systemImage: "camera.fill")
                } description: {
                    Text(message)
                    Text("You can still review the part of the room you scanned. Export it before leaving to keep it.")
                } actions: {
                    Button("Review partial scan") { Task { await session.finish() } }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("scan.recover")
                }
            case .failed(let message):
                ContentUnavailableView("The scan stopped", systemImage: "exclamationmark.triangle", description: Text(message))
            case .ready, .scanning, .paused, .ended:
                scanning
            }
        }
        .navigationTitle(session.phase == .review ? "Review" : "Room")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { session.start() }
    }

    private var scanning: some View {
        VStack(spacing: 12) {
            ZStack(alignment: .topLeading) {
                Color.black
                camera
                if session.isReplay {
                    Label("Sample room replay", systemImage: "play.rectangle")
                        .font(.footnote)
                        .padding(8)
                        .background(.thinMaterial, in: .capsule)
                        .padding(8)
                        .accessibilityIdentifier("scan.replay")
                }
            }
            .aspectRatio(4 / 3, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 12))

            if let note = trackingNote {
                Label(note, systemImage: "location.slash").font(.footnote).foregroundStyle(.orange)
            }
            if let warning = session.warning {
                Label(warning, systemImage: "thermometer.high").font(.footnote).foregroundStyle(.red).accessibilityIdentifier("scan.warning")
            }
            if session.overBudget {
                Label("More triangles than the baker takes. The scan is thinned when you finish.", systemImage: "triangle").font(.footnote).foregroundStyle(.orange)
            }

            HStack(alignment: .top, spacing: 16) {
                CoverageView(map: session.coverage, trail: session.cameraTrail)
                    .frame(width: 150, height: 150)
                    .accessibilityLabel("Coverage map")
                    .accessibilityValue("\(session.coverage.coveredAreaM2.formatted(.number.precision(.fractionLength(1)))) square metres")
                    .accessibilityIdentifier("scan.coverage")
                VStack(alignment: .leading, spacing: 8) {
                    figure("Triangles", "\(session.triangleCount.formatted()) of \(ScanSession.triangleBudget.formatted())", id: "scan.triangles")
                    ProgressView(value: min(Double(session.triangleCount) / Double(ScanSession.triangleBudget), 1))
                    figure("Keyframes", "\(session.keyframeCount)", id: "scan.keyframes")
                    figure("Floor plan covered", "\(session.coverage.coveredAreaM2.formatted(.number.precision(.fractionLength(1)))) m²", id: "scan.area")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Spacer(minLength: 0)

            HStack(spacing: 12) {
                switch session.phase {
                case .scanning:
                    Button("Pause", systemImage: "pause") { session.pause() }.buttonStyle(.bordered).accessibilityIdentifier("scan.pause")
                case .paused:
                    Button("Resume", systemImage: "play") { session.resume() }.buttonStyle(.bordered).accessibilityIdentifier("scan.resume")
                default:
                    EmptyView()
                }
                Button {
                    Task { await session.finish() }
                } label: {
                    Text(session.phase == .ended ? "Finish: the replay has ended" : "Finish").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!session.canFinish)
                .accessibilityIdentifier("scan.finish")
            }
            .controlSize(.large)
        }
        .padding()
    }

    @ViewBuilder private var camera: some View {
        #if !targetEnvironment(simulator)
        if let live = session.source as? LiveFrameSource {
            LiveCameraView(source: live)
        } else {
            replayFrame
        }
        #else
        replayFrame
        #endif
    }

    @ViewBuilder private var replayFrame: some View {
        if let frame = session.latestFrame {
            Image(decorative: frame, scale: 1).resizable().interpolation(.none).aspectRatio(contentMode: .fit)
                .accessibilityLabel("Latest keyframe").accessibilityIdentifier("scan.frame")
        }
    }

    private var trackingNote: String? {
        switch session.tracking {
        case .normal: nil
        case .limited(let reason): reason
        case .unavailable: "Tracking is not available."
        }
    }

    private func figure(_ title: String, _ value: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            Text(value).font(.body.monospacedDigit())
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityIdentifier(id)
    }
}

/// The floor plan from above: covered cells, and where the camera has been.
struct CoverageView: View {
    let map: CoverageMap
    let trail: [SIMD2<Float>]

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.gray.opacity(0.15)))
            guard map.columns > 0, map.rows > 0 else { return }
            let cell = min(size.width / CGFloat(map.columns), size.height / CGFloat(map.rows))
            let inset = CGPoint(x: (size.width - cell * CGFloat(map.columns)) / 2, y: (size.height - cell * CGFloat(map.rows)) / 2)
            var covered = Path()
            for row in 0..<map.rows {
                for column in 0..<map.columns where map.covered[row * map.columns + column] {
                    covered.addRect(CGRect(x: inset.x + CGFloat(column) * cell, y: inset.y + CGFloat(row) * cell, width: cell + 0.5, height: cell + 0.5))
                }
            }
            context.fill(covered, with: .color(.green.opacity(0.75)))
            var walked = Path()
            for (index, point) in trail.enumerated() {
                let position = CGPoint(x: inset.x + CGFloat((point.x - map.origin.x) / CoverageMap.cellM) * cell,
                                       y: inset.y + CGFloat((point.y - map.origin.y) / CoverageMap.cellM) * cell)
                if index == 0 { walked.move(to: position) } else { walked.addLine(to: position) }
            }
            context.stroke(walked, with: .color(.primary), lineWidth: 1.5)
        }
        .clipShape(.rect(cornerRadius: 8))
    }
}
