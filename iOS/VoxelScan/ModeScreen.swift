import SwiftUI

/// Screen 1: what to scan, and what each kind of scan needs.
struct ModeScreen: View {
    @Environment(CaptureStore.self) private var store
    @State private var session: ScanSession?
    @State private var showsLibrary = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        if let source = ScanSession.makeSource() {
                            session = ScanSession(source: source)
                        } else {
                            problem = "The sample room is missing from this copy of the app."
                        }
                    } label: {
                        ModeRow(symbol: "square.split.bottomrightquarter", title: "Room",
                                detail: roomDetail)
                    }
                    .accessibilityIdentifier("mode.room")
                    NavigationLink {
                        PhotoObjectScreen()
                    } label: {
                        ModeRow(symbol: "photo.on.rectangle.angled", title: "Object from photos",
                                detail: "Choose overlapping photos of one object to build a 3D model and voxelise it on this iPhone.")
                    }
                    .accessibilityIdentifier("mode.object")
                    ModeRow(symbol: "mountain.2", title: "Area", detail: "Not in this version. A corner of a garden or a rock outcrop.")
                        .foregroundStyle(.secondary)
                } footer: {
                    Text("A scan of a room is a map of your home. Scans stay on this iPhone until you share one.")
                }
            }
            .navigationTitle("Voxel Scan")
            .toolbar {
                Button("Library", systemImage: "tray.full") { showsLibrary = true }.accessibilityIdentifier("mode.library")
            }
            .navigationDestination(item: $session) { ScanScreen(session: $0) }
            .sheet(isPresented: $showsLibrary) { LibraryScreen() }
            .alert("Cannot scan", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK") { problem = nil }
            } message: {
                Text(problem ?? "")
            }
        }
    }

    private var roomDetail: String {
        if AppLaunch.session.isolated { return "Replay the recorded sample room with the camera off. Scans are saved in a temporary library." }
        if ScanSession.canScanLive {
            return "Walk the space slowly and point at every wall, the floor and the ceiling. A bedroom takes about one to three minutes."
        }
        return "This iPhone cannot scan a room: it needs a LiDAR scanner. Room plays the recorded sample room instead."
    }
}

extension ScanSession: Hashable {
    nonisolated static func == (a: ScanSession, b: ScanSession) -> Bool { a === b }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

private struct ModeRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol)
        }
        .padding(.vertical, 4)
    }
}
