import Foundation
import simd
import Testing
@testable import StudioKit

private let notch = [(0,0),(8,0),(8,8),(6,8),(6,2),(2,2),(2,8),(0,8)]
private let triangles = [[2,3,4],[2,4,5],[2,5,6],[2,6,1],[1,6,7],[1,7,8]]

private func uMesh(faces: [[Int]], axis: Int = 2, solid: Bool = false) throws -> [Triangle] {
    var text = ""
    for h in solid ? [0,2] : [0] {
        for (a,b) in notch {
            let q = [[h,a,b],[b,h,a],[a,b,h]][axis]
            text += "v \(q[0]) \(q[1]) \(q[2])\n"
        }
    }
    var records = faces
    if solid {
        records = faces.map { Array($0.reversed()) } + faces.map { $0.map { $0+8 } }
        for i in 1...8 {
            let j = i%8+1
            records.append([i,j,j+8,i+8])
        }
    }
    for face in records { text += "f " + face.map(String.init).joined(separator:" ") + "\n" }
    return try Triangle.obj(Data(text.utf8))
}

@Test func concaveOBJMatchesTriangulatedNotchInEveryOrientation() throws {
    for axis in 0...2 {
        let reference = try Grid(uMesh(faces:triangles,axis:axis),size:0.1,limit:1024)
        #expect(reference.cells.count == 4221)
        for start in 0..<8 {
            for winding in [1,-1] {
                let loop = (0..<8).map { (start+8+winding*$0)%8+1 }
                let mesh = try uMesh(faces:[loop],axis:axis)
                #expect(mesh.count == 6)
                let area = mesh.map { simd_cross($0.b-$0.a,$0.c-$0.a)[axis] }
                #expect(area.allSatisfy { $0 * Float(winding) > 0 })
                #expect(area.reduce(0,+) == 80*Float(winding))
                let grid = try Grid(mesh,size:0.1,limit:1024)
                #expect(grid.cells.keys == reference.cells.keys)
            }
        }
    }
}

@Test func concaveSolidKeepsOpenPassageAcrossPartitions() throws {
    let mesh = try uMesh(faces:[Array(1...8)],solid:true)
    let reference = try uMesh(faces:triangles,solid:true)
    let grid = try Grid(mesh,size:0.1,limit:1024,solid:true)
    let bytes = Octree.encode(grid)
    let comparison = try PartitionedBake.data(reference,size:0.1,solid:true)
    #expect(mesh.count == 28 && comparison.1.chunks > 1)
    #expect(bytes == comparison.0)
    #expect(try PartitionedBake.data(mesh,size:0.1,solid:true).0 == bytes)
    #expect(grid.cells.count == 4221 * 21)
    for z in 0...20 {
        #expect(grid.cells[Grid.morton(40,50,z)] == nil)
        #expect(grid.cells[Grid.morton(10,50,z)] != nil)
        #expect(grid.cells[Grid.morton(40,10,z)] != nil)
    }
}

@Test func objPreservesCollinearSeamsAndOriginalPositions() throws {
    let input = "\u{feff}# mixed newlines 日本語\r\nv 10000 -2 0\r" +
        " v 10001 -2 0 1\nv 10002 -2 0\nv 10002 0e0 0\nv 10000 +0 0\n" +
        "f\t-5/1/1  -4//1  -3/2  -2  -1  -5 # explicit closing point\n"
    let faces = try Triangle.obj(Data(input.utf8))
    #expect(faces.count == 3)
    let seam = V3(10001,-2,0)
    #expect(faces.contains { $0.a == seam || $0.b == seam || $0.c == seam })
    let areas = faces.map { simd_cross($0.b-$0.a,$0.c-$0.a).z }
    #expect(areas.allSatisfy { $0 > 0 } && areas.reduce(0,+) == 8)
}

@Test func objRejectsCrossingsOverlapsInvalidIndicesAndBrokenCoordinates() throws {
    let base = "v 0 0 0\nv 3 0 0\nv 3 3 0\nv 0 3 0\nv 1 0 0\n"
    for fields in ["1 3 4 2","1 2 5 3 4","1 2 3 2 4","1 4 4 2","0 1 2","-6 1 2","1 2 /3",
                   "+ 2 3","1 2 6","-9223372036854775808 1 2","1 2 " + String(repeating:"9",count:100)] {
        #expect(throws:StudioError.self) { try Triangle.obj(Data((base+"f "+fields).utf8)) }
    }
    for v in ["0 0","inf 0 0","nan 0 1","1 2 -1e410"] {
        #expect(throws:StudioError.self) { try Triangle.obj(Data(("v "+v).utf8)) }
    }
    let star = "v 0 2 0\nv 2 1 0\nv 1 -2 0\nv -1 -2 0\nv -2 1 0\nf 1 3 5 2 4"
    #expect(throws:StudioError.self) { try Triangle.obj(Data(star.utf8)) }
    #expect(throws:StudioError.self) { try Triangle.obj(Data([0xff,0xff])) }
}

@Test func objDenseScallopedFaceHasConsistentSignedArea() throws {
    let n = 4096
    var text = "", outline = [SIMD3<Float>]()
    for i in 0..<n {
        let angle = Double(i)*2*Double.pi/Double(n)
        let radius = 10 + 0.25*cos(31*angle)
        let x = Float(cos(angle)*radius), y = Float(sin(angle)*radius)
        outline.append(V3(x,y,0))
        text += "v \(x) \(y) 0\n"
    }
    text += "f " + (1...n).map(String.init).joined(separator:" ")
    let faces = try Triangle.obj(Data(text.utf8))
    #expect(faces.count == n-2)
    func det(_ a: V3, _ b: V3, _ c: V3) -> Double {
        let u = SIMD3<Double>(b)-SIMD3<Double>(a), v = SIMD3<Double>(c)-SIMD3<Double>(a)
        return u.x*v.y-u.y*v.x
    }
    let expected = (0..<n).reduce(0.0) { $0+det(.zero,outline[$1],outline[($1+1)%n]) }
    let areas = faces.map { det($0.a,$0.b,$0.c) }
    #expect(areas.allSatisfy { $0 > 0 })
    #expect(abs(areas.reduce(0,+)-expected) < 1e-8)
}

@Suite struct OBJColorTests {
    private func rgb(_ face: Triangle, _ weights: SIMD3<Double>) -> [UInt8] {
        Array(face.material.surface(normal:V3(0,0,1),weights:weights).bytes.prefix(3))
    }

    @Test func concaveFacePreservesCornerColoursAndIndexSeams() throws {
        var text = notch.map { x,y in
            "v \(x) \(y) 0 \(Float(x)/8) \(Float(y)/8) 0.25"
        }.joined(separator:"\n")
        text += "\nf -8/1/1 -7//3 -6 -5 -4 -3 -2 -1 -8 # explicit close\n"
        // Same position as the first vertex with a different paint on the seam.
        text += "v 0 0 0 1 0 0\nv -1 0 0\nv 0 -1 0 1\nf 9 10 11\n"
        let faces = try Triangle.obj(Data(text.utf8))
        try #require(faces.count == 7)
        var tables = Set<ObjectIdentifier>()
        for face in faces {
            guard case .varying(let paint, _) = face.material else {
                Issue.record("Missing OBJ corner colours.")
                return
            }
            tables.insert(ObjectIdentifier(paint))
        }
        #expect(tables.count == 1)
        for face in faces.prefix(6) {
            for (i, p) in [face.a,face.b,face.c].enumerated() {
                var weights = SIMD3<Double>.zero
                weights[i] = 1
                let expected = [UInt8((p.x*255/8).rounded()),UInt8((p.y*255/8).rounded()),64]
                #expect(rgb(face,weights) == expected)
            }
        }
        #expect(rgb(faces[6],[1,0,0]) == [255,0,0])
        #expect(rgb(faces[6],[0,1,0]) == [145,194,184])
        #expect(rgb(faces[6],[0,0,1]) == [145,194,184])
    }

    @Test func lateByteColoursApplyAcrossFaceGroups() throws {
        let text = """
        v 0 0 0
        v 1 0 0 1
        v 0 1 0 1 1 0 0
        f 1 2 3
        v 0 0 1 1 0 0
        v 1 0 1 1 0 0
        v 0 1 1 1 0 0
        f -3 -2 -1
        f 1 2 6
        v 1 1 1 13 129 255
        f 5 6 7
        f 1 2 3
        """
        let faces = try Triangle.obj(Data(text.utf8))
        try #require(faces.count == 5)
        for i in [0,4] { #expect(faces[i].color == V3(0.57,0.76,0.72)) }
        #expect(rgb(faces[1],[1,0,0]) == [1,0,0])
        #expect(rgb(faces[2],[0,0,1]) == [1,0,0])
        #expect(rgb(faces[3],[0,0,1]) == [13,129,255])
        #expect(rgb(faces[3],[1,0,0]) == [1,0,0])
    }

    @Test func solidCutRevealsLinearGradientsAcrossPartitions() throws {
        var text = ""
        for z in 0...1 {
            for y in 0...1 {
                for x in 0...1 {
                    text += "v \(x) \(Float(y)/8) \(Float(z)/8) \(x) \(y) \(z)\n"
                }
            }
        }
        text += "f 1 3 4 2\nf 5 6 8 7\nf 1 2 6 5\nf 3 7 8 4\nf 1 5 7 3\nf 2 4 8 6\n"
        let data = Data(text.utf8)
        let faces = try Triangle.obj(data)
        let cut = VolumeEdit(operation:.cut,center:[0.5,0.0625,0.125],radius:0.05)
        let grid = try Grid(faces,size:1/64,limit:1024,solid:true,edits:[cut])
        #expect(grid.cells[Grid.morton(32,4,5)] == nil)
        for x in [16,32,48] {
            let sample = try #require(grid.cells[Grid.morton(x,4,4)])
            let r = UInt8((pow(Float(x)/64,1/2.2)*0.62*255).rounded())
            #expect(Array(sample.bytes.prefix(4)) == [r,115,0,184])
            #expect(sample.metalness == 0)
        }
        let split = try PartitionedBake.data(faces,size:1/64,solid:true,edits:[cut])
        #expect(split.1.partitions > 1 && split.0 == Octree.encode(grid))
        var project = try Engine.importing(data,named:"Paint.obj",into:Project())
        project["cell"] = 1.5625
        project.solid = true
        project.edits = [cut]
        project.partitioned = true
        let reopened = try Project.read(project.encoded())
        #expect(try Engine.baked(reopened).bytes == split.0)
    }

    @Test func malformedOrMixedColourRangesAreRejected() throws {
        for invalid in ["0 1","nan 0 0","inf 0 0","-1 0 0","0 0 1.01","256 0 0",
                        "255 0 0\nv 0 0 1 0.2 0 0","0.2 0 0\nv 0 0 1 255 0 0"] {
            let data = Data("v 0 0 0 \(invalid)\nv 1 0 0\nv 0 1 0\nf 1 2 3\n".utf8)
            #expect(throws:StudioError.self) { try Triangle.obj(data) }
        }
    }
}
