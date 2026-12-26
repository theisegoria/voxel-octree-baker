import CoreGraphics
import Foundation
import ImageIO
import simd

/// Base-level texture lookup for static mesh baking. glTF UV (0,0) is the
/// upper-left corner. Colour textures are decoded before linear filtering,
/// while metallic-roughness textures carry linear channel values.
struct MeshTexture: Sendable {
    enum Wrap: Int, Sendable {
        case clamp = 33071, mirror = 33648, tile = 10497

        func coordinate(_ value: Double) -> Double {
            switch self {
            case .clamp: return min(1, max(0, value))
            case .tile: return value - floor(value)
            case .mirror:
                let phase = abs(value.truncatingRemainder(dividingBy: 2))
                return min(phase, 2 - phase)
            }
        }

        func pixel(_ index: Int, _ length: Int) -> Int {
            // Coordinates have already been folded, so at most one
            // neighbouring texel can lie outside either end.
            if index < 0 { return self == .tile ? length - 1 : 0 }
            if index >= length { return self == .tile ? 0 : length - 1 }
            return index
        }
    }

    struct Raster: Sendable {
        let width, height: Int
        let rgba: [UInt8]

        init(data: Data, mime: String, remaining: inout Int) throws {
            let malformed = StudioError("Use an embedded PNG or JPEG image with a matching media type.")
            let options = [kCGImageSourceShouldCache:false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, options),
                  let type = CGImageSourceGetType(source) as String?,
                  (mime == "image/png" && type == "public.png" || mime == "image/jpeg" && type == "public.jpeg"),
                  CGImageSourceGetCount(source) == 1,
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString:Any],
                  let w = info[kCGImagePropertyPixelWidth] as? Int,
                  let h = info[kCGImagePropertyPixelHeight] as? Int else { throw malformed }
            guard (1...8192).contains(w), (1...8192).contains(h), w*h <= min(remaining, 16_777_216) else {
                throw StudioError("Reduce texture sizes to 8192 per side, 16 megapixels each and 32 megapixels total.")
            }
            try Task.checkCancellation()
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
                  image.width == w, image.height == h,
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw malformed }
            var pixels = [UInt8](repeating:0, count:w*h*4)
            try pixels.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                // Even alpha-zero texels carry colour and G/B finish data.
                // A premultiplied draw would irreversibly discard those values.
                if image.alphaInfo == .last || image.alphaInfo == .first {
                    let step = image.bitsPerComponent / 8
                    let gray = image.colorSpace?.model == .monochrome
                    let channels = gray ? 2 : 4
                    let order = image.bitmapInfo.intersection(.byteOrderMask)
                    guard (gray || image.colorSpace?.model == .rgb),
                          [8,16].contains(image.bitsPerComponent),
                          image.bitsPerPixel == channels * 8 * step,
                          !image.bitmapInfo.contains(.floatComponents),
                          image.bytesPerRow >= w * channels * step,
                          let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
                          image.bytesPerRow <= CFDataGetLength(data) / h else { throw malformed }
                    let little = order == .byteOrder16Little
                    let reverse = step == 1 && (gray ? little : order == .byteOrder32Little)
                    let first = image.alphaInfo == .first ? 1 : 0
                    for y in 0..<h {
                        if y & 31 == 0 { try Task.checkCancellation() }
                        let row = bytes.advanced(by:y*image.bytesPerRow)
                        let outStart = y*w*4
                        if !gray && first == 0 && step == 1 && !reverse {
                            out.baseAddress!.advanced(by:outStart).copyMemory(from:row,byteCount:w*4)
                            continue
                        }
                        for x in 0..<w {
                            func channel(_ lane: Int) -> UInt8 {
                                let index = first + (gray ? 0 : lane)
                                let offset = (x * channels + (reverse ? channels-1-index : index)) * step
                                if step == 1 { return row[offset] }
                                let high = Int(row[offset + (little ? 1 : 0)])
                                let low = Int(row[offset + (little ? 0 : 1)])
                                return UInt8((high * 256 + low + 128) / 257)
                            }
                            let target = outStart + x*4
                            out[target] = channel(0)
                            out[target+1] = channel(1)
                            out[target+2] = channel(2)
                            out[target+3] = 255
                        }
                    }
                    return
                }
                guard [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else {
                    throw StudioError("Export the glTF texture with straight alpha or without transparency.")
                }
                let space = CGColorSpaceCreateDeviceRGB()
                let bitmap = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                guard let context = CGContext(data:out.baseAddress, width:w, height:h, bitsPerComponent:8,
                                              bytesPerRow:w*4, space:space, bitmapInfo:bitmap) else { throw malformed }
                // glTF defines the transfer curve by texture role. Ignore
                // embedded colour profiles on RGB images, especially data maps.
                let rgb = image.colorSpace?.model == .rgb ? image.copy(colorSpace:space) : nil
                context.setBlendMode(.copy)
                context.draw(rgb ?? image, in:CGRect(x:0,y:0,width:w,height:h))
            }
            remaining -= w*h
            width = w
            height = h
            rgba = pixels
        }
    }

    let image: Raster
    let s, t: Wrap
    let nearest: Bool

    private static let linear: [Float] = (0...255).map { byte in
        let x = Float(byte) / 255
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    func value(_ uv: SIMD2<Double>, sRGB: Bool) -> V3 {
        let x = s.coordinate(uv.x) * Double(image.width)
        let y = t.coordinate(uv.y) * Double(image.height)
        func pixel(_ i: Int, _ j: Int) -> V3 {
            let p = 4 * (t.pixel(j, image.height) * image.width + s.pixel(i, image.width))
            func channel(_ k: Int) -> Float {
                let byte = image.rgba[p+k]
                return sRGB ? Self.linear[Int(byte)] : Float(byte)/255
            }
            return V3(channel(0),channel(1),channel(2))
        }
        if nearest { return pixel(Int(x), Int(y)) }
        let i = floor(x-0.5), j = floor(y-0.5)
        let u = Float(x-0.5-i), v = Float(y-0.5-j)
        let a = pixel(Int(i),Int(j)), b = pixel(Int(i)+1,Int(j))
        let c = pixel(Int(i),Int(j)+1), d = pixel(Int(i)+1,Int(j)+1)
        let top = a + (b-a)*u, bottom = c + (d-c)*u
        return top + (bottom-top)*v
    }
}

extension GLTF {
    struct TextureRef: Decodable { let index: Int; let texCoord: Int? }
    struct Texture: Decodable { let source: Int?; let sampler: Int? }
    struct Image: Decodable { let bufferView: Int?; let uri, mimeType: String? }
    struct Sampler: Decodable { let wrapS, wrapT, magFilter, minFilter: Int? }

    struct ImageCache {
        var remaining = 33_554_432
        var decoded: [Int:MeshTexture.Raster] = [:]
    }

    func texture(_ ref: TextureRef, buffers bytes: [Data], cache: inout ImageCache) throws -> MeshTexture {
        let invalid = StudioError("Check the glTF texture, sampler and embedded image references.")
        guard let textures, textures.indices.contains(ref.index),
              let index = textures[ref.index].source, let images, images.indices.contains(index) else { throw invalid }
        let sampler = try textures[ref.index].sampler.map { i in
            guard let samplers, samplers.indices.contains(i) else { throw invalid }
            return samplers[i]
        }
        guard let s = MeshTexture.Wrap(rawValue:sampler?.wrapS ?? 10497),
              let t = MeshTexture.Wrap(rawValue:sampler?.wrapT ?? 10497),
              [9728,9729].contains(sampler?.magFilter ?? 9729),
              [9728,9729,9984,9985,9986,9987].contains(sampler?.minFilter ?? 9729) else { throw invalid }
        let nearest = sampler?.magFilter.map { $0 == 9728 } ?? [9728,9984,9986].contains(sampler?.minFilter ?? 9729)
        if let image = cache.decoded[index] { return MeshTexture(image:image, s:s, t:t, nearest:nearest) }
        let source = images[index]
        let data: Data, mime: String
        if let uri = source.uri {
            guard source.bufferView == nil, let comma = uri.firstIndex(of:","),
                  uri[..<comma] == "data:image/png;base64" || uri[..<comma] == "data:image/jpeg;base64",
                  let raw = Data(base64Encoded:String(uri[uri.index(after:comma)...])) else {
                throw StudioError("Embed glTF textures as PNG or JPEG data URIs or buffer views.")
            }
            mime = uri.hasPrefix("data:image/png;") ? "image/png" : "image/jpeg"
            guard source.mimeType == nil || source.mimeType == mime else { throw invalid }
            data = raw
        } else {
            guard let view = source.bufferView, bufferViews.indices.contains(view),
                  let type = source.mimeType, type == "image/png" || type == "image/jpeg" else { throw invalid }
            let v = bufferViews[view], start = v.byteOffset ?? 0
            guard bytes.indices.contains(v.buffer), v.byteStride == nil, start >= 0, start <= bytes[v.buffer].count,
                  v.byteLength > 0, v.byteLength <= bytes[v.buffer].count - start else { throw invalid }
            // GLB buffers can be slices with a nonzero start index.
            data = bytes[v.buffer].dropFirst(start).prefix(v.byteLength)
            mime = type
        }
        let raster = try MeshTexture.Raster(data:data, mime:mime, remaining:&cache.remaining)
        cache.decoded[index] = raster
        return MeshTexture(image:raster, s:s, t:t, nearest:nearest)
    }
}
