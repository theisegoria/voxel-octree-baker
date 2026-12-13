import CoreGraphics
import Foundation

/// Turns rows of pixels into an image SwiftUI can show.
enum PixelImage {
    /// `rgba` holds four bytes per pixel, rows top to bottom. Alpha is ignored: the image is opaque.
    static func opaque(rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, rgba.count == width * height * 4, let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// `rgb` holds three bytes per pixel, rows top to bottom.
    static func opaque(rgb: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, rgb.count == width * height * 3 else { return nil }
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for pixel in 0..<(width * height) {
            rgba[pixel * 4] = rgb[pixel * 3]
            rgba[pixel * 4 + 1] = rgb[pixel * 3 + 1]
            rgba[pixel * 4 + 2] = rgb[pixel * 3 + 2]
        }
        return opaque(rgba: rgba, width: width, height: height)
    }
}
