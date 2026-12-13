import SwiftUI

/// Screen 5: the scans on this iPhone.
struct LibraryScreen: View {
    @Environment(CaptureStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: StoredScan?

    var body: some View {
        NavigationStack {
            List {
                if store.scans.isEmpty {
                    Text("No scans yet.").foregroundStyle(.secondary).accessibilityIdentifier("library.empty")
                }
                ForEach(store.scans) { scan in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(scan.name)
                        if let problem = scan.problem {
                            Text(problem).font(.footnote).foregroundStyle(.red)
                        } else {
                            Text("\(scan.triangleCount.formatted()) triangles · \(scan.paletteSize) colours · \(scan.suggestedCellCm) cm cells")
                                .font(.footnote).foregroundStyle(.secondary)
                            ShareLink("Send", item: scan.url).font(.footnote)
                        }
                    }
                    .accessibilityIdentifier("library.scan")
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = scan }
                    }
                }
            }
            .navigationTitle("Library")
            .toolbar {
                Button("Done") { dismiss() }.accessibilityIdentifier("library.done")
            }
            .confirmationDialog("Delete this scan?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { scan in
                Button("Delete \(scan.name)", role: .destructive) { store.delete(scan) }
            } message: { _ in
                Text("The scan is removed from this iPhone. This cannot be undone.")
            }
            .onAppear { store.refresh() }
        }
    }
}
