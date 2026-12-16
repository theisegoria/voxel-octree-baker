import AppKit
import SwiftUI
import StudioKit

struct TerrainControls: View {
    let document: StudioDocument
    @Environment(\.undoManager) private var undo
    @State private var x = 0
    @State private var z = 0
    @State private var depthCM = 100
    @State private var request: Request?
    @State private var routeRequest: Request?
    @State private var tick = 0
    @State private var copied: Bool?
    private var project: Project { document.project }
    private var digs: [TerrainDig] { project.terrainDigs ?? [] }
    private var dig: TerrainDig { TerrainDig(x:x,z:z,depthCM:depthCM) }

    private struct Request: Identifiable {
        let id = UUID()
        let source: Project
    }

    private func commit(_ changes: [TerrainDig], _ label: String) {
        var updated = project
        updated.terrainDigs = changes.isEmpty ? nil : changes
        document.change(updated,undo:undo,name:NSLocalizedString(label,comment:"Terrain operation"))
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("Terrain columns").font(.headline)
            LabeledContent("Source grid",value:"\(project.terrainWidth) × \(project.terrainWidth)")
            if let region = project.terrainRegion {
                LabeledContent("Original map",value:"\(project.terrainMapWidth) × \(project.terrainMapWidth)")
                LabeledContent("Region origin",value:"X \(region.x) · Z \(region.z)")
                Text("Use coordinates from the original map.").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Terrain cell size",selection:Binding(get:{ Int(project["cell"]) },set:{ value in
                var updated = project
                updated["cell"] = Double(value)
                document.change(updated,undo:undo,name:String(localized:"Terrain cell size"))
            })) {
                ForEach(project.terrainCellSizes,id:\.self) { edge in
                    Text(verbatim:"\(edge) cm").tag(edge)
                }
            }
            Text("One sample covers 1 m². Sediment, soil and bedrock are removed from the top.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Text("Top-down dig").font(.headline)
            Button("Excavate Area…", systemImage: "circle.dotted") {
                request = Request(source: project)
            }.disabled(digs.count >= 512)
            Button("Review Routes…", systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
                routeRequest = Request(source: project)
            }
            HStack {
                Text("X")
                TextField("X",value:$x,format:.number).textFieldStyle(.roundedBorder)
                Text("Z")
                TextField("Z",value:$z,format:.number).textFieldStyle(.roundedBorder)
            }
            if let height = project.terrainHeightCM(x:x,z:z) {
                LabeledContent("Ground height",value:"\(height.formatted()) cm")
                if let water = project.terrainWaterMM(x:x,z:z) {
                    LabeledContent("Initial depth",value:"\(water.formatted()) mm")
                    if let after = project.terrainRemainingWaterMM(x: x, z: z), after != water {
                        LabeledContent("After digging", value: "\(after.formatted()) mm")
                    }
                }
            }
            LabeledContent("Dig depth (cm)") {
                TextField("Dig depth (cm)",value:$depthCM,format:.number).textFieldStyle(.roundedBorder)
                    .labelsHidden().frame(width:82)
            }
            HStack {
                Button("Dig") { commit(digs+[dig],"Dig") }.disabled(!project.canDig(dig))
                Button("Remove Last Point") { commit(Array(digs.dropLast()),"Remove Last Point") }.disabled(digs.isEmpty)
            }
            if !project.canDig(dig) {
                Text("Choose unprotected ground and a valid depth. Limit of 512 digs.").font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("Saved digs",value:String(digs.count))
            if !digs.isEmpty {
                Stepper("Terrain tick \(tick)", value: $tick, in: 0...120)
                Button("Copy Terrain Digs", systemImage: "doc.on.doc") {
                    guard let lines = try? project.terrainDigArguments(tick: tick) else { copied = false; return }
                    let board = NSPasteboard.general
                    board.clearContents()
                    copied = board.setString(lines.joined(separator: " "), forType: .string)
                }.help("Copy all cuts as --dig arguments for Terrain Studio’s simulate command.")
                if let copied {
                    if copied { Text("Terrain arguments copied.").font(.caption).foregroundStyle(.secondary) }
                    else { Text("Could not copy the cuts.").font(.caption).foregroundStyle(.red) }
                }
            }
            if let hash = project.terrainManifestHash {
                Text("Manifest SHA-256").font(.caption.bold())
                Text(verbatim:hash).font(.system(.caption2,design:.monospaced))
                    .textSelection(.enabled).foregroundStyle(.secondary)
            }
        }.font(.callout)
        .onChange(of: project.terrainRegion, initial: true) { _, region in
            x = region?.x ?? 0
            z = region?.z ?? 0
        }
        .onChange(of: digs) { copied = nil }
        .onChange(of: tick) { copied = nil }
        .onChange(of: project.terrainManifestHash, initial: true) { tick = project.terrainSnapshotTick }
        .sheet(item: $routeRequest) { input in TerrainRouteSheet(source: input.source) }
        .sheet(item: $request) { input in
            TerrainExcavationSheet(source: input.source) { additions in
                guard project == input.source else {
                    throw StudioError(String(localized: "The project changed. Close this review and reopen it."))
                }
                commit(digs + additions, "Excavate Area")
            }
        }
    }
}

/// Keep saved volume cuts separate from the authored Terrain layers.
struct VolumeControls: View {
    let document: StudioDocument
    @Environment(\.undoManager) private var undo
    @State private var request: Request?
    @State private var selected = 1
    private var project: Project { document.project }
    private var edits: [VolumeEdit] { project.edits ?? [] }

    private struct Request: Identifiable {
        let id = UUID()
        let source: Project
        let replacing: Int?
    }

    private func commit(_ next: [VolumeEdit]) {
        var updated = project
        updated.edits = next.isEmpty ? nil : next
        document.change(updated,undo:undo,name:String(localized:"Change terrain cuts"))
        selected = min(selected,max(1,next.count))
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("Terrain distance bricks").font(.headline)
            LabeledContent("Source grid",value:"\(project.terrainWidth) × \(project.terrainWidth)")
            LabeledContent("Volume cell") { Text(verbatim:"\(project.volumeCellM.formatted()) m") }
            Picker("Terrain cell size",selection:Binding(get:{ project["cell"] },set:{ value in
                var updated = project
                updated["cell"] = value
                document.change(updated,undo:undo,name:String(localized:"Terrain cell size"))
            })) {
                ForEach(project.volumeCellSizes,id:\.self) { edge in
                    Text(verbatim:"\(edge.formatted()) cm").tag(edge)
                }
            }
            Toggle("Partitioned bake",isOn:Binding(get:{ project.partitioned == true },set:{ enabled in
                var updated = project
                updated.partitioned = enabled ? true : nil
                document.change(updated,undo:undo,name:String(localized:"Partitioned bake"))
            }))
            Divider()
            Text("Terrain cuts").font(.headline)
            Text("Carve the solid voxels without changing the source bricks. Cuts stay in world metres when you change resolution.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Button("New Cut…",systemImage:"minus.circle") {
                request = Request(source:project,replacing:nil)
            }.disabled(edits.count >= 128)
            let saved = edits
            if !saved.isEmpty {
                // The selection identifies a numbered operation slot. Editing
                // its position, radius or type keeps the same slot selected.
                Picker("Saved cuts",selection:$selected) {
                    ForEach(1...saved.count,id:\.self) { number in
                        let op = saved[number-1].operation
                        let title = op.isCapsule ? String(localized:"Tunnel") :
                            op.isBox ? String(localized:"Box") : String(localized:"Sphere")
                        Text(verbatim:"\(number) · \(title)").tag(number)
                    }
                }
                HStack {
                    Button("Edit Cut…") { request = Request(source:project,replacing:selected-1) }
                    Button("Remove Cut") {
                        guard edits.indices.contains(selected-1) else { return }
                        var next = edits
                        next.remove(at:selected-1)
                        commit(next)
                    }
                }.disabled(!edits.indices.contains(selected-1))
            }
            if let hash = project.terrainManifestHash {
                Text("Manifest SHA-256").font(.caption.bold())
                Text(verbatim:hash).font(.system(.caption2,design:.monospaced))
                    .textSelection(.enabled).foregroundStyle(.secondary)
            }
        }.font(.callout)
        .onChange(of:edits.count) { _, count in selected = min(selected,max(count,1)) }
        .sheet(item:$request) { input in
            VolumeCutSheet(source:input.source,replacing:input.replacing) { edit in
                guard project == input.source else {
                    throw StudioError(String(localized:"The project changed. Close this review and reopen it."))
                }
                var next = edits
                if let index = input.replacing { next[index] = edit }
                else { next.append(edit); selected = next.count }
                commit(next)
            }
        }
    }
}
