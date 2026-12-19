import CryptoKit
import Foundation
import Testing
import simd
@testable import StudioKit

@Suite struct EngineExportTests {
    typealias Export = EngineExports
    typealias D = SIMD3<Double>

    struct Seed {
        var value: UInt64 = 0x5eed452
        mutating func unit() -> Double {
            value = value &* 6364136223846793005 &+ 1442695040888963407
            return Double(value >> 11) / 9007199254740992.0
        }
    }

    func cube(_ cm: Double = 5) -> Project {
        var p = StudioBench.editCube()
        p["cell"] = cm
        return p
    }

    func checkFile(_ file: Data, _ repeatFile: Data) throws {
        #expect(SHA256.hash(data:file) == SHA256.hash(data:repeatFile))
        try Export.validate(file)
        var bad = file
        bad[48] = 1
        var crc = Data()
        Export.append(EditLog.checksum(bad.prefix(60)),to:&crc)
        bad.replaceSubrange(60..<64,with:crc)
        #expect(throws:StudioError.self) { try Export.validate(bad) }
        var changed = file
        changed[changed.count-1] ^= 1
        #expect(throws:StudioError.self) { try Export.validate(changed) }
        #expect(throws:StudioError.self) { try Export.validate(file.dropLast()) }
        #expect(throws:StudioError.self) { try Export.validate(file+Data([0])) }
    }

    /// Independent double-precision Möller-Trumbore intersection.
    func hit(_ o: D, _ d: D, _ triangles: [Triangle]) -> Double {
        var best = Double.infinity
        for t in triangles {
            let a = D(t.a), u = D(t.b)-a, v = D(t.c)-a
            let p = simd_cross(d,v), det = simd_dot(u,p)
            if abs(det) < 1e-14 { continue }
            let w = o-a, s = simd_dot(w,p)/det
            if s < 0 || s > 1 { continue }
            let q = simd_cross(w,u), b = simd_dot(d,q)/det
            if b < 0 || b+s > 1 { continue }
            let distance = simd_dot(v,q)/det
            if distance >= 0 { best = min(best,distance) }
        }
        return best
    }

    func intersection(_ box: Export.Box, source: Export.Source, eye: D, direction: D) -> (Double,Double)? {
        let a = (source.origin+D(box.low)*source.cell-eye)/direction
        let b = (source.origin+D(box.high)*source.cell-eye)/direction
        let near = simd_reduce_max(simd_min(a,b)), far = simd_reduce_min(simd_max(a,b))
        return far >= max(near,0) ? (near,far) : nil
    }

    @Test func occludersStayInsideTheSource() throws {
        var aqueduct = Project()
        aqueduct.solid = true
        for project in [cube(),aqueduct] {
            let bytes = try Engine.streamed(project).bytes
            let source = try Export.Source(bytes,reference:project)
            let triangles = try Triangle.scene(project)
            let boxes = try Export.occluders(source)
            try #require(!boxes.isEmpty)
            let repeatBoxes = try Export.occluders(source)
            try checkFile(Export.encodeBoxes(source,boxes),Export.encodeBoxes(source,repeatBoxes))
            let gltf = try Export.gltf(source,boxes), second = try Export.gltf(source,repeatBoxes)
            #expect(SHA256.hash(data:gltf) == SHA256.hash(data:second))
            #expect(try GLTF.read(gltf).count == 12*boxes.count)
            var random = Seed(), blocked = 0, falseHits = 0
            let width = Double(source.side)*source.cell
            for _ in 0..<10_000 {
                let target = source.origin+D(random.unit(),random.unit(),random.unit())*width
                let eye = source.origin+D(random.unit(),random.unit(),-1)*width
                let d = simd_normalize(target-eye)
                var last = Double.infinity
                for box in boxes {
                    if let (_,far) = intersection(box,source:source,eye:eye,direction:d) { last = min(last,far) }
                }
                if last.isFinite {
                    blocked += 1
                    if hit(eye,d,triangles) > last { falseHits += 1 }
                }
            }
            print("Occlusion triangles \(triangles.count), boxes \(boxes.count), coverage \(boxes.reduce(0) { $0+$1.volume })/\(source.occupied.count), blocked \(blocked), false \(falseHits)")
            #expect(blocked > 0 && falseHits == 0)
            #expect(try Export.occluders(source,cap:1).count == 1)
        }
    }

    @Test func rejectSurfacesUnidentifiedSnapshotsAndSourceMismatch() throws {
        let project = cube()
        #expect(throws:StudioError.self) { try Export.Source(Engine.streamed(Project()).bytes) }
        #expect(throws:StudioError.self) { try Export.Source(Engine.baked(project).bytes) }
        #expect(throws:StudioError.self) { try Export.Source(Engine.streamed(project).bytes,reference:Project()) }
    }
}
