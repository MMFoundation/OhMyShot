import CoreGraphics
import CoreText
import Foundation

/// Downsampled luma for the watch preview and the native-resolution OCR frame.
public enum LiveFrameDiff {
    public static let sampleWidth = 192
    public static let sampleHeight = 108
    /// Mean absolute luma difference (0...255) above which a watched frame is considered visually changed.
    public static let changeThreshold: Double = 2.0

    /// Rows are in image order, from top to bottom.
    public static func fingerprint(of image: CGImage) -> [UInt8]? {
        let count = sampleWidth * sampleHeight
        var buffer = [UInt8](repeating: 0, count: count)
        let space = CGColorSpaceCreateDeviceGray()
        let created = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: sampleWidth,
                      height: sampleHeight,
                      bitsPerComponent: 8,
                      bytesPerRow: sampleWidth,
                      space: space,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: sampleWidth, height: sampleHeight))
            return true
        }
        return created ? buffer : nil
    }

    /// Mean absolute per-pixel difference in `[0, 255]` between two same-size fingerprints.
    public static func meanAbsoluteDifference(_ lhs: [UInt8], _ rhs: [UInt8]) -> Double {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return 255 }
        var sum = 0
        for index in lhs.indices {
            sum += abs(Int(lhs[index]) - Int(rhs[index]))
        }
        return Double(sum) / Double(lhs.count)
    }

    /// Whether two fingerprints differ enough to warrant re-running OCR and translation.
    public static func hasChanged(_ lhs: [UInt8], _ rhs: [UInt8], threshold: Double = changeThreshold) -> Bool {
        guard lhs != rhs else { return false }
        guard lhs.count == sampleWidth * sampleHeight, rhs.count == lhs.count else { return true }
        if meanAbsoluteDifference(lhs, rhs) >= threshold { return true }
        for y in stride(from: 0, to: sampleHeight, by: 4) {
            for x in stride(from: 0, to: sampleWidth, by: 8) {
                var delta = 0
                for row in y..<(y + 4) {
                    let start = row * sampleWidth + x
                    for i in start..<(start + 8) { delta += abs(Int(lhs[i]) - Int(rhs[i])) }
                }
                if Double(delta) >= threshold * 3 * 32 { return true }
            }
        }
        return false
    }
}

/// Bounded LRU translation cache for Live Translate so static or previously scrolled text translates instantaneously.
public struct LiveTranslationCache: Sendable {
    public struct Key: Hashable, Sendable {
        public let text: String
        public let target: String
        public let model: String

        public init(text: String, target: String, model: String) {
            self.text = text
            self.target = target
            self.model = model
        }
    }

    private let capacity: Int
    private var entries: [Key: String] = [:]
    private var order: [Key] = []

    public init(capacity: Int = 500) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { entries.count }

    public struct Batch {
        public fileprivate(set) var translations: [Int: String] = [:]
        public fileprivate(set) var requests: [TranslationUnit] = []
        fileprivate var occurrences: [[Int]] = []

        public mutating func apply(_ results: [Int: String], cache: inout LiveTranslationCache, target: String, model: String) {
            for (index, text) in results where occurrences.indices.contains(index) {
                cache.store(text, for: requests[index].text, target: target, model: model)
                for location in occurrences[index] { translations[location] = text }
            }
        }
    }

    public mutating func batch(for units: [TranslationUnit], target: String, model: String) -> Batch {
        var batch = Batch()
        var requested: [String: Int] = [:]
        for (index, unit) in units.enumerated() where unit.skip == nil {
            if let hit = lookup(text: unit.text, target: target, model: model) {
                batch.translations[index] = hit
            } else if let request = requested[unit.text] {
                batch.occurrences[request].append(index)
            } else {
                requested[unit.text] = batch.requests.count
                batch.requests.append(unit)
                batch.occurrences.append([index])
            }
        }
        return batch
    }

    public mutating func lookup(text: String, target: String, model: String) -> String? {
        let key = Key(text: text, target: target, model: model)
        guard let value = entries[key] else { return nil }
        touch(key)
        return value
    }

    public mutating func store(_ translation: String, for text: String, target: String, model: String) {
        let key = Key(text: text, target: target, model: model)
        entries[key] = translation
        touch(key)
        while order.count > capacity {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
    }

    public mutating func clear() {
        entries.removeAll(keepingCapacity: false)
        order.removeAll(keepingCapacity: false)
    }

    private mutating func touch(_ key: Key) {
        if let existing = order.firstIndex(of: key) {
            order.remove(at: existing)
        }
        order.append(key)
    }
}

/// Renders Live Translate overlays onto a transparent bitmap so the live desktop remains visible underneath.
/// Supports replacing original text (including vertical manga speech bubbles) or placing floating callouts beside
/// each original text block without covering the original text.
public enum LiveTranslationOverlayRenderer {
    public enum Placement: Sendable, Equatable {
        case replace
        case beside
    }

    /// Renders only the translated overlays onto a transparent image matching `source`'s pixel dimensions.
    @concurrent
    public static func render(
        _ source: CGImage,
        lines: [OCRLine],
        units: [TranslationUnit],
        translations: [Int: String],
        language: Locale.Language,
        placement: Placement,
        scale: CGFloat = 1
    ) async -> CGImage? {
        let width = source.width
        let height = source.height
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))

        let activeUnits = units.indices.filter { index in
            guard let translated = translations[index], !units[index].lines.isEmpty else { return false }
            return translated.trimmingCharacters(in: .whitespacesAndNewlines) != units[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !activeUnits.isEmpty else { return context.makeImage() }

        switch placement {
        case .replace:
            Pixels.reading(source) { pixels in
                drawReplace(
                    in: context, pixels: pixels, width: width, height: height,
                    lines: lines, units: units, activeUnits: activeUnits,
                    translations: translations, language: language, scale: scale
                )
            }
        case .beside:
            drawBeside(
                in: context, width: width, height: height,
                lines: lines, units: units, activeUnits: activeUnits,
                translations: translations, language: language, scale: scale
            )
        }
        return context.makeImage()
    }

    // MARK: Replace Mode

    private static func drawReplace(
        in context: CGContext,
        pixels: Pixels,
        width: Int,
        height: Int,
        lines: [OCRLine],
        units: [TranslationUnit],
        activeUnits: [Int],
        translations: [Int: String],
        language: Locale.Language,
        scale: CGFloat
    ) {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let sizes = TranslationOverlay.harmonized(lines.map { TranslationOverlay.typeSize(of: $0, scale: scale) }, boxes: lines.map(\.box))
        let lefts = TranslationOverlay.columnLefts(
            lines.map(\.box), sizes: sizes,
            edges: lines.map { TranslationOverlay.inkLeft(of: $0.box, in: pixels) ?? $0.box.minX }
        )
        let aligns = TranslationOverlay.alignments(lines.map(\.box), sizes: sizes)
        let rightToLeft = language.characterDirection == .rightToLeft
        let widens = !TranslationOverlay.isCJK(language)
        let floor = TranslationOverlay.readableFloor(for: language, scale: scale, sizes: sizes)
        let erasedLines = Set(activeUnits.flatMap { units[$0].lines })
        let keptBoxes = lines.indices.filter { !erasedLines.contains($0) }.map { lines[$0].box }
        let words = lines.indices.filter { lines[$0].math == nil }
        let bodySize = median((words.count < 3 ? Array(lines.indices) : words).map { sizes[$0] }) ?? (14 * scale)

        func flipped(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height)
        }

        for index in activeUnits {
            let unit = units[index]
            guard var text = translations[index] else { continue }
            if unit.hasMath { text = MathText.readable(in: text) }
            if unit.bulleted { text = Bullets.drawnMark + text }

            if unit.isVertical {
                drawVerticalReplacement(
                    unit: unit, text: text, in: context, pixels: pixels,
                    bounds: bounds, language: language, scale: scale, flipped: flipped
                )
            } else {
                drawHorizontalReplacement(
                    unit: unit, text: text, lines: lines, pixels: pixels,
                    sizes: sizes, lefts: lefts, aligns: aligns, keptBoxes: keptBoxes,
                    bodySize: bodySize, floor: floor, rightToLeft: rightToLeft, widens: widens,
                    bounds: bounds, height: height, language: language, in: context, flipped: flipped
                )
            }
        }
    }

    private static func drawHorizontalReplacement(
        unit: TranslationUnit,
        text: String,
        lines: [OCRLine],
        pixels: Pixels,
        sizes: [CGFloat],
        lefts: [CGFloat],
        aligns: [TranslationOverlay.Alignment],
        keptBoxes: [CGRect],
        bodySize: CGFloat,
        floor: CGFloat?,
        rightToLeft: Bool,
        widens: Bool,
        bounds: CGRect,
        height: Int,
        language: Locale.Language,
        in context: CGContext,
        flipped: (CGRect) -> CGRect
    ) {
        let colors = unit.lines.map { LineColors(pixels: pixels, box: lines[$0].box) }
        let members = unit.lines.map { lines[$0] }
        let memberSet = Set(unit.lines)
        let others = lines.indices.filter { !memberSet.contains($0) }.map { lines[$0].box }
        let alignment: TranslationOverlay.Alignment = rightToLeft ? .right
            : unit.lines.allSatisfy({ aligns[$0] == .center }) ? .center : aligns[unit.lines[0]]
        var room = unit.box.width
        if alignment == .left, unit.lines.count == 1 || widens {
            room = TranslationOverlay.clear(
                TranslationOverlay.room(for: unit.box, beside: others, imageWidth: bounds.width),
                beside: unit.box, of: colors[0].paper, in: pixels
            )
        }
        let lastLine = lines[unit.lines[unit.lines.count - 1]].box.height
        let below = widens ? TranslationOverlay.blankBelow(unit.box, lineHeight: lastLine, width: room, beside: others, of: colors[colors.count - 1].paper, in: pixels) : 0
        let size = median(unit.lines.map { sizes[$0] }) ?? unit.box.height
        let isHeading = unit.lines.count <= 2 && size >= bodySize * 1.3
        let minScale = floor.map { max(TranslationOverlay.minimumScale, min(1, $0 / max(size, 1))) } ?? TranslationOverlay.minimumScale

        // Paint rounded patches over each erased source line.
        for (lineIndex, lineColors) in zip(unit.lines, colors) {
            let patch = TranslationOverlay.erasure(of: lines[lineIndex].box, keeping: keptBoxes).intersection(bounds)
            guard !patch.isEmpty else { continue }
            let radius = min(4, patch.height * 0.25)
            context.setFillColor(lineColors.background)
            let path = CGPath(roundedRect: flipped(patch), cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.addPath(path)
            context.fillPath()
        }

        var box = unit.box
        let inked = colors.compactMap(\.inkRows)
        if let top = inked.map(\.lowerBound).min(), let bottom = inked.map(\.upperBound).max(), bottom > top {
            box = CGRect(x: box.minX, y: top, width: box.width, height: bottom - top)
        }
        if alignment == .left {
            let left = lefts[unit.lines[0]]
            box = CGRect(x: left, y: box.minY, width: box.maxX - left, height: box.height)
        }
        let layout = TranslationOverlay.layout(
            text, box: box, room: room, members: members, size: size, bold: isHeading,
            language: language, color: colors[0].ink, minimumScale: minScale, widens: widens, below: below
        )
        // If translated text ran slightly wider or below the original lines, cover its backing cleanly too.
        if room > unit.box.width || below > 0 {
            let expanded = CGRect(x: box.minX - 2, y: box.minY - 2, width: max(box.width, min(room, bounds.width - box.minX)) + 4, height: box.height + below + 4).intersection(bounds)
            if expanded.width > unit.box.width + 6 || expanded.height > unit.box.height + 6 {
                let textSpan = measuredBounds(of: layout.lines, origins: layout.origins, box: box, alignment: alignment).insetBy(dx: -3, dy: -2).intersection(bounds)
                if !textSpan.isEmpty {
                    let radius = min(4, textSpan.height * 0.25)
                    context.setFillColor(colors[0].background)
                    context.addPath(CGPath(roundedRect: flipped(textSpan), cornerWidth: radius, cornerHeight: radius, transform: nil))
                    context.fillPath()
                }
            }
        }
        drawLines(layout.lines, origins: layout.origins, box: box, alignment: alignment, height: height, in: context)
    }

    private static func drawVerticalReplacement(
        unit: TranslationUnit,
        text: String,
        in context: CGContext,
        pixels: Pixels,
        bounds: CGRect,
        language: Locale.Language,
        scale: CGFloat,
        flipped: (CGRect) -> CGRect
    ) {
        let colors = LineColors(pixels: pixels, box: unit.box)
        let pad = 4 * max(scale, 1)
        // Ensure a single thin vertical column expands enough for readable horizontal translation inside the bubble.
        let minWidth = max(unit.box.width, 76 * max(scale, 1))
        let targetWidth = min(bounds.width - pad * 2, max(unit.box.width + pad * 2, minWidth))
        var patch = CGRect(
            x: unit.box.midX - targetWidth / 2,
            y: unit.box.minY - pad,
            width: targetWidth,
            height: unit.box.height + pad * 2
        )
        patch = clamped(patch, inside: bounds, margin: 2)
        let radius = min(12 * max(scale, 1), min(patch.width, patch.height) * 0.22)
        let cgPatch = flipped(patch)

        context.saveGState()
        let path = CGPath(roundedRect: cgPatch, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.setFillColor(colors.background)
        context.addPath(path)
        context.fillPath()
        // Soft edge when widened beyond the vertical column so the bubble patch blends neatly.
        if targetWidth > unit.box.width + pad * 2.5 {
            let lightPaper = colors.paper.0 + colors.paper.1 + colors.paper.2 > 3 * 128
            context.setStrokeColor(CGColor(gray: lightPaper ? 0 : 1, alpha: 0.14))
            context.setLineWidth(max(1, scale * 0.5))
            context.addPath(path)
            context.strokePath()
        }
        context.restoreGState()

        let inner = patch.insetBy(dx: 5 * max(scale, 1), dy: 4 * max(scale, 1))
        guard inner.width > 4, inner.height > 4 else { return }
        let fitted = fitCenteredBlock(text, in: inner, language: language, color: colors.ink, scale: scale)
        drawLines(fitted.lines, origins: fitted.origins, box: inner, alignment: .center, height: Int(bounds.height), in: context)
    }

    // MARK: Beside Mode

    /// Computes a non-overlapping adjacent callout rectangle for `source` avoiding `obstacles` (source text and prior callouts).
    public static func placeCallout(
        size: CGSize,
        beside source: CGRect,
        avoiding obstacles: [CGRect],
        in bounds: CGRect,
        gap: CGFloat = 8
    ) -> CGRect {
        let candidates: [CGRect] = [
            // Right of source
            CGRect(x: source.maxX + gap, y: source.midY - size.height / 2, width: size.width, height: size.height),
            // Left of source (ideal for right-margin manga speech bubbles)
            CGRect(x: source.minX - gap - size.width, y: source.midY - size.height / 2, width: size.width, height: size.height),
            // Below source
            CGRect(x: source.midX - size.width / 2, y: source.maxY + gap, width: size.width, height: size.height),
            // Above source
            CGRect(x: source.midX - size.width / 2, y: source.minY - gap - size.height, width: size.width, height: size.height),
        ].map { clamped($0, inside: bounds, margin: 4) }

        var best = candidates[0]
        var bestPenalty = CGFloat.greatestFiniteMagnitude
        for candidate in candidates {
            let penalty = overlapArea(of: candidate, with: obstacles)
            if penalty <= 0.5 {
                return candidate
            }
            if penalty < bestPenalty {
                bestPenalty = penalty
                best = candidate
            }
        }
        return best
    }

    private static func drawBeside(
        in context: CGContext,
        width: Int,
        height: Int,
        lines: [OCRLine],
        units: [TranslationUnit],
        activeUnits: [Int],
        translations: [Int: String],
        language: Locale.Language,
        scale: CGFloat
    ) {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let s = max(scale, 1)
        let padX = 10 * s
        let padY = 7 * s
        let gap = 8 * s
        let fontSize = (TranslationOverlay.isCJK(language) ? 13.5 : 13.0) * s
        let font = TranslationOverlay.font(size: fontSize, bold: false, language: language)
        let ink = CGColor(gray: 0.98, alpha: 1)
        let fill = CGColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 0.88)
        let stroke = CGColor(gray: 1, alpha: 0.18)

        var obstacles = units.map(\.box)

        for index in activeUnits {
            let unit = units[index]
            guard var text = translations[index] else { continue }
            if unit.hasMath { text = MathText.readable(in: text) }
            if unit.bulleted { text = Bullets.drawnMark + text }

            let maxTextWidth = min(max(unit.box.width * 1.35, 220 * s), max(160 * s, bounds.width * 0.42))
            let (ctLines, textSize, pitch) = typesetBlock(text, font: font, maxWidth: maxTextWidth, color: ink)
            guard !ctLines.isEmpty else { continue }
            let cardSize = CGSize(
                width: min(bounds.width - 8 * s, ceil(textSize.width) + padX * 2),
                height: min(bounds.height - 8 * s, ceil(textSize.height) + padY * 2)
            )
            let rect = placeCallout(size: cardSize, beside: unit.box, avoiding: obstacles, in: bounds, gap: gap)
            obstacles.append(rect)

            let cgRect = CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height)
            let radius = min(9 * s, min(rect.width, rect.height) * 0.35)
            let path = CGPath(roundedRect: cgRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -2 * s), blur: 6 * s, color: CGColor(gray: 0, alpha: 0.28))
            context.setFillColor(fill)
            context.addPath(path)
            context.fillPath()
            context.restoreGState()

            context.saveGState()
            context.setStrokeColor(stroke)
            context.setLineWidth(max(1, 0.5 * s))
            context.addPath(path)
            context.strokePath()
            context.restoreGState()

            let inner = rect.insetBy(dx: padX, dy: padY)
            let origins = baselineOrigins(for: ctLines, in: inner, pitch: pitch)
            let alignment: TranslationOverlay.Alignment = language.characterDirection == .rightToLeft ? .right : .left
            drawLines(ctLines, origins: origins, box: inner, alignment: alignment, height: height, in: context)
        }
    }

    // MARK: CoreText & Geometry Helpers

    private static func fitCenteredBlock(
        _ text: String, in rect: CGRect, language: Locale.Language, color: CGColor, scale: CGFloat
    ) -> (lines: [CTLine], origins: [CGPoint]) {
        let s = max(scale, 1)
        let maxSize = min(max(rect.width * 0.22, 13 * s), 20 * s)
        let minSize = (TranslationOverlay.isCJK(language) ? 10.5 : 10.0) * s
        var chosenSize = maxSize
        var chosenLines: [CTLine] = []
        var chosenPitch: CGFloat = maxSize * 1.25

        while chosenSize >= minSize {
            let font = TranslationOverlay.font(size: chosenSize, bold: false, language: language)
            let (lines, measured, pitch) = typesetBlock(text, font: font, maxWidth: rect.width, color: color)
            chosenLines = lines
            chosenPitch = pitch
            if measured.height <= rect.height + 1 {
                break
            }
            chosenSize -= 1 * s
        }

        let maxVisible = max(1, Int(floor(rect.height / max(chosenPitch, 1))))
        if chosenLines.count > maxVisible {
            let font = TranslationOverlay.font(size: max(chosenSize, minSize), bold: false, language: language)
            let range = CTLineGetStringRange(chosenLines[maxVisible - 1])
            let rest = (text as NSString).substring(from: range.location)
            let full = CTLineCreateWithAttributedString(attributed(rest, font: font, color: color))
            let ellipsis = CTLineCreateWithAttributedString(attributed("…", font: font, color: color))
            chosenLines = Array(chosenLines.prefix(maxVisible - 1))
                + [CTLineCreateTruncatedLine(full, Double(rect.width), .end, ellipsis) ?? full]
        }
        let origins = baselineOrigins(for: chosenLines, in: rect, pitch: chosenPitch)
        return (chosenLines, origins)
    }

    private static func typesetBlock(
        _ text: String, font: CTFont, maxWidth: CGFloat, color: CGColor
    ) -> (lines: [CTLine], size: CGSize, pitch: CGFloat) {
        let attr = attributed(text, font: font, color: color)
        let framesetter = CTFramesetterCreateWithAttributedString(attr)
        let width = max(maxWidth, CTFontGetSize(font))
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 100_000), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        let lines = (CTFrameGetLines(frame) as? [CTLine]) ?? []
        let lineHeight = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        let pitch = max(lineHeight * 1.18, CTFontGetSize(font) * 1.2)
        var maxLineWidth: CGFloat = 0
        for line in lines {
            let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            if w > maxLineWidth { maxLineWidth = w }
        }
        let totalHeight = CGFloat(lines.count) * pitch
        return (lines, CGSize(width: min(maxLineWidth, width), height: totalHeight), pitch)
    }

    private static func baselineOrigins(for lines: [CTLine], in box: CGRect, pitch: CGFloat) -> [CGPoint] {
        let totalHeight = CGFloat(lines.count) * pitch
        let top = box.midY - totalHeight / 2
        return lines.indices.map { index in
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            CTLineGetTypographicBounds(lines[index], &ascent, &descent, &leading)
            let slotMiddle = top + pitch * (CGFloat(index) + 0.5)
            return CGPoint(x: box.minX, y: slotMiddle + (ascent - descent) / 2)
        }
    }

    private static func drawLines(
        _ lines: [CTLine],
        origins: [CGPoint],
        box: CGRect,
        alignment: TranslationOverlay.Alignment,
        height: Int,
        in context: CGContext
    ) {
        context.saveGState()
        context.textMatrix = .identity
        for (line, origin) in zip(lines, origins) {
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let x: CGFloat = if ink.isNull || ink.isEmpty {
                origin.x
            } else {
                switch alignment {
                case .left: box.minX - ink.minX
                case .center: box.midX - ink.midX
                case .right: box.maxX - ink.maxX
                }
            }
            context.textPosition = CGPoint(x: x, y: CGFloat(height) - origin.y)
            CTLineDraw(line, context)
        }
        context.restoreGState()
    }

    private static func measuredBounds(
        of lines: [CTLine], origins: [CGPoint], box: CGRect, alignment: TranslationOverlay.Alignment
    ) -> CGRect {
        var result = CGRect.null
        for (line, origin) in zip(lines, origins) {
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
            let x: CGFloat = switch alignment {
            case .left: box.minX
            case .center: box.midX - width / 2
            case .right: box.maxX - width
            }
            let lineRect = CGRect(x: x, y: origin.y - ascent, width: width, height: ascent + descent)
            result = result.union(lineRect)
        }
        return result.isNull ? .zero : result
    }

    private static func attributed(_ text: String, font: CTFont, color: CGColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ])
    }

    private static func clamped(_ rect: CGRect, inside bounds: CGRect, margin: CGFloat) -> CGRect {
        let minX = bounds.minX + margin
        let maxX = max(minX, bounds.maxX - margin - rect.width)
        let minY = bounds.minY + margin
        let maxY = max(minY, bounds.maxY - margin - rect.height)
        return CGRect(
            x: min(max(rect.minX, minX), maxX),
            y: min(max(rect.minY, minY), maxY),
            width: min(rect.width, max(0, bounds.width - margin * 2)),
            height: min(rect.height, max(0, bounds.height - margin * 2))
        )
    }

    private static func overlapArea(of rect: CGRect, with obstacles: [CGRect]) -> CGFloat {
        obstacles.reduce(0) { total, obstacle in
            let intersection = rect.intersection(obstacle)
            guard !intersection.isNull, !intersection.isEmpty else { return total }
            return total + intersection.width * intersection.height
        }
    }

    private static func median(_ values: [CGFloat]) -> CGFloat? {
        guard !values.isEmpty else { return nil }
        return values.sorted()[values.count / 2]
    }
}
