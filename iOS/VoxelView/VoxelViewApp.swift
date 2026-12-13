import SwiftUI

@main
struct VoxelViewApp: App {
    @State private var library = ViewerLibrary()
    @State private var showsFirstRun = false

    init() {
        if AppLaunch.resetsState {
            UserDefaults.standard.removeObject(forKey: FirstRun.key)
            UserDefaults.standard.removeObject(forKey: "renderScale")
        }
    }

    var body: some Scene {
        WindowGroup {
            OpenScreen()
                .environment(library)
                .onAppear {
                    if AppLaunch.resetsState { library.deleteAll() }
                    library.refresh()
                    showsFirstRun = FirstRun.isNeeded
                }
                .sheet(isPresented: $showsFirstRun) {
                    FirstRunNote(title: "Voxel View", points: [
                        ("cube.transparent", "Voxel View shows octrees baked by Voxel Octree Baker on your Mac."),
                        ("play.rectangle", "This version draws them along a recorded camera path. It does not use the camera yet."),
                        ("lock", "Files you add stay on this iPhone. Nothing is sent anywhere, and there is no account.")
                    ]) {
                        FirstRun.isNeeded = false
                        showsFirstRun = false
                    }
                }
        }
    }
}
