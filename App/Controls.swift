import SwiftUI
import StudioKit
import UniformTypeIdentifiers

struct Controls: View {
    let document: StudioDocument
    let metrics: [(String,String)]
    let preview: StudioKit.Preview?
    let mesh: Bool
    let compare: () -> Void
    let canExport: Bool
    let exportPair: () -> Void
    let exportStream: () -> Void
    let exportRecipe: () -> Void
    let didExport: (URL) -> Void
    @State private var engineExport: EngineExportSnapshot?
    @State private var lighting = false
    @State private var coverage = false
    @State private var choosingPose = false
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
                    if document.project.isVolume {
                        VolumeControls(document:document)
                    } else if document.project.isTerrain {
                        TerrainControls(document:document)
                    } else if document.project.isOctree {
                        Text("Baked octree").font(.headline)
                        Text("This file contains baked voxels. Import a source mesh to change voxelisation settings. Export saves an identical copy.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                    Text(LocalizedStringKey(Workspace.section)).font(.headline)
                    if ["gltf","glb"].contains(Engine.recipeMeshExtension(document.project) ?? "") {
                        Button("Sample Morph Pose…",systemImage:"timeline.selection") { choosingPose = true }
                            .sheet(isPresented:$choosingPose) {
                                MorphPoseSheet(document:document,source:document.project)
                            }
                        if let pose = document.project.morphPose {
                            HStack {
                                Text(verbatim:"#\(pose.clip) · \(pose.seconds.formatted()) s").monospacedDigit()
                                Spacer()
                                Button("Use Base Mesh") {
                                    var next = document.project
                                    next.setMorphPose(nil)
                                    document.change(next,undo:undo,name:String(localized:"Use Base Mesh"))
                                }
                            }.font(.callout)
                        }
                    }
                    Toggle("Metal surface bake", isOn: Binding(get: { document.project.metal == true }, set: { enabled in
                        var next = document.project
                        next.metal = enabled ? true : nil
                        document.change(next, undo: undo, name: String(localized: "Change surface path"))
                    }))
                    Text("The GPU tests triangle coverage. The CPU resolves boundary cells and assigns attributes.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Partitioned bake", isOn: Binding(get: { document.project.partitioned == true }, set: { enabled in
                        var next = document.project
                        next.partitioned = enabled ? true : nil
                        document.change(next, undo: undo, name: String(localized: "Change surface path"))
                    }))
                    Text("Bakes one block of cells at a time and streams the export, for surface and solid bakes above two million cells. The file matches the single-pass bake.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    SolidControls(preview:preview,document:document)
                    ForEach(Engine.controls.filter { mesh || ($0.key != "gap" && $0.key != "clip") }) { control in
                        ParameterRow(control: control, document: document)
                    }
                    Divider()
                    Button("Compare Views…",systemImage:"viewfinder.circle",action:compare)
                        .disabled(!canExport)
                    Text("Check the six axes and camera angle against the original triangles.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    Button("Inspect Surface Coverage…",systemImage:"viewfinder",action:{ coverage = true })
                        .disabled(!canExport || document.project.solid == true || document.project.edits?.isEmpty == false)
                        .sheet(isPresented:$coverage) { SurfaceCoverageSheet(project:document.project) }
                    Group {
                        if document.project.solid == true || document.project.edits?.isEmpty == false {
                            Text("Use the original mesh with solid interiors off and no volume edits.")
                        } else {
                            Text("Check every cell against the source mesh, including hidden surfaces.")
                        }
                    }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    Divider()
                    Text("Export").font(.headline)
                    if Engine.recipeMeshExtension(document.project) != nil {
                        Button("Export Portable Recipe…",action:exportRecipe).disabled(!canExport)
                        Text("Keeps the bake settings and a relative reference to the original mesh.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    Text(LocalizedStringKey(Workspace.details)).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Export Precise Ray Pair…",action:exportPair)
                        .disabled(!canExport || document.project.metal == true || document.project.solid == true)
                    Text("For triangle hits, turn off Metal surface bake and Solid interiors. The extra file contains the source geometry. The viewer still shows voxel coverage.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    Button("Export Streaming Octree…",action:exportStream).disabled(!canExport)
                    Text("Writes the optional version 2 layout with a version for every chunk. Older readers need the normal export.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    Button("Export Engine Data…",systemImage:"shippingbox") {
                        if let source = preview?.engineSnapshot, source.matches(document.project) {
                            engineExport = source
                        }
                    }
                    .disabled(!canExport || mesh || preview?.engineSnapshot == nil)
                    .sheet(item:$engineExport) { source in
                        EngineExportSheet(source:source) { url in
                            if source.matches(document.project) { didExport(url) }
                        }
                    }
                    if mesh {
                        Text("Turn off Mesh to export engine data at bake resolution.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Sample Light Field…", systemImage: "lightbulb") { lighting = true }
                        .disabled(!canExport)
                        .sheet(isPresented: $lighting) { IrradianceSheet(project: document.project) }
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
                    updated.partitioned = nil
                    updated.setMorphPose(nil)
                    updated.edits = nil
                    if updated.isVolume { updated["cell"] = updated.volumeCellSizes.first ?? 100 }
                    else if updated.isTerrain { updated["cell"] = 100; updated.terrainDigs = nil }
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

struct ShellFillPicker: View {
    @Binding var parity: Bool

    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            Text("Shell fill").font(.subheadline.weight(.medium))
            Picker("Shell fill",selection:$parity) {
                Text("Union").tag(false)
                Text("Even–odd").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            Group {
                if parity {
                    Text("Nested shells form cavities. Overlapping interiors cancel in pairs. Saves a version 2 recipe.")
                } else {
                    Text("Fill every closed shell, including overlaps and nested interiors.")
                }
            }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }
}

struct SolidControls: View {
    @State private var reviewing = false
    let preview: StudioKit.Preview?
    let document: StudioDocument
    @Environment(\.undoManager) private var undo
    @State private var operation = VolumeEdit.Operation.cut
    @State private var material = VolumeEdit.Material.amber
    @State private var x = -0.38
    @State private var y = 0.28
    @State private var z = -0.15
    @State private var radius = 0.09
    @State private var endX = -0.1
    @State private var endY = 0.28
    @State private var endZ = -0.15
    @State private var roughness = 184.0
    @State private var brick: Data?
    @State private var brickName: String?
    @State private var brickError: String?
    private var edits: [VolumeEdit] { document.project.edits ?? [] }

    private func update(_ title: String, _ action: (inout Project) -> Void) {
        var next = document.project
        action(&next)
        document.change(next, undo:undo, name:NSLocalizedString(title, comment:"Solid edit undo"))
    }

    static func label(_ op: VolumeEdit.Operation) -> LocalizedStringKey {
        switch op {
        case .cut: "Cut sphere"
        case .add: "Add sphere"
        case .paint: "Paint sphere"
        case .cutBox: "Cut box"
        case .addBox: "Add box"
        case .paintBox: "Paint box"
        case .cutCapsule: "Cut capsule"
        case .addCapsule: "Add capsule"
        case .paintCapsule: "Paint capsule"
        case .roughness: "Roughness sphere"
        case .roughnessBox: "Roughness box"
        case .roughnessCapsule: "Roughness capsule"
        case .cutBrick: "Cut brick"
        case .addBrick: "Add brick"
        }
    }

    private func chooseBrick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension:"i16") ?? .data]
        panel.message = String(localized:"Choose a distance brick of 512 signed 16-bit samples.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            brick = try Engine.brickBrush(contentsOf:url)
            brickName = url.lastPathComponent
            brickError = nil
        } catch { brickError = error.localizedDescription }
    }

    var body: some View {
        VStack(alignment:.leading, spacing:9) {
            Toggle("Solid interiors",isOn:Binding(get: { document.project.solid == true }, set:{ enabled in
                update("Solid interiors") {
                    $0.solid = enabled ? true : nil
                }
            }))
            if document.project.solid == true {
                Text("Closed meshes only. Edits use scaled world metres.").font(.caption).foregroundStyle(.secondary)
                ShellFillPicker(parity:Binding(get:{ document.project.shellParity == true },set:{ enabled in
                    update("Shell fill") { $0.setShellParity(enabled) }
                }))
                Picker("Shape",selection:$operation) {
                    ForEach(VolumeEdit.Operation.allCases,id:\.self) { op in Text(Self.label(op)).tag(op) }
                }
                if operation.isRoughness {
                    LabeledContent("Roughness",value:String(Int(roughness)))
                    Slider(value:$roughness,in:0...255,step:1) { Text("Roughness") }
                    Text("Inspect roughness in the ray view. Dark is smooth and light is rough.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if !operation.isCut {
                    Picker("Edit material",selection:$material) {
                        Text("Amber").tag(VolumeEdit.Material.amber)
                        Text("Slate").tag(VolumeEdit.Material.slate)
                        Text("Chalk").tag(VolumeEdit.Material.chalk)
                    }
                }
                if operation.isBrick {
                    HStack {
                        Button("Load Brick…") { chooseBrick() }
                        if let brickName { Text(verbatim:brickName).font(.caption).lineLimit(1).truncationMode(.middle) }
                    }
                    Text("A brick is an 8 × 8 × 8 signed distance field. It stamps the cells whose centres it holds, across the centre plus and minus the half-extent.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    if let brickError { Text(verbatim:brickError).font(.caption).fixedSize(horizontal:false,vertical:true) }
                }
                if operation.isCapsule { Text("Start point").font(.caption) }
                HStack {
                    TextField("X",value:$x,format:.number)
                    TextField("Y",value:$y,format:.number)
                    TextField("Z",value:$z,format:.number)
                }.textFieldStyle(.roundedBorder)
                if operation.isCapsule {
                    Text("End point").font(.caption)
                    HStack {
                        TextField("End X",value:$endX,format:.number)
                        TextField("End Y",value:$endY,format:.number)
                        TextField("End Z",value:$endZ,format:.number)
                    }.textFieldStyle(.roundedBorder)
                }
                LabeledContent {
                    TextField("Size",value:$radius,format:.number).labelsHidden()
                        .frame(width:88).textFieldStyle(.roundedBorder)
                } label: {
                    if operation.isBox || operation.isBrick { Text("Half-extent") }
                    else { Text("Radius") }
                }
                HStack {
                    Button("Apply edit") {
                        let selected = operation.isCut || operation.isRoughness || material == .amber ? nil : material
                        let edit = VolumeEdit(operation:operation,center:SIMD3(x,y,z),radius:radius,material:selected,
                            end:operation.isCapsule ? SIMD3(endX,endY,endZ) : nil,
                            roughness:operation.isRoughness ? UInt8(roughness) : nil,
                            brick:operation.isBrick ? brick : nil)
                        update("Apply edit") { $0.edits = edits + [edit] }
                    }.disabled(radius <= 0 || edits.count >= 128 || ![x,y,z,radius].allSatisfy { abs($0) <= 4e12 }
                                || (operation.isCapsule && ![endX,endY,endZ].allSatisfy { abs($0) <= 4e12 })
                                || (operation.isBrick && brick == nil))
                    Button("Remove last") {
                        update("Remove last") { $0.edits = edits.count > 1 ? Array(edits.dropLast()) : nil }
                    }.disabled(edits.isEmpty)
                }
                LabeledContent("Saved edits", value: String(edits.count))
                Button("Review Solid Edits…",systemImage:"list.number") { reviewing = true }
                    .disabled(edits.isEmpty)
                    .sheet(isPresented:$reviewing) {
                        EditImpactSheet(document:document,preview:preview,undo:undo)
                    }
                EditLogControls(document:document)
            }
        }
    }
}

private struct EditLogControls: View {
    let document: StudioDocument
    @Environment(\.undoManager) private var undo
    private struct Request: Equatable {
        let url: URL
        let saving: Bool
        let project: Project
    }
    @State private var pending: Request?
    @State private var message: String?

    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Button("Save Log…") { choose(saving:true) }
                    .disabled(document.project.edits?.isEmpty != false)
                Button("Replay Log…") { choose(saving:false) }
                if pending != nil { ProgressView().controlSize(.small) }
            }.disabled(pending != nil)
            Text("Logs use the unedited solid as their base. Replay is undoable.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if let message { Text(message).font(.caption).fixedSize(horizontal:false,vertical:true) }
        }
        .task(id:pending) {
            guard let request = pending else { return }
            let task = Task.detached(priority:.userInitiated) { () throws -> Project? in
                let access = request.url.startAccessingSecurityScopedResource()
                defer { if access { request.url.stopAccessingSecurityScopedResource() } }
                if request.saving {
                    try Engine.exportEditLog(request.project,to:request.url)
                    return nil
                }
                return try Engine.replayEditLog(request.url,onto:request.project)
            }
            do {
                let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                try Task.checkCancellation()
                if let result {
                    if request.project == document.project {
                        document.change(result,undo:undo,name:String(localized:"Replay Log"))
                        message = String(localized:"Edit log replayed.")
                    } else {
                        message = String(localized:"The project changed. Select the log again.")
                    }
                } else { message = String(localized:"Edit log saved.") }
            } catch is CancellationError {} catch { message = error.localizedDescription }
            if pending == request { pending = nil }
        }
    }

    private func choose(saving: Bool) {
        let panel: NSSavePanel = saving ? NSSavePanel() : NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension:"svoedits") ?? .data]
        if saving { panel.nameFieldStringValue = document.project.name + ".svoedits" }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        message = nil
        pending = Request(url:url,saving:saving,project:document.project)
    }
}

/// Preview scrubbing is local to the sheet. Only Apply creates an undo step.
private struct MorphPoseSheet: View {
    let document: StudioDocument
    let source: Project
    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undo
    @State private var clips: [MorphClip]?
    @State private var selected: Int?
    @State private var seconds = 0.0
    @State private var rendered: MorphPose?
    @State private var mesh: Mesh?
    @State private var revision = 0
    @State private var issue: String?
    @State private var renderIssue: String?
    @State private var camera = Camera()
    @State private var dragStart: Camera?

    var body: some View {
        let current = clips?.first { $0.id == selected }
        let pose = current.map { MorphPose(clip:$0.id,seconds:seconds) }
        VStack(alignment:.leading,spacing:14) {
            Text("Sample Morph Pose").font(.title2.bold())
            Text(verbatim:source.inputName ?? source.name).lineLimit(1).truncationMode(.middle)
            if let current, let clips {
                Picker("Animation",selection:Binding(get:{ current.id },set:{ id in
                    selected = id
                    seconds = 0
                })) {
                    ForEach(clips) { clip in
                        Text(verbatim:"#\(clip.id)  \(clip.name ?? "")").tag(clip.id)
                    }
                }
                ZStack {
                    if let mesh {
                        let displayed = revision
                        Viewport(mesh:mesh,revision:revision,camera:camera) { failure in
                            if revision == displayed { renderIssue = failure }
                        }
                        .accessibilityLabel("Voxel pose preview")
                        .gesture(DragGesture().onChanged { event in
                            let start = dragStart ?? camera
                            dragStart = start
                            camera.yaw = start.yaw + event.translation.width / 120
                            camera.pitch = min(1.5,max(-1.5,start.pitch + event.translation.height / 120))
                        }.onEnded { _ in dragStart = nil })
                        .opacity(rendered == pose ? 1 : 0.35)
                    }
                    if rendered != pose && issue == nil { ProgressView() }
                }
                .frame(maxWidth:.infinity,minHeight:230,maxHeight:300)
                .background(.black,in:RoundedRectangle(cornerRadius:12))
                .clipShape(RoundedRectangle(cornerRadius:12))
                HStack {
                    if current.duration > 0 {
                        Slider(value:$seconds,in:0...current.duration) { Text("Time in seconds") }
                    }
                    TextField("Time in seconds",value:$seconds,format:.number.precision(.fractionLength(0...6)))
                        .frame(width:90).monospacedDigit()
                    Text(verbatim:"/ \(current.duration.formatted()) s").monospacedDigit()
                }
                Text("Drag to orbit. Apply saves this pose for baking and keeps the original animation.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if clips?.isEmpty == true {
                Text("This mesh has no morph animation.")
            } else if issue == nil { ProgressView() }
            if let warning = issue ?? renderIssue {
                Text(LocalizedStringKey(warning)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply Pose") {
                    guard let pose, pose == rendered, source == document.project else { return }
                    var next = source
                    next.setMorphPose(pose)
                    document.change(next,undo:undo,name:String(localized:"Apply Pose"))
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(pose == nil || rendered != pose || issue != nil || renderIssue != nil || source != document.project)
            }
        }.padding(20).frame(width:500)
        .task(id:source) {
            clips = nil
            selected = nil
            issue = nil
            mesh = nil
            renderIssue = nil
            rendered = nil
            do {
                let options = try await Engine.morphClips(in:source)
                try Task.checkCancellation()
                let saved = source.morphPose
                let initial = options.first { $0.id == saved?.clip } ?? options.first
                seconds = saved?.clip == initial?.id ? (saved?.seconds ?? 0) : 0
                selected = initial?.id
                clips = options
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
        .task(id:pose) {
            guard let pose else { return }
            issue = nil
            rendered = nil
            do {
                try await Task.sleep(for:.milliseconds(120))
                let next = try await Engine.poseMesh(pose,in:source)
                try Task.checkCancellation()
                revision += 1
                mesh = next
                rendered = pose
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}
