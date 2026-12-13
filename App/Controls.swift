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
                    if document.project.isTerrain {
                        TerrainControls(document:document)
                    } else if document.project.isOctree {
                        Text("Baked octree").font(.headline)
                        Text("This file contains baked voxels. Import a source mesh to change voxelisation settings. Export saves an identical copy.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                    Text(LocalizedStringKey(Workspace.section)).font(.headline)
                    Toggle("Metal surface bake", isOn: Binding(get: { document.project.metal == true }, set: { enabled in
                        var next = document.project
                        next.metal = enabled ? true : nil
                        document.change(next, undo: undo, name: String(localized: "Change surface path"))
                    }))
                    Text("The GPU tests triangle coverage. The CPU resolves boundary cells and assigns attributes.")
                        .font(.caption).foregroundStyle(.secondary)
                    SolidControls(document:document)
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
                    updated.solid = nil
                    updated.metal = nil
                    updated.edits = nil
                    if updated.isTerrain { updated["cell"] = 100; updated.terrainDigs = nil }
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

private struct SolidControls: View {
    let document: StudioDocument
    @Environment(\.undoManager) private var undo
    @State private var operation = VolumeEdit.Operation.cut
    @State private var x = -0.38
    @State private var y = 0.28
    @State private var z = -0.15
    @State private var radius = 0.09
    private var edits: [VolumeEdit] { document.project.edits ?? [] }

    private func update(_ title: String, _ action: (inout Project) -> Void) {
        var next = document.project
        action(&next)
        document.change(next, undo:undo, name:NSLocalizedString(title, comment:"Solid edit undo"))
    }

    private func label(_ op: VolumeEdit.Operation) -> LocalizedStringKey {
        switch op {
        case .cut: "Cut sphere"
        case .add: "Add sphere"
        case .paint: "Paint amber"
        case .cutBox: "Cut box"
        case .addBox: "Add box"
        }
    }

    var body: some View {
        VStack(alignment:.leading, spacing:9) {
            Toggle("Solid interiors",isOn:Binding(get: { document.project.solid == true }, set:{ enabled in
                update("Solid interiors") { $0.solid = enabled ? true : nil }
            }))
            if document.project.solid == true {
                Text("Closed meshes only. Edits use scaled world metres.").font(.caption).foregroundStyle(.secondary)
                Picker("Shape",selection:$operation) {
                    ForEach(VolumeEdit.Operation.allCases,id:\.self) { op in Text(label(op)).tag(op) }
                }
                HStack {
                    TextField("X",value:$x,format:.number)
                    TextField("Y",value:$y,format:.number)
                    TextField("Z",value:$z,format:.number)
                }.textFieldStyle(.roundedBorder)
                LabeledContent {
                    TextField("Size",value:$radius,format:.number).labelsHidden()
                        .frame(width:88).textFieldStyle(.roundedBorder)
                } label: {
                    if operation == .addBox || operation == .cutBox { Text("Half-extent") }
                    else { Text("Radius") }
                }
                HStack {
                    Button("Apply edit") {
                        let edit = VolumeEdit(operation:operation,center:SIMD3(x,y,z),radius:radius)
                        update("Apply edit") { $0.edits = edits + [edit] }
                    }.disabled(radius <= 0 || edits.count >= 128 || ![x,y,z,radius].allSatisfy { abs($0) <= 4e12 })
                    Button("Remove last") {
                        update("Remove last") { $0.edits = edits.count > 1 ? Array(edits.dropLast()) : nil }
                    }.disabled(edits.isEmpty)
                }
                LabeledContent("Saved edits", value: String(edits.count))
            }
        }
    }
}
