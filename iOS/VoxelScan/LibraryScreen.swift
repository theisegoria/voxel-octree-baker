import CompanionFormat
import SwiftUI
import UIKit

/// Screen 5: the scans on this iPhone.
struct LibraryScreen: View {
    @Environment(CaptureStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: StoredScan?

    var body: some View {
        NavigationStack {
            List {
                if store.loading {
                    ProgressView("Checking scans…")
                } else if store.scans.isEmpty {
                    Text("No scans yet.").foregroundStyle(.secondary).accessibilityIdentifier("library.empty")
                }
                ForEach(store.scans) { scan in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(scan.name).accessibilityIdentifier("library.scan")
                        if let problem = scan.problem {
                            Text(problem).font(.footnote).foregroundStyle(.red)
                        } else {
                            Group {
                                if scan.hasFaceColours {
                                    Text("\(scan.triangleCount.formatted()) triangles · Original face colours · \(scan.suggestedCellCm) cm cells")
                                } else {
                                    Text("\(scan.triangleCount.formatted()) triangles · \(scan.paletteSize) colours · \(scan.suggestedCellCm) cm cells")
                                }
                            }
                            .font(.footnote).foregroundStyle(.secondary)
                            HStack(spacing: 24) {
                                NavigationLink(value: scan) {
                                    Label("Review", systemImage: "cube")
                                }
                                .accessibilityIdentifier("library.open")
                                ScanShareButton(scan: scan)
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.regular)
                            .padding(.vertical, 4)
                        }
                    }
                    .swipeActions {
                        if scan.canDelete {
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = scan }
                        }
                    }
                }
            }
            .navigationTitle("Library")
            .navigationDestination(for: StoredScan.self) { scan in
                SavedScanReview(saved: scan)
                    .navigationTitle(scan.name)
                    .navigationBarTitleDisplayMode(.inline)
            }
            .toolbar {
                Button("Done") { dismiss() }.accessibilityIdentifier("library.done")
            }
            .confirmationDialog("Delete this scan?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { scan in
                Button("Delete \(scan.name)", role: .destructive) { Task { await store.delete(scan) } }
            } message: { _ in
                Text("The scan is removed from this iPhone. This cannot be undone.")
            }
            .alert("Could not delete", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
                Button("OK") { store.message = nil }
            } message: {
                Text(store.message ?? "")
            }
            .task(id: scenePhase) { if scenePhase == .active { await store.refresh() } }
            .refreshable { await store.refresh() }
        }
    }
}

private struct SavedScanReview: View {
    let saved: StoredScan
    @Environment(CaptureStore.self) private var store
    @State private var scan: VoxelScan.Prepared?
    @State private var problem: String?

    var body: some View {
        Group {
            if let scan {
                ReviewScreen(object: scan, saved: saved)
            } else if let problem {
                ContentUnavailableView("Could not open scan", systemImage: "exclamationmark.triangle",
                                       description: Text(verbatim: problem))
            } else {
                ProgressView("Opening scan…")
            }
        }
        .task(id: saved) {
            guard scan == nil else { return }
            do {
                let loaded = try await CaptureStore.reopen(saved, in: store.folder)
                try Task.checkCancellation()
                scan = loaded
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}

/// Review and Library both send the revision the owner saw.
struct ScanShareButton: View {
    let scan: StoredScan
    @Environment(CaptureStore.self) private var store
    @State private var preparing = false
    @State private var transfer: ScanTransfer?
    @State private var failure: String?

    var body: some View {
        Button {
            preparing = true
        } label: {
            if preparing { ProgressView("Preparing scan…") }
            else { Label("Send", systemImage: "square.and.arrow.up") }
        }
        .disabled(preparing)
        .task(id: preparing) {
            guard preparing else { return }
            defer { preparing = false }
            do {
                let copy = try await CaptureStore.prepareTransfer(scan, in: store.folder)
                try Task.checkCancellation()
                transfer = copy
            } catch is CancellationError {
                // Leaving the screen discards the private copy.
            } catch {
                failure = error.localizedDescription
            }
        }
        .sheet(item: $transfer) { ScanActivity(transfer: $0) }
        .alert("Could not send", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }
}

private struct ScanActivity: UIViewControllerRepresentable {
    let transfer: ScanTransfer
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let activity = UIActivityViewController(activityItems: [transfer.url], applicationActivities: nil)
        activity.completionWithItemsHandler = { [transfer] _, _, _, _ in
            withExtendedLifetime(transfer) { dismiss() }
        }
        return activity
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
