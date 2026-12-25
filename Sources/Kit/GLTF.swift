import Foundation
import simd

/// Static, embedded glTF 2.0. No network or implicit sibling-file access.
struct GLTF: Decodable {
    struct Asset: Decodable { let version: String }
    struct Scene: Decodable { let nodes: [Int] }
    struct Node: Decodable {
        let children: [Int]?
        let mesh: Int?
        let matrix, translation, rotation, scale: [Float]?
        let skin: Int?
        func transform() throws -> simd_float4x4 {
            if let matrix {
                guard matrix.count == 16 else { throw StudioError("Invalid glTF matrix.") }
                func col(_ i: Int) -> SIMD4<Float> { SIMD4(matrix[i],matrix[i+1],matrix[i+2],matrix[i+3]) }
                return simd_float4x4(columns: (col(0),col(4),col(8),col(12)))
            }
            let t = translation ?? [0,0,0], r = rotation ?? [0,0,0,1], s = scale ?? [1,1,1]
            guard t.count == 3, r.count == 4, s.count == 3 else { throw StudioError("Invalid glTF node transform.") }
            var m = simd_float4x4(simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3]))
            m.columns.0 *= s[0]
            m.columns.1 *= s[1]
            m.columns.2 *= s[2]
            m.columns.3 = SIMD4(t[0], t[1], t[2], 1)
            return m
        }
    }
    struct Primitive: Decodable {
        let attributes: [String:Int]
        let indices, mode, material: Int?
    }
    struct Geometry: Decodable { let primitives: [Primitive] }
    struct Material: Decodable {
        struct PBR: Decodable {
            let baseColorFactor: [Float]?
            let roughnessFactor, metallicFactor: Double?
        }
        let pbrMetallicRoughness: PBR?

        /// The glTF scalar factors are linear. Only the base colour uses
        /// the baker's display transfer function.
        func baked() throws -> Triangle.Material {
            let base = pbrMetallicRoughness?.baseColorFactor ?? [1,1,1,1]
            let roughness = pbrMetallicRoughness?.roughnessFactor ?? 1
            let metalness = pbrMetallicRoughness?.metallicFactor ?? 1
            guard base.count == 4, base.allSatisfy({ (0...1).contains($0) }),
                  (0...1).contains(roughness), (0...1).contains(metalness) else {
                throw StudioError("Use glTF base colour, roughness and metallic factors between 0 and 1.")
            }
            func channel(_ i: Int) -> Float { pow(base[i],1 / 2.2) }
            return Triangle.Material(V3(channel(0),channel(1),channel(2)),
                                     roughness:UInt8((roughness * 255).rounded()),
                                     metalness:UInt8((metalness * 255).rounded()))
        }
    }
    struct Buffer: Decodable { let uri: String; let byteLength: Int }
    struct View: Decodable { let buffer, byteLength: Int; let byteOffset, byteStride: Int? }
    struct Accessor: Decodable {
        let bufferView, componentType, count: Int
        let byteOffset: Int?
        let type: String
        let sparse: Sparse?
        struct Sparse: Decodable {}
    }
    let asset: Asset
    let scenes: [Scene]
    let scene: Int?
    let nodes: [Node]
    let meshes: [Geometry]
    let buffers: [Buffer]
    let bufferViews: [View]
    let accessors: [Accessor]
    let materials: [Material]?
    let extensionsRequired: [String]?

    /// The complete range of every element is checked before borrowing its bytes.
    private struct Elements {
        let data: Data
        let base, stride, count, size: Int

        func index(_ i: Int, in bytes: UnsafeRawBufferPointer) -> Int {
            let at = base + stride * i
            switch size {
            case 1: return Int(bytes[at])
            case 2: return Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt16.self)))
            default: return Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
            }
        }
    }

    static func read(_ data: Data) throws -> [Triangle] {
        try Task.checkCancellation()
        let gltf = try JSONDecoder().decode(Self.self, from: data)
        return try gltf.triangles()
    }

    private func triangles() throws -> [Triangle] {
        guard asset.version == "2.0", scenes.indices.contains(scene ?? 0),
              (extensionsRequired ?? []).isEmpty else {
            throw StudioError("Use static glTF 2.0 with a default scene and no required extensions.")
        }
        let bytes = try buffers.map { b -> Data in
            try Task.checkCancellation()
            guard let comma = b.uri.firstIndex(of: ","), b.uri.hasPrefix("data:"),
                  b.uri[..<comma].hasSuffix(";base64"),
                  let raw = Data(base64Encoded: String(b.uri[b.uri.index(after: comma)...])),
                  raw.count == b.byteLength else { throw StudioError("Expected embedded base64 glTF buffers with valid lengths.") }
            return raw
        }
        func array(_ index: Int, positions: Bool) throws -> Elements {
            guard accessors.indices.contains(index) else { throw StudioError("Invalid glTF accessor.") }
            let a = accessors[index]
            guard bufferViews.indices.contains(a.bufferView), a.sparse == nil,
                  (1...3_000_000).contains(a.count), a.type == (positions ? "VEC3" : "SCALAR"),
                  (positions ? [5126] : [5121,5123,5125]).contains(a.componentType) else {
                throw StudioError("Expected dense Float32 positions and unsigned triangle indices.")
            }
            let v = bufferViews[a.bufferView]
            let start = v.byteOffset ?? 0, local = a.byteOffset ?? 0
            let elementSize = positions ? 12 : (a.componentType == 5121 ? 1 : (a.componentType == 5123 ? 2 : 4))
            let stride = v.byteStride ?? elementSize
            guard bytes.indices.contains(v.buffer), start >= 0, start <= bytes[v.buffer].count,
                  v.byteLength >= 0, v.byteLength <= bytes[v.buffer].count - start,
                  local >= 0, local <= v.byteLength, (elementSize...252).contains(stride),
                  (a.count - 1) * stride + elementSize <= v.byteLength - local else {
                throw StudioError("glTF accessor exceeds its buffer.")
            }
            return Elements(data: bytes[v.buffer], base: start + local, stride: stride, count: a.count, size: elementSize)
        }
        var result = [Triangle]()
        var seen = Set<Int>()
        func visit(_ index: Int, parent: simd_float4x4, parentReflected: Bool, depth: Int) throws {
            try Task.checkCancellation()
            guard nodes.indices.contains(index), depth < 128, seen.insert(index).inserted else {
                throw StudioError("Invalid, cyclic or excessively deep glTF hierarchy.")
            }
            let node = nodes[index]
            guard node.skin == nil else { throw StudioError("Bake skinned geometry to a static mesh first.") }
            let local = try node.transform()
            let matrix = parent * local
            // glTF 2.0 §3.7.4 defines winding per instance. Combine determinant
            // signs before small scales can underflow in the Float position matrix.
            let columns = local.columns
            let determinant = simd_double4x4(SIMD4(columns.0), SIMD4(columns.1),
                                             SIMD4(columns.2), SIMD4(columns.3)).determinant
            let reflected = parentReflected != (determinant < 0)
            for child in node.children ?? [] {
                try visit(child, parent: matrix, parentReflected: reflected, depth: depth + 1)
            }
            guard let m = node.mesh else { return }
            guard meshes.indices.contains(m) else { throw StudioError("Missing glTF mesh.") }
            for part in meshes[m].primitives {
                guard (part.mode ?? 4) == 4, let pos = part.attributes["POSITION"] else {
                    throw StudioError("Use glTF TRIANGLES primitives with POSITION attributes.")
                }
                let vertices = try array(pos, positions: true)
                let ids = try part.indices.map { try array($0, positions: false) }
                let material: Triangle.Material
                if let k = part.material {
                    guard let materials, materials.indices.contains(k) else { throw StudioError("Missing glTF material.") }
                    material = try materials[k].baked()
                } else {
                    // Keep unassigned primitives identical to earlier bakes.
                    material = Triangle.Material(V3(0.67,0.75,0.79))
                }
                try Self.append(vertices:vertices, ids:ids, matrix:matrix, reflected:reflected, material:material, to:&result)
            }
        }
        for root in scenes[scene ?? 0].nodes { try visit(root, parent: matrix_identity_float4x4, parentReflected: false, depth: 0) }
        return result
    }

    private static func append(vertices: Elements, ids: Elements?, matrix: simd_float4x4, reflected: Bool,
                               material: Triangle.Material, to result: inout [Triangle]) throws {
        let length = ids?.count ?? vertices.count
        guard length % 3 == 0, result.count + length / 3 <= 1_000_000 else {
            throw StudioError("Expected complete triangles and at most one million primitives.")
        }
        if result.isEmpty { result.reserveCapacity(length / 3) }
        // Borrow once per primitive instead of opening Data for each coordinate.
        try vertices.data.withUnsafeBytes { (points: UnsafeRawBufferPointer) in
            try (ids?.data ?? Data()).withUnsafeBytes { (indices: UnsafeRawBufferPointer) in
                func point(_ i: Int) throws -> V3 {
                    let j = ids?.index(i, in: indices) ?? i
                    guard j < vertices.count else { throw StudioError("glTF index exceeds the POSITION count.") }
                    let start = vertices.base + j * vertices.stride
                    func value(_ offset: Int) -> Float {
                        let bits = points.loadUnaligned(fromByteOffset: start + offset, as: UInt32.self)
                        return Float(bitPattern: UInt32(littleEndian: bits))
                    }
                    let p = matrix * SIMD4<Float>(value(0), value(4), value(8), 1)
                    return V3(p.x,p.y,p.z)
                }
                for k in Swift.stride(from: 0, to: length, by: 3) {
                    if k & 4095 == 0 { try Task.checkCancellation() }
                    let a = try point(k), b = try point(k+1), c = try point(k+2)
                    result.append(reflected ? Triangle(a,c,b,material:material) : Triangle(a,b,c,material:material))
                }
            }
        }
    }
}
