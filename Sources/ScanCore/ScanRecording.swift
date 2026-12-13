import Foundation
import simd

public struct ScanRecordingError: LocalizedError, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A recorded scan session: mesh anchor versions and keyframes, each with its time on the capture clock.
/// A replay source plays one back through the same events a live session sends.
public struct ScanRecording: Sendable, Equatable {
    public struct AnchorEvent: Sendable, Equatable {
        public var timestamp: Double
        public var snapshot: MeshAnchorSnapshot
        public init(timestamp: Double, snapshot: MeshAnchorSnapshot) {
            self.timestamp = timestamp
            self.snapshot = snapshot
        }
    }

    public var anchors: [AnchorEvent]
    public var keyframes: [Keyframe]

    public init(anchors: [AnchorEvent] = [], keyframes: [Keyframe] = []) {
        self.anchors = anchors
        self.keyframes = keyframes
    }

    public static let magic: [UInt8] = [0x53, 0x43, 0x4E, 0x52]
    public static let version: UInt32 = 1
    public static let fileExtension = "scanrec"

    /// Little-endian bytes: `SCNR`, version, anchor event count, keyframe count, then the records. Every record is padded to four bytes.
    public func encoded() -> Data {
        var data = Data(Self.magic)
        func append<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        func put(_ value: UInt32) { append(value.littleEndian) }
        func put(_ value: Float) { append(value.bitPattern.littleEndian) }
        func put(_ value: Double) { append(value.bitPattern.littleEndian) }
        func put(_ matrix: simd_float4x4) {
            for column in [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3] { for row in 0..<4 { put(column[row]) } }
        }
        func put(_ bytes: [UInt8]) {
            data.append(contentsOf: bytes)
            data.append(contentsOf: [UInt8](repeating: 0, count: (4 - bytes.count % 4) % 4))
        }
        func put(_ k: CameraIntrinsics) {
            put(k.fx); put(k.fy); put(k.cx); put(k.cy)
            put(UInt32(k.width)); put(UInt32(k.height))
        }
        put(Self.version)
        put(UInt32(anchors.count))
        put(UInt32(keyframes.count))
        for event in anchors {
            put(event.timestamp)
            put(withUnsafeBytes(of: event.snapshot.id.uuid) { Array($0) })
            put(event.snapshot.transform)
            put(UInt32(event.snapshot.vertices.count))
            put(UInt32(event.snapshot.faceCount))
            put(UInt32(event.snapshot.classifications.isEmpty ? 0 : 1))
            for vertex in event.snapshot.vertices { put(vertex.x); put(vertex.y); put(vertex.z) }
            for index in event.snapshot.faces { put(index) }
            put(event.snapshot.classifications)
        }
        for frame in keyframes {
            put(frame.timestamp)
            put(frame.worldFromCamera)
            put(frame.colourIntrinsics)
            put(frame.depthIntrinsics)
            put(frame.rgb)
            for depth in frame.depthM { put(depth) }
            put(frame.confidence)
        }
        return data
    }

    public init(_ data: Data) throws {
        let bytes = [UInt8](data)
        var at = 0
        let invalid = ScanRecordingError("The scan recording is damaged or cut short.")
        func need(_ count: Int) throws { guard count >= 0, at + count <= bytes.count else { throw invalid } }
        func u32() throws -> UInt32 {
            try need(4)
            defer { at += 4 }
            return UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
        }
        func float() throws -> Float { Float(bitPattern: try u32()) }
        func double() throws -> Double {
            let low = UInt64(try u32()), high = UInt64(try u32())
            return Double(bitPattern: low | high << 32)
        }
        func matrix() throws -> simd_float4x4 {
            var columns = [SIMD4<Float>]()
            for _ in 0..<4 { columns.append(SIMD4(try float(), try float(), try float(), try float())) }
            return simd_float4x4(columns[0], columns[1], columns[2], columns[3])
        }
        func raw(_ count: Int) throws -> [UInt8] {
            let padded = count + (4 - count % 4) % 4
            try need(padded)
            defer { at += padded }
            return Array(bytes[at..<(at + count)])
        }
        func intrinsics() throws -> CameraIntrinsics {
            let k = CameraIntrinsics(fx: try float(), fy: try float(), cx: try float(), cy: try float(), width: Int(try u32()), height: Int(try u32()))
            guard k.width > 0, k.height > 0, k.width <= 8_192, k.height <= 8_192 else { throw invalid }
            return k
        }
        guard bytes.count >= 16, Array(bytes[0..<4]) == Self.magic else { throw ScanRecordingError("This file is not a scan recording.") }
        at = 4
        let version = try u32()
        guard version == Self.version else { throw ScanRecordingError("Scan recording version \(version) is not supported. This build reads version \(Self.version).") }
        let anchorCount = Int(try u32()), frameCount = Int(try u32())
        anchors = []
        keyframes = []
        for _ in 0..<anchorCount {
            let time = try double()
            let id = try raw(16)
            let transform = try matrix()
            let vertexCount = Int(try u32()), faceCount = Int(try u32()), classified = try u32()
            try need(vertexCount * 12 + faceCount * 12)
            var vertices = [SIMD3<Float>]()
            vertices.reserveCapacity(vertexCount)
            for _ in 0..<vertexCount { vertices.append(SIMD3(try float(), try float(), try float())) }
            var faces = [UInt32]()
            faces.reserveCapacity(faceCount * 3)
            for _ in 0..<(faceCount * 3) { faces.append(try u32()) }
            let classes = classified == 1 ? try raw(faceCount) : []
            let uuid = UUID(uuid: (id[0], id[1], id[2], id[3], id[4], id[5], id[6], id[7], id[8], id[9], id[10], id[11], id[12], id[13], id[14], id[15]))
            let snapshot = MeshAnchorSnapshot(id: uuid, transform: transform, vertices: vertices, faces: faces, classifications: classes)
            guard snapshot.isConsistent, time.isFinite, classified <= 1 else { throw invalid }
            anchors.append(AnchorEvent(timestamp: time, snapshot: snapshot))
        }
        for _ in 0..<frameCount {
            let time = try double()
            let transform = try matrix()
            let colour = try intrinsics(), depth = try intrinsics()
            let rgb = try raw(colour.width * colour.height * 3)
            try need(depth.width * depth.height * 4)
            var metres = [Float]()
            metres.reserveCapacity(depth.width * depth.height)
            for _ in 0..<(depth.width * depth.height) { metres.append(try float()) }
            let confidence = try raw(depth.width * depth.height)
            let frame = Keyframe(timestamp: time, worldFromCamera: transform, colourIntrinsics: colour, rgb: rgb, depthIntrinsics: depth, depthM: metres, confidence: confidence)
            guard frame.isConsistent else { throw invalid }
            keyframes.append(frame)
        }
        guard at == bytes.count else { throw invalid }
    }

    /// Seconds from the first to the last record.
    public var duration: Double {
        let times = anchors.map(\.timestamp) + keyframes.map(\.timestamp)
        guard let first = times.min(), let last = times.max() else { return 0 }
        return last - first
    }
}

/// Plays a recording in time order.
@MainActor
public final class ReplayFrameSource: FrameSource {
    public let events: AsyncStream<ScanEvent>
    public let isReplay = true
    public let capability = ScanCapability(worldTracking: true, sceneDepth: true, sceneReconstruction: true, meshClassification: true)
    public let recording: ScanRecording
    /// Recorded seconds per real second. Zero plays without waiting.
    public let speed: Double
    private let continuation: AsyncStream<ScanEvent>.Continuation
    private var task: Task<Void, Never>?
    private var paused = false
    private var next = 0
    private let order: [(time: Double, anchor: Int?, frame: Int?)]

    public init(recording: ScanRecording, speed: Double = 1) {
        self.recording = recording
        self.speed = max(speed, 0)
        (events, continuation) = AsyncStream.makeStream(of: ScanEvent.self)
        var order = [(time: Double, anchor: Int?, frame: Int?)]()
        for (index, event) in recording.anchors.enumerated() { order.append((event.timestamp, index, nil)) }
        for (index, frame) in recording.keyframes.enumerated() { order.append((frame.timestamp, nil, index)) }
        // Anchors before frames at the same time, then recording order.
        self.order = order.enumerated().sorted { a, b in
            a.element.time != b.element.time ? a.element.time < b.element.time
                : ((a.element.anchor != nil) != (b.element.anchor != nil) ? a.element.anchor != nil : a.offset < b.offset)
        }.map(\.element)
    }

    public convenience init(contentsOf url: URL, speed: Double = 1) throws {
        try self.init(recording: ScanRecording(Data(contentsOf: url, options: .mappedIfSafe)), speed: speed)
    }

    public func start() {
        guard task == nil else { return }
        continuation.yield(.tracking(.normal))
        run()
    }

    private func run() {
        task = Task { [weak self] in
            while let self, !Task.isCancelled, !self.paused {
                guard self.next < self.order.count else {
                    self.continuation.yield(.finished)
                    return
                }
                let item = self.order[self.next]
                if let anchor = item.anchor { self.continuation.yield(.mesh(self.recording.anchors[anchor].snapshot)) }
                if let frame = item.frame {
                    let keyframe = self.recording.keyframes[frame]
                    self.continuation.yield(.camera(keyframe.worldFromCamera))
                    self.continuation.yield(.frame(keyframe))
                }
                self.next += 1
                if self.speed > 0, self.next < self.order.count {
                    let wait = max(self.order[self.next].time - item.time, 0) / self.speed
                    try? await Task.sleep(nanoseconds: UInt64(min(wait, 5) * 1_000_000_000))
                } else {
                    await Task.yield()
                }
            }
        }
    }

    public func pause() {
        paused = true
        task?.cancel()
        task = nil
    }

    public func resume() {
        guard paused else { return }
        paused = false
        run()
    }

    public func stop() {
        task?.cancel()
        task = nil
        continuation.finish()
    }
}
