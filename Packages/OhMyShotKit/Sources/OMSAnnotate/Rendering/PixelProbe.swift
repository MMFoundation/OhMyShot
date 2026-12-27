import CoreGraphics
import Foundation

/// Single pixels read from a picture: the eyedropper's color, and whether a capture's corners are see-through.
nonisolated enum PixelProbe {
    /// The color of the pixel at `point` (pixels from the picture's top-left corner), converted to sRGB and
    /// un-premultiplied; nil off the picture or on a completely transparent pixel.
    static func color(at point: CGPoint, in image: CGImage) -> RGBA? {
        guard point.x >= 0, point.y >= 0, point.x < CGFloat(image.width), point.y < CGFloat(image.height) else { return nil }
        let origin = CGPoint(x: point.x.rounded(.down), y: point.y.rounded(.down))
        var pixel = [UInt8](repeating: 0, count: 4)
        guard read(origin, in: image, into: &pixel, order: .byteOrder32Big), pixel[3] > 0 else { return nil }
        let a = Double(pixel[3])
        return RGBA(
            red: min(1, Double(pixel[0]) / a),
            green: min(1, Double(pixel[1]) / a),
            blue: min(1, Double(pixel[2]) / a),
            alpha: 1
        )
    }

    /// Whether the picture's four corners are opaque: false for a window captured with its shadow.
    static func hasOpaqueCorners(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return true
        default: break
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: image.width - 1, y: 0), CGPoint(x: 0, y: image.height - 1), CGPoint(x: image.width - 1, y: image.height - 1)]
        return corners.allSatisfy { read($0, in: image, into: &pixel, order: []) && pixel[3] == 255 }
    }

    private static func read(_ origin: CGPoint, in image: CGImage, into pixel: inout [UInt8], order: CGBitmapInfo) -> Bool {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard let crop = image.cropping(to: CGRect(origin: origin, size: unit.size)) else { return false }
        return pixel.withUnsafeMutableBytes { raw in
            guard let context = CGContext(
                data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | order.rawValue
            ) else { return false }
            context.clear(unit)
            context.draw(crop, in: unit)
            return true
        }
    }
}
