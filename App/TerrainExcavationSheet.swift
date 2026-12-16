import StudioKit
import SwiftUI

/// The immutable map and dig sequence belong to this sheet until Apply.
struct TerrainExcavationSheet: View {
    let source: Project
    let apply: ([TerrainDig]) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var prepared: Prepared?
    @State private var issue: String?

    private struct Prepared: Sendable {
        let plan: TerrainExcavationPlan
        let map: CGImage

        @concurrent static func load(_ project: Project) async throws -> Self {
            let plan = try TerrainExcavationPlan(project)
            let rgba = try plan.overviewRGBA()
            let side = plan.bounds.width
            guard let provider = CGDataProvider(data: rgba as CFData),
                  let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                    decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            else { throw StudioError("Could not display the terrain overview.") }
            return Self(plan: plan, map: image)
        }
    }

    var body: some View {
        Group {
            if let prepared {
                ExcavationEditor(plan: prepared.plan, map: prepared.map, apply: apply)
            } else {
                VStack(spacing: 14) {
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                    } else { ProgressView("Reading terrain…") }
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }.frame(width: 380).padding(24)
            }
        }
        .task {
            do { prepared = try await Prepared.load(source) }
            catch {
                if !Task.isCancelled {
                    let message = (error as? StudioError)?.message ?? error.localizedDescription
                    issue = Bundle.main.localizedString(forKey: message, value: message, table: nil)
                }
            }
        }
    }
}

private struct ExcavationEditor: View {
    let plan: TerrainExcavationPlan
    let map: CGImage
    let apply: ([TerrainDig]) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var x: String
    @State private var z: String
    @State private var depth = "100"
    @State private var radius: Int
    @State private var profile = TerrainExcavation.Profile.bowl
    @State private var detail: TerrainRegion?
    @State private var issue: String?

    init(plan: TerrainExcavationPlan, map: CGImage, apply: @escaping ([TerrainDig]) throws -> Void) {
        self.plan = plan
        self.map = map
        self.apply = apply
        let bounds = plan.bounds
        _x = State(initialValue: String(bounds.x + bounds.width / 2))
        _z = State(initialValue: String(bounds.z + bounds.width / 2))
        _radius = State(initialValue: min(6, max(1, bounds.width / 5)))
    }

    private var brush: TerrainExcavation? {
        guard let x = Int(x), let z = Int(z), let depth = Int(depth) else { return nil }
        return TerrainExcavation(x: x, z: z, radius: radius, depthCM: depth, profile: profile)
    }

    var body: some View {
        let result = brush.flatMap { try? plan.preview($0) }
        let warning = warning(for: result)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Excavate Terrain").font(.title2.bold())
                Spacer()
                Text("Voxel edge").foregroundStyle(.secondary)
                Text(verbatim: "\(plan.cellCM) cm").monospacedDigit()
            }
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 9) {
                    mapView(result)
                    HStack {
                        key("Dig area", color: .orange)
                        key("Protected", color: Theme.color(0x9B63AD))
                        if result?.totals.drainedL != nil { key("Water", color: .blue) }
                        Spacer()
                        if plan.bounds.width > 35 {
                            Button {
                                if detail != nil { detail = nil }
                                else if let brush { detail = zoom(around: brush) }
                            } label: {
                                if detail == nil { Text("Zoom to brush") }
                                else { Text("Full map") }
                            }
                            .controlSize(.small).disabled(detail == nil && result == nil)
                        }
                    }.font(.caption)
                }.frame(width: 376)
                VStack(alignment: .leading, spacing: 12) {
                    settings
                    Divider()
                    if let result { figures(result) }
                }.font(.callout).frame(width: 282, alignment: .leading)
            }
            if let message = issue ?? warning {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            } else if result?.totals.removedVoxels == 0 {
                Text("This cut changes the ground but is too shallow to change any voxels.")
                    .foregroundStyle(.secondary).font(.callout)
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Text("Undo restores the entire area.").font(.caption).foregroundStyle(.secondary)
                Button("Apply Dig") {
                    guard let result, warning == nil else { return }
                    do { try apply(result.digs); dismiss() }
                    catch { issue = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(warning != nil || issue != nil)
            }
        }
        .padding(22)
        .frame(width: 722)
        .onChange(of: brush) { _, next in
            guard let next, let area = detail, (try? plan.preview(next)) != nil else { return }
            if next.x < area.x || next.z < area.z || next.x >= area.x + area.width || next.z >= area.z + area.width {
                detail = zoom(around: next)
            }
        }
    }

    private func warning(for preview: TerrainExcavationPlan.Preview?) -> String? {
        guard let preview else {
            return String(localized: "Place the centre inside the region. Use a radius of 1–12 m and depth of 1–65535 cm.")
        }
        if preview.changes.isEmpty { return String(localized: "No unprotected ground under this brush.") }
        if preview.changes.count > plan.remaining {
            return String(localized: "This area would exceed 512 digs. Reduce the radius or undo previous cuts.")
        }
        if preview.totals.removedVoxels >= plan.occupied { return String(localized: "Keep some solid terrain.") }
        return nil
    }

    @ViewBuilder private var settings: some View {
        Text("Click or drag to place the brush. Coordinates refer to the original map.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
            entry("X", value: $x)
            entry("Z", value: $z)
            entry("Dig depth (cm)", value: $depth)
        }
        Picker("Depth profile", selection: $profile) {
            Text("Even depth").tag(TerrainExcavation.Profile.flat)
            Text("Bowl").tag(TerrainExcavation.Profile.bowl)
        }.pickerStyle(.segmented).labelsHidden()
        HStack {
            Text("Radius")
            Slider(value: Binding(get: { Double(radius) }, set: { radius = Int($0.rounded()) }),
                   in: 1...12, step: 1) { Text("Radius") }.labelsHidden()
            Text(verbatim: "\(radius) m").monospacedDigit().frame(width: 34, alignment: .trailing)
        }
    }

    private func entry(_ label: LocalizedStringKey, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption)
            TextField(label, text: value).labelsHidden().textFieldStyle(.roundedBorder).monospacedDigit()
        }
    }

    private func figures(_ result: TerrainExcavationPlan.Preview) -> some View {
        let removed = result.totals
        let depths = result.changes.map(\.removedCM)
        return Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 7) {
            figure("Digs used / available", "\(result.changes.count) / \(plan.remaining)")
            figure("Protected · Empty · Outside", "\(result.protected) · \(result.empty) · \(result.outside)")
                .foregroundStyle(.secondary)
            figure("Actual depth", "\(depths.min() ?? 0) – \(depths.max() ?? 0) cm")
            figure("Voxels removed", removed.removedVoxels.formatted())
            Divider()
            figure("Ground removed", "\(removed.groundL.formatted()) L").bold()
            figure("Sediment", "\(removed.sedimentL.formatted()) L")
            figure("Soil", "\(removed.soilL.formatted()) L")
            figure("Bedrock", "\(removed.bedrockL.formatted()) L")
            if let litres = removed.drainedL {
                figure("Water drained", "\(litres.formatted()) L").bold()
            } else {
                Text("No water snapshot").foregroundStyle(.secondary)
            }
        }.monospacedDigit()
    }

    private func figure(_ title: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: value).gridColumnAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func key(_ title: LocalizedStringKey, color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(title)
        }
    }

    private func zoom(around brush: TerrainExcavation) -> TerrainRegion {
        let area = plan.bounds, width = 35
        let x = min(area.x + area.width - width, max(area.x, brush.x - width / 2))
        let z = min(area.z + area.width - width, max(area.z, brush.z - width / 2))
        return TerrainRegion(x: x, z: z, width: width)
    }

    private func mapView(_ result: TerrainExcavationPlan.Preview?) -> some View {
        let area = detail ?? plan.bounds
        let side: CGFloat = 376
        let step = side / CGFloat(area.width)
        let rect = CGRect(x: area.x - plan.bounds.x, y: area.z - plan.bounds.z,
                          width: area.width, height: area.width)
        let picture = detail == nil ? map : map.cropping(to: rect) ?? map
        return Image(decorative: picture, scale: 1)
            .resizable().interpolation(.none)
            .frame(width: side, height: side)
            .overlay {
                if let result, let brush {
                    Canvas { context, _ in
                        for change in result.changes {
                            let dig = change.dig
                            let fraction = Double(change.removedCM) / Double(brush.depthCM)
                            let colour = Color(.sRGB, red: 1, green: 0.83 - 0.53 * fraction, blue: 0.12)
                            let box = CGRect(x: CGFloat(dig.x - area.x) * step, y: CGFloat(dig.z - area.z) * step,
                                             width: step, height: step)
                            context.fill(Path(box), with: .color(colour.opacity(0.92)))
                        }
                        let centre = CGPoint(x: (CGFloat(brush.x - area.x) + 0.5) * step,
                                             y: (CGFloat(brush.z - area.z) + 0.5) * step)
                        let ring = max(5, (CGFloat(radius) + 0.5) * step)
                        let outline = Path(ellipseIn: CGRect(x: centre.x - ring, y: centre.y - ring,
                                                             width: 2 * ring, height: 2 * ring))
                        context.stroke(outline, with: .color(.black.opacity(0.65)), lineWidth: 3)
                        context.stroke(outline, with: .color(.white), lineWidth: 1.3)
                        let cursor = Path(ellipseIn: CGRect(x: centre.x - 3, y: centre.y - 3, width: 6, height: 6))
                        context.fill(cursor, with: .color(.white))
                        context.stroke(cursor, with: .color(.black.opacity(0.65)), lineWidth: 1)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                x = String(area.x + min(area.width - 1, max(0, Int(event.location.x / step))))
                z = String(area.z + min(area.width - 1, max(0, Int(event.location.y / step))))
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Dig area")
            .accessibilityValue("X \(x), Z \(z), \(String(radius)) metres")
    }
}
