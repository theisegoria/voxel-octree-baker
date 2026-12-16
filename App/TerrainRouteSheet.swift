import AppKit
import StudioKit
import SwiftUI

private typealias RoutePlan = TerrainRoutePlan
private typealias RoutePoint = RoutePlan.Point
private typealias RouteStage = RoutePlan.Stage

struct TerrainRouteSheet: View {
    let source: Project
    @Environment(\.dismiss) private var dismiss
    @State private var loaded: Loaded?
    @State private var issue: String?

    private struct Loaded: Sendable {
        let plan: RoutePlan
        let maps: RouteMaps

        @concurrent static func prepare(_ source: Project) async throws -> Self {
            let plan = try RoutePlan(source)
            return Self(plan: plan, maps: try RouteMaps(review: plan.review()))
        }
    }

    var body: some View {
        Group {
            if let loaded {
                RouteEditor(plan: loaded.plan, initial: loaded.maps)
            } else {
                VStack(spacing: 16) {
                    if let issue { Text(issue) } else { ProgressView("Checking terrain routes…") }
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }.frame(width: 360).padding(20)
            }
        }
        .task {
            do { loaded = try await Loaded.prepare(source) }
            catch { if !Task.isCancelled { issue = routeIssue(error) } }
        }
    }
}

private func routeIssue(_ error: Error) -> String {
    let message = (error as? StudioError)?.message ?? error.localizedDescription
    return Bundle.main.localizedString(forKey: message, value: message, table: nil)
}

private struct RouteFields: Sendable, Equatable {
    var fromX, fromZ, toX, toZ, grade, depth: String

    init(_ summary: RoutePlan.Summary) {
        let a = summary.source.start.point, b = summary.source.finish.point
        fromX = String(a.x)
        fromZ = String(a.z)
        toX = String(b.x)
        toZ = String(b.z)
        grade = String(summary.maxGradePercent)
        depth = String(summary.maxDepthMM)
    }

    @concurrent func solve(_ plan: RoutePlan) async throws -> RouteMaps {
        guard let x = Int(fromX), let z = Int(fromZ), let u = Int(toX), let v = Int(toZ),
              let grade = Int(grade), let depth = Int(depth) else {
            throw StudioError("Use whole numbers for coordinates, grade and depth.")
        }
        return try RouteMaps(review: plan.review(from: RoutePoint(x: x, z: z), to: RoutePoint(x: u, z: v),
                                                 maxGradePercent: grade, maxDepthMM: depth))
    }
}

private struct RouteMaps: Sendable {
    let review: RoutePlan.Review
    let images: [RouteStage: CGImage]
    let paths: [RouteStage: [RoutePoint]]
    let detail: TerrainRegion

    init(review: RoutePlan.Review) throws {
        self.review = review
        let bounds = review.summary.region
        var images = [RouteStage: CGImage](), paths = [RouteStage: [RoutePoint]]()
        var points = [review.summary.source.start.point, review.summary.source.finish.point]
        for stage in RouteStage.allCases {
            let pixels = try review.overviewRGBA(stage)
            guard let provider = CGDataProvider(data: pixels as CFData),
                  let image = CGImage(width: bounds.width, height: bounds.width, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: bounds.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                    decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
                throw StudioError("Could not display the terrain overview.")
            }
            images[stage] = image
            let route = review.summary.route(stage)
            guard let steps = route.steps else { continue }
            var path: [RoutePoint] = []
            var cursor = route.start.point
            var previous: UInt8?
            for step in steps.utf8 {
                if previous != step { path.append(cursor) }
                previous = step
                switch step {
                case 78: cursor.z -= 1
                case 69: cursor.x += 1
                case 83: cursor.z += 1
                default: cursor.x -= 1
                }
            }
            path.append(cursor)
            paths[stage] = path
            points.append(contentsOf: path)
        }
        self.images = images
        self.paths = paths
        let left = points.map(\.x).min()!, top = points.map(\.z).min()!
        let right = points.map(\.x).max()!, bottom = points.map(\.z).max()!
        let span = max(right - left, bottom - top) + 1
        let side = min(bounds.width, max(15, span + max(6, span / 3)))
        let x = min(bounds.x + bounds.width - side, max(bounds.x, (left + right - side + 1) / 2))
        let z = min(bounds.z + bounds.width - side, max(bounds.z, (top + bottom - side + 1) / 2))
        detail = TerrainRegion(x: x, z: z, width: side)
    }

    @concurrent func export(to url: URL) async throws { try review.export(to: url) }
}

private struct RouteEditor: View {
    let plan: RoutePlan
    @Environment(\.dismiss) private var dismiss
    @State private var maps: RouteMaps
    @State private var stage: RouteStage = .voxel
    @State private var editingStart = true
    @State private var zoom = true
    @State private var hover: RoutePoint?
    @State private var draft: RouteFields
    @State private var applied: RouteFields
    @State private var issue: String?
    @State private var destination: URL?
    @State private var saved = false

    init(plan: RoutePlan, initial: RouteMaps) {
        self.plan = plan
        _maps = State(initialValue: initial)
        let fields = RouteFields(initial.review.summary)
        _draft = State(initialValue: fields)
        _applied = State(initialValue: fields)
    }

    private var summary: RoutePlan.Summary { maps.review.summary }
    private var route: RoutePlan.Route { summary.route(stage) }
    private var displayedRegion: TerrainRegion { zoom ? maps.detail : plan.region }
    private var difference: RoutePlan.Difference? {
        switch stage {
        case .source: nil
        case .excavated: summary.excavationChange
        case .voxel: summary.voxelChange
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Terrain Routes").font(.title2.bold())
                Spacer()
                Text("Voxel edge").foregroundStyle(.secondary)
                Text(verbatim: "\(plan.cellCM) cm").monospacedDigit()
            }
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Route surface", selection: $stage) {
                        Text("Source").tag(RouteStage.source)
                        Text("After digs").tag(RouteStage.excavated)
                        Text("Voxel surface").tag(RouteStage.voxel)
                    }.pickerStyle(.segmented).labelsHidden()
                    routeMap
                    legend
                    inspection
                }.frame(width: 410)
                VStack(alignment: .leading, spacing: 11) {
                    controls
                    Divider()
                    results
                    Divider()
                    routeLimits
                    Spacer(minLength: 0)
                }.frame(width: 325, height: 503).font(.callout)
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            } else {
                Text("Grid estimate only. Character size, props, currents and later water flow are excluded.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Export Route Maps…", systemImage: "square.and.arrow.down") { chooseDestination() }
                    .disabled(draft != applied || destination != nil)
                if saved { Label("Route maps saved.", systemImage: "checkmark") }
                if draft != applied && issue == nil || destination != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).disabled(destination != nil)
            }
        }
        .padding(22)
        .disabled(destination != nil)
        .task(id: draft) {
            let fields = draft
            issue = nil
            saved = false
            guard fields != applied else { return }
            do {
                try await Task.sleep(for: .milliseconds(130))
                let result = try await fields.solve(plan)
                try Task.checkCancellation()
                maps = result
                applied = fields
                hover = nil
            } catch { if !Task.isCancelled { issue = routeIssue(error) } }
        }
        .task(id: destination) {
            guard let destination else { return }
            defer { self.destination = nil }
            do {
                saved = false
                try await maps.export(to: destination)
                saved = true
                issue = nil
            } catch { if !Task.isCancelled { issue = routeIssue(error) } }
        }
    }

    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "RouteMaps"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK { destination = panel.url }
    }

    @ViewBuilder private var controls: some View {
        HStack {
            Picker("Move endpoint", selection: $editingStart) {
                Text("Start A").tag(true)
                Text("End B").tag(false)
            }.pickerStyle(.segmented).labelsHidden()
            Button { zoom.toggle(); hover = nil } label: {
                if zoom { Text("Full map") } else { Text("Fit route") }
            }.disabled(maps.detail == plan.region)
        }
        Text("Click the map to move the selected endpoint.").foregroundStyle(.secondary)
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 7) {
            GridRow {
                Text(verbatim: "A").bold()
                field("X", text: $draft.fromX)
                field("Z", text: $draft.fromZ)
            }
            GridRow {
                Text(verbatim: "B").bold()
                field("X", text: $draft.toX)
                field("Z", text: $draft.toZ)
            }
        }.textFieldStyle(.roundedBorder)
        HStack {
            field("Max grade (%)", text: $draft.grade)
            if summary.waterSnapshot { field("Max depth (mm)", text: $draft.depth) }
        }.textFieldStyle(.roundedBorder)
        if !summary.waterSnapshot {
            Text("No water snapshot. Depth is unchecked.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func field(_ label: LocalizedStringKey, text: Binding<String>) -> some View {
        HStack(spacing: 5) {
            Text(label).fixedSize()
            TextField(label, text: text).labelsHidden().monospacedDigit().frame(minWidth: 51)
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Route length").font(.headline)
                Spacer()
                Text("Passable cells").foregroundStyle(.secondary)
            }
            resultRow("Source", summary.source)
            resultRow("After digs", summary.excavated)
            resultRow("Voxel surface", summary.voxel)
            Divider()
            change("Excavation", summary.excavationChange)
            change("Voxel rounding", summary.voxelChange)
        }.monospacedDigit()
    }

    private func resultRow(_ label: LocalizedStringKey, _ result: RoutePlan.Route) -> some View {
        HStack {
            Text(label).frame(width: 95, alignment: .leading)
            if let distance = result.distanceM { Text(verbatim: "\(distance.formatted()) m") }
            else {
                switch result.status {
                case .startBlocked: Text("A blocked")
                case .endBlocked: Text("B blocked")
                case .bothBlocked: Text("Both blocked")
                case .disconnected, .connected: Text("Disconnected")
                }
            }
            Spacer()
            Text(result.passableCount, format: .number)
        }.fontWeight(result.stage == stage ? .semibold : .regular)
    }

    private func change(_ label: LocalizedStringKey, _ change: RoutePlan.Difference) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).bold()
                Spacer()
                switch change.outcome {
                case .opened: Text("Route opened")
                case .closed: Text("Route closed")
                case .rerouted: Text("Rerouted")
                case .unchanged: Text("Unchanged")
                }
            }
            if let a = change.before, let b = change.after {
                HStack(spacing: 5) {
                    Text(verbatim: "(\(a.point.x), \(a.point.z))")
                    barrier(a.barrier ?? b.barrier)
                    if a.gradePercent != b.gradePercent {
                        Text(verbatim: "\(a.gradePercent) → \(b.gradePercent)%")
                    }
                    if let d = a.depthMM, let e = b.depthMM, d != e { Text(verbatim: "\(d) → \(e) mm") }
                }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    Text("Passable cells")
                    Text(verbatim: "+\(change.gainedCells.formatted())  −\(change.lostCells.formatted())")
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var routeLimits: some View {
        let previous = difference?.previousPathRequirements
        let changed = previous.map { req in
            req.unsupportedCells > 0 || req.gradePercent > summary.maxGradePercent ||
            (req.depthMM ?? 0) > summary.maxDepthMM
        } ?? false
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                if changed { Text("Prior path requirements").bold() }
                else { Text("Selected surface").bold() }
                Spacer()
                Button("Reset limits") {
                    draft.grade = "35"
                    draft.depth = "450"
                }.controlSize(.small).disabled(draft.grade == "35" && draft.depth == "450")
            }
            if changed, let previous {
                if previous.unsupportedCells > 0 {
                    Text("The prior path crosses empty columns. Raising the limits cannot restore its support.")
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    requirements(previous)
                    if previous.canTest {
                        Button("Try prior path limits") {
                            draft.grade = String(max(summary.maxGradePercent, previous.gradePercent))
                            draft.depth = String(max(summary.maxDepthMM, previous.depthMM ?? 0))
                        }.disabled(applied != draft)
                    } else { Text("The required grade exceeds 1,000%.") }
                }
            } else if let req = route.requirements {
                requirements(req)
                if let up = route.ascentCM, let down = route.descentCM {
                    HStack {
                        Text("Climb / descent").foregroundStyle(.secondary)
                        Text(verbatim: "\(up.formatted()) / \(down.formatted()) cm")
                    }.monospacedDigit()
                }
            } else {
                Text("Move a blocked endpoint or adjust the limits to test another route.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func requirements(_ req: RoutePlan.Requirements) -> some View {
        HStack(spacing: 7) {
            Text("Steepest grade").foregroundStyle(.secondary)
            Text(verbatim: "\(req.gradePercent)%")
            if let depth = req.depthMM {
                Spacer()
                Text("Deepest water").foregroundStyle(.secondary)
                Text(verbatim: "\(depth) mm")
            }
        }.monospacedDigit()
    }

    @ViewBuilder private func barrier(_ cause: RoutePlan.Sample.Barrier?) -> some View {
        switch cause {
        case .noSupport: Text("No voxel")
        case .water: Text("Deep water")
        case .grade: Text("Steep")
        case .gradeAndWater: Text("Steep and deep")
        case nil: Text("Passable")
        }
    }

    private var legend: some View {
        HStack(spacing: 12) {
            key("Passable", 0x379A82)
            key("Steep", 0x424652)
            if summary.waterSnapshot { key("Deep water", 0x3164B5) }
            if stage == .voxel { key("No voxel", 0x9E5E3A) }
            Spacer()
            if difference?.outcome == .closed || difference?.outcome == .rerouted {
                Text("Dashed · prior path")
            }
        }.font(.caption)
    }

    private func key(_ title: LocalizedStringKey, _ rgb: UInt32) -> some View {
        HStack(spacing: 4) {
            Circle().fill(Theme.color(rgb)).frame(width: 9, height: 9)
            Text(title)
        }
    }

    @ViewBuilder private var inspection: some View {
        let target = hover ?? difference?.after?.point ?? (editingStart ? route.start.point : route.finish.point)
        if let s = maps.review.sample(target, stage: stage) {
            HStack(spacing: 7) {
                Text(verbatim: "(\(target.x), \(target.z))")
                barrier(s.barrier)
                Spacer()
                Text(verbatim: "Y \(s.heightCM) cm")
                Text(verbatim: "\(s.gradePercent)%")
                if let depth = s.depthMM { Text(verbatim: "\(depth) mm") }
            }.font(.callout).monospacedDigit()
        }
    }

    private var routeMap: some View {
        let region = displayedRegion
        let paths = maps.paths
        let width = CGFloat(region.width)
        let scale = 410 / width
        func locate(_ location: CGPoint) -> RoutePoint {
            RoutePoint(x: region.x + max(0, min(region.width - 1, Int(location.x / scale))),
                       z: region.z + max(0, min(region.width - 1, Int(location.y / scale))))
        }
        return Canvas { context, _ in
            let origin = plan.region
            if let image = maps.images[stage] {
                let rect = CGRect(x: CGFloat(origin.x - region.x) * scale, y: CGFloat(origin.z - region.z) * scale,
                                  width: CGFloat(origin.width) * scale, height: CGFloat(origin.width) * scale)
                context.draw(Image(decorative: image, scale: 1).interpolation(.none), in: rect)
            }
            func position(_ p: RoutePoint) -> CGPoint {
                CGPoint(x: (CGFloat(p.x - region.x) + 0.5) * scale, y: (CGFloat(p.z - region.z) + 0.5) * scale)
            }
            func path(_ surface: RouteStage, prior: Bool) {
                guard let points = paths[surface], let first = points.first else { return }
                var line = Path()
                line.move(to: position(first))
                for p in points.dropFirst() { line.addLine(to: position(p)) }
                let stroke = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: prior ? [5, 6] : [])
                context.stroke(line, with: .color(prior ? .white : .yellow), style: stroke)
            }
            if difference?.outcome == .closed || difference?.outcome == .rerouted {
                path(stage == .voxel ? .excavated : .source, prior: true)
            }
            path(stage, prior: false)
            if let p = difference?.after?.point {
                let centre = position(p)
                context.stroke(Path(ellipseIn: CGRect(x: centre.x - 12, y: centre.y - 12, width: 24, height: 24)),
                               with: .color(.orange), lineWidth: 3)
            }
            for (point, label) in [(route.start.point, "A"), (route.finish.point, "B")] {
                let pos = position(point)
                let centre = CGPoint(x: min(399, max(11, pos.x)), y: min(399, max(11, pos.y)))
                context.fill(Path(ellipseIn: CGRect(x: centre.x - 10, y: centre.y - 10, width: 20, height: 20)),
                             with: .color(.black))
                context.draw(Text(verbatim: label).font(.caption.bold()).foregroundStyle(.white), at: centre)
            }
        }
        .frame(width: 410, height: 410)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture { location in
            let p = locate(location)
            if editingStart {
                draft.fromX = String(p.x)
                draft.fromZ = String(p.z)
                editingStart = false
            } else {
                draft.toX = String(p.x)
                draft.toZ = String(p.z)
                editingStart = true
            }
        }
        .onContinuousHover { phase in
            if case .active(let point) = phase { hover = locate(point) } else { hover = nil }
        }.accessibilityLabel("Terrain route map")
    }
}
