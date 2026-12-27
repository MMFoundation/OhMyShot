import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import OMSCore

extension RecordingFinisher {
    /// What the recording window changes in a kept recording: the part kept, its sound and how loud it is, its
    /// size, how closely its picture is encoded again, and any color adjustments or image filters.
    public struct Edits: Equatable, Sendable {
        /// The part kept, in the movie's time; nil keeps all of it.
        public var timeRange: CMTimeRange?
        /// Whether the sound stays.
        public var keepsAudio: Bool
        /// The size against the recording's own, from a twentieth up to 1.
        public var scale: Double
        /// `scale`, held from a twentieth up to 1.
        var clampedScale: Double { min(max(scale, 0.05), 1) }
        /// How loud the sound that stays is against the recording's own, from 0 to 1.
        public var volume: Double
        /// How closely the picture is encoded when it is encoded again.
        public var quality: RecordingQuality
        /// Non-destructive color adjustments and image filters to bake into the exported video.
        public var adjustments: MediaColorAdjustments

        public init(
            timeRange: CMTimeRange? = nil, keepsAudio: Bool = true, scale: Double = 1, volume: Double = 1,
            quality: RecordingQuality = .medium, adjustments: MediaColorAdjustments = .identity
        ) {
            self.timeRange = timeRange
            self.keepsAudio = keepsAudio
            self.scale = scale
            self.volume = volume
            self.quality = quality
            self.adjustments = adjustments
        }

        public static let none = Edits()

        /// Whether the picture is encoded again to make these edits of a movie lasting `whole`, keeping
        /// `range` of it. A trim falls between key frames, a smaller size has fewer pixels, and color
        /// adjustments/filters change pixel values, so all re-encode; a quality other than Medium asks for it.
        /// The sound alone is changed with the picture copied.
        func encodesVideo(keeping range: CMTimeRange, of whole: CMTimeRange) -> Bool {
            range != whole || clampedScale < 1 || quality != .medium || !adjustments.isIdentity
        }
    }

    /// Writes the movie at `source` with `edits` as an MP4 at `destination` (replacing anything there), or as a
    /// QuickTime movie when `destination` ends in .mov.
    ///
    /// The video is encoded again only when the movie is trimmed, made smaller, given another quality, or color-adjusted;
    /// leaving out the sound alone copies the video as it is. Encoding again keeps the codec (H.264 unless the movie was
    /// HEVC) and the recorder's quality, and runs as fast as the encoder goes. The last frame is written again just
    /// before the end, as the recorder does, so the video lasts as long as the part kept.
    @concurrent
    public static func export(
        _ source: URL,
        to destination: URL,
        edits: Edits,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Movie {
        try await export(source, to: destination, edits: edits, progress: progress, buffers: RecordingExportBuffers())
    }

    static func export(
        _ source: URL, to destination: URL, edits: Edits, progress: (@Sendable (Double) -> Void)? = nil,
        buffers: RecordingExportBuffers
    ) async throws -> Movie {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: source)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw FinishError.noVideo }
        let audioTracks = edits.keepsAudio ? try await asset.loadTracks(withMediaType: .audio) : []
        let whole = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
        let range = (edits.timeRange ?? whole).intersection(whole)
        guard range.duration.seconds > 0 else { throw FinishError.noVideo }
        let scale = edits.clampedScale
        let natural = try await videoTrack.load(.naturalSize)
        guard edits.encodesVideo(keeping: range, of: whole) else {
            return try await finish(
                source, to: destination, audio: edits.keepsAudio ? .all : .none, volume: edits.volume, progress: progress
            )
        }
        try Task.checkCancellation()

        let description = try await videoTrack.load(.formatDescriptions).first
        let isHEVC = description.map { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_HEVC } ?? false
        let nominal = try await videoTrack.load(.nominalFrameRate)
        let format = RecordingFormat.choose(
            width: Int((natural.width * scale).rounded()), height: Int((natural.height * scale).rounded()),
            framesPerSecond: nominal > 1 ? min(Int(nominal.rounded()), 120) : 60, quality: edits.quality.videoQuality, prefersHEVC: isHEVC
        )

        let appliesColor = !edits.adjustments.isIdentity
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: appliesColor
                ? kCVPixelFormatType_32BGRA
                : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        reader.add(videoOutput)
        var audioOutput: AVAssetReaderOutput?
        if !audioTracks.isEmpty {
            let output = mixedOutput(of: audioTracks, mix: audioMix(for: audioTracks, volume: edits.volume))
            reader.add(output)
            audioOutput = output
        }

        try? FileManager.default.removeItem(at: destination)
        let writer = try AVAssetWriter(outputURL: destination, fileType: fileType(for: destination))
        writer.shouldOptimizeForNetworkUse = true
        var videoSettings = format.videoSettings(realTime: false)
        // Frames come at the recording's size and are scaled to the new one as they are encoded.
        videoSettings[AVVideoScalingModeKey] = AVVideoScalingModeResize
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.transform = try await videoTrack.load(.preferredTransform)
        let naturalWidth = max(2, Int(natural.width.rounded()))
        let naturalHeight = max(2, Int(natural.height.rounded()))
        let pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor? = appliesColor
            ? AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: videoInput,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: naturalWidth,
                    kCVPixelBufferHeightKey as String: naturalHeight,
                ]
            )
            : nil
        try add(videoInput, to: writer)
        let audioInput = audioOutput.map { _ in AVAssetWriterInput(mediaType: .audio, outputSettings: RecordingAudio.settings(channels: 2)) }
        if let audioInput { try add(audioInput, to: writer) }

        // Samples move to the part's own time. The frame showing when the part begins comes first, a little
        // before it: it starts the movie. Times must keep increasing.
        let start = range.start
        let length = range.duration
        let interval = format.frameInterval
        // All timing and last-frame state is local to the video pump's serial queue.
        var lastTime: CMTime?
        func presentationTime(_ sample: CMSampleBuffer) -> CMTime? {
            let time = max(sample.presentationTimeStamp - start, .zero)
            guard time < length, lastTime.map({ time > $0 }) ?? true else { return nil }
            lastTime = time
            return time
        }
        let report = sampleProgress(totalSeconds: length.seconds, report: progress)
        let videoPump: Pump
        if let adaptor = pixelBufferAdaptor {
            var last: CVPixelBuffer?
            func append(_ pixels: CVPixelBuffer, at time: CMTime) throws {
                guard adaptor.append(pixels, withPresentationTime: time) else {
                    throw FinishError.writingFailed("Could not append a filtered frame")
                }
            }
            videoPump = Pump(output: videoOutput, input: videoInput, label: "edit.filteredVideo") { sample in
                guard let source = sample.imageBuffer, let time = presentationTime(sample) else { return }
                guard let rendered = buffers.render(source, adjustments: edits.adjustments, pool: adaptor.pixelBufferPool) else {
                    throw FinishError.writingFailed("Could not render a filtered frame")
                }
                try append(rendered, at: time)
                last = rendered
                report?(time)
            } end: {
                if let last, let lastTime, length - interval > lastTime { try append(last, at: length - interval) }
            }
        } else {
            videoPump = Pump(
                output: videoOutput, input: videoInput, label: "edit.video",
                transform: { sample in
                    guard let time = presentationTime(sample) else { return nil }
                    return try retime(sample, to: time)
                },
                ending: { last in
                    // The last frame again a frame before the end, for a frame's length.
                    let time = length - interval
                    guard time > last.presentationTimeStamp else { return nil }
                    return try retime(last, to: time, duration: interval)
                },
                onSample: report
            )
        }
        let audioPump = audioOutput.flatMap { output in
            audioInput.map { input in
                Pump(output: output, input: input, label: "edit.audio", transform: { sample in
                    let time = sample.presentationTimeStamp - start
                    guard time >= .zero, time < length else { return nil }
                    return try retime(sample, to: time)
                })
            }
        }
        return try await write(
            video: videoPump, audio: audioPump, from: reader, with: writer, endingAt: length, to: destination,
            pixelWidth: format.width, pixelHeight: format.height, progress: progress
        )
    }

    private static func retime(_ sample: CMSampleBuffer, to time: CMTime, duration: CMTime? = nil) throws -> CMSampleBuffer {
        guard let copy = RecordingWriter.retimed(sample, to: time, duration: duration) else {
            throw FinishError.writingFailed("Could not retime a sample")
        }
        return copy
    }
}

extension RecordingQuality {
    /// The encoder's constant quality, from 0 to 1. Medium is the quality recordings are made at; Low is
    /// Studio's smaller file, and High its best quality (Docs/perf.md, "Studio movie quality").
    var videoQuality: Double {
        switch self {
        case .high: 0.8
        case .medium: RecordingFormat.standardQuality
        case .low: 0.45
        }
    }
}
