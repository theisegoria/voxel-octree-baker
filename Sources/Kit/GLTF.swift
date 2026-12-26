import CompanionFormat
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
    struct Geometry: Decodable {
        let primitives: [Primitive]
        let extras: PaletteGLTF.MeshExtras?
    }
    struct Material: Decodable {
        struct PBR: Decodable {
            let baseColorFactor: [Float]?
            let baseColorTexture, metallicRoughnessTexture: TextureRef?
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
    struct Buffer: Decodable { let uri: String?; let byteLength: Int }
    typealias View = PaletteGLTF.BufferView
    struct Accessor: Decodable {
        let componentType, count: Int
        // Unused morph targets can be sparse with an implicit zero base.
        let bufferView, byteOffset: Int?
        let type: String
        let normalized: Bool?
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
    let textures: [Texture]?
    let images: [Image]?
    let samplers: [Sampler]?
    let extensionsRequired: [String]?

    /// The complete range of every element is checked before borrowing its bytes.
    private enum Attribute { case position, index, color, uv }
    private struct Elements {
        let data: Data
        let base, stride, count, size, scalarSize: Int

        /// Expand only referenced corners and follow reflected winding exactly.
        func corners<T>(_ indices: [Int], channels: Int, make: (V3) -> T) throws -> [T] {
            try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                var output: [T] = []
                output.reserveCapacity(indices.count)
                for (i, vertex) in indices.enumerated() {
                    if i & 4095 == 0 { try Task.checkCancellation() }
                    let start = base + vertex * stride
                    func component(_ channel: Int) -> Float {
                        let offset = start + channel * scalarSize
                        if scalarSize == 1 { return Float(raw[offset]) / 255 }
                        if scalarSize == 2 {
                            let bits = raw.loadUnaligned(fromByteOffset:offset, as:UInt16.self)
                            return Float(UInt16(littleEndian:bits)) / 65535
                        }
                        let bits = raw.loadUnaligned(fromByteOffset:offset, as:UInt32.self)
                        return Float(bitPattern:UInt32(littleEndian:bits))
                    }
                    let value = V3(component(0),component(1),channels == 3 ? component(2) : 0)
                    guard value.x.isFinite, value.y.isFinite, value.z.isFinite else {
                        throw StudioError("Use finite glTF colours and texture coordinates.")
                    }
                    if channels == 3 {
                        let alpha = size == scalarSize * 4 ? component(3) : 1
                        guard simd_reduce_min(value) >= 0, simd_reduce_max(value) <= 1, (0...1).contains(alpha) else {
                            throw StudioError("Use glTF vertex colours between 0 and 1.")
                        }
                    }
                    output.append(make(value))
                }
                return output
            }
        }

        func index(_ i: Int, in bytes: UnsafeRawBufferPointer, vertexCount: Int) throws -> Int {
            let at = base + stride * i
            let value: Int
            switch size {
            case 1: value = Int(bytes[at])
            case 2: value = Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt16.self)))
            default: value = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
            }
            // The maximum value is reserved even if POSITION is large enough.
            guard value != (1 << (size * 8)) - 1 else {
                throw StudioError("Use valid glTF vertex indices without primitive restart markers.")
            }
            guard value < vertexCount else { throw StudioError("glTF index exceeds the POSITION count.") }
            return value
        }
    }

    static func read(_ data: Data) throws -> [Triangle] {
        try Task.checkCancellation()
        let json: Data, binary: Data?
        if data.starts(with: "glTF".utf8) {
            (json, binary) = try chunks(data)
        } else {
            json = data
            binary = nil
        }
        let gltf: Self
        do { gltf = try JSONDecoder().decode(Self.self, from: json) }
        catch is DecodingError { throw StudioError("Invalid or unsupported glTF 2.0 scene.") }
        try Task.checkCancellation()
        return try gltf.triangles(binary: binary)
    }

    /// GLB 2.0 has a JSON chunk first, an optional BIN chunk second and
    /// potentially extension chunks. Keep bounded slices of the original file.
    private static func chunks(_ data: Data) throws -> (Data, Data?) {
        let invalid = StudioError("Check the GLB version, file length and aligned JSON and BIN chunks.")
        return try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            func word(_ offset: Int) -> Int {
                Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            }
            guard bytes.count >= 20, word(4) == 2, word(8) == bytes.count else { throw invalid }
            var offset = 12, ordinal = 0, json: Data?, binary: Data?
            while offset < bytes.count {
                try Task.checkCancellation()
                guard bytes.count - offset >= 8 else { throw invalid }
                let length = word(offset), type = word(offset + 4)
                offset += 8
                guard length.isMultiple(of: 4), length <= bytes.count - offset else { throw invalid }
                if ordinal == 0 {
                    guard type == 0x4E4F534A, length > 0 else { throw invalid }
                    json = data.dropFirst(offset).prefix(length)
                } else if type == 0x004E4942 {
                    guard ordinal == 1, length > 0 else { throw invalid }
                    binary = data.dropFirst(offset).prefix(length)
                } else if type == 0x4E4F534A {
                    throw invalid
                }
                offset += length
                ordinal += 1
            }
            guard let json else { throw invalid }
            return (json, binary)
        }
    }

    /// Resolve a strip or fan once for both geometry and corner attributes.
    /// The caller has charged all candidate faces against the scene limit.
    private static func expand(mode: Int, ids: Elements?, vertexCount: Int) throws -> Elements {
        try Task.checkCancellation()
        let count = ids?.count ?? vertexCount
        var data = Data(count: (count - 2) * 12)
        var written = 0
        try (ids?.data ?? Data()).withUnsafeBytes { (source: UnsafeRawBufferPointer) in
            try data.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) in
                var a = 0, b = 0
                for i in 0..<count {
                    if i & 4095 == 0 { try Task.checkCancellation() }
                    let c = try ids?.index(i, in:source, vertexCount:vertexCount) ?? i
                    if i >= 2, a != b, b != c, a != c {
                        // Parity follows the source even across skipped connectors.
                        let flip = mode == 5 && !i.isMultiple(of:2)
                        target.storeBytes(of:UInt32(flip ? b : a).littleEndian, toByteOffset:written, as:UInt32.self)
                        target.storeBytes(of:UInt32(flip ? a : b).littleEndian, toByteOffset:written+4, as:UInt32.self)
                        target.storeBytes(of:UInt32(c).littleEndian, toByteOffset:written+8, as:UInt32.self)
                        written += 12
                    }
                    if mode == 5 { a = b }
                    else if i == 0 { a = c }
                    b = c
                }
            }
        }
        guard written != 0 else { throw StudioError("The glTF strip or fan contains only repeated indices.") }
        return Elements(data:data, base:0, stride:4, count:written/4, size:4, scalarSize:4)
    }

    private func triangles(binary: Data?) throws -> [Triangle] {
        guard asset.version == "2.0", scenes.indices.contains(scene ?? 0),
              (extensionsRequired ?? []).isEmpty else {
            throw StudioError("Use static glTF 2.0 with a default scene and no required extensions.")
        }
        guard !buffers.isEmpty else { throw StudioError("The glTF scene has no buffers.") }
        let bytes = try buffers.enumerated().map { index, b -> Data in
            try Task.checkCancellation()
            if index == 0, let binary {
                // Accessors and images cannot address GLB's trailing alignment bytes.
                guard b.uri == nil, b.byteLength > 0, b.byteLength <= binary.count,
                      binary.count - b.byteLength <= 3,
                      binary.dropFirst(b.byteLength).allSatisfy({ $0 == 0 }) else {
                    throw StudioError("Check the GLB buffer length, padding and missing or duplicate buffer data.")
                }
                return binary.prefix(b.byteLength)
            }
            guard let uri = b.uri, let comma = uri.firstIndex(of: ","), uri.hasPrefix("data:"),
                  uri[..<comma].hasSuffix(";base64"),
                  let raw = Data(base64Encoded: String(uri[uri.index(after: comma)...])),
                  raw.count == b.byteLength else { throw StudioError("Expected embedded base64 glTF buffers with valid lengths.") }
            return raw
        }
        func array(_ index: Int, _ usage: Attribute) throws -> Elements {
            guard accessors.indices.contains(index) else { throw StudioError("Invalid glTF accessor.") }
            let a = accessors[index]
            guard let view = a.bufferView, bufferViews.indices.contains(view),
                  a.sparse == nil, (1...3_000_000).contains(a.count) else {
                throw StudioError("Expected dense Float32 positions and unsigned triangle indices.")
            }
            let normalized = a.normalized ?? false
            let scalarSize = a.componentType == 5121 ? 1 : (a.componentType == 5123 ? 2 : 4)
            let elementSize: Int
            switch usage {
            case .position, .index:
                guard !normalized, a.type == (usage == .position ? "VEC3" : "SCALAR"),
                      (usage == .position ? [5126] : [5121,5123,5125]).contains(a.componentType) else {
                    throw StudioError("Expected dense Float32 positions and unsigned triangle indices.")
                }
                elementSize = usage == .position ? 12 : scalarSize
            case .color, .uv:
                guard usage == .color ? ["VEC3","VEC4"].contains(a.type) : a.type == "VEC2",
                      normalized ? [5121,5123].contains(a.componentType) : a.componentType == 5126 else {
                    throw StudioError("Use Float32 or normalized unsigned byte or short glTF colours and texture coordinates.")
                }
                elementSize = scalarSize * (a.type == "VEC4" ? 4 : (a.type == "VEC3" ? 3 : 2))
            }
            let v = bufferViews[view]
            let start = v.byteOffset ?? 0, local = a.byteOffset ?? 0
            let stride = v.byteStride ?? elementSize
            guard bytes.indices.contains(v.buffer), start >= 0, start <= bytes[v.buffer].count,
                  v.byteLength >= 0, v.byteLength <= bytes[v.buffer].count - start,
                  local >= 0, local <= v.byteLength, (elementSize...252).contains(stride),
                  (a.count - 1) * stride + elementSize <= v.byteLength - local else {
                throw StudioError("glTF accessor exceeds its buffer.")
            }
            return Elements(data: bytes[v.buffer], base: start + local, stride: stride, count: a.count, size: elementSize, scalarSize: scalarSize)
        }
        // A node changes the position of each corner, not its vertex colour
        // or texture coordinates. Mirrored placements swap B and C, so they
        // need their own corner order. Keep this cache local to one import.
        struct PaintKey: Hashable {
            let mesh, primitive: Int
            let reflected: Bool
        }
        var paints = [PaintKey: MeshPaint]()
        var cache = ImageCache()
        func paint(_ part: Primitive, _ pbr: Material.PBR?, vertices: Elements,
                   ids: Elements?, key: PaintKey) throws -> MeshPaint? {
            let color = part.attributes["COLOR_0"]
            guard color != nil || pbr?.baseColorTexture != nil || pbr?.metallicRoughnessTexture != nil else { return nil }
            if let stored = paints[key] { return stored }
            let length = ids?.count ?? vertices.count
            var indices = [Int]()
            indices.reserveCapacity(length)
            try (ids?.data ?? Data()).withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for i in 0..<length {
                    if i & 4095 == 0 { try Task.checkCancellation() }
                    let j = try ids?.index(i, in:raw, vertexCount:vertices.count) ?? i
                    indices.append(j)
                }
            }
            if key.reflected {
                for i in stride(from:0, to:length, by:3) {
                    if i & 4095 == 0 { try Task.checkCancellation() }
                    indices.swapAt(i+1,i+2)
                }
            }
            func attribute(_ index: Int, _ kind: Attribute) throws -> Elements {
                let view = try array(index, kind)
                guard view.count == vertices.count else {
                    throw StudioError("Match the glTF colour and texture coordinate counts to POSITION.")
                }
                return view
            }
            let colors = try color.map { try attribute($0,.color).corners(indices, channels:3) { $0 } } ?? []
            var uvSets: [Int:[SIMD2<Float>]] = [:]
            func map(_ ref: TextureRef) throws -> MeshPaint.Map {
                let set = ref.texCoord ?? 0
                guard set >= 0, let index = part.attributes["TEXCOORD_\(set)"] else {
                    throw StudioError("Provide the glTF texture coordinates requested by the material.")
                }
                let uv: [SIMD2<Float>]
                if let stored = uvSets[index] { uv = stored }
                else {
                    uv = try attribute(index,.uv).corners(indices, channels:2) { SIMD2($0.x,$0.y) }
                    uvSets[index] = uv
                }
                return MeshPaint.Map(texture:try texture(ref, buffers:bytes, cache:&cache), uv:uv)
            }
            let f = pbr?.baseColorFactor ?? [1,1,1,1]
            let paint = try MeshPaint(base:V3(f[0],f[1],f[2]), colors:colors, albedo:pbr?.baseColorTexture.map(map),
                                      finish:pbr?.metallicRoughnessTexture.map(map),
                                      roughness:pbr?.roughnessFactor ?? (part.material == nil ? 184.0/255 : 1),
                                      metalness:pbr?.metallicFactor ?? (part.material == nil ? 0 : 1))
            paints[key] = paint
            return paint
        }
        var result = [Triangle]()
        var remaining = 1_000_000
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
            // A Voxel Scan stores one measured RGB8 triplet per triangle,
            // grouped exactly like the index triples in the palette mesh.
            // Use constant materials so bends, cuts and mirrored instances
            // follow the same compact path as older, palette-only scans.
            let colours: [UInt8]?
            if let ref = meshes[m].extras?.faceColours {
                guard bytes.count == 1, meshes.count == 1 else { throw PaletteGLTF.FaceColours.invalid }
                let range = try ref.byteRange(in:bufferViews, bufferLength:bytes[0].count)
                colours = Array(bytes[0].dropFirst(range.lowerBound).prefix(range.count))
            } else { colours = nil }
            var colourOffset = 0
            for (ordinal, part) in meshes[m].primitives.enumerated() {
                let mode = part.mode ?? 4
                guard (4...6).contains(mode), let pos = part.attributes["POSITION"] else {
                    throw StudioError("Use glTF triangle lists, strips or fans with POSITION attributes.")
                }
                let vertices = try array(pos, .position)
                let source = try part.indices.map { try array($0, .index) }
                let count = source?.count ?? vertices.count
                let candidates = mode == 4 ? count / 3 : count - 2
                guard count >= 3, mode != 4 || count.isMultiple(of:3), candidates <= remaining else {
                    throw StudioError("Expected complete triangles and at most one million primitives.")
                }
                remaining -= candidates
                // The Voxel Scan side table is defined over original index triples.
                guard mode == 4 || colours == nil else { throw PaletteGLTF.FaceColours.invalid }
                let ids = mode == 4 ? source : try Self.expand(mode:mode, ids:source, vertexCount:vertices.count)
                let length = ids?.count ?? vertices.count
                let pbr: Material.PBR?
                let material: Triangle.Material
                if let k = part.material {
                    guard let materials, materials.indices.contains(k) else { throw StudioError("Missing glTF material.") }
                    material = try materials[k].baked()
                    pbr = materials[k].pbrMetallicRoughness
                } else {
                    pbr = nil
                    // Keep unpainted primitives identical to earlier bakes.
                    material = Triangle.Material(V3(0.67,0.75,0.79))
                }
                if let colours {
                    guard colourOffset <= colours.count, length <= colours.count - colourOffset,
                          part.attributes["COLOR_0"] == nil, pbr?.baseColorTexture == nil,
                          pbr?.metallicRoughnessTexture == nil else { throw PaletteGLTF.FaceColours.invalid }
                }
                let key = PaintKey(mesh:m, primitive:ordinal, reflected:reflected)
                let variation = try paint(part, pbr, vertices:vertices, ids:ids, key:key)
                try Self.append(vertices:vertices, ids:ids, matrix:matrix, reflected:reflected,
                                material:material, paint:variation, colours:colours, colourOffset:colourOffset, to:&result)
                colourOffset += length
            }
            if let colours, colourOffset != colours.count { throw PaletteGLTF.FaceColours.invalid }
        }
        for root in scenes[scene ?? 0].nodes { try visit(root, parent: matrix_identity_float4x4, parentReflected: false, depth: 0) }
        return result
    }

    private static func append(vertices: Elements, ids: Elements?, matrix: simd_float4x4, reflected: Bool,
                               material: Triangle.Material, paint: MeshPaint?, colours: [UInt8]?,
                               colourOffset: Int, to result: inout [Triangle]) throws {
        let length = ids?.count ?? vertices.count
        if result.isEmpty { result.reserveCapacity(length / 3) }
        // Borrow once per primitive instead of opening Data for each coordinate.
        try vertices.data.withUnsafeBytes { (points: UnsafeRawBufferPointer) in
            try (ids?.data ?? Data()).withUnsafeBytes { (indices: UnsafeRawBufferPointer) in
                func point(_ i: Int) throws -> V3 {
                    let j = try ids?.index(i, in:indices, vertexCount:vertices.count) ?? i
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
                    let finish: Triangle.Material
                    if let colours {
                        let i = colourOffset + k
                        let rgb = SIMD3(colours[i], colours[i+1], colours[i+2])
                        finish = Triangle.Material(V3(rgb)/255, roughness:material.roughness, metalness:material.metalness)
                    } else if let paint {
                        finish = .varying(paint, UInt32(k))
                    } else {
                        finish = material
                    }
                    result.append(reflected ? Triangle(a,c,b,material:finish) : Triangle(a,b,c,material:finish))
                }
            }
        }
    }
}
