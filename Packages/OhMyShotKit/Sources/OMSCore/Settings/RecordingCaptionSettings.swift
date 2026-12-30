import CoreGraphics
import Foundation

/// Preferences only. Never store a transcript, recording path or device identifier in defaults.
public struct RecordingCaptionSettings: Codable, Equatable, Sendable {
    public enum Input: String, CaseIterable, Codable, Sendable {
        case automatic, microphone, system
    }

    public enum Background: String, CaseIterable, Codable, Sendable {
        case dark, light, blue
    }

    public enum Position: String, CaseIterable, Codable, Sendable {
        case top, middle, bottom, custom
    }

    public var enabled = false
    public var input = Input.automatic
    public var language = Locale.preferredLanguages.first ?? "en-US"
    public var translation: String?
    public var includesInVideo = false
    public var offersSubtitles = false
    /// An empty family uses the system font.
    public var fontFamily = ""
    public var fontSize = 26.0
    public var background = Background.dark
    public var backgroundOpacity = 0.78
    public var position = Position.bottom
    /// Fractions of the capture bounds, with the origin at the lower left, as on the Mac.
    public var box = CGRect(x: 0.12, y: 0.06, width: 0.76, height: 0.15)

    public init() {}

    public var pointSize: CGFloat { fontSize.isFinite ? min(80, max(12, fontSize)) : 26 }
    public var opacity: CGFloat { backgroundOpacity.isFinite ? min(1, max(0, backgroundOpacity)) : 0.78 }

    public var placement: CGRect {
        let saved = Self.fitted(box)
        let margin = min(0.06, (1 - saved.height) / 2)
        var result = saved
        if position != .custom { result.origin.x = (1 - saved.width) / 2 }
        switch position {
        case .top: result.origin.y = 1 - saved.height - margin
        case .middle: result.origin.y = (1 - saved.height) / 2
        case .bottom: result.origin.y = margin
        case .custom: break
        }
        return result
    }

    /// Fit two lines on large monitors without an almost full-width box. A manually resized
    /// window keeps its proportions across displays and recording resolutions.
    public func sized(for region: CGRect) -> Self {
        guard position != .custom, !region.isEmpty, box == Self().box else { return self }
        var value = self
        value.box.size = CGSize(width: min(0.88, max(480, pointSize * 29) / region.width),
                                height: min(0.5, max(68, pointSize * 3.3) / region.height))
        return value
    }

    public func frame(in region: CGRect) -> CGRect {
        let unit = placement
        return CGRect(x: region.minX + unit.minX * region.width, y: region.minY + unit.minY * region.height,
                      width: unit.width * region.width, height: unit.height * region.height)
    }

    public mutating func place(_ frame: CGRect, in region: CGRect) {
        guard !region.isEmpty, !frame.isEmpty else { return }
        box = Self.fitted(CGRect(x: (frame.minX - region.minX) / region.width, y: (frame.minY - region.minY) / region.height,
                                 width: frame.width / region.width, height: frame.height / region.height))
        position = .custom
    }

    static func fitted(_ value: CGRect) -> CGRect {
        guard !value.isInfinite, !value.isNull, value.minX.isFinite, value.minY.isFinite,
              value.width.isFinite, value.height.isFinite else { return Self().box }
        let width = min(1, max(0.08, value.width)), height = min(1, max(0.04, value.height))
        return CGRect(x: min(max(0, value.minX), 1 - width), y: min(max(0, value.minY), 1 - height),
                      width: width, height: height)
    }
}

/// A finalized phrase, timed on the movie timeline after removing pauses.
public struct RecordingCaption: Sendable, Equatable {
    public let start: TimeInterval
    public let end: TimeInterval
    public let text: String
    public let box: CGRect

    public init(start: TimeInterval, end: TimeInterval, text: String, box: CGRect) {
        self.start = start
        self.end = end
        self.text = text
        self.box = RecordingCaptionSettings.fitted(box)
    }

    /// Leave a short reading interval after a phrase without overlapping later speech.
    public static func timed(_ phrases: [Self], duration: TimeInterval) -> [Self] {
        guard duration.isFinite, duration > 0 else { return [] }
        let valid = phrases.filter { $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.start < duration
            && $0.end >= $0.start && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let ordered = valid.sorted { $0.start < $1.start }
        return ordered.indices.compactMap { i in
            let phrase = ordered[i]
            let stop = i + 1 < ordered.count ? ordered[i + 1].start : duration
            let end = min(stop, max(phrase.start + 1, phrase.end + 0.35))
            guard end - phrase.start >= 0.001 else { return nil }
            return Self(start: phrase.start, end: end, text: phrase.text, box: phrase.box)
        }
    }

    public static func subtitles(_ cues: [Self], offset: TimeInterval = 0) -> String {
        func timestamp(_ time: TimeInterval) -> String {
            let ms = Int((max(0, min(359_999, time)) * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
        }
        return cues.enumerated().map { index, cue in
            let text = cue.text.split(whereSeparator: \.isNewline).joined(separator: " ")
            return "\(index + 1)\n\(timestamp(cue.start + offset)) --> \(timestamp(cue.end + offset))\n\(text)\n"
        }.joined(separator: "\n")
    }
}
