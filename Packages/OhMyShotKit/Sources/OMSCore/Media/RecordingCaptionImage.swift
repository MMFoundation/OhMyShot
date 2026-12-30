import CoreGraphics
import CoreText
import Foundation

/// The floating preview and the encoded frame use the same layout, including Core Text font fallback.
public enum RecordingCaptionImage {
    public static func draw(
        _ text: String, in size: CGSize, style: RecordingCaptionSettings, scale: CGFloat = 1
    ) -> CGImage? {
        guard scale.isFinite, scale > 0, size.width.isFinite, size.height.isFinite,
              (1...16384).contains(size.width), (1...16384).contains(size.height),
              size.width * size.height <= 36_000_000 else { return nil }
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let radius = min(12 * scale, bounds.height / 4)
        let fill: CGColor = switch style.background {
        case .dark: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: style.opacity)
        case .light: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: style.opacity)
        case .blue: CGColor(srgbRed: 0.02, green: 0.15, blue: 0.32, alpha: style.opacity)
        }
        context.setFillColor(fill)
        context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
        let area = bounds.insetBy(dx: min(14 * scale, bounds.width * 0.08), dy: min(7 * scale, bounds.height * 0.11))
        let ink: CGColor = style.background == .light ? .black : .white
        let shadow: CGColor = style.background == .light ? .white : .black
        context.setShadow(offset: CGSize(width: 0, height: -scale), blur: 3 * scale, color: shadow.copy(alpha: 0.65))
        let maximum = min(style.pointSize * scale, area.height / 1.25)
        let minimum = min(12 * scale, maximum)
        var pointSize = maximum
        var lines = wrap(text, family: style.fontFamily, size: pointSize, width: area.width, color: ink)
        while CGFloat(lines.count) * pointSize * 1.25 > area.height, pointSize > minimum {
            pointSize = max(minimum, pointSize * 0.85)
            lines = wrap(text, family: style.fontFamily, size: pointSize, width: area.width, color: ink)
        }
        let pitch = max(1, pointSize * 1.25)
        let visible = lines.suffix(max(1, Int(area.height / pitch)))
        var y = area.midY + CGFloat(visible.count - 1) * pitch / 2
        for line in visible {
            var ascent: CGFloat = 0, descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let x = area.minX + CTLineGetPenOffsetForFlush(line, 0.5, area.width)
            context.textPosition = CGPoint(x: x, y: y - (ascent - descent) / 2)
            CTLineDraw(line, context)
            y -= pitch
        }
        return context.makeImage()
    }

    private static func wrap(_ text: String, family: String, size: CGFloat, width: CGFloat, color: CGColor) -> [CTLine] {
        let font: CTFont
        if family.isEmpty, let system = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) {
            font = system
        } else {
            let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
            font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        }
        let value = NSAttributedString(string: String(text.suffix(1024)), attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ])
        let typesetter = CTTypesetterCreateWithAttributedString(value)
        var offset = 0, lines: [CTLine] = []
        while offset < value.length {
            let count = CTTypesetterSuggestLineBreak(typesetter, offset, width)
            guard count > 0 else { break }
            lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: count)))
            offset += count
        }
        return lines
    }
}
