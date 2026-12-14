import SwiftUI
import StudioKit
import UniformTypeIdentifiers

/// A working copy of the edit sequence. Identity belongs to a row, so two
/// identical strokes can be selected and moved independently.
struct EditImpactSheet: View {
    private struct Row: Identifiable {
        let id = UUID()
        let edit: VolumeEdit
    }
    let document: StudioDocument
    @State private var original: Project
    let preview: StudioKit.Preview?
    @Environment(\.dismiss) private var dismiss
    let undo: UndoManager?
    @State private var rows: [Row]
    @State private var selected: UUID?
    @State private var result: EditImpactReport?
    @State private var measured: Project?
    @State private var issue: String?
    @State private var exportTask: Task<Void,Never>?
    @State private var exportError: String?

    init(document: StudioDocument, preview: StudioKit.Preview?, undo: UndoManager?) {
        self.document = document
        _original = State(initialValue:document.project)
        self.undo = undo
        self.preview = preview
        let initial = (document.project.edits ?? []).map { Row(edit:$0) }
        _rows = State(initialValue:initial)
        _selected = State(initialValue:initial.last?.id)
    }

    private var draft: Project {
        var next = original
        next.edits = rows.isEmpty ? nil : rows.map(\.edit)
        return next
    }
    private var index: Int? { rows.firstIndex { $0.id == selected } }
    private var report: EditImpactReport? { measured == draft ? result : nil }

    var body: some View {
        let project = draft
        VStack(alignment:.leading,spacing:14) {
            Text("Review Solid Edits").font(.title2.bold())
            Text("Reorder or remove strokes to test the result. Apply saves the sequence as one undoable change.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(alignment:.top,spacing:18) {
                VStack(alignment:.leading) {
                    List(selection:$selected) {
                        ForEach(Array(rows.enumerated()),id:\.element.id) { i, row in
                            HStack {
                                Text("\(i + 1)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                    .frame(width:28,alignment:.trailing)
                                Text(SolidControls.label(row.edit.operation))
                                Spacer()
                                if let report, report.steps.indices.contains(i) {
                                    Text(report.steps[i].changed,format:.number).monospacedDigit()
                                        .accessibilityLabel("\(report.steps[i].changed) cells changed")
                                }
                            }
                            .padding(.vertical,3).tag(row.id)
                        }
                    }.listStyle(.bordered(alternatesRowBackgrounds:true))
                    HStack {
                        Button("Move Up",systemImage:"arrow.up") { move(-1) }.disabled((index ?? 0) == 0)
                        Button("Move Down",systemImage:"arrow.down") { move(1) }
                            .disabled((index ?? rows.count) + 1 >= rows.count)
                        Spacer()
                        Button("Remove",systemImage:"minus.circle",action:remove).disabled(index == nil)
                    }.controlSize(.small)
                }.frame(minWidth:260)
                VStack(alignment:.leading,spacing:12) {
                    if let report {
                        Group {
                            LabeledContent("Initial cells") { Text(report.initial,format:.number) }
                            LabeledContent("Final cells") { Text(report.final,format:.number) }
                        }.monospacedDigit()
                        Divider()
                        if let i = index {
                            detail(report.steps[i])
                        } else {
                            Text("Select a stroke to see its effect.").foregroundStyle(.secondary)
                        }
                    } else if let issue {
                        Label(issue,systemImage:"exclamationmark.triangle").foregroundStyle(.secondary)
                    } else {
                        ProgressView("Measuring edits…")
                    }
                }.frame(width:278,alignment:.leading)
            }
            .disabled(exportTask != nil)
            Text("Counts refer to occupied cells and stored paint values. Volume is measured on the voxel grid. Coordinates are in world metres.")
                .font(.caption).foregroundStyle(.secondary)
            if document.project != original {
                Label("The project changed. Close this review and reopen it.",systemImage:"exclamationmark.triangle")
            }
            HStack {
                Button("Save JSON…",systemImage:"square.and.arrow.down",action:save)
                    .disabled(report == nil || exportTask != nil)
                if exportTask != nil {
                    ProgressView("Exporting…").controlSize(.small)
                } else if let i = index, let report, report.steps[i].operation.isCut {
                    Button("Save Removed Cells…",systemImage:"cube.transparent") {
                        exportCells(project, step:report.steps[i])
                    }
                    .disabled(report.steps[i].removed == 0 || document.project != original)
                    .help("Save cell centres and materials from this cut as a PLY point cloud.")
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    guard document.project == original, report != nil else { return }
                    document.change(project,undo:undo,name:String(localized:"Change solid edit sequence"))
                    if document.project == project { dismiss() }
                }
                .disabled(exportTask != nil || report == nil || original == project || document.project != original)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth:660,idealWidth:730,minHeight:490,idealHeight:530)
        .task(id:project) { await measure(project) }
        .onDisappear { exportTask?.cancel() }
        .alert("Could not export removed cells", isPresented:Binding(get:{ exportError != nil },set:{ if !$0 { exportError = nil } })) {
            Button("OK") { exportError = nil }
        } message: { Text(verbatim:exportError ?? "") }
    }

    @ViewBuilder private func detail(_ step: EditImpactReport.Step) -> some View {
        Text(SolidControls.label(step.operation)).font(.headline)
        Group {
            LabeledContent("Changed cells") { Text(step.changed,format:.number) }
            LabeledContent("Occupied before") { Text(step.before,format:.number) }
            LabeledContent("Occupied after") { Text(step.after,format:.number) }
            LabeledContent("Volume change") {
                Text("\(step.volumeDeltaM3 * 1000,format:.number.precision(.fractionLength(0...4))) L")
            }
        }.monospacedDigit()
        if let point = step.centroidM {
            Text("Centre of changed cells").font(.subheadline.bold())
            Text(verbatim: [point.x,point.y,point.z].map {
                $0.formatted(.number.precision(.fractionLength(4)))
            }.joined(separator:"  ·  ")).font(.callout.monospacedDigit()).textSelection(.enabled)
        } else {
            Label("No stored cells changed.", systemImage:"equal.circle").foregroundStyle(.secondary)
        }
    }

    private func move(_ delta: Int) {
        guard let i = index, rows.indices.contains(i+delta) else { return }
        rows.swapAt(i,i+delta)
    }
    private func remove() {
        guard let i = index else { return }
        rows.remove(at:i)
        selected = rows.isEmpty ? nil : rows[min(i,rows.count-1)].id
    }
    private func measure(_ project: Project) async {
        issue = nil
        do {
            let snapshot: EditImpactReport
            if let cached = try preview?.editImpact(for:project) { snapshot = cached }
            else {
                try await Task.sleep(for:.milliseconds(200))
                let worker = Task.detached(priority:.userInitiated) { try Engine.editImpact(project) }
                snapshot = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            }
            try Task.checkCancellation()
            result = snapshot
            measured = project
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }
    private func exportCells(_ project: Project, step: EditImpactReport.Step) {
        guard exportTask == nil, project == draft, document.project == original else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension:"ply") ?? .data]
        panel.nameFieldStringValue = original.name + "-cut-\(step.sequence).ply"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportTask = Task {
            defer { exportTask = nil }
            do {
                let worker = Task.detached(priority:.userInitiated) {
                    let cloud = try Engine.removedCells(project,step:step.sequence)
                    guard cloud.count == step.removed else {
                        throw StudioError("Removed cells differ from the selected cut. Reopen the review.")
                    }
                    try cloud.save(to:url)
                }
                try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            } catch {
                if !Task.isCancelled { exportError = error.localizedDescription }
            }
        }
    }

    private func save() {
        guard let report else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = original.name + "-edits.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try report.encoded().write(to:url,options:.atomic) }
        catch { NSAlert(error:error).runModal() }
    }
}
