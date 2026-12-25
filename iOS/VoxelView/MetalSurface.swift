import MetalKit
import SVOReader
import SwiftUI

/// The drawable is the final colour attachment. Only timings return to SwiftUI.
struct MetalSurface: UIViewRepresentable {
    let model: ViewerModel
    let renderer: ReplayMetal
    let scene: ReplayScene
    let scale: Double

    func makeCoordinator() -> Presenter { Presenter() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.delegate = context.coordinator
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.autoResizeDrawable = false
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "view.image"
        view.accessibilityLabel = "Octree \(model.name)"
        view.accessibilityTraits = .image
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.content = self
        view.setNeedsDisplay()
    }

    @MainActor final class Presenter: NSObject, MTKViewDelegate {
        var content: MetalSurface?
        private var flight = DrawFlight()

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let content, view.bounds.width > 0, view.bounds.height > 0 else { return }
            if flight.deferIfBusy() { return }
            let width = max(16, Int((view.bounds.width * view.contentScaleFactor * content.scale).rounded()))
            let height = max(16, Int((view.bounds.height * view.contentScaleFactor * content.scale).rounded()))
            let size = CGSize(width: width, height: height)
            if view.drawableSize != size { view.drawableSize = size }
            guard let drawable = view.currentDrawable else { return }
            let start = ContinuousClock.now
            guard let command = content.renderer.encode(content.scene, into: drawable.texture) else {
                content.model.fallback()
                return
            }
            flight.begin()
            command.present(drawable)
            command.addCompletedHandler { [weak self, weak view, weak model = content.model] result in
                let success = result.status == .completed
                Task { @MainActor in
                    let redraw = self?.flight.complete() == true
                    if success {
                        model?.didRender(started: start, width: width, height: height)
                        if redraw { view?.setNeedsDisplay() }
                    } else { model?.fallback() }
                }
            }
            command.commit()
        }
    }
}

/// Coalesce edits made while the drawable is busy. A paused camera has
/// no subsequent frame to trigger a retry.
struct DrawFlight {
    private var busy = false
    private var pending = false

    mutating func deferIfBusy() -> Bool {
        if busy { pending = true }
        return busy
    }

    mutating func begin() { busy = true }

    mutating func complete() -> Bool {
        defer { busy = false; pending = false }
        return pending
    }
}
