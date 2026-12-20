import AppKit
import StudioKit
import SwiftUI
import UniformTypeIdentifiers

struct EngineExportSheet: View {
    private enum Kind { case occluders, density, farfield }

    private struct Job: Equatable, Sendable {
        let output: EngineOutput
        let destination: URL
        let useMesh: Bool
    }

    let source: EngineExportSnapshot
    let didExport: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var kind: Kind
    @State private var cap = 256
    @State private var samplePower: Int
    @State private var occupancy = false
    @State private var useMesh: Bool
    @State private var level: Int
    @State private var merge = false
    @State private var job: Job?
    @State private var issue: String?

    init(source: EngineExportSnapshot, didExport: @escaping (URL) -> Void) {
        self.source = source
        self.didExport = didExport
        _kind = State(initialValue:source.solid ? .occluders : .farfield)
        _level = State(initialValue:min(5,source.depth))
        _samplePower = State(initialValue:min(2,source.depth))
        _useMesh = State(initialValue:source.canUseMesh)
    }

    private var output: EngineOutput {
        switch kind {
        case .occluders: .occluders(cap:cap)
        case .density: .density(factor:1 << samplePower,occupancy:occupancy)
        case .farfield: .farfield(level:level,merged:merge)
        }
    }

    private var allowsMesh: Bool {
        source.canUseMesh && (kind == .occluders || (kind == .density && !occupancy))
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Export Engine Data").font(.title2.bold())
            Text(verbatim:source.name)
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Divider()
            Form {
                Picker("Output",selection:$kind) {
                    if source.solid {
                        Text("Occluders").tag(Kind.occluders)
                        Text("Density").tag(Kind.density)
                    }
                    Text("Far-field proxies").tag(Kind.farfield)
                }
                options
                if allowsMesh {
                    Toggle("Use original triangles",isOn:$useMesh)
                }
            }
            .disabled(job != nil)
            Group {
                switch kind {
                case .occluders:
                    Text("Writes interior boxes and a glTF preview. Choose a new name for both files.")
                    if !allowsMesh || !useMesh {
                        Text("Use these boxes only to cull the voxel scene. They can hide visible parts of the original mesh.")
                    }
                case .density:
                    if occupancy {
                        Text("One bit marks each block containing an occupied voxel.")
                    } else if allowsMesh && useMesh {
                        Text("Signed distance in metres to one closed mesh shell.")
                    } else {
                        Text("Signed distance in metres to the boundary of the baked voxels.")
                    }
                case .farfield:
                    Text("Each box covers an occupied node at the selected level. Merging joins adjacent boxes.")
                    if !source.solid {
                        Text("For occluders and density, enable Solid interiors or open a solid version 2 stream.")
                    }
                }
            }
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if let issue {
                Label { Text(verbatim:issue).textSelection(.enabled) } icon: {
                    Image(systemName:"exclamationmark.triangle")
                }
                .fixedSize(horizontal:false,vertical:true)
            }
            Divider()
            HStack {
                if job != nil { ProgressView("Exporting…").controlSize(.small) }
                else { Text(verbatim:"." + output.fileExtension).monospaced().foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel",role:.cancel) {
                    if job == nil { dismiss() } else { job = nil }
                }.keyboardShortcut(.cancelAction)
                Button("Save…",action:chooseDestination)
                    .keyboardShortcut(.defaultAction).disabled(job != nil)
            }
        }
        .padding(20)
        .frame(minWidth:420,idealWidth:470,maxWidth:600)
        .fixedSize(horizontal:false,vertical:true)
        .interactiveDismissDisabled(job != nil)
        .task(id:job) {
            guard let request = job else { return }
            do {
                try await Self.write(source,request)
                try Task.checkCancellation()
                didExport(request.destination)
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                job = nil
                let message = (error as? StudioError)?.message ?? error.localizedDescription
                issue = Bundle.main.localizedString(forKey:message,value:message,table:nil)
            }
        }
    }

    @ViewBuilder private var options: some View {
        switch kind {
        case .occluders:
            Picker("Boxes per 16 m tile",selection:$cap) {
                ForEach([16,32,64,128,256,512,1024,2048],id:\.self) { Text($0,format:.number).tag($0) }
            }
        case .density:
            Picker("Voxels per sample edge",selection:$samplePower) {
                ForEach(0...source.depth,id:\.self) { power in Text(1 << power,format:.number).tag(power) }
            }
            Toggle("Store occupancy bits",isOn:$occupancy)
        case .farfield:
            Picker("Octree level",selection:$level) {
                ForEach(0...source.depth,id:\.self) { Text($0,format:.number).tag($0) }
            }
            Toggle("Merge adjacent boxes",isOn:$merge)
        }
    }

    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = source.name + "." + output.fileExtension
        if let type = UTType(filenameExtension:output.fileExtension) { panel.allowedContentTypes = [type] }
        panel.message = String(localized:"Choose a new filename. Existing engine data is preserved.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        issue = nil
        job = Job(output:output,destination:url,useMesh:allowsMesh && useMesh)
    }

    @concurrent private static func write(_ source: EngineExportSnapshot, _ job: Job) async throws {
        try source.export(job.output,to:job.destination,useMesh:job.useMesh)
    }
}
