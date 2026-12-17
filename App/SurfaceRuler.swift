import StudioKit
import SwiftUI

struct ViewportQualityMenu: View {
    @Binding var quality: ViewerQuality
    let lowPower: Bool

    private var value: LocalizedStringKey {
        switch quality {
        case .automatic: lowPower ? "Auto · Economy" : "Auto · Sharp"
        case .economy: "Economy · 860 px"
        case .sharp: "Sharp · 1,920 px"
        }
    }

    var body: some View {
        Menu {
            Picker("Viewport quality", selection: $quality) {
                Text("Auto").tag(ViewerQuality.automatic)
                Text("Economy · 860 px").tag(ViewerQuality.economy)
                Text("Sharp · 1,920 px").tag(ViewerQuality.sharp)
            }.pickerStyle(.inline)
            Divider()
            Text("Auto uses Economy in Low Power Mode.")
        } label: {
            Label(value, systemImage: "display")
        }
        .labelStyle(.titleAndIcon).fixedSize()
        .accessibilityLabel("Viewport quality")
        .accessibilityValue(Text(value))
        .help("Viewport quality")
    }
}

struct SurfaceOverlay: View {
    let lens: ViewerLens
    let ruler: ViewerRuler
    let texture: SIMD2<Int>

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let a = projected(ruler.a, texture: texture, size: size)
            let b = projected(ruler.b, texture: texture, size: size)
            ZStack {
                if let a, let b, let distance = ruler.distanceMetres {
                    Path { path in
                        path.move(to: a)
                        path.addLine(to: b)
                    }
                    .stroke(.white, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, dash: [6, 4]))
                    .shadow(color: .black, radius: 1.5)
                    if let position = labelPosition(between: a, and: b, size: size) {
                        Text(verbatim: SurfaceFormat.metres(distance))
                            .font(.system(.callout, design: .rounded, weight: .bold)).monospacedDigit()
                            .foregroundStyle(Theme.hudText).padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Theme.viewportBackground.opacity(0.92), in: Capsule())
                            .overlay(Capsule().stroke(.white.opacity(0.4)))
                            .position(position)
                    }
                }
                Image(systemName: "plus").font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white).shadow(color: .black, radius: 1)
                    .position(x: size.width / 2, y: size.height / 2)
                if let a { pin(.a, at: a, size: size) }
                if let b { pin(.b, at: b, size: size) }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    private func projected(_ sample: ViewerSample?, texture: SIMD2<Int>, size: CGSize) -> CGPoint? {
        guard let sample, let p = lens.project(sample, size: texture) else { return nil }
        return CGPoint(x: p.x * size.width, y: p.y * size.height)
    }

    // Leave the centre target usable when the line crosses the crosshair.
    // On short spans the panel still reports the exact distance.
    private func labelPosition(between a: CGPoint, and b: CGPoint, size: CGSize) -> CGPoint? {
        guard size.width >= 148, size.height >= 70, abs(a.x - b.x) > 148 || abs(a.y - b.y) > 78 else { return nil }
        let x = min(max(64, (a.x + b.x) / 2), size.width - 64)
        let avoid = [a, b, badge(.a, at: a, size: size), badge(.b, at: b, size: size),
                     CGPoint(x: size.width / 2, y: size.height / 2)]
        for shift: CGFloat in [0, 30, -30, 58, -58] {
            let y = min(max(19, (a.y + b.y) / 2 + shift), size.height - 19)
            if avoid.allSatisfy({ abs(x - $0.x) >= 72 || abs(y - $0.y) >= 27 }) {
                return CGPoint(x: x, y: y)
            }
        }
        return nil
    }

    private func badge(_ pin: ViewerRuler.Pin, at point: CGPoint, size: CGSize) -> CGPoint {
        let dx: CGFloat = pin == .a ? -19 : 19
        return CGPoint(x: min(max(13, point.x + dx), size.width - 13),
                       y: min(max(13, point.y - 17), size.height - 13))
    }

    private func pin(_ pin: ViewerRuler.Pin, at point: CGPoint, size: CGSize) -> some View {
        let accent = SurfaceFormat.colour(pin)
        return ZStack {
            Circle().fill(accent).frame(width: 10, height: 10).overlay(Circle().stroke(.black, lineWidth: 1.5))
                .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 1).padding(-2))
                .position(point)
            Text(verbatim: pin.rawValue).font(.system(size: 12, weight: .bold, design: .rounded))
                .frame(width: 21, height: 21).foregroundStyle(.black).background(accent, in: Circle())
                .shadow(color: .black.opacity(0.5), radius: 2)
                .position(badge(pin, at: point, size: size))
        }
    }
}

private enum SurfaceFormat {
    static func colour(_ pin: ViewerRuler.Pin) -> Color {
        Theme.color(pin == .a ? 0x6EE6FC : 0xFFC673)
    }

    static func metres(_ value: Double) -> String {
        String(format: "%.4f m", abs(value) < 0.00005 ? 0 : value)
    }

    static func axes(_ point: SIMD3<Double>) -> String {
        zip(["X", "Y", "Z"], [point.x, point.y, point.z]).map { name, value in
            "\(name) " + String(format: "%.4f", abs(value) < 0.00005 ? 0 : value)
        }.joined(separator: "    ") + " m"
    }
}

struct SurfaceRuler: View {
    @Bindable var instrument: SurfaceInstrument
    let pickCentre: () -> Void
    private var ruler: ViewerRuler { instrument.ruler }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Picker("Next surface", selection: $instrument.ruler.active) {
                    Text(verbatim: "A").tag(ViewerRuler.Pin.a)
                    Text(verbatim: "B").tag(ViewerRuler.Pin.b)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 86)
                    .disabled(instrument.pending != nil)
                    .help("Choose which point to place or replace.")
                Button("Pick at crosshair", systemImage: "scope", action: pickCentre)
                    .labelStyle(.iconOnly).help("Pick at crosshair").disabled(!instrument.ready)
                if let distance = ruler.distanceMetres {
                    Text("Distance").foregroundStyle(.secondary)
                    Text(verbatim: SurfaceFormat.metres(distance)).font(.headline).monospacedDigit()
                        .textSelection(.enabled)
                } else {
                    if ruler.a == nil && ruler.b == nil { Text("Choose two surfaces").font(.headline) }
                    else { Text("Choose the other surface").font(.headline) }
                }
                Spacer(minLength: 0)
                if !instrument.ready && instrument.message == nil { ProgressView().controlSize(.small) }
                Button(LocalizedStringKey(instrument.copied ? "Copied" : "Copy JSON"),
                       systemImage: instrument.copied ? "checkmark" : "doc.on.doc") {
                    instrument.copyReport()
                }.disabled(ruler.selected == nil)
                Button("Clear", systemImage: "trash") { instrument.clear() }
                    .disabled(ruler.selected == nil && instrument.pending == nil && instrument.message == nil)
                Button("Close ruler", systemImage: "xmark") { instrument.enabled = false }
                    .labelStyle(.iconOnly).help("Close ruler")
            }
            if let message = instrument.message {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary).font(.callout)
            } else if let point = ruler.selected {
                pointDetails(point)
            } else {
                Text("Click a surface or press Return at the crosshair. Drag to turn the camera. Pins stay visible through the model.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minHeight: 96, alignment: .topLeading)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.separator))
        .padding(.horizontal, Theme.Spacing.content)
        .controlSize(.small)
    }

    private func pointDetails(_ point: ViewerSample) -> some View {
        let colour = point.albedoSRGB
        let pin: ViewerRuler.Pin = point == ruler.a && (ruler.active == .a || ruler.b == nil) ? .a : .b
        return VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    cellDetails(point, pin: pin)
                    Divider().frame(height: 14)
                    material(point, colour)
                }.fixedSize()
                VStack(alignment: .leading, spacing: 4) {
                    cellDetails(point, pin: pin)
                    material(point, colour)
                }
            }
            HStack {
                Text("World").foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                Text(verbatim: SurfaceFormat.axes(point.positionMetres)).textSelection(.enabled)
            }
            if let delta = ruler.deltaMetres {
                HStack {
                    Text(verbatim: "B − A").foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                    Text(verbatim: SurfaceFormat.axes(delta)).textSelection(.enabled)
                }
            }
            if ruler.a?.runtimeAgrees == false || ruler.b?.runtimeAgrees == false {
                Label("Boundary hit differs from the game reader. Showing the Metal cell.", systemImage: "exclamationmark.triangle")
            }
        }.font(.callout).monospacedDigit()
    }

    private func cellDetails(_ point: ViewerSample, pin: ViewerRuler.Pin) -> some View {
        HStack(spacing: 7) {
            Text(verbatim: pin.rawValue).font(.caption.bold()).frame(width: 18, height: 18)
                .foregroundStyle(.black).background(SurfaceFormat.colour(pin), in: Circle())
            Text("Cell").foregroundStyle(.secondary)
            Text(verbatim: "\(point.cell.x), \(point.cell.y), \(point.cell.z)").textSelection(.enabled)
            Text("Face").foregroundStyle(.secondary)
            if point.faces.isEmpty { Text("Inside") }
            else { Text(verbatim: point.faces.joined(separator: " ")) }
        }.accessibilityElement(children: .combine)
    }

    private func material(_ point: ViewerSample, _ colour: SIMD3<UInt8>) -> some View {
        HStack(spacing: 7) {
            if let layer = point.stratum {
                switch layer {
                case .bedrock: Text("Bedrock")
                case .soil: Text("Soil")
                case .sediment: Text("Sediment")
                }
            }
            RoundedRectangle(cornerRadius: 3)
                .fill(Color(.sRGB, red: Double(colour.x)/255, green: Double(colour.y)/255, blue: Double(colour.z)/255))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.separator))
                .frame(width: 15, height: 15).accessibilityHidden(true)
            Text(verbatim: point.hexColour).textSelection(.enabled)
            Text("Roughness").foregroundStyle(.secondary)
            Text(verbatim: "\(point.roughness)/255")
        }.accessibilityElement(children: .combine)
    }
}
