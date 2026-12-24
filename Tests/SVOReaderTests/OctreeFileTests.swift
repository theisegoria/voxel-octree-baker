import Foundation
import SVORuntimeBridge
import simd
import Testing
@testable import SVOReader

@Suite struct OctreeFileTests {
    @Test func opensTheVersionOneAqueduct() throws {
        let file = try OctreeFile(contentsOf: Fixture.aqueduct)
        #expect(file.version == 1)
        #expect(file.depth == 5 && file.side == 32)
        #expect(file.nodeCount == 462 && file.leafCount == 1_799 && file.chunkCount == 1)
        #expect(file.levelCounts == [1, 4, 14, 72, 371])
        #expect(abs(file.cellSize - 0.05) < 1e-6)
        #expect(simd_distance(file.origin, SIMD3(-0.565, -0.035, -0.275)) < 1e-6)
        #expect(file.stream == nil)
        guard case .mesh(let triangles) = file.source, triangles > 0 else { Issue.record("no source triangles"); return }
        #expect(file.occupiedMinimum.x >= 0 && file.occupiedMaximum.x < 32)
        #expect(file.boundsMaximum.x >= file.occupiedBoundsMaximum.x && file.boundsMinimum.x <= file.occupiedBoundsMinimum.x)
        #expect(file.canonicalData == (try Fixture.data(Fixture.aqueduct)))
        #expect(sha256(file.canonicalData) == "d99a5c0b45dc28c89a9c9da16ef4e112dff5e3271e60b3d8c4c7d39b1dcc030d")
        #expect(file.byteCount == 18_240)
    }

    @Test func sharedBytesRetainTheirOwnerAndDetachOnMutation() throws {
        for url in [Fixture.aqueduct, Fixture.shell] {
            let expected = try OctreeFile(contentsOf: url).canonicalData
            var bytes = try autoreleasepool {
                let file = try OctreeFile(contentsOf: url)
                var writable = file.sharedCanonicalData
                let shares = file.withBytes { storage in
                    writable.withUnsafeBytes { $0.baseAddress == storage.baseAddress }
                }
                #expect(shares)
                writable[0] = 0
                #expect(file.canonicalData == expected)
                return file.sharedCanonicalData
            }
            #expect(bytes == expected)
            bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in buffer[0] = 1 }
            #expect(bytes[0] == 1)
            #expect(try OctreeFile(contentsOf: url).canonicalData == expected)
        }
        let original = try Fixture.data(Fixture.aqueduct)
        var slice = (Data([1, 2, 3]) + original).dropFirst(3)
        let reader = try OctreeFile(sharing: slice)
        slice[slice.startIndex] = 0
        #expect(reader.sharedCanonicalData.startIndex == 0)
        #expect(reader.canonicalData == original)
    }

    @Test func summaryReadsOnlyTheHeader() throws {
        let aqueduct = try OctreeSummary.read(from: Fixture.aqueduct)
        #expect(aqueduct.version == 1 && aqueduct.depth == 5 && aqueduct.leafCount == 1_799 && aqueduct.nodeCount == 462)
        let shell = try OctreeSummary.read(from: Fixture.shell)
        #expect(shell.version == 2 && shell.depth == 7 && shell.leafCount == 38_402 && shell.side == 128)
        #expect(throws: OctreeError.notAnOctree) { try OctreeSummary(header: Data(repeating: 7, count: 200)) }
        #expect(throws: OctreeError.tooSmall(bytes: 12)) { try OctreeSummary(header: Data(repeating: 7, count: 12)) }
    }

    /// The hashes are of `svo-bake flatten` on the same streams, printed by iOS/script/make-fixtures.sh.
    @Test(arguments: [
        ("CubeLive.gen1.svo", "fd9ac741ce7418c07ec3af5a418d70610d69304c7dc54763416a76382331cc03", 1, 9_261, 5, true),
        ("CubeLive.gen2.svo", "7ecad7ae3aadfc4d6339d50ec8b7bfe6abeb46da93e19244cddea37090a606ba", 2, 8_532, 5, true),
        ("CubeShell.svo", "ec1f00fedaa7a2943591031c048df6970248653814416fe6ff06d5cfdaf6d957", 1, 38_402, 7, false)
    ])
    func flattensStreamsToTheBakersVersionOneBytes(name: String, hash: String, generation: Int, cells: Int, depth: Int, solid: Bool) throws {
        let url = Fixture.folder.appendingPathComponent(name)
        let file = try OctreeFile(contentsOf: url)
        #expect(file.version == 2 && file.depth == depth && file.leafCount == cells)
        let stream = try #require(file.stream)
        #expect(stream.generation == generation && stream.solid == solid && stream.emptyEntries == 0)
        #expect(stream.interiorMaterials.count == (solid ? 1 : 0))
        #expect(stream.liveChunks == file.chunkCount)
        #expect((depth > 6) == (file.chunkCount > 1))
        #expect(sha256(file.canonicalData) == hash)
        #expect(try OctreeFile(data: Fixture.data(url)).canonicalData == file.canonicalData)
        let again = try OctreeFile(data: file.canonicalData)
        #expect(again.version == 1 && again.leafCount == cells && again.levelCounts == file.levelCounts)
    }

    @Test func theBoxCutRemovesCellsFromTheSecondGeneration() throws {
        let first = try OctreeFile(contentsOf: Fixture.cubeFirst), second = try OctreeFile(contentsOf: Fixture.cubeSecond)
        #expect(first.leafIndex(x: 10, y: 10, z: 10) != nil)
        #expect(second.leafIndex(x: 10, y: 10, z: 10) == nil)
        #expect(first.leafCount - second.leafCount == 729)
        #expect(first.origin == second.origin && first.cellSize == second.cellSize && first.depth == second.depth)
    }

    @Test func everyShellCellMatchesThePortableStreamReader() throws {
        let file = try OctreeFile(contentsOf: Fixture.shell)
        #expect(file.chunkCount == 2_403)
        var message = [CChar](repeating: 0, count: 160)
        let reader = try #require(svo_bridge_stream_open(Fixture.shell.path, &message, message.count))
        defer { svo_bridge_stream_close(reader) }
        #expect(Int(svo_bridge_stream_side(reader)) == file.side)
        #expect(svo_bridge_stream_generation(reader) == 1 && svo_bridge_stream_entries(reader) == 2_403 && !svo_bridge_stream_solid(reader))
        let caster = OctreeRayCaster(file)
        var occupied = 0, mismatches = 0
        var bytes = [UInt8](repeating: 0, count: 8)
        // Block order keeps the file-backed reader on one chunk at a time.
        for block in 0..<64 {
            let base = SIMD3(Int32(block & 3), Int32((block >> 2) & 3), Int32(block >> 4)) &* 32
            for z in 0..<32 { for y in 0..<32 { for x in 0..<32 {
                let p = base &+ SIMD3(Int32(x), Int32(y), Int32(z))
                let sample = svo_bridge_stream_sample(reader, p.x, p.y, p.z, &bytes)
                let index = file.leafIndex(x: Int(p.x), y: Int(p.y), z: Int(p.z))
                if caster.leafIndex(x: Int(p.x), y: Int(p.y), z: Int(p.z)) != index { mismatches += 1 }
                switch (sample, index) {
                case (0, nil): break
                case (1, let index?):
                    occupied += 1
                    let a = file.attribute(at: index)
                    if [a?.red, a?.green, a?.blue, a?.roughness, a?.normalX, a?.normalY, a?.metalness, a?.emission] != bytes.map(Optional.init) { mismatches += 1 }
                default: mismatches += 1
                }
            } } }
        }
        #expect(mismatches == 0)
        #expect(occupied == 38_402)
    }

    @Test func lookupsAndColoursAgreeWithThePortableReader() throws {
        for (url, cells) in [(Fixture.aqueduct, 1_799), (Fixture.cubeSecond, 8_532)] {
            let file = try OctreeFile(contentsOf: url)
            let caster = OctreeRayCaster(file)
            var occupied = 0
            for z in -1...32 { for y in -1...32 { for x in -1...32 {
                let index = file.leafIndex(x: x, y: y, z: z)
                if caster.leafIndex(x: x, y: y, z: z) != index { Issue.record("cell \(x),\(y),\(z)"); return }
                if index != nil { occupied += 1 }
            } } }
            #expect(occupied == cells)
            #expect(file.attribute(at: UInt32(cells)) == nil)
            let colours = file.colours(limit: 8)
            #expect(colours.count >= 1 && colours.count <= 8)
            #expect(zip(colours, colours.dropFirst()).allSatisfy { $0.count >= $1.count })
            #expect(file.colours(limit: 100_000).map(\.count).reduce(0, +) == cells)
            let first = try #require(file.attribute(at: 0))
            #expect(abs(simd_length(first.normal) - 1) < 1e-4)
        }
    }

    @Test func syntheticTreesOfEveryDepthRoundTrip() throws {
        for depth in 1...10 {
            let cells = Synthetic.cloud(depth: depth, count: depth == 1 ? 4 : (depth > 6 ? 600 : 60), seed: UInt64(depth))
            let data = Synthetic.encode(cells, depth: depth)
            let file = try OctreeFile(data: data)
            #expect(file.depth == depth && file.leafCount == cells.count)
            #expect((depth > 6) == (file.chunkCount > 1))
            #expect(file.cellSize == 0.25 && file.origin == SIMD3(-1, 0, 2))
            #expect(file.occupiedMinimum == cells.keys.reduce(SIMD3<Int32>(repeating: .max)) { simd_min($0, $1) })
            #expect(file.occupiedMaximum == cells.keys.reduce(SIMD3<Int32>(repeating: .min)) { simd_max($0, $1) })
            for (position, bytes) in cells {
                let index = try #require(file.leafIndex(x: Int(position.x), y: Int(position.y), z: Int(position.z)))
                let a = try #require(file.attribute(at: index))
                #expect([a.red, a.green, a.blue, a.roughness, a.normalX, a.normalY, a.metalness, a.emission] == bytes)
            }
        }
    }

    @Test func boundsMatchEveryNonemptyLeafMask() throws {
        for mask in 1...255 {
            var cells: [SIMD3<Int32>: [UInt8]] = [:]
            for i in 0..<8 where mask & (1 << i) != 0 {
                let p = SIMD3(Int32(i & 1), Int32((i >> 1) & 1), Int32(i >> 2))
                cells[p] = [UInt8](repeating: 0, count: 8)
            }
            let file = try OctreeFile(data: Synthetic.encode(cells, depth: 1))
            #expect(file.occupiedMinimum == cells.keys.reduce(SIMD3<Int32>(repeating: 1)) { simd_min($0, $1) })
            #expect(file.occupiedMaximum == cells.keys.reduce(.zero) { simd_max($0, $1) })
        }
    }
}

@Suite struct OctreeRejectionTests {
    private func aqueduct() throws -> Data { try Fixture.data(Fixture.aqueduct) }
    private func refusal(_ data: Data) -> OctreeError? {
        do { _ = try OctreeFile(data: data) } catch let error as OctreeError { return error } catch { return nil }
        return nil
    }

    @Test func refusesFilesThatAreNotOctrees() throws {
        #expect(refusal(Data()) == .tooSmall(bytes: 0))
        #expect(refusal(Data(repeating: 0, count: 127)) == .tooSmall(bytes: 127))
        #expect(refusal(Data(repeating: 0, count: 4_096)) == .notAnOctree)
        #expect(refusal(Data("{\"format\":\"io.github.theisegoria.voxeloctreebaker.project\"}".utf8) + Data(repeating: 32, count: 200)) == .notAnOctree)
        var version = try aqueduct()
        version.setWord(4, 3)
        #expect(refusal(version) == .unsupportedVersion(3))
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".svo")
        #expect(throws: OctreeError.self) { try OctreeFile(contentsOf: missing) }
        try Data(repeating: 1, count: 40).write(to: missing)
        defer { try? FileManager.default.removeItem(at: missing) }
        #expect(throws: OctreeError.tooSmall(bytes: 40)) { try OctreeFile(contentsOf: missing) }
    }

    @Test func refusesDamagedVersionOneHeaders() throws {
        let good = try aqueduct()
        func edited(_ at: Int, _ value: Int) -> Data {
            var data = good
            data.setWord(at, value)
            return data
        }
        for (offset, value) in [(8, 160), (12, 0), (12, 11), (16, 0), (20, 0), (28, Int(Float.nan.bitPattern)), (28, 0),
                                (28, Int((-0.05 as Float).bitPattern)), (32, Int(Float.infinity.bitPattern)), (44, 132), (48, 136), (52, 0), (24, 0)] {
            guard case .header = refusal(edited(offset, value)) else {
                Issue.record("offset \(offset) value \(value) gave \(String(describing: refusal(edited(offset, value))))")
                continue
            }
        }
        #expect(refusal(good.dropLast(1)) == .sizeMismatch(expected: UInt64(good.count), actual: UInt64(good.count - 1)))
        #expect(refusal(good + Data([0])) == .sizeMismatch(expected: UInt64(good.count), actual: UInt64(good.count + 1)))
        #expect(refusal(good.prefix(4_000)) == .sizeMismatch(expected: UInt64(good.count), actual: 4_000))
        // More nodes and fewer cells with the same total keeps the size and breaks the offsets.
        var counts = good
        counts.setWord(16, good.word(16) + 1)
        counts.setWord(20, good.word(20) - 1)
        guard case .header = refusal(counts) else { Issue.record("swapped counts were accepted"); return }
    }

    @Test func refusesDamagedDirectoriesAndNodes() throws {
        let good = try aqueduct()
        let nodes = good.word(16), cells = good.word(20), directory = good.word(52)
        func edited(_ at: Int, _ value: Int) -> Data {
            var data = good
            data.setWord(at, value)
            return data
        }
        for at in [directory, directory + 4, directory + 8, directory + 12, directory + 16, directory + 20] {
            guard case .directory = refusal(edited(at, good.word(at) + 1)) else { Issue.record("directory field \(at - directory)"); continue }
        }
        var empty = good
        empty[128 + 8] = 0
        #expect(refusal(empty) == .structure("node 1 has no children"))
        var mask = good
        mask[128 + 1] = mask[128]
        #expect(refusal(mask) == .structure("node 0 has the wrong leaf mask"))
        let leafNodes = (0..<nodes).filter { good[128 + $0 * 8 + 1] != 0 }
        #expect(leafNodes.count == 371)
        let leaf = try #require(leafNodes.last), leafAt = 128 + leaf * 8
        var lastLevel = good
        lastLevel[leafAt + 1] = 0
        #expect(refusal(lastLevel) == .structure("node \(leaf) has the wrong leaf mask"))
        #expect(refusal(edited(128 + 4, nodes)) == .structure("node 0 points past the end of its section"))
        #expect(refusal(edited(leafAt + 4, cells)) == .structure("node \(leaf) points past the end of its section"))
        // The root pointing at itself, two nodes sharing children, and two leaf-level nodes sharing cells.
        #expect(refusal(edited(128 + 4, 0)) == .structure("node 0 is referenced twice"))
        guard case .structure = refusal(edited(128 + 2 * 8 + 4, good.word(128 + 8 + 4))) else { Issue.record("shared children were accepted"); return }
        let other = try #require(leafNodes.first)
        guard case .structure = refusal(edited(leafAt + 4, good.word(128 + other * 8 + 4))) else { Issue.record("shared cells were accepted"); return }
    }

    @Test func rejectsWrongChunkOwnershipEvenWhenTotalsMatch() throws {
        let colour = [UInt8](repeating: 17, count: 8)
        let cells: [SIMD3<Int32>: [UInt8]] = [
            .zero: colour, SIMD3(2, 0, 0): colour, SIMD3(8, 0, 0): colour, SIMD3(10, 0, 0): colour
        ]
        let good = Synthetic.encode(cells, depth: 7)
        let file = try OctreeFile(data: good)
        #expect(file.chunkCount == 3)
        let a = good.word(52) + 24, b = a + 24
        func reject(_ data: Data) {
            guard case .directory = refusal(data) else { Issue.record("Accepted a misplaced chunk"); return }
        }
        var prefix = good
        prefix.setWord(b, good.word(b) + 1)
        reject(prefix)
        for offset in [8, 16] {
            var shifted = good
            shifted.setWord(a + offset + 4, 1)
            shifted.setWord(b + offset, good.word(b + offset) - 1)
            shifted.setWord(b + offset + 4, 3)
            reject(shifted)
        }
        // Swap the first attribute references, keeping every cell reachable exactly once.
        var swapped = good
        let x = 128 + good.word(a + 8) * 8 + 4, y = 128 + good.word(b + 8) * 8 + 4
        swapped.setWord(x, good.word(y))
        swapped.setWord(y, good.word(x))
        reject(swapped)
    }

    @Test func detectsAnOverlapInTheSecondCoverageWord() throws {
        let colour = [UInt8](repeating: 1, count: 8)
        var cells: [SIMD3<Int32>: [UInt8]] = [:]
        for x in Int32(0)..<8 { for y in Int32(0)..<8 { for z in Int32(0)..<8 {
            let p = SIMD3(x, y, z), key = Synthetic.key(p, depth: 3)
            if key < 80 && key != 0 { cells[p] = colour }
        } } }
        var data = Synthetic.encode(cells, depth: 3)
        _ = try OctreeFile(data: data)
        // The run 63...70 overlaps the later run only at 70.
        let at = try #require((0..<data.word(16)).map { 128 + $0 * 8 }.first { data[$0+1] != 0 && data.word($0+4) == 71 })
        data.setWord(at + 4, 70)
        #expect(refusal(data) == .structure("cell 70 is referenced twice"))
    }

    @Test func refusesDamagedVersionTwoStreams() throws {
        let good = try Fixture.data(Fixture.shell)
        #expect(refusal(good) == nil)
        func flipped(_ at: Int) -> Data {
            var data = good
            data[at] ^= 0x40
            return data
        }
        #expect(refusal(flipped(57)) == .checksum("the stream header"))
        #expect(refusal(flipped(130)) == .checksum("the stream header"))
        #expect(refusal(flipped(170)) == .checksum("the stream directory and material table"))
        let first = good.word(52)
        // One flipped byte in a chunk, and a truncated tail.
        #expect(refusal(flipped(first + 3)) == .checksum("chunk 0"))
        #expect(refusal(flipped(good.count - 1)) == .checksum("chunk 2402"))
        #expect(refusal(good.dropLast(8)) == .sizeMismatch(expected: UInt64(good.count), actual: UInt64(good.count - 8)))
        var length = good
        length.setWord(8, 128)
        guard case .header = refusal(length) else { Issue.record("header length 128 was accepted"); return }

        // Structural damage with both checksums recomputed.
        func resealed(_ edit: (inout Data) -> Void) -> Data {
            var data = good
            edit(&data)
            data.resealStream()
            return data
        }
        let directoryFaults: [(String, (inout Data) -> Void)] = [
            ("entry version zero", { $0.setWord(160 + 32 + 8, 0) }),
            ("entry version above the generation", { $0.setWord(160 + 32 + 8, 2) }),
            ("subtree level", { $0.setWord(160 + 32 + 4, 4) }),
            ("prefix order", { $0.setWord(160 + 64, $0.word(160 + 32)) }),
            ("chunk offset", { $0.setWord(160 + 32 + 12, $0.word(160 + 32 + 12) + 8) }),
            ("node count", { $0.setWord(160 + 32 + 16, $0.word(160 + 32 + 16) + 1) }),
            ("reserved entry word", { $0.setWord(160 + 32 + 28, 1) })
        ]
        for (name, edit) in directoryFaults {
            switch refusal(resealed(edit)) {
            case .directory, .checksum: break
            default: Issue.record("\(name) was not refused as a directory fault")
            }
        }
        let headerFaults: [(String, (inout Data) -> Void)] = [
            ("flags", { $0.setWord(128, 2) }), ("generation", { $0.setWord(132, 0) }),
            ("materials without solid", { $0.setWord(136, 1) }), ("reserved", { $0.setWord(152, 9) }), ("depth", { $0.setWord(12, 12) })
        ]
        for (name, edit) in headerFaults {
            guard case .header = refusal(resealed(edit)) else { Issue.record("\(name) was not refused as a header fault"); continue }
        }
        // A resident level-five node that already carries an index, with its chunk checksum recomputed.
        var linked = good
        let residentNodes = linked.word(160 + 16)
        linked.setWord(first + (residentNodes - 1) * 8 + 4, 5)
        linked.setWord(160 + 24, linked.crc(first..<(first + residentNodes * 8)))
        linked.resealStream()
        #expect(refusal(linked) == .structure("a level-five node has no live subtree"))
    }

    @Test func errorsReadAsSentences() {
        let all: [OctreeError] = [.unreadable("No such file."), .tooSmall(bytes: 3), .notAnOctree, .unsupportedVersion(9), .header("x"),
                                  .sizeMismatch(expected: 2, actual: 1), .directory("x"), .checksum("x"), .structure("x"), .runtimeReader("x")]
        for error in all {
            let text = error.errorDescription ?? ""
            #expect(text.hasSuffix(".") && text.count > 20)
        }
    }
}
