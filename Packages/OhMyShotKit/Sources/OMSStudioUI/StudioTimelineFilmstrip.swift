import AVFoundation
import CoreGraphics
import Foundation
import Observation
@_spi(StudioUI) import OMSStudio

/// Owns only the thumbnails needed by an open timeline. SwiftUI cancels `load` when the viewport changes.
@Observable
final class StudioTimelineFilmstrip {
    typealias ReadFrames = @Sendable (URL, [StudioFilmstripRequest.Sample], Double) -> AsyncStream<Frame>
    struct Input: Equatable {
        let source: URL
        let request: StudioFilmstripRequest
    }

    private var source: URL?
    private var visible: [Int64: Frame] = [:]
    @ObservationIgnored private var cache = StudioFrameCache<Frame>()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let readFrames: ReadFrames

    init(readFrames: @escaping ReadFrames = StudioTimelineFilmstrip.frames) {
        self.readFrames = readFrames
    }

    /// SwiftUI can draw the new viewport before its load task has started.
    func frame(for sample: StudioFilmstripRequest.Sample, in input: Input) -> Frame? {
        guard source == input.source, let frame = visible[sample.tick],
              frame.matches(tolerance: input.request.tolerance) else { return nil }
        return frame
    }

    func load(source: URL, request: StudioFilmstripRequest) async {
        guard !Task.isCancelled else { return }
        generation += 1
        let mine = generation
        if source != self.source {
            visible.removeAll()
            cache = StudioFrameCache()
            self.source = source
        }
        var cached: [Int64: Frame] = [:]
        for sample in request.samples {
            if let frame = cache.value(for: sample.tick), frame.matches(tolerance: request.tolerance) {
                cached[sample.tick] = frame
            }
        }
        visible = cached
        var requested = Set<Int64>()
        let missing = request.samples.filter { cached[$0.tick] == nil && requested.insert($0.tick).inserted }
        guard !missing.isEmpty else { return }
        // A fast pan or zoom doesn't start a decoder for every intermediate position.
        do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
        guard !Task.isCancelled, mine == generation else { return }
        for await frame in readFrames(source, missing, request.tolerance) {
            guard !Task.isCancelled, mine == generation else { return }
            guard requested.contains(frame.key), frame.matches(tolerance: request.tolerance) else { continue }
            cache.insert(frame, for: frame.key, cost: frame.image.bytesPerRow * frame.image.height)
            visible[frame.key] = frame
        }
    }

    nonisolated struct Cover {
        let rect: CGRect
        let color: StudioProject.RedactionMask.Color
    }

    nonisolated struct Frame: Sendable {
        let key: Int64
        let image: CGImage
        let actualTime: Double
        let tolerance: Double

        /// Even an exact seek can return the earlier timestamp of a frame held across the seek.
        /// A tighter request must decode again if a looser seek landed outside its tolerance.
        func matches(tolerance requested: Double) -> Bool {
            actualTime.isFinite && actualTime >= 0
                && (tolerance <= requested || abs(actualTime - Double(key) / 600) <= requested)
        }

        /// The decoder orients the thumbnail. Apply the same transform to the encoded masks, and
        /// withhold a protected tile until the preview has established the recording's geometry.
        func covers(
            for sample: StudioFilmstripRequest.Sample, tolerance: Double,
            masks: [StudioProject.RedactionMask], composition: StudioComposition?
        ) -> [Cover]? {
            let start = min(actualTime, sample.start - tolerance)
            let end = max(actualTime, sample.end + tolerance)
            var covers: [Cover] = []
            for mask in masks where mask.mediaAsset == nil && mask.start <= end && mask.end > start {
                guard let composition else { return nil }
                let rect = composition.displayedRedactionRect(mask)
                guard !rect.isEmpty, !rect.isInfinite else { return nil }
                covers.append(Cover(rect: rect, color: mask.style == .solid ? mask.color : .black))
            }
            return covers
        }
    }

    /// Image generation runs on one task; AVFoundation permits cancellation from another task.
    private nonisolated final class Decoder: @unchecked Sendable {
        let generator: AVAssetImageGenerator

        init(source: URL, tolerance: Double) {
            generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
            generator.maximumSize = CGSize(width: 640, height: 80)
            generator.appliesPreferredTrackTransform = true
            let allowed = CMTime(seconds: tolerance, preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = allowed
            generator.requestedTimeToleranceAfter = allowed
        }
    }

    private nonisolated static func frames(
        source: URL, samples: [StudioFilmstripRequest.Sample], tolerance: Double
    ) -> AsyncStream<Frame> {
        AsyncStream(bufferingPolicy: .bufferingOldest(65)) { continuation in
            let task = Task.detached(priority: .utility) {
                let decoder = Decoder(source: source, tolerance: tolerance)
                await withTaskCancellationHandler { @Sendable in
                    for sample in samples {
                        guard !Task.isCancelled else { break }
                        let time = CMTime(value: sample.tick, timescale: 600)
                        if let result = try? await decoder.generator.image(at: time), !Task.isCancelled {
                            continuation.yield(Frame(
                                key: sample.tick, image: result.image, actualTime: result.actualTime.seconds, tolerance: tolerance
                            ))
                        }
                    }
                } onCancel: {
                    decoder.generator.cancelAllCGImageGeneration()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
