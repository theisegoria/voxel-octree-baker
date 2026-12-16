import Foundation
import simd

/// A single pass over Wavefront vertex and face records. Only positions are
/// needed by the baker. Texture and normal indices can follow each position.
enum OBJReader {
    private static let triangleLimit = 1_000_000
    private static let color = V3(0.57,0.76,0.72)

    static func read(_ data: Data) throws -> [Triangle] {
        guard var text = String(data:data,encoding:.utf8) else { throw StudioError("OBJ must use UTF-8 text.") }
        return try text.withUTF8 { bytes in
            var scanner = Scanner(bytes:bytes)
            return try scanner.parse()
        }
    }

    private struct Scanner {
        let bytes: UnsafeBufferPointer<UInt8>
        var cursor = 0, line = 0
        var positions = [V3]()
        var output = [Triangle]()
        var face = [V3]()

        mutating func parse() throws -> [Triangle] {
            if bytes.starts(with:[0xef,0xbb,0xbf]) { cursor = 3 }
            // Reuse one small face buffer and avoid splitting large files into
            // arrays of lines, then allocating strings for every corner.
            positions.reserveCapacity(min(bytes.count / 80,500_000))
            output.reserveCapacity(min(bytes.count / 60,triangleLimit))
            while cursor < bytes.count {
                line += 1
                if line & 4095 == 1 { try Task.checkCancellation() }
                let tag = token()
                if tag.count == 1 {
                    switch bytes[tag.lowerBound] {
                    case 118: // v
                        let x = try coordinate(), y = try coordinate(), z = try coordinate()
                        positions.append(V3(x,y,z))
                    case 102: // f
                        try readFace()
                    default: break
                    }
                }
                while cursor < bytes.count && bytes[cursor] != 10 && bytes[cursor] != 13 { cursor += 1 }
                if cursor < bytes.count && bytes[cursor] == 13 { cursor += 1 }
                if cursor < bytes.count && bytes[cursor] == 10 { cursor += 1 }
            }
            return output
        }

        /// Tabs and spaces separate fields. A comment or line break ends a record.
        mutating func token() -> Range<Int> {
            while cursor < bytes.count {
                let b = bytes[cursor]
                if b != 32 && b != 9 && b != 11 && b != 12 { break }
                cursor += 1
            }
            let start = cursor
            while cursor < bytes.count {
                let b = bytes[cursor]
                if b <= 32 || b == 35 { break }
                cursor += 1
            }
            return start..<cursor
        }

        mutating func coordinate() throws -> Float {
            let field = token()
            guard !field.isEmpty, let value = Float(String(decoding:bytes[field],as:UTF8.self)), value.isFinite else {
                throw StudioError("Invalid OBJ vertex at line \(line).")
            }
            return value
        }

        func position(_ field: Range<Int>) throws -> V3 {
            var i = field.lowerBound
            let negative = bytes[i] == 45
            if negative || bytes[i] == 43 { i += 1 }
            var value = 0
            while i < field.upperBound && bytes[i] != 47 {
                let digit = Int(bytes[i]) - 48
                // A prefix larger than the number of vertices is already
                // invalid. Bound it before multiplying a long decimal token.
                guard (0...9).contains(digit), value <= positions.count/10 else {
                    throw StudioError("Invalid OBJ face at line \(line).")
                }
                value = value*10+digit
                i += 1
            }
            guard value > 0, value <= positions.count else {
                throw StudioError("OBJ index is out of range at line \(line).")
            }
            return positions[negative ? positions.count-value : value-1]
        }

        mutating func readFace() throws {
            face.removeAll(keepingCapacity:true)
            while true {
                let field = token()
                if field.isEmpty { break }
                let vertex = try position(field)
                face.append(vertex)
                if face.count > triangleLimit - output.count + 3 {
                    throw StudioError("Expected at most one million triangles.")
                }
            }
            if face.count > 3 && face.first == face.last { face.removeLast() }
            guard face.count >= 3, face.count-2 <= triangleLimit-output.count else {
                throw StudioError("Expected 3 or more vertices per face and at most one million triangles.")
            }
            if face.count == 3 {
                output.append(Triangle(face[0],face[1],face[2],color))
            } else {
                try OBJPolygon.emit(face,line:line,color:color,into:&output)
            }
        }
    }
}
