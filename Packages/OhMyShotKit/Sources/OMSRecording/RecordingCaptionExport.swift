import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import OMSCore
import os

extension RecordingFinisher {
    /// Render finalized phrases into a local copy after Stop. The live window, its resize affordance
    /// and interim recognition results are not recording sources. Only screen recordings reach here.
    @concurrent
    public static func caption(
        _ file: URL, cues: [RecordingCaption], style: RecordingCaptionSettings, pixelsPerPoint: CGFloat, to destination: URL
    ) async throws -> Movie {
        let files = FileManager.default
        guard style.enabled, style.includesInVideo, !cues.isEmpty, !files.fileExists(atPath: destination.path),
              let stamp = RegularFileStamp(file) else { throw CocoaError(.fileWriteNoPermission) }
        try Task.checkCancellation()
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration > .zero, let source = try await asset.loadTracks(withMediaType: .video).first else {
            throw FinishError.noVideo
        }
        let (size, fps) = try await source.load(.naturalSize, .nominalFrameRate)
        guard let width = Int(exactly: size.width), let height = Int(exactly: size.height), fps.isFinite else { throw FinishError.noVideo }
        let timeline = AVMutableComposition()
        try await timeline.insertTimeRange(.init(start: .zero, duration: duration), of: asset, at: .zero)
        let filter = CaptionFilter(cues: cues, style: style, scale: pixelsPerPoint)
        let rate = Int(min(120, max(30, fps.rounded())))
        let composition = try await filter.composition(for: timeline, rate: rate)
        let staging = destination.deletingLastPathComponent().appending(path: ".caption-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }
        let url = staging.appending(path: "captioned.mp4")
        try await renderMovie(timeline, composition: composition, width: width, height: height,
                              fps: rate, to: url)
        let result = try await checkedMovie(
            at: url, destination: destination, duration: duration, expectedAudio: !timeline.tracks(withMediaType: .audio).isEmpty
        )
        try Task.checkCancellation()
        guard RegularFileStamp(file) == stamp else { throw CocoaError(.fileReadUnknown) }
        try files.moveItem(at: url, to: destination)
        return result
    }
}

/// Core Image can request frames out of order. Find the current cue by time and keep only one
/// rasterized caption, independent of recording duration.
private final class CaptionFilter: Sendable {
    private let cues: [RecordingCaption]
    private let style: RecordingCaptionSettings
    private let scale: CGFloat
    private let cache = OSAllocatedUnfairLock<(index: Int, image: CGImage)?>(initialState: nil)

    init(cues: [RecordingCaption], style: RecordingCaptionSettings, scale: CGFloat) {
        self.cues = cues.sorted { $0.start < $1.start }
        self.style = style
        self.scale = scale
    }

    func composition(for asset: AVAsset, rate: Int) async throws -> AVVideoComposition {
        // A screen recording can contain just one sample for many seconds of still text.
        // Use a steady output clock so captions change between those samples.
        let step = CMTime(value: 1, timescale: CMTimeScale(rate))
        if #available(macOS 26, *) {
            let prepared = try await AVVideoComposition(applyingFiltersTo: asset) { [self] input in
                let frame = try draw(over: input.sourceImage, at: input.compositionTime.seconds)
                return AVCIImageFilteringResult(resultImage: frame)
            }
            return AVVideoComposition(configuration: .init(
                customVideoCompositorClass: prepared.customVideoCompositorClass, frameDuration: step,
                instructions: prepared.instructions, renderSize: prepared.renderSize,
                sourceTrackIDForFrameTiming: kCMPersistentTrackID_Invalid
            ))
        } else {
            let filtered = try await AVVideoComposition.videoComposition(with: asset) { [self] request in
                do {
                    let frame = try draw(over: request.sourceImage, at: request.compositionTime.seconds)
                    request.finish(with: frame, context: nil)
                } catch {
                    request.finish(with: error)
                }
            }
            guard let prepared = filtered.mutableCopy() as? AVMutableVideoComposition else { throw RecordingFinisher.FinishError.noVideo }
            prepared.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
            prepared.frameDuration = step
            return prepared
        }
    }

    private func draw(over source: CIImage, at time: TimeInterval) throws -> CIImage {
        var low = 0, high = cues.count
        while low < high {
            let mid = (low + high) / 2
            if cues[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0, time < cues[low - 1].end else { return source }
        let index = low - 1, cue = cues[index], extent = source.extent
        let size = CGSize(width: extent.width * cue.box.width, height: extent.height * cue.box.height)
        let image = try cache.withLock { last -> CGImage in
            if let last, last.index == index { return last.image }
            guard let result = RecordingCaptionImage.draw(cue.text, in: size, style: style, scale: scale)
            else { throw RecordingFinisher.FinishError.writingFailed("Could not draw captions") }
            last = (index, result)
            return result
        }
        let layer = CIImage(cgImage: image).transformed(by: CGAffineTransform(
            translationX: (extent.minX + extent.width * cue.box.minX).rounded(),
            y: (extent.minY + extent.height * cue.box.minY).rounded()
        ))
        return layer.composited(over: source).cropped(to: extent)
    }
}
