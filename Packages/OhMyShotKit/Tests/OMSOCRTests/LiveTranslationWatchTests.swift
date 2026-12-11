import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import OMSOCR

struct LiveTranslationWatchTests {
    private let size = CGSize(width: 1920, height: 1080)
    private let start = ContinuousClock.now

    private func fingerprint(_ byte: UInt8) -> [UInt8] {
        Array(repeating: byte, count: LiveFrameDiff.sampleWidth * LiveFrameDiff.sampleHeight)
    }

    @Test func stoppedScrollReadsTheLastFrameEvenWhenItStopsBetweenPolls() {
        var watch = LiveTranslationWatch()
        let a = fingerprint(0), b = fingerprint(60), c = fingerprint(120)
        #expect(watch.observe(a, size: size, at: start) == .read)
        watch.didRead(a, size: size)
        #expect(watch.observe(b, size: size, at: start) == .settling)
        #expect(watch.observe(c, size: size, at: start + .milliseconds(100)) == .settling)
        #expect(watch.observe(c, size: size, at: start + .milliseconds(200)) == .read)
        #expect(watch.observe(c, size: size, at: start + .milliseconds(300)) == .read)
        watch.didRead(c, size: size)
        for _ in 0..<100 { #expect(watch.observe(c, size: size) == .unchanged) }
        #expect(watch.delay == .milliseconds(700))
        #expect(watch.observe(c, size: CGSize(width: 960, height: 540)) == .read)
    }

    @Test func continuousMotionHasAnUpperBoundAndReturningToThePreviousFrameRestoresIt() {
        var watch = LiveTranslationWatch()
        watch.didRead(fingerprint(0), size: size)
        for i in 1...5 {
            #expect(watch.observe(fingerprint(UInt8(i * 10)), size: size, at: start + .milliseconds((i - 1) * 100)) == .settling)
        }
        #expect(watch.observe(fingerprint(60), size: size, at: start + .milliseconds(500)) == .read)
        watch.didRead(fingerprint(60), size: size)
        #expect(watch.observe(fingerprint(70), size: size, at: start + .seconds(1)) == .settling)
        #expect(watch.observe(fingerprint(60), size: size, at: start + .milliseconds(1100)) == .settling)
        #expect(watch.observe(fingerprint(60), size: size, at: start + .milliseconds(1200)) == .read)
    }

    @Test func aSmallCaptionIsNotAveragedAwayAndWidespreadChangesRequireAFullRead() throws {
        let base = fingerprint(255)
        var next = base
        for x in 100..<108 { next[95 * LiveFrameDiff.sampleWidth + x] = 0 }
        #expect(LiveFrameDiff.meanAbsoluteDifference(base, next) < LiveFrameDiff.changeThreshold)
        #expect(LiveFrameDiff.hasChanged(base, next))
        let previousLine = OCRLine(text: "A long column", box: CGRect(x: 100, y: 820, width: 30, height: 120), confidence: 1)
        let band = try #require(LiveTranslationReading.changedBand(from: base, to: next, size: size, lines: [previousLine]))
        #expect(band.contains(previousLine.box))
        #expect(band.width == size.width && band.height < size.height / 3)
        next[8 * LiveFrameDiff.sampleWidth] = 0
        #expect(LiveTranslationReading.changedBand(from: base, to: next, size: size, lines: []) == nil)
    }

    @Test func repeatedLinesShareARequestWithoutMixingTargetsOrFillingSkippedLines() {
        let lines = ["Inbox", "Inbox", "Settings", "17", "Archive"].enumerated().map { index, text in
            TranslationUnit(lines: [index], text: text, box: .zero, skip: index == 3 ? .figures : nil)
        }
        var cache = LiveTranslationCache()
        cache.store("设置", for: "Settings", target: "zh", model: "cloud")
        cache.store("Boîte", for: "Inbox", target: "fr", model: "cloud")
        var batch = cache.batch(for: lines, target: "zh", model: "cloud")
        #expect(batch.requests.map(\.text) == ["Inbox", "Archive"])
        batch.apply([0: "收件箱", 1: "归档"], cache: &cache, target: "zh", model: "local")
        #expect(batch.translations == [0: "收件箱", 1: "收件箱", 2: "设置", 4: "归档"])
        #expect(cache.lookup(text: "Inbox", target: "zh", model: "cloud") == nil)
        #expect(cache.lookup(text: "Inbox", target: "zh", model: "local") == "收件箱")
    }

    @Test func automaticLanguageUsesTheWholePageBeforeLookingUpCachedText() async {
        let translator = Translator()
        let english = Locale.Language(identifier: "en"), chinese = Locale.Language(identifier: "zh-Hans")
        let units = ["The train leaves from the east platform in the morning.", "你好"].map {
            TranslationUnit(lines: [], text: $0, box: .zero)
        }
        let preferred = [english, chinese]
        #expect(await translator.automaticTarget(for: units, preferred: preferred) == chinese)
        #expect(await translator.automaticTarget(for: [units[1]], preferred: preferred) == english)
    }

    private func page(caption: String?) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        let font = CTFontCreateWithName("Helvetica Neue" as CFString, 36, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1),
        ]
        for (y, text) in [(940, "Morning timetable"), (690, "Trains leave from the east platform."),
                          (450, "All times shown are local."), (100, caption)] {
            guard let text else { continue }
            context.textPosition = CGPoint(x: 90, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), context)
        }
        return try #require(context.makeImage())
    }

    @Test func incrementalReadingPreservesPageCoordinatesAndRemovesVanishedSubtitles() async throws {
        let initial = try await LiveTranslationReading.read(page(caption: "The next train leaves at seven."), languages: ["en"])
        let changed = try page(caption: "The train is delayed.")
        let next = try await LiveTranslationReading.read(changed, languages: ["en"], previous: initial)
        let reference = try await LiveTranslationReading.read(changed, languages: ["en"])
        #expect(next.lines.map(\.text) == reference.lines.map(\.text))
        let caption = try #require(next.lines.first { $0.text.contains("delayed") })
        #expect(caption.box.minY > 900)
        #expect(next.lines.first == initial.lines.first)
        let empty = try await LiveTranslationReading.read(page(caption: nil), languages: ["en"], previous: next)
        #expect(empty.lines.map(\.text) == next.lines.filter { $0 != caption }.map(\.text))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_LIVE_REPLAY"] == "1"))
    func benchmarkCaptionChanges() async throws {
        let images = try ["The train leaves at seven.", "The next train is delayed."].map { try page(caption: $0) }
        let pipeline = VisionPipeline(options: .configured(["en"]))
        var previous = try await LiveTranslationReading.read(images[1], languages: ["en"])
        var full: [Duration] = [], incremental: [Duration] = []
        for i in 0..<9 {
            let image = images[i % 2]
            var baseline: [TranslationUnit] = []
            full.append(try await ContinuousClock().measure {
                let lines = try await pipeline.recognize(image).lines
                baseline = TranslationUnits.group(lines, image: image, includeVertical: true)
            })
            incremental.append(try await ContinuousClock().measure {
                previous = try await LiveTranslationReading.read(image, languages: ["en"], previous: previous)
            })
            #expect(previous.units.map(\.text) == baseline.map(\.text))
        }
        print("LIVE_REPLAY 1920×1080 n=9 median full=\(full.sorted()[4]) incremental=\(incremental.sorted()[4])")
    }
}
