import SwiftUI
import StudioKit

struct TerrainControls: View {
    let document: StudioDocument
    @Environment(\.undoManager) private var undo
    @State private var x = 0
    @State private var z = 0
    @State private var depthCM = 100
    private var project: Project { document.project }
    private var digs: [TerrainDig] { project.terrainDigs ?? [] }
    private var dig: TerrainDig { TerrainDig(x:x,z:z,depthCM:depthCM) }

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
                }
            }
            LabeledContent("Dig depth (cm)") {
                TextField("Dig depth (cm)",value:$depthCM,format:.number).textFieldStyle(.roundedBorder)
                    .labelsHidden().frame(width:82)
            }
            HStack {
                Button("Dig") { commit(digs+[dig],"Dig") }.disabled(!project.canDig(dig))
                Button("Undo last dig") { commit(Array(digs.dropLast()),"Undo last dig") }.disabled(digs.isEmpty)
            }
            if !project.canDig(dig) {
                Text("Invalid depth, protected cell or dig limit reached.").font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("Saved digs",value:String(digs.count))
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
    }
}

/// A Terrain 1.3 bundle read from its signed distance bricks. Layers are
/// edited in Terrain Studio, so only the voxel size changes here.
struct VolumeControls: View {
    let document: StudioDocument
    @Environment(\.undoManager) private var undo
    private var project: Project { document.project }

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
            Text("A cell is solid where the signed field at its centre is zero or negative. Caves and overhangs come from the bricks, without a mesh. Edit the layers in Terrain Studio.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if let hash = project.terrainManifestHash {
                Text("Manifest SHA-256").font(.caption.bold())
                Text(verbatim:hash).font(.system(.caption2,design:.monospaced))
                    .textSelection(.enabled).foregroundStyle(.secondary)
            }
        }.font(.callout)
    }
}
