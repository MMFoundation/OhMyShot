import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import OMSCore

extension RecordingFinisher {
    /// Make a new movie for Continue Recording. A new selection can have a different aspect ratio,
    /// orientation, codec or audio source. Keep the first canvas and fit the second take inside it.
    @concurrent
    public static func join(
        _ first: URL, with second: URL, to destination: URL
    ) async throws -> (movie: Movie, continuationStart: TimeInterval) {
        let files = FileManager.default
        guard destination.isFileURL, !files.fileExists(atPath: destination.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        guard let original = RegularFileStamp(first), let next = RegularFileStamp(second) else {
            throw CocoaError(.fileReadUnknown)
        }
        try Task.checkCancellation()
        let timeline = AVMutableComposition()
        let start = try await appendMovie(first, to: timeline, at: .zero)
        let end = try await appendMovie(second, to: timeline, at: start.range.end)
        let folder = destination.deletingLastPathComponent().appending(path: ".continue-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        let temporary = folder.appending(path: "joined.mp4")
        try Task.checkCancellation()
        try await writeTakes([start, end], in: timeline, to: temporary)
        let result = try await checkedMovie(
            at: temporary, destination: destination, duration: end.range.end, expectedAudio: start.hasAudio || end.hasAudio
        )
        try Task.checkCancellation()
        guard RegularFileStamp(first) == original, RegularFileStamp(second) == next else { throw CocoaError(.fileReadUnknown) }
        try files.moveItem(at: temporary, to: destination)
        // The first video track can end before the asset's last audio packet. Subtitles for
        // the new take must follow the actual edit point, even if History rounded the duration.
        return (result, end.range.start.seconds)
    }

    private struct Take {
        let track: CMPersistentTrackID
        let range: CMTimeRange
        let transform: CGAffineTransform
        let bounds: CGRect
        let fps: Int32
        let hasAudio: Bool

        var canvas: CGSize {
            CGSize(width: (bounds.width / 2).rounded(.up) * 2, height: (bounds.height / 2).rounded(.up) * 2)
        }

        func fit(to size: CGSize) -> CGAffineTransform {
            let factor = min(size.width / bounds.width, size.height / bounds.height)
            let x = (size.width - bounds.width * factor) / 2
            let y = (size.height - bounds.height * factor) / 2
            return transform
                .concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
                .concatenating(CGAffineTransform(scaleX: factor, y: factor))
                .concatenating(CGAffineTransform(translationX: x, y: y))
        }
    }

    private static func appendMovie(_ url: URL, to timeline: AVMutableComposition, at offset: CMTime) async throws -> Take {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let source = try await asset.loadTracks(withMediaType: .video).first,
              let video = timeline.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw FinishError.noVideo }
        let (natural, transform, range, rate) = try await source.load(.naturalSize, .preferredTransform, .timeRange, .nominalFrameRate)
        let bounds = CGRect(origin: .zero, size: natural).applying(transform).standardized
        guard range.start.isNumeric, range.duration.isNumeric, range.duration > .zero, !bounds.isEmpty,
              bounds.width.isFinite, bounds.height.isFinite, rate.isFinite else { throw FinishError.noVideo }
        try video.insertTimeRange(range, of: source, at: offset)
        var hasAudio = false
        // Preserve silence before a late microphone start and when only one take has sound.
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let sound = try await track.load(.timeRange).intersection(range)
            guard sound.duration.isNumeric, sound.duration > .zero else { continue }
            guard let audio = timeline.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw FinishError.noAudio }
            try audio.insertTimeRange(sound, of: track, at: offset + (sound.start - range.start))
            hasAudio = true
        }
        return Take(track: video.trackID, range: CMTimeRange(start: offset, duration: range.duration),
                    transform: transform, bounds: bounds, fps: Int32(min(max(rate.rounded(), 30), 120)), hasAudio: hasAudio)
    }

    private static func composition(for takes: [Take], size: CGSize, fps: Int32) -> AVVideoComposition {
        let interval = CMTime(value: 1, timescale: fps)
        if #available(macOS 26, *) {
            let instructions = takes.map { take in
                var layer = AVVideoCompositionLayerInstruction.Configuration(trackID: take.track)
                layer.setTransform(take.fit(to: size), at: take.range.start)
                return AVVideoCompositionInstruction(configuration: .init(
                    backgroundColor: .black, layerInstructions: [.init(configuration: layer)], timeRange: take.range
                ))
            }
            return AVVideoComposition(configuration: .init(frameDuration: interval, instructions: instructions, renderSize: size))
        } else {
            let output = AVMutableVideoComposition()
            output.renderSize = size
            output.frameDuration = interval
            output.instructions = takes.map { take in
                let layer = AVMutableVideoCompositionLayerInstruction()
                layer.trackID = take.track
                layer.setTransform(take.fit(to: size), at: take.range.start)
                let instruction = AVMutableVideoCompositionInstruction()
                instruction.backgroundColor = .black
                instruction.layerInstructions = [layer]
                instruction.timeRange = take.range
                return instruction
            }
            return output
        }
    }

    /// Export sessions can stop at the last encoded timestamp rather than the end of a still frame.
    /// Use the recorder's writer and an explicit end time for both tracks.
    private static func writeTakes(_ takes: [Take], in timeline: AVMutableComposition, to url: URL) async throws {
        guard let size = takes.first?.canvas, let last = takes.last, let fps = takes.map(\.fps).max(),
              let width = Int(exactly: size.width), let height = Int(exactly: size.height) else { throw FinishError.noVideo }
        let video = composition(for: takes, size: size, fps: fps)
        try await renderMovie(timeline, composition: video, width: width, height: height, fps: Int(fps),
                              lastStart: last.range.start, to: url)
    }

    static func renderMovie(
        _ timeline: AVMutableComposition, composition: AVVideoComposition,
        width: Int, height: Int, fps: Int, lastStart: CMTime = .zero, to url: URL
    ) async throws {
        let reader = try AVAssetReader(asset: timeline)
        let video = AVAssetReaderVideoCompositionOutput(videoTracks: timeline.tracks(withMediaType: .video), videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        video.videoComposition = composition
        guard reader.canAdd(video) else { throw FinishError.noVideo }
        reader.add(video)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let format = RecordingFormat.choose(width: width, height: height, framesPerSecond: fps)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: format.videoSettings(realTime: false))
        try add(input, to: writer)
        let tracks = timeline.tracks(withMediaType: .audio)
        var audio: Pump?
        if !tracks.isEmpty {
            let sound = mixedOutput(of: tracks, mix: nil)
            guard reader.canAdd(sound) else { throw FinishError.noAudio }
            reader.add(sound)
            let output = AVAssetWriterInput(mediaType: .audio, outputSettings: RecordingAudio.settings(channels: 2))
            try add(output, to: writer)
            audio = Pump(output: sound, input: output, label: "render.audio")
        }
        let interval = format.frameInterval, final = timeline.duration - interval
        let pump = Pump(output: video, input: input, label: "render.video", ending: { sample in
            guard sample.presentationTimeStamp >= lastStart else { throw FinishError.noVideo }
            guard sample.presentationTimeStamp < final else { return nil }
            guard let repeated = RecordingWriter.retimed(sample, to: final, duration: interval) else {
                throw FinishError.writingFailed("Could not extend the final frame")
            }
            return repeated
        })
        _ = try await write(video: pump, audio: audio, from: reader, with: writer, endingAt: timeline.duration,
                            to: url, pixelWidth: format.width, pixelHeight: format.height)
    }

    static func checkedMovie(at url: URL, destination: URL, duration: CMTime, expectedAudio: Bool) async throws -> Movie {
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first,
              let file = RegularFileStamp(url), file.size > 0 else { throw FinishError.noVideo }
        let (size, range) = try await video.load(.naturalSize, .timeRange)
        let length = try await asset.load(.duration)
        let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        guard !expectedAudio || hasAudio else { throw FinishError.noAudio }
        guard length.isNumeric, abs(length.seconds - duration.seconds) < 0.15,
              abs(range.duration.seconds - duration.seconds) < 0.15 else { throw FinishError.readingFailed("Incomplete rendered movie") }
        return Movie(url: destination, duration: length.seconds, pixelWidth: Int(size.width), pixelHeight: Int(size.height),
                     byteCount: file.size, hasAudio: hasAudio)
    }
}
