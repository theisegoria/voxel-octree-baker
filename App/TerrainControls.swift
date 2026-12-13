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
    }
}
