import CoreGraphics
import Foundation
import Testing
@testable import OMSOCR

struct LiveTranslationTests {
    private func solidImage(width: Int, height: Int, gray: CGFloat, rect: CGRect? = nil, rectGray: CGFloat = 0) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let rect {
            context.setFillColor(CGColor(gray: rectGray, alpha: 1))
            context.fill(rect)
        }
        return context.makeImage()!
    }

    private func alpha(atX x: Int, y: Int, in image: CGImage) -> UInt8 {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixel: [UInt8] = [0, 0, 0, 0]
        pixel.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        }
        return pixel[3]
    }

    private func inkBounds(_ image: CGImage, light: Bool) throws -> CGRect {
        try #require(Pixels.reading(image) { pixels in
            var bounds = CGRect.null
            for y in 0..<pixels.height {
                for x in 0..<pixels.width {
                    let red = pixels.rgb(x, y).0
                    let alpha = pixels.base[y * pixels.bytesPerRow + x * 4 + 3]
                    if light ? red > 150 : red < 70 && alpha > 200 {
                        bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
            }
            return bounds
        })
    }

    @Test func verticalSpeechBubbleColumnsGroupRightToLeftWhenEnabled() {
        let lines = [
            // Right bubble, two vertical columns: right column first, left column second.
            OCRLine(text: "今日は", box: CGRect(x: 420, y: 80, width: 28, height: 120), confidence: 1.0, direction: .topToBottom),
            OCRLine(text: "いい天気", box: CGRect(x: 382, y: 86, width: 28, height: 130), confidence: 1.0, direction: .topToBottom),
            // Separate bubble far to the left.
            OCRLine(text: "本当だ", box: CGRect(x: 80, y: 90, width: 28, height: 110), confidence: 1.0, direction: .topToBottom),
        ]

        // Default behavior keeps vertical lines skipped as .vertical.
        let defaultUnits = TranslationUnits.group(lines)
        #expect(defaultUnits.allSatisfy { $0.skip == .vertical })

        // With includeVertical, the two close columns merge right-to-left into one bubble unit.
        let liveUnits = TranslationUnits.group(lines, includeVertical: true)
        #expect(liveUnits.count == 2)
        let texts = Set(liveUnits.map(\.text))
        #expect(texts.contains("今日はいい天気"))
        #expect(texts.contains("本当だ"))
        #expect(liveUnits.allSatisfy { $0.isVertical && $0.skip == nil })
    }

    @Test func staggeredColumnsHaveTheSameReadingOrderForEveryInputOrder() {
        let fragments = ["甲", "乙", "丙"].enumerated().map { index, text in
            OCRLine(text: text, box: CGRect(x: 5 + 3 * index, y: 22 * index, width: 10, height: 20), confidence: 1, direction: .topToBottom)
        }
        for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            let lines = order.map { fragments[$0] }
            let units = TranslationUnits.group(lines, includeVertical: true)
            // The rightmost fragment anchors the column containing the middle one. The leftmost starts its own.
            #expect(units.map(\.text) == ["乙丙甲"])
            #expect(units.flatMap(\.lines).map { order[$0] } == [1, 2, 0])
        }
    }

    @Test func horizontalWrapsStopAtVerticalRunsAndTheLastLine() {
        let lines = (0..<8).map { index in
            let vertical = index == 2 || index == 5
            return OCRLine(
                text: vertical ? "縦書き" : "word", box: CGRect(x: 5, y: 25 * index, width: vertical ? 10 : 80, height: 20),
                confidence: 1, direction: vertical ? .topToBottom : .leftToRight, wrapsToNextLine: true
            )
        }
        #expect(TranslationUnits.group(lines).map(\.lines) == [[0, 1], [2], [3, 4], [5], [6, 7]])
        #expect(TranslationUnits.group(lines, includeVertical: true).map(\.lines) == [[0, 1], [3, 4], [6, 7], [2], [5]])
    }

    @Test func frameDiffDetectsStaticVsChangedFrames() throws {
        let base = solidImage(width: 200, height: 120, gray: 1.0)
        let same = solidImage(width: 200, height: 120, gray: 1.0)
        let changed = solidImage(width: 200, height: 120, gray: 1.0, rect: CGRect(x: 20, y: 20, width: 120, height: 60), rectGray: 0.1)

        let fpBase = try #require(LiveFrameDiff.fingerprint(of: base))
        let fpSame = try #require(LiveFrameDiff.fingerprint(of: same))
        let fpChanged = try #require(LiveFrameDiff.fingerprint(of: changed))

        #expect(LiveFrameDiff.meanAbsoluteDifference(fpBase, fpSame) == 0)
        #expect(!LiveFrameDiff.hasChanged(fpBase, fpSame))
        #expect(LiveFrameDiff.hasChanged(fpBase, fpChanged))
    }

    @Test func translationCacheEvictsLeastRecentlyUsedAndSeparatesTargets() {
        var cache = LiveTranslationCache(capacity: 2)
        cache.store("Hello", for: "こんにちは", target: "en", model: "local")
        cache.store("Goodbye", for: "さようなら", target: "en", model: "local")
        #expect(cache.count == 2)
        // Touch first entry so second becomes LRU.
        #expect(cache.lookup(text: "こんにちは", target: "en", model: "local") == "Hello")
        #expect(cache.lookup(text: "こんにちは", target: "fr", model: "local") == nil)

        cache.store("Thanks", for: "ありがとう", target: "en", model: "local")
        #expect(cache.count == 2)
        #expect(cache.lookup(text: "こんにちは", target: "en", model: "local") == "Hello")
        #expect(cache.lookup(text: "さようなら", target: "en", model: "local") == nil)
        #expect(cache.lookup(text: "ありがとう", target: "en", model: "local") == "Thanks")

        cache.clear()
        #expect(cache.count == 0)
    }

    @Test func besideCalloutPlacementAvoidsSourceAndPriorCallouts() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let source = CGRect(x: 300, y: 200, width: 120, height: 40)
        let size = CGSize(width: 140, height: 34)
        let first = LiveTranslationOverlayRenderer.placeCallout(
            size: size, beside: source, avoiding: [source], in: bounds
        )
        // Right side has plenty of room.
        #expect(first.minX >= source.maxX)
        #expect(first.size == size && bounds.contains(first))

        // When right side is blocked by another obstacle, chooses the left side.
        let rightBlocker = CGRect(x: 424, y: 180, width: 200, height: 80)
        let second = LiveTranslationOverlayRenderer.placeCallout(
            size: size, beside: source, avoiding: [source, rightBlocker], in: bounds
        )
        #expect(second.maxX <= source.minX)
        #expect(second.size == size && bounds.contains(second))

        let crowded = LiveTranslationOverlayRenderer.placeCallout(
            size: size, beside: bounds, avoiding: [bounds, rightBlocker], in: bounds
        )
        #expect(bounds.contains(crowded))
        #expect(crowded.intersection(rightBlocker).isEmpty)
    }

    @Test func narrowAndShallowCalloutsKeepTheirInkInsideTheCard() async throws {
        for scale in [1, 2] {
            let line = OCRLine(text: "ABC", box: CGRect(x: 5 * scale, y: 4 * scale, width: 24 * scale, height: 14 * scale), confidence: 1)
            let units = TranslationUnits.group([line])
            for (language, phrase) in [("en", "Long translations wrap over several lines. "), ("ar", "هذه ترجمة طويلة تحتاج إلى عدة أسطر. ")] {
                for (width, height) in [(120, 180), (120, 46), (340, 32), (15, 10)] {
                    let source = solidImage(width: width * scale, height: height * scale, gray: 1)
                    let overlay = try #require(await LiveTranslationOverlayRenderer.render(
                        source, lines: [line], units: units, translations: [0: String(repeating: phrase, count: 4)],
                        language: Locale.Language(identifier: language), placement: .beside, scale: CGFloat(scale)
                    ))
                    let ink = try inkBounds(overlay, light: true)
                    if height == 10 {
                        #expect(ink.isNull)
                        #expect(alpha(atX: 8, y: 5, in: overlay) == 0)
                        continue
                    }
                    let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
                    #expect(bounds.insetBy(dx: CGFloat(scale * 7), dy: CGFloat(scale * 4)).contains(ink))
                    if height < 50 {
                        #expect(ink.height > 0 && ink.height <= CGFloat(20 * scale))
                    } else {
                        #expect(ink.height > CGFloat(50 * scale) && ink.width <= CGFloat(100 * scale))
                    }
                }
            }
        }
    }

    @Test func staticAndLiveReplacementAlignTheSameGlyphs() async throws {
        let source = solidImage(width: 500, height: 150, gray: 1)
        for (language, text, centered) in [("en", "New", false), ("en", "New", true), ("ar", "مرحبا", false), ("en", "   ", false)] {
            let lines = (centered ? [300, 400, 240] : [300]).enumerated().map { index, width in
                OCRLine(text: "Source", box: CGRect(x: 250 - width / 2, y: 20 + index * 30, width: width, height: 20), confidence: 1, wrapsToNextLine: false)
            }
            let units = TranslationUnits.group(lines)
            let target = Locale.Language(identifier: language)
            let live = try #require(await LiveTranslationOverlayRenderer.render(
                source, lines: lines, units: units, translations: [0: text], language: target, placement: .replace
            ))
            let rendered = try #require(await TranslationOverlay.render(source, lines: lines, units: units, translations: [0: text], language: target))
            let liveInk = try inkBounds(live, light: false)
            let staticInk = try inkBounds(rendered.image, light: false)
            #expect(liveInk == staticInk)
            if text == "   " {
                #expect(liveInk.isNull)
            } else if centered {
                #expect(abs(liveInk.midX - 250) <= 2)
            } else if language == "ar" {
                #expect(abs(liveInk.maxX - 400) <= 2)
            } else {
                #expect(abs(liveInk.minX - 100) <= 2)
            }
        }
    }

    @Test func bothPlacementsRestoreMathAndBulletsOnlyForChangedText() async throws {
        let source = solidImage(width: 512, height: 120, gray: 1)
        let line = OCRLine(text: "Original", box: CGRect(x: 20, y: 35, width: 160, height: 24), confidence: 1)
        let math = TranslationUnit(lines: [0], text: line.text, box: line.box, hasMath: true, bulleted: true)
        let plain = TranslationUnit(lines: [0], text: line.text, box: line.box)
        for placement in [LiveTranslationOverlayRenderer.Placement.replace, .beside] {
            func render(_ unit: TranslationUnit, _ text: String) async throws -> CGImage {
                try #require(await LiveTranslationOverlayRenderer.render(
                    source, lines: [line], units: [unit], translations: [0: text], language: Locale.Language(identifier: "en"), placement: placement
                ))
            }
            let unchanged = try await render(math, "  Original\n")
            #expect(alpha(atX: 80, y: 45, in: unchanged) == 0)
            #expect(try inkBounds(unchanged, light: true).isNull)
            let rendered = try await render(math, "Use $x^2$")
            let expected = try await render(plain, Bullets.drawnMark + "Use x²")
            let actualData = try #require(rendered.dataProvider?.data)
            let expectedData = try #require(expected.dataProvider?.data)
            #expect(CFEqual(actualData, expectedData))
            #expect(!(try inkBounds(rendered, light: placement == .beside)).isNull)
        }
    }

    @Test func neitherReplacementPaintsOverTheFirstPixelOfAKeptNumber() async throws {
        let number = CGRect(x: 111, y: 20, width: 40, height: 20)
        let source = solidImage(width: 160, height: 60, gray: 1, rect: number)
        let lines = [
            OCRLine(text: "Source", box: CGRect(x: 10, y: 20, width: 100, height: 20), confidence: 1),
            OCRLine(text: "1234", box: number, confidence: 1),
        ]
        let units = TranslationUnits.group(lines)
        let target = Locale.Language(identifier: "en")
        let live = try #require(await LiveTranslationOverlayRenderer.render(
            source, lines: lines, units: units, translations: [0: "Hi"], language: target, placement: .replace
        ))
        #expect(alpha(atX: 100, y: 30, in: live) > 200)
        #expect(alpha(atX: 111, y: 30, in: live) == 0)
        let rendered = try #require(await TranslationOverlay.render(source, lines: lines, units: units, translations: [0: "Hi"], language: target))
        #expect(Pixels.reading(rendered.image) { $0.rgb(111, 30).0 } == 0)
    }

    @Test func rendererProducesTransparentImageInReplaceAndBesideModes() async throws {
        let source = solidImage(width: 600, height: 400, gray: 0.96)
        let lines = [
            OCRLine(text: "今日はいい天気", box: CGRect(x: 400, y: 100, width: 40, height: 140), confidence: 1.0, direction: .topToBottom),
        ]
        let units = TranslationUnits.group(lines, includeVertical: true)
        #expect(units.count == 1)
        let translations = [0: "Nice weather today"]

        let replaced = try #require(await LiveTranslationOverlayRenderer.render(
            source, lines: lines, units: units, translations: translations,
            language: Locale.Language(identifier: "en"), placement: .replace, scale: 1
        ))
        // Untouched top-left corner stays completely transparent.
        #expect(alpha(atX: 10, y: 10, in: replaced) == 0)
        // Inside the replaced bubble is painted opaque.
        #expect(alpha(atX: 420, y: 170, in: replaced) > 200)

        let beside = try #require(await LiveTranslationOverlayRenderer.render(
            source, lines: lines, units: units, translations: translations,
            language: Locale.Language(identifier: "en"), placement: .beside, scale: 1
        ))
        // Untouched corner stays transparent.
        #expect(alpha(atX: 10, y: 10, in: beside) == 0)
        // Original text area stays transparent in Beside mode!
        #expect(alpha(atX: 420, y: 170, in: beside) == 0)
    }
}
