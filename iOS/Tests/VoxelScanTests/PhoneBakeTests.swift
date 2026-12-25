import CompanionFormat
import CoreGraphics
import Foundation
import ImageIO
import PhotosUI
import SVOReader
import SwiftUI
import Testing
import UniformTypeIdentifiers
import simd
@testable import VoxelScan

@Suite struct PhoneBakeTests {
    private final class FixtureBundle {}

    private func triangle(side: Float) throws -> VoxelScan.Prepared {
        let mesh = ScanMesh(positions: [.zero, SIMD3(side, 0, 0), SIMD3(0, side, 0)], indices: [0, 1, 2])
        return try VoxelScan.prepare(mesh, colours: [SIMD3(220, 70, 25)], options: .init(mode: .object))
    }

    /// Front-facing square, red below the diagonal and blue above it.
    private func splitSquare(limit: Int = 1) throws -> VoxelScan.Prepared {
        let mesh = ScanMesh(positions: [.zero, SIMD3(0.08, 0, 0), SIMD3(0.08, 0.08, 0), SIMD3(0, 0.08, 0)],
                            indices: [0, 1, 2, 0, 2, 3])
        return try VoxelScan.prepare(mesh, colours: [SIMD3(255, 0, 0), SIMD3(0, 0, 255)],
                                     options: .init(mode: .object, paletteLimit: limit))
    }

    @Test func roomPreviewCoversOnlyIntersectingPixelsAndRespectsCentreSamples() throws {
        // The middle sample misses both strips. The pixel itself touches both
        // for a narrow seam, and neither when there is a real opening.
        func centre(gap: Float, mode: VoxelScan.Mode = .room, rear: Bool = false) throws -> SIMD3<UInt8> {
            var mesh = ScanMesh()
            var colours = [SIMD3<UInt8>]()
            func strip(_ left: Float, _ right: Float, _ z: Float, _ rgb: SIMD3<UInt8>) {
                let i = UInt32(mesh.positions.count)
                mesh.positions += [[left,-1,z], [right,-1,z], [right,1,z], [left,1,z]]
                mesh.indices += [i,i+1,i+2,i,i+2,i+3]
                colours += [rgb, rgb]
            }
            strip(-1, -gap/2, 0, [255,0,0])
            strip(gap/2, 1, 0, [255,0,0])
            if rear { strip(-1, 1, -0.1, [0,0,255]) }
            let scan = try VoxelScan.prepare(mesh, colours: colours, options: .init(mode: mode))
            let image = MeshPreview.render(scan, yaw: 0, pitch: 0, width: 65, height: 65)
            try #require(image.count == 65 * 65 * 4)
            let i = (32 * 65 + 32) * 4
            return [image[i], image[i+1], image[i+2]]
        }
        #expect(try centre(gap: 0.01).x > 220)
        #expect(try centre(gap: 0.01, mode: .area).x > 220)
        #expect(try centre(gap: 0.01, mode: .object) == MeshPreview.background)
        #expect(try centre(gap: 0.15) == MeshPreview.background)
        #expect(try centre(gap: 0.01, rear: true).z > 220)
    }

    @Test(arguments: [1, 2])
    func previewAndBakeKeepBothTriangleColours(paletteLimit: Int) async throws {
        let scan = try splitSquare(limit: paletteLimit)
        #expect(scan.palette.count == paletteLimit)
        #expect((scan.faceColours != nil) == (paletteLimit == 1))
        #expect((scan.studio.colorErrorMean > 0) == (paletteLimit == 1))
        let pixels = MeshPreview.render(scan, yaw: 0, pitch: 0, width: 64, height: 64)
        try #require(pixels.count == 64 * 64 * 4)
        let file = try await PhoneBake.make(scan, millimetres: 10)
        for (x, y, pixel, channel) in [(6, 2, 43, 0), (2, 6, 21, 2)] {
            // The turntable shades the front face. The octree stores the unlit source bytes.
            let offset = (pixel * 64 + pixel) * 4
            #expect(pixels[offset + channel] > 220)
            #expect(pixels[offset + 1] == 0 && pixels[offset + 2 - channel] == 0)
            let leaf = try #require(file.leafIndex(x: x, y: y, z: 0))
            let sample = try #require(file.attribute(at: leaf))
            let rgb = SIMD3(sample.red, sample.green, sample.blue)
            #expect(rgb[channel] == 255 && rgb[1] == 0 && rgb[2 - channel] == 0)
            #expect(sample.roughness == 184 && sample.metalness == 0 && sample.emission == 0)
            #expect(sample.normal.z > 0.99)
        }
    }

    @Test func inconsistentFaceColoursNeverProducePartialImagesOrBakes() async throws {
        let scan = try splitSquare()
        var broken = Array(repeating: scan, count: 5)
        broken[0].faceColours = [.zero]
        broken[1].faceColours = [.zero, .zero, .zero]
        broken[2].assignment = [0]
        broken[3].assignment = [0, -1]
        broken[4].assignment = [0, scan.palette.count]
        for invalid in broken {
            #expect(MeshPreview.render(invalid, yaw: 0, width: 16, height: 16).isEmpty)
            #expect(MeshPreview.render(invalid, yaw: .pi, width: 16, height: 16).isEmpty)
            await #expect(throws: PhoneBake.Failure.invalidMesh) { try await PhoneBake.make(invalid, millimetres: 10) }
        }
    }

    @MainActor @Test func reopeningWithoutTheCameraKeepsBakesAndOriginalFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for limit in [1, 2] {
            let original = try splitSquare(limit: limit)
            let saved = try CaptureStore.write(original, preview: nil, capabilities: ["photogrammetry"],
                                              systemVersion: "test", into: folder)
            let before = try VoxelScan.read(saved.url)
            let store = CaptureStore(folder: folder)
            await store.refresh()
            let row = try #require(store.scans.first { $0.url.lastPathComponent == saved.url.lastPathComponent })
            let restored = try await CaptureStore.reopen(row, in: folder)
            #expect(restored == original)
            for size in [5, 10] {
                let initial = try await PhoneBake.make(original, millimetres: size)
                let again = try await PhoneBake.make(restored, millimetres: size)
                #expect(initial.withBytes { Data($0) } == again.withBytes { Data($0) })
            }
            #expect(try VoxelScan.read(saved.url) == before)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == limit)
        }
    }

    @MainActor @Test func savedScanAndThumbnailKeepBothTriangleColours() async throws {
        let scan = try splitSquare()
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureStore(folder: folder)
        let saved = try #require(await ScanSession.export(scan, capabilities: ["photogrammetry"], to: store))
        #expect(saved.hasFaceColours && saved.paletteSize == 1)
        await store.refresh()
        #expect(store.scans.first?.hasFaceColours == true && store.scans.first?.problem == nil)
        let url = saved.url.appending(path: VoxelScan.previewPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            // Some simulators cannot encode HEIC. A missing image is only valid on those systems.
            let pixels = MeshPreview.render(scan, yaw: 0.6, width: 512, height: 512)
            try #require(pixels.count == 512 * 512 * 4)
            #expect(ScanSession.heic(rgba: pixels, width: 512, height: 512) == nil)
            return
        }
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 512 && image.height == 512)
        // Decode the actual saved image, allowing for shading, chroma subsampling and compression.
        var pixels = [UInt8](repeating: 0, count: 32 * 32 * 4)
        try pixels.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            let format = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            let context = try #require(CGContext(data: buffer.baseAddress, width: 32, height: 32, bitsPerComponent: 8,
                                               bytesPerRow: 32 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        let offsets = stride(from: 0, to: pixels.count, by: 4)
        #expect(offsets.contains { pixels[$0] > 150 && pixels[$0 + 2] < 75 })
        #expect(offsets.contains { pixels[$0 + 2] > 150 && pixels[$0] < 75 })
    }

    @MainActor @Test func exportRejectsAnIncompleteFaceTableBeforeWriting() async throws {
        var scan = try splitSquare()
        scan.faceColours = []
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureStore(folder: folder)
        let saved = await ScanSession.export(scan, capabilities: ["photogrammetry"], to: store)
        #expect(saved == nil && store.scans.isEmpty && store.message != nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func smallTriangleCoversOnlyItsSurface() async throws {
        let file = try await PhoneBake.make(triangle(side: 0.04), millimetres: 10)
        #expect(file.version == 1 && file.depth == 3 && file.chunkCount == 1)
        #expect(file.leafIndex(x: 4, y: 4, z: 0) == nil)
        #expect(file.leafIndex(x: 0, y: 0, z: 1) == nil)
        let leaf = try #require(file.leafIndex(x: 1, y: 1, z: 0))
        let sample = try #require(file.attribute(at: leaf))
        #expect(sample.red == 220 && sample.green == 70 && sample.blue == 25)
        #expect(sample.normal.z > 0.99)
    }

    @Test func longSlopingTriangleRoundTripsAcrossChunks() async throws {
        let mesh = ScanMesh(positions: [.zero, SIMD3(1.5, 1.5, 1.5), SIMD3(0, 0.4, 0)], indices: [0, 1, 2])
        let scan = try VoxelScan.prepare(mesh, colours: [SIMD3(60, 90, 200)])
        let first = try await PhoneBake.make(scan, millimetres: 10)
        let second = try await PhoneBake.make(scan, millimetres: 10)
        let document = BakedScan(file: first, name: "Object")
        #expect(document.data == BakedScan(file: second, name: "Second").data)
        let folder = FileManager.default.temporaryDirectory.appending(path: "\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await document.export(to: folder, contentType: BakedScan.type)
        #expect(url.lastPathComponent == "Object.svo")
        #expect(try Data(contentsOf: url) == document.data)
        let file = try OctreeFile(contentsOf: url)
        #expect(file.depth == 8 && file.chunkCount > 1 && file.leafCount == first.leafCount)
        #expect(file.occupiedMinimum == .zero && file.occupiedMaximum == SIMD3(repeating: 150))
        #expect(file.leafIndex(x: 75, y: 85, z: 75) != nil)
        #expect(file.leafIndex(x: 75, y: 85, z: 78) == nil)
        #expect(file.leafIndex(x: 75, y: 120, z: 75) == nil)
    }

    /// Independent reference: clip the actual triangle polygon against the
    /// six faces of each box, without Morton coding or separating-axis spans.
    @Test func rowsMatchPolygonClippingForEverySweepAxis() async throws {
        typealias Point = SIMD3<Double>
        func intersects(_ vertices: [Point], _ cell: Point) -> Bool {
            var polygon = vertices
            for axis in 0..<3 {
                for sign in [-1.0, 1.0] {
                    func offset(_ p: Point) -> Double { (p[axis] - cell[axis] - 0.5) * sign - 0.50005 }
                    guard var previous = polygon.last else { return false }
                    var kept = [Point]()
                    for p in polygon {
                        let a = offset(previous), b = offset(p)
                        if (a < 0) != (b < 0) { kept.append(previous + (p - previous) * (a / (a - b))) }
                        if b <= 0 { kept.append(p) }
                        previous = p
                    }
                    polygon = kept
                }
            }
            return !polygon.isEmpty
        }
        var points: [SIMD3<Float>] = [.zero, SIMD3(0.061, 0.042, 0.013), SIMD3(0.025, 0.016, 0.038)]
        for _ in 0..<3 {
            let scan = try VoxelScan.prepare(ScanMesh(positions: points, indices: [0, 2, 1]), colours: [SIMD3(100, 50, 20)])
            let file = try await PhoneBake.make(scan, millimetres: 10)
            let triangle = scan.mesh.positions.map { (Point($0) - Point(file.origin)) / Double(file.cellSize) }
            for z in 0..<file.side {
                for y in 0..<file.side {
                    for x in 0..<file.side {
                        let position = Point(Double(x), Double(y), Double(z))
                        let hit = file.leafIndex(x: x, y: y, z: z) != nil
                        #expect(hit == intersects(triangle, position), "cell \(position)")
                    }
                }
            }
            points = points.map { SIMD3($0.z, $0.x, $0.y) }
        }
    }

    @Test func rejectingBadInputsAndCancellation() async throws {
        let scan = try triangle(side: 12)
        await #expect(throws: PhoneBake.Failure.tooLarge) { try await PhoneBake.make(scan, millimetres: 10) }
        await #expect(throws: PhoneBake.Failure.invalidMesh) { try await PhoneBake.make(scan, millimetres: 0) }
        var broken = scan
        broken.assignment = [4]
        await #expect(throws: PhoneBake.Failure.invalidMesh) { try await PhoneBake.make(broken, millimetres: 20) }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PhoneBake.make(scan, millimetres: 100)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @MainActor @Test func roomReplayAndClassFilterReachTheBaker() async throws {
        let session = try await RoomReplayTests.replayed()
        await session.finish()
        let room = try #require(session.prepared)
        let full = try await PhoneBake.make(room, millimetres: 50)
        #expect(full.leafCount > 1000)
        #expect(full.colours().count == 7)
        await session.setClass(3, kept: false)
        let filtered = try #require(session.prepared)
        let open = try await PhoneBake.make(filtered, millimetres: 50)
        #expect(open.leafCount < full.leafCount)
        let coarse = try await PhoneBake.make(filtered, millimetres: 100)
        #expect(coarse.leafCount < open.leafCount)
    }

    @Test func modelIOToObjectToOctree() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).obj")
        defer { try? FileManager.default.removeItem(at: url) }
        try "v 0 0 0\nv 1 0 0\nv 0 1 0\nvt 0 0\nvt 1 0\nvt 0 1\nf 1/1 2/2 3/3\n".write(to: url, atomically: true, encoding: .utf8)
        let object = try PhotoModel.read(url, longestSideCM: 20)
        #expect(object.studio.mode == .object && object.mesh.triangleCount == 1)
        let bounds = try #require(object.mesh.bounds)
        #expect(abs(bounds.maximum.x - bounds.minimum.x - 0.2) < 0.0001)
        let file = try await PhoneBake.make(object, millimetres: 5)
        #expect(file.leafCount > 500 && file.depth == 6)
        #expect(throws: CaptureError.self) { try PhotoModel.read(url, longestSideCM: 0) }
    }

    @Test func texturedUSDZPreservesTransformsAndUVs() async throws {
        let bundle = Bundle(for: FixtureBundle.self)
        let url = try #require(bundle.url(forResource: "PhotoSurface", withExtension: "usdz"))
        let object = try PhotoModel.read(url, longestSideCM: 20)
        let bounds = try #require(object.mesh.bounds)
        let size = bounds.maximum - bounds.minimum
        #expect(abs(size.x - 0.2) < 0.0001 && abs(size.y - 0.1) < 0.0001)
        let file = try await PhoneBake.make(object, millimetres: 5)
        let top = try #require(file.leafIndex(x: 5, y: 15, z: 0))
        let bottom = try #require(file.leafIndex(x: 35, y: 5, z: 0))
        let red = try #require(file.attribute(at: top))
        let yellow = try #require(file.attribute(at: bottom))
        #expect(red.red == 255 && red.green == 0 && red.blue == 0)
        #expect(yellow.red == 255 && yellow.green == 255 && yellow.blue == 0)
    }

    @Test func stagingChecksImageBytesAndRejectsSingleView() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not a photo".utf8).write(to: url)
        #expect(throws: CaptureError.self) { try ObjectPhoto(url: url) }
        let single = PhotosPickerItem(itemIdentifier: "test-photo")
        await #expect(throws: CaptureError.self) {
            try await PhotoReconstruction().build([single], longestSideCM: nil) { _ in }
        }
    }

    @Test(arguments: [UTType.png, UTType.jpeg, UTType.heic])
    func photoTransferKeepsOriginalBytes(_ type: UTType) async throws {
        let formats = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        guard type != .heic || formats.contains(type.identifier) else { return }
        let suffix = try #require(type.preferredFilenameExtension)
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).\(suffix)")
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try #require(PixelImage.opaque(rgb: [UInt8](repeating: 123, count: 64 * 64 * 3), width: 64, height: 64))
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        #expect(CGImageDestinationFinalize(writer))
        let original = try ObjectPhoto(url: url)
        #expect(UTType(filenameExtension: original.suffix) == type)
        let photo = try await ObjectPhoto(importing: url, contentType: type)
        #expect(photo.bytes == original.bytes)
    }
}
