import SwiftUI

@main
struct VoxelScanApp: App {
    @State private var store = CaptureStore()
    @State private var showsFirstRun = false

    init() {
        if AppLaunch.resetsState { UserDefaults.standard.removeObject(forKey: FirstRun.key) }
    }

    var body: some Scene {
        WindowGroup {
            ModeScreen()
                .environment(store)
                .onAppear {
                    if AppLaunch.resetsState { store.deleteAll() }
                    store.refresh()
                    showsFirstRun = FirstRun.isNeeded
                }
                .sheet(isPresented: $showsFirstRun) {
                    FirstRunNote(title: "Voxel Scan", points: [
                        ("camera.viewfinder", "Voxel Scan measures a room with the camera and the LiDAR scanner, and colours the shape it finds."),
                        ("house.lodge", "A scan of a room is personal data: it is a map of your home. Scans are kept on this iPhone, locked with it."),
                        ("square.and.arrow.up", "A scan leaves this iPhone only when you share it. Camera pictures are not part of a scan, and no location is recorded."),
                        ("lock", "Nothing is sent anywhere else, and there is no account.")
                    ]) {
                        FirstRun.isNeeded = false
                        showsFirstRun = false
                    }
                }
        }
    }
}
