import CoreGraphics
import Foundation

/// The built-in backgrounds: soft gradients in the manner of a desktop picture, light and dark.
nonisolated public enum MediaBackdropGradient: String, Codable, Sendable, CaseIterable {
    case sky
    case lilac
    case rose
    case peach
    case citrus
    case mint
    case ocean
    case dusk
    case graphite
    case paper

    public static let oceanStart: UInt32 = 0x5E9CF5
    public static let oceanEnd: UInt32 = 0x37CDBE

    /// How a built-in gradient is drawn: a soft linear blend corner to corner, and glows of light laid over
    /// it, as in a desktop picture.
    public struct Recipe {
        struct Glow {
            /// In the rect's unit square, y down.
            var center: CGPoint
            /// As a fraction of the rect's longer side.
            var radius: CGFloat
            var color: CGColor
        }

        public let startColor: CGColor
        public let endColor: CGColor
        var glows: [Glow] = []

        public func draw(in rect: CGRect, context: CGContext) {
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            func point(_ unit: CGPoint) -> CGPoint {
                CGPoint(x: rect.minX + unit.x * rect.width, y: rect.minY + unit.y * rect.height)
            }
            if let gradient = CGGradient(colorsSpace: space, colors: [startColor, endColor] as CFArray, locations: [0, 1]) {
                context.drawLinearGradient(
                    gradient, start: point(.zero), end: point(CGPoint(x: 1, y: 1)), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
            let longest = max(rect.width, rect.height)
            for glow in glows {
                guard let middle = glow.color.copy(alpha: glow.color.alpha * 0.45),
                      let edge = glow.color.copy(alpha: 0),
                      let gradient = CGGradient(
                          colorsSpace: space, colors: [glow.color, middle, edge] as CFArray, locations: [0, 0.45, 1]
                      ) else { continue }
                let center = point(glow.center)
                context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: glow.radius * longest, options: [])
            }
        }
    }

    public var recipe: Recipe {
        func hex(_ value: UInt32, _ alpha: Double = 1) -> CGColor {
            CGColor(srgbRed: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255, alpha: alpha)
        }
        switch self {
        case .sky:
            return Recipe(startColor: hex(0x9CC8FA), endColor: hex(0xD9C6FA), glows: [
                .init(center: CGPoint(x: 0.12, y: 0.08), radius: 0.62, color: hex(0xFFFFFF, 0.42)),
                .init(center: CGPoint(x: 0.92, y: 0.95), radius: 0.7, color: hex(0xB4A2F7, 0.5)),
            ])
        case .lilac:
            return Recipe(startColor: hex(0xA996DC), endColor: hex(0xF6C5E6), glows: [
                .init(center: CGPoint(x: 0.85, y: 0.12), radius: 0.6, color: hex(0xFFE0F0, 0.5)),
                .init(center: CGPoint(x: 0.1, y: 0.9), radius: 0.65, color: hex(0x8E7CD6, 0.45)),
            ])
        case .rose:
            return Recipe(startColor: hex(0xFFA6A9), endColor: hex(0xFDD6EC), glows: [
                .init(center: CGPoint(x: 0.1, y: 0.15), radius: 0.6, color: hex(0xFFD1B0, 0.5)),
                .init(center: CGPoint(x: 0.9, y: 0.85), radius: 0.6, color: hex(0xF79CC4, 0.45)),
            ])
        case .peach:
            return Recipe(startColor: hex(0xFFE3C2), endColor: hex(0xFFA488), glows: [
                .init(center: CGPoint(x: 0.88, y: 0.1), radius: 0.6, color: hex(0xFFF3DC, 0.55)),
                .init(center: CGPoint(x: 0.15, y: 0.92), radius: 0.62, color: hex(0xFF8A80, 0.4)),
            ])
        case .citrus:
            return Recipe(startColor: hex(0xF9DB72), endColor: hex(0xFCA982), glows: [
                .init(center: CGPoint(x: 0.1, y: 0.1), radius: 0.62, color: hex(0xFFF6C4, 0.55)),
                .init(center: CGPoint(x: 0.92, y: 0.9), radius: 0.62, color: hex(0xFF9473, 0.42)),
            ])
        case .mint:
            return Recipe(startColor: hex(0xCFF5DE), endColor: hex(0x5ACFC2), glows: [
                .init(center: CGPoint(x: 0.12, y: 0.1), radius: 0.62, color: hex(0xF4FFE6, 0.5)),
                .init(center: CGPoint(x: 0.9, y: 0.92), radius: 0.6, color: hex(0x39B8B5, 0.4)),
            ])
        case .ocean:
            // The app icon's ground too, so the two colors are kept in one place.
            return Recipe(startColor: hex(Self.oceanStart), endColor: hex(Self.oceanEnd), glows: [
                .init(center: CGPoint(x: 0.88, y: 0.1), radius: 0.62, color: hex(0x9FD8FF, 0.45)),
                .init(center: CGPoint(x: 0.12, y: 0.9), radius: 0.62, color: hex(0x3C63D9, 0.42)),
            ])
        case .dusk:
            return Recipe(startColor: hex(0x464FBF), endColor: hex(0xC07BE8), glows: [
                .init(center: CGPoint(x: 0.9, y: 0.88), radius: 0.62, color: hex(0xF29AC8, 0.42)),
                .init(center: CGPoint(x: 0.1, y: 0.1), radius: 0.6, color: hex(0x2E3591, 0.45)),
            ])
        case .graphite:
            return Recipe(startColor: hex(0x4A4E57), endColor: hex(0x1E2024), glows: [
                .init(center: CGPoint(x: 0.15, y: 0.1), radius: 0.7, color: hex(0x7A808C, 0.35)),
            ])
        case .paper:
            return Recipe(startColor: hex(0xFBFBFC), endColor: hex(0xE6E7EC), glows: [
                .init(center: CGPoint(x: 0.85, y: 0.1), radius: 0.6, color: hex(0xFFFFFF, 0.6)),
            ])
        }
    }

    /// The gradient as a picture `width` × `height` pixels in sRGB, for renderers outside the editor: Studio
    /// films its recordings over the same backgrounds.
    public func image(width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        // Recipes are drawn y down, as the canvas draws them.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        recipe.draw(in: CGRect(x: 0, y: 0, width: width, height: height), context: context)
        return context.makeImage()
    }
}
