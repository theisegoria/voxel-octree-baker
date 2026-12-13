import SwiftUI
import StudioKit

struct Controls: View {
    let document: StudioDocument
    let metrics: [(String,String)]
    let mesh: Bool
    @Environment(\.undoManager) private var undo
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Statistics").font(.caption.bold()).textCase(.uppercase).foregroundStyle(.secondary)
                    ForEach(metrics,id:\.0) { item in
                        LabeledContent(LocalizedStringKey(item.0),value:item.1).font(.callout).monospacedDigit()
                    }
                    Divider()
                    if document.project.isOctree {
                        Text("Baked octree").font(.headline)
                        Text("This file contains baked voxels. Import a source mesh to change voxelisation settings. Export saves an identical copy.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                    Text(LocalizedStringKey(Workspace.section)).font(.headline)
                    ForEach(Engine.controls.filter { mesh || ($0.key != "gap" && $0.key != "clip") }) { control in
                        ParameterRow(control: control, document: document)
                    }
                    Divider()
                    Text("Export").font(.headline)
                    Text(LocalizedStringKey(Workspace.details)).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Label("." + Engine.outputExtension, systemImage: "doc").font(.system(.caption, design: .monospaced))
                }.padding(18)
            }
            Divider()
            HStack {
                Button("Reset Controls") {
                    var updated = document.project
                    updated.values = Project().values
                    document.change(updated, undo: undo, name: "Reset Controls")
                }
                Spacer()
                if document.project.input != nil {
                    Button("Use Sample") { document.change(Project(), undo: undo, name: "Use Sample") }
                }
            }.controlSize(.small).padding(14)
        }
    }
}

private struct ParameterRow: View {
    let control: Control
    let document: StudioDocument
    @Environment(\.undoManager) private var undo
    @State private var draft: Double?
    private var value: Double { draft ?? document.project[control.key] }
    private func update(_ newValue: Double) {
        var next = document.project
        next[control.key] = newValue
        document.change(next, undo: undo, name: NSLocalizedString(control.title,comment:"Control undo action"))
    }
    var body: some View {
        if control.step == 1 && control.range == 0...1 {
            Toggle(LocalizedStringKey(control.title), isOn: Binding(get: { value > 0.5 }, set: { update($0 ? 1 : 0) }))
        } else {
            VStack(spacing: 5) {
                HStack {
                    Text(LocalizedStringKey(control.title)).font(.callout)
                    Spacer()
                    Text(value, format: .number.precision(.fractionLength(0...3))).monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { value }, set: { newValue in
                    // Quantize the value without asking SwiftUI to lay out thousands of tick labels.
                    let start = control.range.lowerBound
                    let ticks = ((newValue - start) / control.step).rounded()
                    let next = min(control.range.upperBound, max(start, start + ticks * control.step))
                    if draft == nil { update(next) } else { draft = next }
                }), in: control.range) {
                    Text(LocalizedStringKey(control.title))
                } onEditingChanged: { editing in
                    if editing { draft = value }
                    else if let current = draft { draft = nil; update(current) }
                }.labelsHidden().controlSize(.small)
            }
        }
    }
}
