import Foundation
import simd

/// A single pass over Wavefront vertex and face records, including optional
/// per-position RGB. Texture and normal indices can follow each position.
enum OBJReader {
    private static let triangleLimit = 1_000_000
    private static let color = V3(0.57,0.76,0.72)
    private static let unpainted = V3(repeating:-1)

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
        // Allocate only from the first coloured position onward. Keep explicit
        // indices through triangulation rather than welding by position.
        var colors = [V3]()
        var faceColors = [V3]()
        var corners = [V3]()
        var varying = [Int](), flat = [Int]()
        var byteRGB = false, fractionalRGB = false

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
                        if let rgb = try vertexColor() { colors.append(rgb) }
                        else if !colors.isEmpty { colors.append(unpainted) }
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
            try applyPaint()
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
            return try number(field)
        }

        func number(_ field: Range<Int>) throws -> Float {
            guard !field.isEmpty, let value = Float(String(decoding:bytes[field],as:UTF8.self)), value.isFinite else {
                throw StudioError("Invalid OBJ vertex at line \(line).")
            }
            return value
        }

        /// Only the unambiguous six-value extension carries RGB. A fourth
        /// coordinate is the optional w. Longer vendor records stay unpainted.
        mutating func vertexColor() throws -> V3? {
            let r = token()
            if r.isEmpty { return nil }
            let g = token()
            if g.isEmpty { return nil }
            let b = token()
            guard token().isEmpty else { return nil }
            let value = try V3(number(r), number(g), number(b))
            byteRGB = byteRGB || simd_reduce_max(value) > 1
            fractionalRGB = fractionalRGB || value.x.rounded() != value.x ||
                value.y.rounded() != value.y || value.z.rounded() != value.z
            guard simd_reduce_min(value) >= 0, simd_reduce_max(value) <= 255, !(byteRGB && fractionalRGB) else {
                throw StudioError("Use OBJ vertex RGB in 0–1 or whole bytes in 0–255 throughout the file. Check line \(line).")
            }
            return value
        }

        func position(_ field: Range<Int>) throws -> Int {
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
            return negative ? positions.count-value : value-1
        }

        mutating func readFace() throws {
            face.removeAll(keepingCapacity:true)
            faceColors.removeAll(keepingCapacity:true)
            let firstColor = positions.count - colors.count
            while true {
                let field = token()
                if field.isEmpty { break }
                let vertex = try position(field)
                face.append(positions[vertex])
                if !colors.isEmpty {
                    faceColors.append(vertex < firstColor ? unpainted : colors[vertex-firstColor])
                }
                if face.count > triangleLimit - output.count + 3 {
                    throw StudioError("Expected at most one million triangles.")
                }
            }
            if face.count > 3 && face.first == face.last { face.removeLast() }
            guard face.count >= 3, face.count-2 <= triangleLimit-output.count else {
                throw StudioError("Expected 3 or more vertices per face and at most one million triangles.")
            }
            if face.count == 3 {
                add(0,1,2)
            } else {
                try OBJPolygon.emit(face,line:line) { add($0,$1,$2) }
            }
        }

        mutating func add(_ i: Int, _ j: Int, _ k: Int) {
            guard !faceColors.isEmpty else {
                output.append(Triangle(face[i],face[j],face[k],color))
                return
            }
            let a = faceColors[i], b = faceColors[j], c = faceColors[k]
            if a == b && b == c {
                // Uniform faces can keep the inline material and skip per-hit interpolation.
                if a != unpainted { flat.append(output.count) }
                output.append(Triangle(face[i],face[j],face[k],a == unpainted ? color : a))
                return
            }
            varying.append(output.count)
            output.append(Triangle(face[i],face[j],face[k],color))
            corners.append(a)
            corners.append(b)
            corners.append(c)
        }

        /// A byte-valued channel can appear after earlier faces. Resolve one
        /// scale per file, then reuse the glTF linear interpolation path.
        mutating func applyPaint() throws {
            if byteRGB {
                for (index, slot) in flat.enumerated() {
                    if index & 4095 == 0 { try Task.checkCancellation() }
                    let t = output[slot]
                    output[slot] = Triangle(t.a,t.b,t.c,t.color / 255)
                }
            }
            guard !varying.isEmpty else { return }
            let divisor: Float = byteRGB ? 255 : 1
            for i in corners.indices {
                if i & 16383 == 0 { try Task.checkCancellation() }
                let c = corners[i] == unpainted ? color : corners[i] / divisor
                corners[i] = V3(pow(c.x,2.2), pow(c.y,2.2), pow(c.z,2.2))
            }
            let paint = MeshPaint(base:V3(repeating:1), colors:corners, albedo:nil, finish:nil,
                                  roughness:184.0/255, metalness:0)
            for (index, slot) in varying.enumerated() {
                if index & 4095 == 0 { try Task.checkCancellation() }
                let t = output[slot]
                output[slot] = Triangle(t.a,t.b,t.c,material:.varying(paint,UInt32(index*3)))
            }
        }
    }
}
