#if canImport(ARKit) && os(iOS)
import ARKit
import Foundation
import simd

extension ScanCapability {
    /// What this phone supports.
    public static var current: ScanCapability {
        let tracking = ARWorldTrackingConfiguration.isSupported
        return ScanCapability(worldTracking: tracking,
                              sceneDepth: tracking && ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth),
                              sceneReconstruction: tracking && ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh),
                              meshClassification: tracking && ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification))
    }
}

/// A LiDAR world-tracking session: gravity-aligned, with scene depth and a classified mesh where the phone supports them.
@MainActor
public final class LiveFrameSource: FrameSource {
    public let events: AsyncStream<ScanEvent>
    public let isReplay = false
    public let capability = ScanCapability.current
    /// The session, so a view can show its camera.
    public let session: ARSession
    private let receiver: Receiver

    /// Pass the session of the view that shows the camera, or leave it out for a session of its own.
    public init(session: ARSession = ARSession(), policy: KeyframeStore.Policy = .init(), colourWidth: Int = 480) {
        self.session = session
        let (stream, continuation) = AsyncStream.makeStream(of: ScanEvent.self)
        events = stream
        receiver = Receiver(continuation: continuation, policy: policy, colourWidth: colourWidth)
        session.delegate = receiver
        session.delegateQueue = receiver.queue
    }

    public func start() {
        guard capability.canScanRooms else {
            receiver.continuation.yield(.failed("This iPhone has no LiDAR scanner, so it cannot scan a room."))
            return
        }
        session.run(configuration(), options: [.resetTracking, .removeExistingAnchors])
    }

    private func configuration() -> ARWorldTrackingConfiguration {
        let configuration = ARWorldTrackingConfiguration()
        configuration.worldAlignment = .gravity
        configuration.frameSemantics = [.sceneDepth]
        configuration.sceneReconstruction = capability.meshClassification ? .meshWithClassification : .mesh
        configuration.isAutoFocusEnabled = true
        return configuration
    }

    public func pause() { session.pause() }

    public func resume() {
        guard capability.canScanRooms else { return }
        session.run(configuration(), options: [])
    }

    public func stop() {
        session.pause()
        receiver.continuation.finish()
    }

    /// Receives ARKit callbacks on its own queue and turns them into events.
    private final class Receiver: NSObject, ARSessionDelegate, @unchecked Sendable {
        let continuation: AsyncStream<ScanEvent>.Continuation
        let queue = DispatchQueue(label: "scan-core.arkit")
        private let colourWidth: Int
        // Touched only on `queue`.
        private var gate: KeyframeStore
        private var lastPose = -Double.infinity
        private var lastTracking: TrackingQuality?

        init(continuation: AsyncStream<ScanEvent>.Continuation, policy: KeyframeStore.Policy, colourWidth: Int) {
            self.continuation = continuation
            self.colourWidth = max(colourWidth, 16)
            // The gate decides which frames are worth converting. It never fills, so the scan's own store sets the limit.
            gate = KeyframeStore(policy: .init(minimumTranslation: policy.minimumTranslation, minimumRotation: policy.minimumRotation, maximumCount: .max))
        }

        func session(_ session: ARSession, didUpdate frame: ARFrame) {
            report(frame.camera.trackingState)
            if frame.timestamp - lastPose >= 0.1 {
                lastPose = frame.timestamp
                continuation.yield(.camera(frame.camera.transform))
            }
            guard case .normal = frame.camera.trackingState, gate.wants(frame.camera.transform),
                  let depth = frame.sceneDepth, let confidence = depth.confidenceMap,
                  let keyframe = Self.keyframe(frame, depth: depth.depthMap, confidence: confidence, colourWidth: colourWidth) else { return }
            // Remember the pose without holding the images a second time.
            var marker = keyframe
            marker.rgb = [0, 0, 0]
            marker.colourIntrinsics = CameraIntrinsics(fx: 1, fy: 1, cx: 0, cy: 0, width: 1, height: 1)
            marker.depthIntrinsics = marker.colourIntrinsics
            marker.depthM = [0]
            marker.confidence = [0]
            gate.offer(marker)
            if gate.keyframes.count > 2 { gate = Self.trimmed(gate) }
            continuation.yield(.frame(keyframe))
        }

        /// Keep only the last pose, which is all the gate compares against.
        private static func trimmed(_ gate: KeyframeStore) -> KeyframeStore {
            var fresh = KeyframeStore(policy: gate.policy)
            if let last = gate.keyframes.last { fresh.offer(last) }
            return fresh
        }

        func session(_ session: ARSession, didAdd anchors: [ARAnchor]) { send(anchors) }
        func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) { send(anchors) }

        func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
            for anchor in anchors where anchor is ARMeshAnchor { continuation.yield(.meshRemoved(anchor.identifier)) }
        }

        func session(_ session: ARSession, didFailWithError error: Error) {
            continuation.yield(.failed(error.localizedDescription))
        }

        func sessionWasInterrupted(_ session: ARSession) {
            continuation.yield(.tracking(.limited("The scan was interrupted. Tracking may jump when it resumes.")))
        }

        private func send(_ anchors: [ARAnchor]) {
            for case let anchor as ARMeshAnchor in anchors {
                if let snapshot = Self.snapshot(anchor) { continuation.yield(.mesh(snapshot)) }
            }
        }

        private func report(_ state: ARCamera.TrackingState) {
            let quality: TrackingQuality
            switch state {
            case .normal: quality = .normal
            case .notAvailable: quality = .unavailable
            case .limited(let reason):
                switch reason {
                case .initializing: quality = .limited("Starting up. Move the phone slowly.")
                case .excessiveMotion: quality = .limited("Moving too fast. Slow down.")
                case .insufficientFeatures: quality = .limited("Not enough detail in view. Point at textured surfaces.")
                case .relocalizing: quality = .limited("Finding its place again. Hold still.")
                @unknown default: quality = .limited("Tracking is limited.")
                }
            }
            if quality != lastTracking {
                lastTracking = quality
                continuation.yield(.tracking(quality))
            }
        }

        /// Copies one mesh anchor out of ARKit's buffers.
        static func snapshot(_ anchor: ARMeshAnchor) -> MeshAnchorSnapshot? {
            let geometry = anchor.geometry
            let vertices = geometry.vertices, faces = geometry.faces
            guard faces.indexCountPerPrimitive == 3, faces.bytesPerIndex == 4, vertices.format == .float3 else { return nil }
            let vertexBase = vertices.buffer.contents() + vertices.offset
            var positions = [SIMD3<Float>]()
            positions.reserveCapacity(vertices.count)
            for index in 0..<vertices.count {
                let p = (vertexBase + index * vertices.stride).loadUnaligned(as: (Float, Float, Float).self)
                positions.append(SIMD3(p.0, p.1, p.2))
            }
            let faceBase = faces.buffer.contents()
            var indices = [UInt32]()
            indices.reserveCapacity(faces.count * 3)
            for slot in 0..<(faces.count * 3) { indices.append((faceBase + slot * 4).loadUnaligned(as: UInt32.self)) }
            var classes = [UInt8]()
            if let source = geometry.classification, source.count == faces.count {
                let classBase = source.buffer.contents() + source.offset
                classes.reserveCapacity(faces.count)
                for face in 0..<faces.count { classes.append((classBase + face * source.stride).loadUnaligned(as: UInt8.self)) }
            }
            let snapshot = MeshAnchorSnapshot(id: anchor.identifier, transform: anchor.transform, vertices: positions, faces: indices, classifications: classes)
            return snapshot.isConsistent ? snapshot : nil
        }

        /// The camera image reduced to `colourWidth` pixels across as sRGB, with the full depth and confidence maps.
        static func keyframe(_ frame: ARFrame, depth: CVPixelBuffer, confidence: CVPixelBuffer, colourWidth: Int) -> Keyframe? {
            guard CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_DepthFloat32,
                  CVPixelBufferGetPixelFormatType(confidence) == kCVPixelFormatType_OneComponent8 else { return nil }
            let camera = frame.camera
            let full = CameraIntrinsics(fx: camera.intrinsics[0][0], fy: camera.intrinsics[1][1], cx: camera.intrinsics[2][0], cy: camera.intrinsics[2][1],
                                        width: Int(camera.imageResolution.width), height: Int(camera.imageResolution.height))
            guard full.width > 0, full.height > 0 else { return nil }
            let width = min(colourWidth, full.width), height = max(1, width * full.height / full.width)
            guard let rgb = colours(frame.capturedImage, width: width, height: height) else { return nil }

            CVPixelBufferLockBaseAddress(depth, .readOnly)
            CVPixelBufferLockBaseAddress(confidence, .readOnly)
            defer {
                CVPixelBufferUnlockBaseAddress(depth, .readOnly)
                CVPixelBufferUnlockBaseAddress(confidence, .readOnly)
            }
            let depthWidth = CVPixelBufferGetWidth(depth), depthHeight = CVPixelBufferGetHeight(depth)
            guard let depthBase = CVPixelBufferGetBaseAddress(depth), let confidenceBase = CVPixelBufferGetBaseAddress(confidence),
                  CVPixelBufferGetWidth(confidence) == depthWidth, CVPixelBufferGetHeight(confidence) == depthHeight,
                  depthWidth > 1, depthHeight > 1 else { return nil }
            let depthRow = CVPixelBufferGetBytesPerRow(depth), confidenceRow = CVPixelBufferGetBytesPerRow(confidence)
            var metres = [Float](repeating: 0, count: depthWidth * depthHeight)
            var levels = [UInt8](repeating: 0, count: depthWidth * depthHeight)
            for y in 0..<depthHeight {
                let depths = (depthBase + y * depthRow).assumingMemoryBound(to: Float32.self)
                let marks = (confidenceBase + y * confidenceRow).assumingMemoryBound(to: UInt8.self)
                for x in 0..<depthWidth {
                    let value = depths[x]
                    metres[y * depthWidth + x] = value.isFinite && value > 0 ? value : 0
                    levels[y * depthWidth + x] = min(2, marks[x])
                }
            }
            return Keyframe(timestamp: frame.timestamp, worldFromCamera: camera.transform,
                            colourIntrinsics: full.scaled(toWidth: width, height: height), rgb: rgb,
                            depthIntrinsics: full.scaled(toWidth: depthWidth, height: depthHeight), depthM: metres, confidence: levels)
        }

        /// Full-range YCbCr camera pixels sampled at the centres of a `width` by `height` grid, as sRGB.
        static func colours(_ image: CVPixelBuffer, width: Int, height: Int) -> [UInt8]? {
            guard CVPixelBufferGetPlaneCount(image) == 2 else { return nil }
            CVPixelBufferLockBaseAddress(image, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            guard let lumaBase = CVPixelBufferGetBaseAddressOfPlane(image, 0), let chromaBase = CVPixelBufferGetBaseAddressOfPlane(image, 1) else { return nil }
            let imageWidth = CVPixelBufferGetWidthOfPlane(image, 0), imageHeight = CVPixelBufferGetHeightOfPlane(image, 0)
            let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(image, 0), chromaRow = CVPixelBufferGetBytesPerRowOfPlane(image, 1)
            let chromaWidth = CVPixelBufferGetWidthOfPlane(image, 1), chromaHeight = CVPixelBufferGetHeightOfPlane(image, 1)
            guard imageWidth > 0, imageHeight > 0, chromaWidth > 0, chromaHeight > 0 else { return nil }
            var rgb = [UInt8](repeating: 0, count: width * height * 3)
            for y in 0..<height {
                let v = min(imageHeight - 1, (2 * y + 1) * imageHeight / (2 * height))
                let luma = (lumaBase + v * lumaRow).assumingMemoryBound(to: UInt8.self)
                let chroma = (chromaBase + min(chromaHeight - 1, v / 2) * chromaRow).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    let u = min(imageWidth - 1, (2 * x + 1) * imageWidth / (2 * width))
                    let c = min(chromaWidth - 1, u / 2)
                    let colour = ColourProjection.srgb(luma: luma[u], cb: chroma[2 * c], cr: chroma[2 * c + 1])
                    let at = (y * width + x) * 3
                    rgb[at] = colour.x
                    rgb[at + 1] = colour.y
                    rgb[at + 2] = colour.z
                }
            }
            return rgb
        }
    }
}
#endif
