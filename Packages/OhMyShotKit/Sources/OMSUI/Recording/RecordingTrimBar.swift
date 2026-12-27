import AVFoundation
import CoreGraphics
import OMSCore
import OMSDesign
import SwiftUI

/// Pure, testable value model for the in-app Recording trim range (replacing Apple's QuickTime trimming sheet).
public struct RecordingTrimRange: Equatable, Sendable {
    public static let minimumDuration: Double = 0.1
    private static let endpointSlack: Double = 0.01

    public var start: Double
    public var end: Double
    public var duration: Double

    public init(start: Double = 0, end: Double, duration: Double) {
        let safeDuration = duration.isFinite ? max(0, duration) : 0
        self.duration = safeDuration
        let minSpan = min(Self.minimumDuration, safeDuration)
        let clampedStart = min(max(start.isFinite ? start : 0, 0), max(0, safeDuration - minSpan))
        let rawEnd = end.isFinite ? end : safeDuration
        let clampedEnd = max(min(rawEnd, safeDuration), clampedStart + minSpan)
        self.start = clampedStart
        self.end = clampedEnd
    }

    public var keptDuration: Double {
        max(0, end - start)
    }

    /// True when either trim handle has been pulled away from the full clip bounds beyond 0.01 s slack.
    public var isTrimmed: Bool {
        guard duration > Self.minimumDuration else { return false }
        return start > Self.endpointSlack || end < duration - Self.endpointSlack
    }

    /// Converts the active trim into a `CMTimeRange`, or `nil` when the full clip is kept.
    public var cmTimeRange: CMTimeRange? {
        guard isTrimmed else { return nil }
        let startTime = CMTime(seconds: start, preferredTimescale: 600)
        let endTime = CMTime(seconds: end, preferredTimescale: 600)
        guard endTime > startTime else { return nil }
        return CMTimeRange(start: startTime, end: endTime)
    }

    /// Moves the leading trim edge while maintaining `minimumDuration`.
    public mutating func setStart(_ candidate: Double) {
        let minSpan = min(Self.minimumDuration, duration)
        let clamped = min(max(candidate.isFinite ? candidate : 0, 0), max(0, end - minSpan))
        start = clamped
    }

    /// Moves the trailing trim edge while maintaining `minimumDuration`.
    public mutating func setEnd(_ candidate: Double) {
        let minSpan = min(Self.minimumDuration, duration)
        let clamped = max(min(candidate.isFinite ? candidate : duration, duration), start + minSpan)
        end = clamped
    }

    public mutating func reset() {
        start = 0
        end = duration
    }

    public static func formatClock(_ seconds: Double) -> String {
        let safe = seconds.isFinite ? max(0, seconds) : 0
        let totalHundredths = Int((safe * 100).rounded(.down))
        let hundredths = totalHundredths % 100
        let totalSeconds = totalHundredths / 100
        let secs = totalSeconds % 60
        let mins = (totalSeconds / 60) % 60
        let hours = totalSeconds / 3600
        if hours > 0 {
            return String(format: "%d:%02d:%02d.%02d", hours, mins, secs, hundredths)
        }
        return String(format: "%d:%02d.%02d", mins, secs, hundredths)
    }
}

/// Native in-app filmstrip trim bar docked beneath the Recording window player so users can trim
/// start and end points directly in OhMyShot without relying on Apple's QuickTime trimming sheet.
struct RecordingTrimBar: View {
    @Bindable var model: RecordingWindowModel
    let fileURL: URL
    let onSeek: (Double) -> Void
    let onRangeChanged: (RecordingTrimRange) -> Void
    let onDone: () -> Void
    let onOpenTimelineEditor: (() -> Void)?

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var thumbnails: [CGImage] = []
    @State private var activeDrag: DragKind?

    private static let barHeight: CGFloat = 44
    private static let handleWidth: CGFloat = 12
    private static let horizontalInset: CGFloat = 14

    enum DragKind {
        case start(Double)
        case end(Double)
        case scrub

        init(at x: CGFloat, startX: CGFloat, endX: CGFloat, range: RecordingTrimRange) {
            let distStart = abs(x - (startX - handleWidth / 2))
            let distEnd = abs(x - (endX + handleWidth / 2))
            let reach: CGFloat = 18
            if distStart <= reach && distStart <= distEnd {
                self = .start(range.start)
            } else if distEnd <= reach {
                self = .end(range.end)
            } else {
                self = .scrub
            }
        }

        /// Keep the grabbed point under the pointer. Only a scrub uses the pointer's absolute position.
        func moved(
            _ range: RecordingTrimRange, translation: CGFloat, location: CGFloat, trackWidth: CGFloat
        ) -> (range: RecordingTrimRange?, time: Double) {
            let delta = Double(translation / trackWidth) * range.duration
            var updated = range
            switch self {
            case .start(let initial):
                updated.setStart(initial + delta)
                return (updated, updated.start)
            case .end(let initial):
                updated.setEnd(initial + delta)
                return (updated, updated.end)
            case .scrub:
                let fraction = Double(min(max((location - handleWidth) / trackWidth, 0), 1))
                return (nil, fraction * range.duration)
            }
        }
    }

    var body: some View {
        let range = model.trimRangeModel
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Text(verbatim: RecordingTrimRange.formatClock(range.start))
                        .accessibilityLabel(Text("Trim start \(RecordingTrimRange.formatClock(range.start))", bundle: .module))
                    Text(verbatim: "–")
                        .foregroundStyle(.tertiary)
                    Text(verbatim: RecordingTrimRange.formatClock(range.end))
                        .accessibilityLabel(Text("Trim end \(RecordingTrimRange.formatClock(range.end))", bundle: .module))
                    Text(verbatim: "(\(RecordingTrimRange.formatClock(range.keptDuration)))")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Kept duration \(RecordingTrimRange.formatClock(range.keptDuration))", bundle: .module))
                }
                .font(.callout.monospacedDigit())

                Spacer(minLength: 8)

                if range.isTrimmed {
                    Button {
                        guard model.isTrimming, model.busy == nil else { return }
                        var reset = range
                        reset.reset()
                        onRangeChanged(reset)
                        onSeek(0)
                    } label: {
                        Text("Reset Trim", bundle: .module)
                    }
                    .controlSize(.small)
                }

                if let onOpenTimelineEditor {
                    Button {
                        onOpenTimelineEditor()
                    } label: {
                        Label { Text("Full Timeline…", bundle: .module) } icon: { Image(systemName: "wand.and.sparkles") }
                    }
                    .controlSize(.small)
                    .help(Text("Open in the Studio timeline editor for zooms, splits, titles, transitions, and cuts", bundle: .module))
                }

                Button {
                    guard model.isTrimming, model.busy == nil else { return }
                    onDone()
                } label: {
                    Text("Done", bundle: .module)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut(.return, modifiers: [])
            }

            GeometryReader { geometry in
                let width = max(geometry.size.width, 1)
                let trackLeft = Self.handleWidth
                let trackWidth = max(width - Self.handleWidth * 2, 1)
                let duration = max(range.duration, 0.001)
                let startX = trackLeft + CGFloat(range.start / duration) * trackWidth
                let endX = trackLeft + CGFloat(range.end / duration) * trackWidth
                let playheadTime = min(max(model.playback.currentTime, 0), duration)
                let playheadX = trackLeft + CGFloat(playheadTime / duration) * trackWidth

                ZStack(alignment: .leading) {
                    // Filmstrip background
                    HStack(spacing: 0) {
                        if thumbnails.isEmpty {
                            Color(nsColor: .quaternaryLabelColor).opacity(0.35)
                        } else {
                            ForEach(Array(thumbnails.enumerated()), id: \.offset) { _, frame in
                                Image(decorative: frame, scale: 2)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: trackWidth / CGFloat(thumbnails.count), height: Self.barHeight)
                                    .clipped()
                            }
                        }
                    }
                    .frame(width: trackWidth, height: Self.barHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .offset(x: trackLeft)

                    // Dimmed trimmed-out tails
                    if startX > trackLeft {
                        Rectangle()
                            .fill(Color.black.opacity(0.55))
                            .frame(width: max(0, startX - trackLeft), height: Self.barHeight)
                            .offset(x: trackLeft)
                    }
                    if endX < trackLeft + trackWidth {
                        Rectangle()
                            .fill(Color.black.opacity(0.55))
                            .frame(width: max(0, trackLeft + trackWidth - endX), height: Self.barHeight)
                            .offset(x: endX)
                    }

                    // Active trim bracket top/bottom rails
                    let bracketWidth = max(endX - startX, 2)
                    VStack(spacing: 0) {
                        Rectangle().fill(Color.accentColor).frame(height: 3)
                        Spacer(minLength: 0)
                        Rectangle().fill(Color.accentColor).frame(height: 3)
                    }
                    .frame(width: bracketWidth, height: Self.barHeight)
                    .offset(x: startX)

                    // Leading trim handle
                    trimHandle(systemImage: "chevron.compact.left", isStart: true)
                        .offset(x: startX - Self.handleWidth)
                        .accessibilityLabel(Text("Trim start", bundle: .module))
                        .accessibilityValue(Text(verbatim: RecordingTrimRange.formatClock(range.start)))
                        .accessibilityAdjustableAction { direction in
                            guard model.isTrimming, model.busy == nil else { return }
                            var updated = range
                            updated.setStart(range.start + (direction == .increment ? 0.25 : -0.25))
                            onRangeChanged(updated)
                            onSeek(updated.start)
                        }

                    // Trailing trim handle
                    trimHandle(systemImage: "chevron.compact.right", isStart: false)
                        .offset(x: endX)
                        .accessibilityLabel(Text("Trim end", bundle: .module))
                        .accessibilityValue(Text(verbatim: RecordingTrimRange.formatClock(range.end)))
                        .accessibilityAdjustableAction { direction in
                            guard model.isTrimming, model.busy == nil else { return }
                            var updated = range
                            updated.setEnd(range.end + (direction == .increment ? 0.25 : -0.25))
                            onRangeChanged(updated)
                            onSeek(updated.end)
                        }

                    // Playhead line
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 2.5, height: Self.barHeight + 6)
                        .shadow(color: .black.opacity(0.45), radius: 1.5, y: 0)
                        .offset(x: playheadX - 1.25)
                        .allowsHitTesting(false)
                }
                .frame(width: width, height: Self.barHeight, alignment: .leading)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard model.busy == nil, model.isTrimming, range.duration > 0 else { return }
                            let drag = activeDrag ?? DragKind(at: value.startLocation.x, startX: startX, endX: endX, range: range)
                            activeDrag = drag
                            let result = drag.moved(
                                model.trimRangeModel, translation: value.translation.width,
                                location: value.location.x, trackWidth: trackWidth
                            )
                            if let updated = result.range { onRangeChanged(updated) }
                            onSeek(result.time)
                        }
                        .onEnded { _ in
                            activeDrag = nil
                        }
                )
            }
            .frame(height: Self.barHeight)
        }
        .padding(.horizontal, Self.horizontalInset)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor))
        .disabled(model.busy != nil)
        .onChange(of: model.busy) { activeDrag = nil }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor).opacity(contrast == .increased ? 1 : 0.6))
                .frame(height: contrast == .increased ? 1 : 0.5)
        }
        .task(id: fileURL) {
            thumbnails = await Self.loadFilmstrip(from: fileURL, count: 14)
        }
    }

    private func trimHandle(systemImage: String, isStart: Bool) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: isStart ? 6 : 0,
            bottomLeadingRadius: isStart ? 6 : 0,
            bottomTrailingRadius: isStart ? 0 : 6,
            topTrailingRadius: isStart ? 0 : 6,
            style: .continuous
        )
        return ZStack {
            shape.fill(Color.accentColor)
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(width: Self.handleWidth, height: Self.barHeight)
        .accessibilityElement()
    }

    @concurrent
    private static func loadFilmstrip(from url: URL, count: Int) async -> [CGImage] {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0 else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 180, height: 100)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
        var result: [CGImage] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            if Task.isCancelled { return [] }
            let fraction = (Double(index) + 0.5) / Double(count)
            let time = CMTime(seconds: fraction * duration, preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image {
                result.append(image)
            }
        }
        return result
    }
}
