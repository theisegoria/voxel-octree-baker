import Foundation
import Metal
import Testing
@testable import StudioKit

@Suite struct ViewerMeasurementTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func viewportQualityUsesBackingPixelsAndFollowsPowerOnlyInAuto() {
        func size(_ quality: ViewerQuality, _ width: Double, _ height: Double,
                  _ scale: Double, power: Bool = false) -> SIMD2<Int> {
            quality.textureSize(width: width, height: height, displayScale: scale, lowPower: power)
        }
        #expect(size(.automatic, 850, 545, 2) == SIMD2(1700,1090))
        #expect(size(.automatic, 850, 545, 2, power: true) == SIMD2(850,545))
        #expect(size(.sharp, 850, 545, 2, power: true) == SIMD2(1700,1090))
        #expect(size(.economy, 850, 545, 2) == SIMD2(850,545))
        #expect(size(.economy, 1920, 1080, 2) == SIMD2(860,484))
        #expect(size(.automatic, 1920, 1080, 2) == SIMD2(1920,1080))
        #expect(size(.sharp, 1500, 3000, 3) == SIMD2(960,1920))
        #expect(size(.automatic, 128.4, 66.8, 1.5) == SIMD2(193,100))
        #expect(size(.automatic, 1.1, 0.1, 2) == SIMD2(2,1))
        #expect(size(.sharp, .nan, 30, 2) == SIMD2(1,1))
        #expect(size(.sharp, 50, 30, .infinity) == SIMD2(50,30))
        #expect(size(.automatic, .greatestFiniteMagnitude, 600, 2) == SIMD2(1920,1))
        #expect(ViewerLens.location(x: 1, y: 1, width: 0, height: 1) == nil)
        #expect(ViewerLens.location(x: -.infinity, y: 1, width: 1, height: 1) == nil)
        #expect(ViewerLens.location(x: 0.5, y: 0.5, width: 1, height: 1) == SIMD2(0.5,0.5))
    }

    @Test func drawableClampingMatchesUpperAndLowerEdges() {
        let size = ViewerLens.textureSize(width: 1180, height: 641)
        #expect(size == SIMD2(860, 467))
        #expect(ViewerLens.texel(at: .zero, size: size) == SIMD4(0, 0, 860, 467))
        #expect(ViewerLens.texel(at: SIMD2(1, 1), size: size) == SIMD4(859, 466, 860, 467))
        #expect(ViewerLens.texel(at: SIMD2(0.5, 0.5), size: size) == SIMD4(430, 233, 860, 467))
        #expect(ViewerLens.texel(at: SIMD2(.nan, 0), size: size) == nil)
        #expect(ViewerLens.texel(at: SIMD2(-1, 0), size: size) == nil)
        #expect(ViewerLens.texel(at: SIMD2(0.5, 0.5), size: .zero) == nil)
    }

    @Test func validatePickedCellsAcrossMaterialsAndCameraChanges() async throws {
        var p = try Engine.importing(Self.root.appendingPathComponent("Examples/Crater.terrain"), into: Project())
        p["cell"] = 100
        let tree = try Engine.baked(p)
        let probe = try ViewerProbe(tree.bytes)
        let offset = try #require(tree.attribute(Grid.morton(0, 0, 0)))
        let index = UInt32((offset - tree.attributeStart) / 8)
        func coordinates(_ x: Float, _ y: Float, _ z: Float) -> SIMD4<UInt32> {
            SIMD4(x.bitPattern, y.bitPattern, z.bitPattern, 0)
        }
        let valid = [SIMD4(index, 0, 0, 0), SIMD4(0, 1, 0, Float(1).bitPattern),
                     coordinates(0.5, 1, 0.5), coordinates(0.5, 2, 0.5), coordinates(0, -1, 0)]
        let hit = try #require(try probe.sample(valid))
        let before = EngineExportSnapshot(project: p, tree: tree, stats: nil)
        let shared = try await ViewerProbe.open(before)
        #expect(try shared.sample(valid) == hit)
        let changed = tree.copyingAttributes { $0[Int(index) * 8] ^= 255 }
        let after = EngineExportSnapshot(project: p, tree: changed, stats: nil)
        let updated = try await ViewerProbe.open(after)
        let painted = try #require(try updated.sample(valid))
        #expect(painted.albedoSRGB.x == (hit.albedoSRGB.x ^ 255))
        #expect(try shared.sample(valid) == hit)
        #expect(hit.runtimeAgrees)
        #expect(hit.entryFaces == SIMD3(0, 1, 0))
        #expect(hit.positionMetres == SIMD3(0, 1, 0))
        #expect(hit.rayDistanceMetres == 1)
        #expect(hit.stratum != nil)
        let camera = ViewerLens(yaw: 0, pitch: 0, zoom: 1, eye: SIMD3<Float>(0.25, 0.25, 0))
        #expect(camera.project(hit, size: SIMD2(701, 540)) == nil)
        for (row, axis, value): (Int, Int, UInt32) in [
            (0, 0, index + 1), (0, 1, 8), (1, 1, 3), (1, 3, Float.nan.bitPattern),
            (2, 0, Float.infinity.bitPattern), (2, 1, Float(0.8).bitPattern), (4, 1, 0)
        ] {
            var damaged = valid
            damaged[row][axis] = value
            #expect(throws: StudioError.self) { try probe.sample(damaged) }
        }
        // A valid adjacent GPU hit retains its leaf details but is flagged
        // whenever the independently replayed ray addresses a different cell.
        var different = valid
        different[3] = coordinates(1.5, 2, 0.5)
        let alternate = try #require(try probe.sample(different))
        #expect(!alternate.runtimeAgrees && alternate.cell == hit.cell)
    }

    // Use the same DDA as the shipping ray viewport, with explicit ray
    // origins to exercise exact boundaries that cannot be clicked reliably.
    private static let direct = """
    kernel void measuredRays(device const uint *tree [[buffer(0)]],
                             device const float4 *rays [[buffer(1)]],
                             device uint4 *result [[buffer(4)]], uint i [[thread_position_in_grid]]) {
        float3 p=rays[i*2].xyz, d=rays[i*2+1].xyz;
        uint index;
        int3 voxel, faces;
        float4 hit=svo_trace_surface(tree,p,d,index,voxel,faces);
        result[5*i]=uint4(index,uint3(voxel));
        result[5*i+1]=uint4(as_type<uint3>(faces),as_type<uint>(hit.w));
        float3 point = clamp(p+hit.w*d,float3(voxel),float3(voxel+1));
        for (int k=0;k<3;k++) if (faces[k]) point[k]=float(voxel[k]+int(faces[k]>0));
        result[5*i+2]=as_type<uint4>(float4(point,0));
        result[5*i+3]=as_type<uint4>(float4(p,0));
        result[5*i+4]=as_type<uint4>(float4(d,0));
    }
    """

    private struct Renderer {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let library: MTLLibrary
        let mapping: MTLBuffer
        let probe: ViewerProbe

        init(_ tree: Octree, uploaded: MTLBuffer? = nil) throws {
            let gpu = try #require(MTLCreateSystemDefaultDevice())
            device = gpu
            queue = try #require(gpu.makeCommandQueue())
            let traversal = try String(contentsOf: root.appendingPathComponent("Runtime/svo_cast.metal"), encoding: .utf8)
            let source = try String(contentsOf: root.appendingPathComponent("App/Scene.metal"), encoding: .utf8)
                .replacingOccurrences(of: "#include \"../Runtime/svo_cast.metal\"", with: traversal)
            library = try gpu.makeLibrary(source: source + "\n" + direct, options: nil)
            mapping = try uploaded ?? tree.bytes.withUnsafeBytes { bytes in
                try #require(gpu.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared))
            }
            probe = try ViewerProbe(tree.bytes)
        }

        func samples(_ count: Int, lens: ViewerLens? = nil, size: SIMD2<Int>? = nil,
                     rays: [SIMD4<Float>] = [], taps: [SIMD4<UInt32>]? = nil) throws -> [ViewerSample?] {
            let kernel = try #require(library.makeFunction(name: lens == nil ? "measuredRays" : "rayViewportProbe"))
            let pipeline = try device.makeComputePipelineState(function: kernel)
            let command = try #require(queue.makeCommandBuffer())
            let encoder = try #require(command.makeComputeCommandEncoder())
            let result = try #require(device.makeBuffer(length: count * ViewerProbe.rowCount * 16, options: .storageModeShared))
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(mapping, offset: 0, index: 0)
            if let lens, let size {
                var uniforms = lens.uniforms(mode: 0), eye = lens.position
                let requests = taps ?? (0..<count).map { i in
                    SIMD4<UInt32>(UInt32(i % size.x), UInt32(i / size.x), UInt32(size.x), UInt32(size.y))
                }
                try #require(requests.count == count)
                encoder.setBytes(&uniforms, length: 16, index: 1)
                encoder.setBytes(&eye, length: 16, index: 2)
                encoder.setBuffer(device.makeBuffer(bytes: requests, length: count * 16), offset: 0, index: 3)
            } else {
                encoder.setBuffer(device.makeBuffer(bytes: rays, length: rays.count * 16), offset: 0, index: 1)
            }
            encoder.setBuffer(result, offset: 0, index: 4)
            encoder.dispatchThreads(MTLSize(width: count, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            try #require(command.status == .completed)
            let rows = result.contents().assumingMemoryBound(to: SIMD4<UInt32>.self)
            return try (0..<count).map { i in
                try probe.sample(Array(UnsafeBufferPointer(start: rows + i * ViewerProbe.rowCount, count: ViewerProbe.rowCount)))
            }
        }

        func pixels(_ size: SIMD2<Int>, lens: ViewerLens, mode: Int) throws -> [SIMD4<UInt8>] {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size.x,
                                                                      height: size.y, mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = .shaderWrite
            let texture = try #require(device.makeTexture(descriptor: descriptor))
            let shader = try #require(library.makeFunction(name: "rayViewport"))
            let pipeline = try device.makeComputePipelineState(function: shader)
            let command = try #require(queue.makeCommandBuffer())
            let encoder = try #require(command.makeComputeCommandEncoder())
            var uniforms = lens.uniforms(mode: mode), eye = lens.position
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(mapping, offset: 0, index: 0)
            encoder.setBytes(&uniforms, length: 16, index: 1)
            encoder.setBytes(&eye, length: 16, index: 2)
            encoder.setTexture(texture, index: 0)
            encoder.dispatchThreads(MTLSize(width: size.x, height: size.y, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            try #require(command.status == .completed)
            var result = [SIMD4<UInt8>](repeating: .zero, count: size.x * size.y)
            result.withUnsafeMutableBytes { raw in
                texture.getBytes(raw.baseAddress!, bytesPerRow: size.x * 4,
                                 from: MTLRegionMake2D(0, 0, size.x, size.y), mipmapLevel: 0)
            }
            return result
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires Metal"))
    func edgesCornersInteriorsAndNarrowIntervals() throws {
        var project = try Engine.importing(Self.root.appendingPathComponent("Examples/Crater.terrain"), into: Project())
        project["cell"] = 100
        let tree = try Engine.baked(project)
        let renderer = try Renderer(tree)
        let rays: [(V3, V3)] = [
            (V3(0.25, 1, 0.25), V3(0, -1, 0)),
            (V3(1, 1, 0.5), V3(-1, -1, 0)),
            (V3(1, 1, 1), V3(-1, -1, -1)),
            (V3(0.5, 0.5, 0.5), V3(1, 0, 0)),
            (V3(0.99995, 1, 0.5), V3(1, -1, 0)),
            (V3(8, 0, 0), V3(0, 1, 0)),
            (V3(2.5, 2, 2.5), V3(0, -1, 0)),
            (V3(0, 0, 0), .zero),
            (V3(-1, 0, 1), V3(1, -1, 0)),
            (V3(1, 2, 0.5), V3(0, -1, 0)),
            (V3(-1, 2, -1), V3(1, -1, 1)),
            (V3(.nan, 1, 0), V3(0, -1, 0)),
            (V3(0.5, 0.5, 0.5), V3(1, .infinity, 0))
        ]
        let result = try renderer.samples(rays.count, rays: rays.flatMap { [SIMD4($0.0, 0), SIMD4($0.1, 0)] })
        for index in [0, 1, 2, 3, 4, 10] { #expect(result[index]?.cell == .zero) }
        #expect(result[0]?.entryFaces == SIMD3(0, 1, 0))
        #expect(result[1]?.entryFaces == SIMD3(1, 1, 0))
        #expect(result[2]?.entryFaces == SIMD3(1, 1, 1))
        #expect(result[3]?.entryFaces == .zero)
        #expect(result[3]?.rayDistanceMetres == 0)
        #expect(result[4]?.entryFaces == SIMD3(0, 1, 0))
        for index in 5...8 { #expect(result[index] == nil) }
        #expect(result[9]?.cell == SIMD3(1, 0, 0))
        #expect(result[9]?.rayDistanceMetres == 1)
        #expect(result[10]?.entryFaces == SIMD3(-1, 1, -1))
        #expect(result[11] == nil && result[12] == nil)
        let agrees = result.compactMap { $0 }.allSatisfy(\.runtimeAgrees)
        #expect(agrees)
        let a = try #require(result[0]), b = try #require(result[9])
        #expect(a.stratum != nil)
        var ruler = ViewerRuler()
        ruler.place(a)
        #expect(ruler.active == .b && ruler.selected == a)
        ruler.place(b)
        #expect(ruler.deltaMetres == SIMD3(0.75, 0, 0.25))
        #expect(abs((ruler.distanceMetres ?? 0) - sqrt(0.625)) < 1e-10)
        let json = try #require(JSONSerialization.jsonObject(with: Data(ruler.json().utf8)) as? [String: Any])
        #expect(json["distanceMetres"] as? Double == ruler.distanceMetres)
        ruler.place(a)
        #expect(ruler.distanceMetres == 0)
        #expect(throws: StudioError.self) { try renderer.probe.sample([]) }
        var bad = [SIMD4<UInt32>](repeating: .zero, count: ViewerProbe.rowCount)
        bad[0] = SIMD4(.max - 1, 0, 0, 0)
        #expect(throws: StudioError.self) { try renderer.probe.sample(bad) }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires Metal"))
    func adjacentPlaneTimesRetainNarrowVisibleIntervals() throws {
        var project = try Engine.importing(Self.root.appendingPathComponent("Examples/Crater.terrain"), into: Project())
        project["cell"] = 5
        let renderer = try Renderer(Engine.baked(project))
        // These flight rays hit the top face between 2e-7 and 1.1e-6 cells
        // from an X plane. Treating the crossings as tied loses the first
        // sliver at X=0 and changes the remaining face or cell.
        let eye = V3(53.7599983, 43.5200005, 163.839996)
        let directions: [V3] = [
            V3(-0.434278667, -0.189996928, -0.880513012),
            V3(-0.172352806, -0.157365620, -0.972383976),
            V3(0.276715845, -0.174767897, -0.944925666),
            V3(0.389797419, -0.246187836, -0.887383521),
            V3(0.207976684, -0.301207602, -0.930601776),
            V3(0.368121564, -0.286316752, -0.884595513)
        ]
        let samples = try renderer.samples(directions.count, rays: directions.flatMap { [SIMD4(eye,0), SIMD4($0,0)] })
        let expected: [SIMD3<Int32>] = [
            SIMD3(0,19,54), SIMD3(28,19,18), SIMD3(91,19,36),
            SIMD3(91,19,79), SIMD3(69,19,91), SIMD3(84,19,91)
        ]
        for (sample, cell) in zip(samples, expected) {
            let hit = try #require(sample)
            #expect(hit.cell == cell)
            #expect(hit.entryFaces == SIMD3(0,1,0))
            #expect(hit.runtimeAgrees)
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires Metal"))
    func sparseJumpsPreserveFirstCellAtGrazingEdges() throws {
        // Single occupied leaves separated by empty octants and by just one
        // cell. Use an independent slab intersection against every leaf so
        // a lost hit cannot be hidden by comparing only nonempty samples.
        let points: [V3] = [
            V3(0,0,0), V3(2,255,16), V3(31,63,127), V3(255,255,255),
            V3(256,255,255), V3(257,255,256), V3(511,512,513),
            V3(512,512,512), V3(768,384,128), V3(999,999,999)
        ]
        let triangles = points.map { Triangle($0, $0 + V3(0.125,0,0), $0 + V3(0,0.125,0), V3(1,0.5,0.2)) }
        let grid = try Grid(triangles, size: 1, limit: 1024)
        try #require(grid.depth == 10 && grid.cells.count == points.count)
        let cells = grid.cells.keys.map(Grid.position).map { SIMD3<Int32>(clamping: $0) }
        let renderer = try Renderer(Octree(data: Octree.encode(grid)))
        var rays = [SIMD4<Float>]()
        for cell in cells {
            // Exit one face at the instant we enter the other two. On
            // either side of this exact tangent a single float step can
            // change an empty ray into a very short occupied interval.
            for axis in 0..<3 {
                let direction = V3(repeating: 1)
                var corner = V3(cell)
                corner[axis] += 1
                let p = corner - direction*1024
                for value in [p[axis].nextDown,p[axis],p[axis].nextUp] {
                    var offset = p
                    offset[axis] = value
                    rays += [SIMD4(offset,0),SIMD4(direction,0)]
                }
            }
            for x in -2...2 { for y in -2...2 { for z in -2...2 {
                let d = V3(Float(x),Float(y),Float(z))
                if d == .zero { continue }
                let corner = V3(cell) + V3(x < 0 ? 1:0, y < 0 ? 1:0, z < 0 ? 1:0)
                let p = corner - d*1024
                rays += [SIMD4(p,0),SIMD4(d,0)]
                for k in 0..<3 where d[k] != 0 {
                    for value in [p[k].nextDown,p[k].nextUp] {
                        var nudged = p
                        nudged[k] = value
                        rays += [SIMD4(nudged,0),SIMD4(d,0)]
                    }
                }
            } } }
        }
        func expected(_ origin: SIMD4<Float>, _ direction: SIMD4<Float>) -> SIMD3<Int32>? {
            var first: SIMD3<Int32>?
            var distance = Double.infinity
            cellLoop: for cell in cells {
                var enter = 0.0, leave = Double.infinity
                for k in 0..<3 {
                    let p = Double(origin[k]), d = Double(direction[k]), lo = Double(cell[k])
                    if d == 0 {
                        if p < lo || p >= lo+1 { continue cellLoop }
                    } else {
                        let a = (lo-p)/d, b = (lo+1-p)/d
                        enter = max(enter,min(a,b))
                        leave = min(leave,max(a,b))
                    }
                }
                if enter < leave && enter < distance { distance = enter; first = cell }
            }
            return first
        }
        let samples = try renderer.samples(rays.count/2,rays:rays)
        var hits = 0, rejected = 0
        for (i, sample) in samples.enumerated() {
            let actual = expected(rays[i*2],rays[i*2+1])
            if sample != nil { hits += 1 }
            if sample?.cell != actual || sample?.runtimeAgrees == false { rejected += 1 }
        }
        print("Sparse boundary rays \(samples.count), \(hits) hits, \(rejected) discrepancies")
        #expect(hits > 1_000 && hits < samples.count)
        #expect(rejected == 0)
    }

    private func curvedShells() throws -> Octree {
        // Two curved, hollow surfaces along the viewing axis. Include a
        // collapsed triangle and a one-cell-depth sliver near the inner lip.
        var tris = [Triangle]()
        for z: Float in [-0.14, 0.14] {
            let colour = z > 0 ? V3(0.9, 0.2, 0.1) : V3(0.1, 0.3, 0.8)
            func point(_ i: Int, _ j: Int) -> V3 {
                let u = Float(i) * .pi / 24, v = Float(j) * .pi / 12
                let r = 0.32 + cos(v) * 0.065
                return V3(cos(u) * r, sin(u) * r, z + sin(v) * 0.065)
            }
            for i in 0..<48 { for j in 0..<24 {
                let a = point(i, j), b = point(i + 1, j), c = point(i + 1, j + 1), d = point(i, j + 1)
                tris += [Triangle(a, b, c, colour), Triangle(a, c, d, colour)]
            } }
            tris.append(Triangle(point(0, 0), point(0, 0), point(0, 0), colour))
            tris.append(Triangle(point(0, 12), point(1, 12), point(1, 12) + V3(0.0002, 0, 0), colour))
        }
        let grid = try Grid(tris, size: 0.01, limit: 1024)
        return try Octree(data: Octree.encode(grid))
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires Metal"))
    func gesturePointsSelectTheDisplayedTexelAtAllBackingScales() throws {
        let renderer = try Renderer(curvedShells())
        let lens = ViewerLens(yaw: 0.317, pitch: 0.452, zoom: 1.1)
        for (width,height,scale): (Double,Double,Double) in [
            (850,545,2), (3840,2160,2), (540,1100,2), (317.3,182.6,1.5), (18,13,1), (0.5,0.5,2)
        ] {
            let size = ViewerQuality.automatic.textureSize(width: width, height: height, displayScale: scale, lowPower: false)
            var taps = [SIMD4<UInt32>]()
            for i in 0...40 { for j in 0...32 {
                let point = try #require(ViewerLens.location(x: width * (Double(i)/40), y: height * (Double(j)/32),
                                                            width: width, height: height))
                taps.append(try #require(ViewerLens.texel(at: point, size: size)))
            } }
            let samples = try renderer.samples(taps.count, lens: lens, size: size, taps: taps)
            var hits = 0, different = 0
            for (tap, sample) in zip(taps,samples) {
                guard let sample else { continue }
                hits += 1
                guard sample.runtimeAgrees, let point = lens.project(sample, size: size),
                      ViewerLens.texel(at: point, size: size) == tap else { different += 1; continue }
            }
            #expect(different == 0)
            if size.x > 1 { #expect(hits > 0) }
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires Metal"))
    func orbitAndFlightPickActualFrontAndReprojectToTheirOwnPixel() throws {
        let tree = try curvedShells()
        let renderer = try Renderer(tree)
        let size = SIMD2(107, 73)
        let cameras = [
            ViewerLens(yaw: 0, pitch: 0, zoom: 1.4),
            ViewerLens(yaw: 0.317, pitch: 0.452, zoom: 1.1),
            ViewerLens(yaw: 0, pitch: 0, zoom: 0.81, eye: SIMD3(0.3, 0.3, 1.24))
        ]
        for (i, lens) in cameras.enumerated() {
            let samples = try renderer.samples(size.x * size.y, lens: lens, size: size)
            let rough = try renderer.pixels(size, lens: lens, mode: 4)
            let relief = try renderer.pixels(size, lens: lens, mode: 5)
            let shaded = try renderer.pixels(size, lens: lens, mode: 0)
            var differentPixels = 0, reliefChanges = 0
            var hits = 0, different = 0, failedProjection = 0, rear = 0
            for (j, hit) in samples.enumerated() {
                guard let hit else {
                    if rough[j] != relief[j] || relief[j] != shaded[j] { differentPixels += 1 }
                    continue
                }
                let r = hit.roughness
                if rough[j] != SIMD4(r, r, r, 255) || relief[j].w != 255 { differentPixels += 1 }
                if relief[j] != shaded[j] { reliefChanges += 1 }
                hits += 1
                if !hit.runtimeAgrees { different += 1 }
                if hit.albedoSRGB.z > hit.albedoSRGB.x { rear += 1 }
                guard let p = lens.project(hit, size: size), let pixel = ViewerLens.texel(at: p, size: size),
                      pixel.x == UInt32(j % size.x), pixel.y == UInt32(j / size.x) else {
                    failedProjection += 1
                    continue
                }
            }
            print("Viewer camera \(i): \(hits) occupied pixels, \(different) boundary differences, \(failedProjection) projection errors")
            #expect(hits > 100)
            #expect(different == 0)
            #expect(failedProjection == 0)
            #expect(differentPixels == 0)
            #expect(reliefChanges > hits / 2)
            if i == 0 { #expect(rear == 0) }
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires Metal"))
    @MainActor func stagedViewerKeepsPreviewPixelsAndPicksOnOneGeneration() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let baker = ViewerBaker(queue: try #require(device.makeCommandQueue()))
        var project = StudioBench.editCube()
        let first = try await baker.bake(project, mode: 4, previous: nil)
        let original = try #require(first.mapping?.buffer)
        let bytes = try #require(first.preview.engineSnapshot?.viewportBytes)
        #expect(Data(bytes: original.contents(), count: original.length) == bytes)

        project.edits = [try VolumeEdit.parse("cut-box,0.5,0.5,0.5,0.2")]
        let edited = try await baker.bake(project, mode: 4, previous: first.preview)
        let mapping = try #require(edited.mapping?.buffer)
        let tree = try #require(edited.preview.publication?.state.tree)
        #expect(Data(bytes: mapping.contents(), count: mapping.length) == tree.bytes.prefix(mapping.length))
        let staged = try Renderer(tree, uploaded: mapping), reference = try Renderer(tree)
        let size = SIMD2(64,64), lens = ViewerLens(yaw: 0.37, pitch: 0.76, zoom: 1.33)
        #expect(try staged.samples(4096, lens: lens, size: size) == reference.samples(4096, lens: lens, size: size))
        #expect(try staged.pixels(size, lens: lens, mode: 0) == reference.pixels(size, lens: lens, mode: 0))
        #expect(Data(bytes: original.contents(), count: original.length) == bytes)

        // No previous generation should leak into a cutaway or a direct upload.
        let mesh = try await baker.bake(Project(), mode: 0, previous: edited.preview)
        #expect(mesh.mapping == nil && mesh.preview.engineSnapshot == nil)
        let direct = try await baker.bake(Project(), mode: 4, previous: mesh.preview)
        let copied = try #require(direct.mapping?.buffer)
        #expect(direct.preview.publication == nil)
        #expect(Data(bytes: copied.contents(), count: copied.length) == direct.preview.engineSnapshot?.viewportBytes)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await baker.bake(Project(), mode: 4, previous: direct.preview)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires Metal"))
    func incrementalMetalUploadMatchesCanonicalPixelsAndPicks() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let cache = try ViewerUpload(queue:#require(device.makeCommandQueue()))
        var current = try SolidPublication(StudioBench.editCube())
        let initial = try cache.upload(current)
        let initialBytes = current.stream.flattened.prefix(initial.length)
        #expect(Data(bytes:initial.contents(),count:initial.length) == initialBytes)
        #expect(cache.payloadBytes == initial.length - 128 && cache.controlBytes == 128 && cache.reused == 0)
        let size = SIMD2(64,64), lens = ViewerLens(yaw:0.37,pitch:0.76,zoom:1.33)
        for op in ["cut-box,0.5,0.5,0.5,0.2","add-box,0.5,0.5,0.5,0.2,amber","roughness,0.2,0.2,0.01,0.05,37"] {
            current = try current.appending([VolumeEdit.parse(op)])
            let mapping = try cache.upload(current)
            let expected = current.stream.entries.filter { $0.level == 0 || $0.version == current.generation }
                .reduce(0) { $0+$1.byteCount }
            #expect(cache.payloadBytes == expected)
            #expect(cache.reused > 0)
            let tree = current.state.tree
            #expect(Data(bytes:mapping.contents(),count:mapping.length) == tree.bytes.prefix(mapping.length))
            let a = try Renderer(tree,uploaded:mapping), b = try Renderer(tree)
            let left = try a.samples(4096,lens:lens,size:size)
            let right = try b.samples(4096,lens:lens,size:size)
            #expect(left == right)
            #expect(try a.pixels(size,lens:lens,mode:0) == b.pixels(size,lens:lens,mode:0))
            print("Upload \(op) payload \(cache.payloadBytes) control \(cache.controlBytes) reused \(cache.reused)")
        }
        #expect(Data(bytes:initial.contents(),count:initial.length) == initialBytes)
    }
}
