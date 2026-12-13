#if !targetEnvironment(simulator)
import ARKit
import RealityKit
import ScanCore
import SwiftUI

/// The camera with ARKit's reconstructed mesh drawn over it, showing the session the scan reads from.
struct LiveCameraView: UIViewRepresentable {
    let source: LiveFrameSource

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        view.session = source.session
        view.debugOptions.insert(.showSceneUnderstanding)
        view.environment.sceneUnderstanding.options = []
        return view
    }

    func updateUIView(_ view: ARView, context: Context) {}
}
#endif
