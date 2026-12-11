import CoreGraphics
import Foundation

public struct LiveTranslationReading: Sendable {
    public let lines: [OCRLine]
    public let units: [TranslationUnit]
    private let size: CGSize
    private let fingerprint: [UInt8]?
    private let languages: [String]

    public static func pipeline(for languages: [String]) -> VisionPipeline {
        var options = VisionPipeline.Options.configured(languages)
        options.timeout = options.overallTimeout
        return VisionPipeline(options: options)
    }

    @concurrent
    public static func read(
        _ image: CGImage, languages: [String], previous: Self? = nil
    ) async throws -> Self {
        let pipeline = pipeline(for: languages)
        let size = CGSize(width: image.width, height: image.height)
        let fingerprint = LiveFrameDiff.fingerprint(of: image)
        let lines: [OCRLine]
        if let previous, previous.size == size, previous.languages == languages,
           let before = previous.fingerprint, let fingerprint,
           let band = changedBand(from: before, to: fingerprint, size: size, lines: previous.lines),
           let crop = image.cropping(to: band) {
            let part = try await pipeline.screenLines(in: crop).map { $0.moved(by: band.origin) }
            if part.contains(where: { line in
                (band.minY > 0 && line.box.minY <= band.minY + 2)
                    || (band.maxY < size.height && line.box.maxY >= band.maxY - 2)
            }) {
                lines = try await pipeline.screenLines(in: image)
            } else {
                lines = ReadingOrder.sorted(previous.lines.filter { !band.intersects($0.box) } + part)
            }
        } else {
            lines = try await pipeline.screenLines(in: image)
        }
        try Task.checkCancellation()
        return Self(lines: lines, units: TranslationUnits.group(lines, image: image, includeVertical: true),
                    size: size, fingerprint: fingerprint, languages: languages)
    }

    static func changedBand(from before: [UInt8], to after: [UInt8], size: CGSize, lines: [OCRLine]) -> CGRect? {
        let width = LiveFrameDiff.sampleWidth, height = LiveFrameDiff.sampleHeight
        guard before.count == width * height, before.count == after.count,
              size.width > 0, size.height > 0 else { return nil }
        var first = height, last = -1
        for i in before.indices where abs(Int(before[i]) - Int(after[i])) >= 2 {
            first = min(first, i / width)
            last = max(last, i / width)
        }
        guard last >= first else { return nil }
        let row = size.height / CGFloat(height)
        let padding = max(32, 3 * row)
        var top = max(0, floor(CGFloat(first) * row - padding))
        var bottom = min(size.height, ceil(CGFloat(last + 1) * row + padding))
        while bottom - top < size.height * 0.55 {
            let oldTop = top, oldBottom = bottom
            for line in lines where line.box.maxY >= top && line.box.minY <= bottom {
                top = min(top, max(0, floor(line.box.minY) - 2))
                bottom = max(bottom, min(size.height, ceil(line.box.maxY) + 2))
            }
            if oldTop == top && oldBottom == bottom {
                return CGRect(x: 0, y: top, width: size.width, height: bottom - top)
            }
        }
        return nil
    }
}
