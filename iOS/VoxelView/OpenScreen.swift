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

    var body: some View {
        @Bindable var library = library
        NavigationStack(path: $path) {
            List {
                Section("Demos") {
                    ForEach(library.demos) { row($0) }
                }
                Section {
                    if library.files.isEmpty {
                        Text("No octrees yet. Add an .svo file baked on your Mac with Add, AirDrop or the Files app.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(library.files) { item in
                        row(item).swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = item }
                        }
                    }
                } header: {
                    Text("On this iPhone")
                }
            }
            .navigationTitle("Voxel View")
            .navigationDestination(for: ViewerItem.self) { ViewScreen(item: $0) }
            .toolbar {
                Button("Add", systemImage: "plus") { importing = true }.accessibilityIdentifier("open.add")
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.voxelOctree]) { result in
                switch result {
                case .success(let url):
                    if let item = library.importFile(from: url) { path = [item] }
                case .failure(let error):
                    library.message = error.localizedDescription
                }
            }
            .confirmationDialog("Delete this octree?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { item in
                Button("Delete \(item.name)", role: .destructive) { library.delete(item) }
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
            if let item = library.importFile(from: url) { path = [item] }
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
