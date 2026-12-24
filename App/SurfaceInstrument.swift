import Metal
import StudioKit
import SwiftUI

/// Each request captures a camera and a preview revision. A completed
/// command from an old preview may never replace a new surface pin.
struct SurfacePick: Sendable {
    let id = UUID()
    let revision: Int
    let point: SIMD2<Double>
    let lens: ViewerLens
    let probe: ViewerProbe
}

@MainActor @Observable final class SurfaceInstrument {
    var enabled = false
    var ruler = ViewerRuler()
    private(set) var pending: SurfacePick?
    private(set) var message: LocalizedStringKey?
    private(set) var copied = false
    private var probe: ViewerProbe?
    private var revision = -1

    var ready: Bool { probe != nil && pending == nil }

    func attach(_ snapshot: EngineExportSnapshot?, revision: Int) async {
        clear()
        probe = nil
        self.revision = revision
        guard let snapshot, enabled else { return }
        do {
            let reader = try await ViewerProbe.open(snapshot)
            try Task.checkCancellation()
            if revision == self.revision, enabled { probe = reader }
        } catch {
            if !Task.isCancelled { message = "Could not read this octree for measurement." }
        }
    }

    func pick(_ point: SIMD2<Double>, lens: ViewerLens, revision: Int) {
        guard let probe, enabled, ready, revision == self.revision else { return }
        copied = false
        message = nil
        pending = SurfacePick(revision: revision, point: point, lens: lens, probe: probe)
    }

    func complete(_ id: UUID, sample: ViewerSample?, failed: Bool) {
        guard pending?.id == id, enabled else { return }
        pending = nil
        guard !failed else { message = "Could not measure this surface."; return }
        guard let sample else { message = "No surface at that pixel. Try another point."; return }
        ruler.place(sample)
        message = nil
    }

    func clear() {
        pending = nil
        copied = false
        ruler = ViewerRuler()
        message = nil
    }

    func copyReport() {
        guard let json = try? ruler.json() else { message = "Could not copy measurements."; return }
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(json, forType: .string)
        message = copied ? nil : "Could not copy measurements."
    }
}

/// One additional compute thread per pick. The renderer and the probe
/// share the validated mapping, queue, exact drawable size and Metal ray.
@MainActor final class SurfaceSampler {
    let pipeline: MTLComputePipelineState
    private var submitted: UUID?
    private var outputs: [UUID: MTLBuffer] = [:]

    init?(device: MTLDevice) {
        guard let function = device.makeDefaultLibrary()?.makeFunction(name: "rayViewportProbe"),
              let state = try? device.makeComputePipelineState(function: function) else { return nil }
        pipeline = state
    }

    func sample(_ pick: SurfacePick, size: SIMD2<Int>, mapping: MTLBuffer,
                queue: MTLCommandQueue, instrument: SurfaceInstrument) {
        guard pick.id != submitted else { return }
        submitted = pick.id
        guard var texel = ViewerLens.texel(at: pick.point, size: size),
              let result = queue.device.makeBuffer(length: ViewerProbe.rowCount * 16, options: .storageModeShared),
              let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            Task { @MainActor in instrument.complete(pick.id, sample: nil, failed: true) }
            return
        }
        var uniforms = pick.lens.uniforms(mode: 0)
        var eye = pick.lens.position
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(mapping, offset: 0, index: 0)
        encoder.setBytes(&uniforms, length: 16, index: 1)
        encoder.setBytes(&eye, length: 16, index: 2)
        encoder.setBytes(&texel, length: 16, index: 3)
        encoder.setBuffer(result, offset: 0, index: 4)
        let one = MTLSize(width: 1, height: 1, depth: 1)
        encoder.dispatchThreads(one, threadsPerThreadgroup: one)
        encoder.endEncoding()
        outputs[pick.id] = result
        command.addCompletedHandler { command in
            let success = command.status == .completed
            Task { @MainActor in
                guard let output = self.outputs.removeValue(forKey: pick.id), success else {
                    instrument.complete(pick.id, sample: nil, failed: true)
                    return
                }
                do {
                    let words = output.contents().assumingMemoryBound(to: SIMD4<UInt32>.self)
                    let rows = Array(UnsafeBufferPointer(start: words, count: ViewerProbe.rowCount))
                    instrument.complete(pick.id, sample: try pick.probe.sample(rows), failed: false)
                } catch { instrument.complete(pick.id, sample: nil, failed: true) }
            }
        }
        command.commit()
    }
}
