import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// The baker's octree file. The Mac app declares no type for it, so this app imports one.
    static let voxelOctree = UTType(importedAs: "io.github.theisegoria.voxeloctreebaker.svo", conformingTo: .data)
}

/// Screen 1: the bundled demos and the octrees on this iPhone.
struct OpenScreen: View {
    @Environment(ViewerLibrary.self) private var library
    @State private var importing = false
    @State private var path: [ViewerItem] = []
    @State private var deleting: ViewerItem?
    @State private var selection: URL?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var library = library
        NavigationStack(path: $path) {
            List {
                if library.adding { ProgressView("Checking octree…") }
                Section("Demos") {
                    ForEach(library.demos) { row($0) }
                }
                Section {
                    if library.files.isEmpty && library.loading {
                        ProgressView()
                    } else if library.files.isEmpty && AppLaunch.session.isolated {
                        Text("Use Add to copy an .svo file into this temporary library.")
                            .foregroundStyle(.secondary)
                    } else if library.files.isEmpty {
                        Text("No octrees yet. Add an .svo file baked on your Mac with Add, AirDrop or the Files app.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(library.files) { item in
                        row(item).swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = item }
                        }
                    }
                } header: {
                    if AppLaunch.session.isolated {
                        Text("Temporary library")
                    } else {
                        Text("On this iPhone")
                    }
                }
            }
            .disabled(library.adding || library.removing)
            .refreshable { await library.refresh() }
            .navigationTitle("Voxel View")
            .navigationDestination(for: ViewerItem.self) { ViewScreen(item: $0) }
            .toolbar {
                if library.adding {
                    Button("Cancel", role: .cancel) { selection = nil }
                        .accessibilityIdentifier("open.cancel")
                } else {
                    Button("Add", systemImage: "plus") { importing = true }
                        .accessibilityIdentifier("open.add")
                        .disabled(library.removing)
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.voxelOctree]) { result in
                switch result {
                case .success(let url):
                    selection = url
                case .failure(let error):
                    library.message = error.localizedDescription
                }
            }
            .confirmationDialog("Delete this octree?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { item in
                Button("Delete \(item.name)", role: .destructive) {
                    Task { await library.delete(item) }
                }
            } message: { _ in
                Text("The copy on this iPhone is removed. The file on your Mac is not touched.")
            }
            .alert("Could not open", isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
                Button("OK") { library.message = nil }
            } message: {
                Text(library.message ?? "")
            }
        }
        .onOpenURL { url in
            // A hosted or replay launch must not automatically copy a real
            // document delivered by Files. The explicit Add picker still works.
            guard !AppLaunch.session.isolated else { return }
            if selection != nil || library.adding || library.removing {
                library.message = "The library is busy. Open this file again when the current operation finishes."
            } else { selection = url }
        }
        .task(id: phase) {
            if phase == .active { await library.refresh() }
        }
        .task(id: selection) {
            guard let url = selection else { return }
            let item = await library.importFile(from: url)
            guard !Task.isCancelled else { return }
            selection = nil
            if let item { path = [item] }
        }
    }

    @ViewBuilder private func row(_ item: ViewerItem) -> some View {
        NavigationLink(value: item) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                Text("\(item.detail) · \(item.bytes.formatted(.byteCount(style: .file)))")
                    .font(.footnote)
                    .foregroundStyle(item.readable ? Color.secondary : Color.red)
            }
        }
        .disabled(!item.readable)
        .accessibilityIdentifier("open.item.\(item.name)")
    }
}
