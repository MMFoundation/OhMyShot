import AVFoundation
import CoreMedia
import Foundation
import OMSCore
import Synchronization

/// Makes the file a recording is kept as from the movie written while recording: an MP4, which every player
/// and upload form takes, with one audio track.
///
/// The video is copied as it was encoded, never encoded again, so finishing takes about as long as reading
/// the file. Audio recorded in one track is copied too; the system's sound and the microphone, recorded in
/// tracks of their own, are mixed into one, since most players play only a file's first audio track. A recording
/// of sound alone is kept the same way, as an M4A.
public enum RecordingFinisher {
    public struct Movie: Equatable, Sendable {
        public let url: URL
        public let duration: TimeInterval
        /// The size it is shown at: a movie from a phone held upright is encoded on its side and turned as it plays.
        /// None for sound alone.
        public let pixelWidth: Int
        public let pixelHeight: Int
        public let byteCount: Int
        public let hasAudio: Bool
    }

    public enum FinishError: Error, Equatable {
        case noVideo
        case noAudio
        case readingFailed(String)
        case writingFailed(String)
    }

    /// Which of a movie's audio tracks the finished file keeps, by their place among its audio tracks; more
    /// than one are mixed into one.
    public enum AudioTracks: Equatable, Sendable {
        case all
        case none
        case only([Int])

        /// The tracks a clip saved from the replay keeps for `sound`, when its tracks hold `buffered`, in order.
        public static func keeping(_ sound: ReplaySound, of buffered: [RecordingWriter.Track]) -> AudioTracks {
            let kept = buffered.indices.filter { index in
                switch buffered[index] {
                case .systemAudio: sound.keepsSystem
                case .microphone: sound.keepsMicrophone
                }
            }
            return kept.count == buffered.count ? .all : kept.isEmpty ? .none : .only(kept)
        }
    }

    /// The audio mix that plays `tracks` at `volume`, or nil at full volume, which needs none.
    static func audioMix(for tracks: [AVAssetTrack], volume: Double) -> AVAudioMix? {
        guard !RecordingVolume.isFull(volume), !tracks.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = tracks.map { track in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.setVolume(Float(max(volume, 0)), at: .zero)
            return parameters
        }
        return mix
    }

    /// Writes the movie at `source` as an MP4 at `destination` (replacing anything there), or as a QuickTime movie
    /// when `destination` ends in .mov, its index first so it starts playing before it has all loaded, with the audio
    /// tracks `audio` keeps, at `volume` against their own. `source` is left as it is.
    ///
    /// Sound at full volume is copied as it was encoded when it is one track; at a lower volume, or mixed from
    /// more tracks, it is decoded and encoded again.
    @concurrent
    public static func finish(
        _ source: URL,
        to destination: URL,
        audio: AudioTracks = .all,
        volume: Double = 1,
        keepingLast seconds: TimeInterval? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Movie {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: source)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw FinishError.noVideo }
        let allAudio = try await asset.loadTracks(withMediaType: .audio)
        let audioTracks: [AVAssetTrack] = switch audio {
        case .all: allAudio
        case .none: []
        case .only(let indices): indices.filter(allAudio.indices.contains).map { allAudio[$0] }
        }
        let duration = try await asset.load(.duration)
        let start: CMTime = if let seconds, seconds > 0, seconds < duration.seconds {
            max(.zero, duration - CMTime(seconds: seconds, preferredTimescale: 600))
        } else { .zero }
        let size = try await videoTrack.load(.naturalSize)
        try Task.checkCancellation()

        let reader = try AVAssetReader(asset: asset)
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        videoOutput.alwaysCopiesSampleData = false
        reader.add(videoOutput)

        let sound = try await audioTrack(audioTracks, volume: volume)
        if let sound { reader.add(sound.output) }

        try? FileManager.default.removeItem(at: destination)
        let writer = try AVAssetWriter(outputURL: destination, fileType: fileType(for: destination))
        writer.shouldOptimizeForNetworkUse = true
        let videoInput = AVAssetWriterInput(
            mediaType: .video, outputSettings: nil, sourceFormatHint: try await videoTrack.load(.formatDescriptions).first
        )
        videoInput.transform = try await videoTrack.load(.preferredTransform)
        try add(videoInput, to: writer)
        if let sound { try add(sound.input, to: writer) }

        let videoPump = Pump(
            output: videoOutput, input: videoInput, label: "video",
            onSample: sampleProgress(totalSeconds: duration.seconds, report: progress)
        )
        let audioPump = sound.map { Pump(output: $0.output, input: $0.input, label: "audio") }
        return try await write(
            video: videoPump, audio: audioPump, from: reader, with: writer, startingAt: start, endingAt: duration, to: destination,
            pixelWidth: Int(size.width.rounded()), pixelHeight: Int(size.height.rounded()), progress: progress
        )
    }

    /// Writes the sound of the movie at `source`, a recording of sound alone, as an M4A at `destination` (replacing
    /// anything there): one track, copied as it was encoded, or the system's sound and the microphone mixed into one,
    /// in stereo. `source` is left as it is.
    @concurrent
    public static func finishSound(_ source: URL, to destination: URL) async throws -> Movie {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let sound = try await audioTrack(tracks, volume: 1) else { throw FinishError.noAudio }
        let duration = try await asset.load(.duration)
        let reader = try AVAssetReader(asset: asset)
        reader.add(sound.output)

        try? FileManager.default.removeItem(at: destination)
        let writer = try AVAssetWriter(outputURL: destination, fileType: .m4a)
        writer.shouldOptimizeForNetworkUse = true
        try add(sound.input, to: writer)
        return try await write(
            video: nil, audio: Pump(output: sound.output, input: sound.input, label: "sound"), from: reader, with: writer, endingAt: duration,
            to: destination, pixelWidth: 0, pixelHeight: 0
        )
    }

    /// A single track at full volume can pass straight through. Anything else needs mixing to stereo AAC.
    private static func audioTrack(
        _ tracks: [AVAssetTrack], volume: Double
    ) async throws -> (output: AVAssetReaderOutput, input: AVAssetWriterInput)? {
        guard !tracks.isEmpty else { return nil }
        let mix = audioMix(for: tracks, volume: volume)
        if tracks.count == 1, mix == nil {
            let copy = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: nil)
            copy.alwaysCopiesSampleData = false
            let hint = try await tracks[0].load(.formatDescriptions).first
            return (copy, AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint))
        }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: RecordingAudio.settings(channels: 2))
        return (mixedOutput(of: tracks, mix: mix), input)
    }

    /// The container a movie written at `destination` takes: a QuickTime movie for .mov, which holds whatever a movie
    /// opened from Finder was encoded with, such as ProRes; an MP4 for anything else.
    static func fileType(for destination: URL) -> AVFileType {
        destination.pathExtension.lowercased() == "mov" ? .mov : .mp4
    }

    /// Adds `input` to `writer`, or throws when its container can't hold the track, as an MP4 can't hold ProRes.
    static func add(_ input: AVAssetWriterInput, to writer: AVAssetWriter) throws {
        guard writer.canAdd(input) else {
            throw FinishError.writingFailed("An \(writer.outputFileType.rawValue) file can't hold this \(input.mediaType.rawValue) track")
        }
        writer.add(input)
    }

    /// A reader output mixing `tracks` into one, played with `mix`: stereo 32-bit float PCM at the recorder's sample
    /// rate, to be encoded again.
    static func mixedOutput(of tracks: [AVAssetTrack], mix: AVAudioMix?) -> AVAssetReaderAudioMixOutput {
        let settings = RecordingAudio.pcmSettings(channels: 2, sampleRate: RecordingAudio.sampleRate)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        output.audioMix = mix
        return output
    }

    /// Maps written video timestamps to monotonically increasing progress values in `0...0.99`, throttled to
    /// ~1% steps so progress observers stay responsive without flooding.
    static func sampleProgress(
        totalSeconds: Double,
        report: (@Sendable (Double) -> Void)?
    ) -> (@Sendable (CMTime) -> Void)? {
        guard let report else { return nil }
        let total = max(totalSeconds, 0.001)
        let lastReported = Mutex<Double>(-1)
        return { time in
            let fraction = min(max(time.seconds / total, 0), 0.99)
            let shouldReport = lastReported.withLock { last in
                guard last < 0 || fraction >= last + 0.01 else { return false }
                last = fraction
                return true
            }
            if shouldReport { report(fraction) }
        }
    }

    /// Runs the pumps, ends the movie `end` into it, and says what was written at `destination`, the writer's file.
    static func write(
        video: Pump?, audio: Pump?, from reader: AVAssetReader, with writer: AVAssetWriter,
        startingAt start: CMTime = .zero, endingAt end: CMTime, to destination: URL,
        pixelWidth: Int, pixelHeight: Int, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Movie {
        do {
            try Task.checkCancellation()
            guard reader.startReading() else { throw FinishError.readingFailed(String(describing: reader.error)) }
            guard writer.startWriting() else { throw FinishError.writingFailed(String(describing: writer.error)) }
            writer.startSession(atSourceTime: start)

            try await Pump.run([video, audio].compactMap { $0 })
            guard reader.status != .failed else { throw FinishError.readingFailed(String(describing: reader.error)) }
            guard writer.status == .writing else { throw FinishError.writingFailed(String(describing: writer.error)) }
            writer.endSession(atSourceTime: end)
            await writer.finishWriting()
            try Task.checkCancellation()
            guard writer.status == .completed else { throw FinishError.writingFailed(String(describing: writer.error)) }
        } catch {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        progress?(1)
        let bytes = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let turn = writer.inputs.first { $0.mediaType == .video }?.transform ?? .identity
        let shown = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight).applying(turn)
        return Movie(
            url: destination, duration: (end - start).seconds, pixelWidth: Int(abs(shown.width).rounded()), pixelHeight: Int(abs(shown.height).rounded()),
            byteCount: bytes, hasAudio: audio != nil
        )
    }
}

/// One writer input and its reader output. The callbacks and continuation belong to the serial queue.
/// Cancellation also sets a synchronous flag so a continuously ready input can stop between samples.
final class Pump: @unchecked Sendable {
    private let output: AVAssetReaderOutput
    private let input: AVAssetWriterInput
    private let queue: DispatchQueue
    private let consume: (CMSampleBuffer) throws -> Void
    private let end: () throws -> Void
    private let cancelled = Mutex(false)
    private var continuation: CheckedContinuation<Void, any Error>?

    init(
        output: AVAssetReaderOutput, input: AVAssetWriterInput, label: String,
        consume: @escaping (CMSampleBuffer) throws -> Void, end: @escaping () throws -> Void
    ) {
        self.output = output
        self.input = input
        self.consume = consume
        self.end = end
        queue = DispatchQueue(label: "OhMyShot.finish.\(label)")
    }

    /// Copies samples directly, or transforms them first. A nil transformed sample is intentionally skipped.
    convenience init(
        output: AVAssetReaderOutput, input: AVAssetWriterInput, label: String,
        transform: ((CMSampleBuffer) throws -> CMSampleBuffer?)? = nil,
        ending: ((CMSampleBuffer) throws -> CMSampleBuffer?)? = nil,
        onSample: (@Sendable (CMTime) -> Void)? = nil
    ) {
        var last: CMSampleBuffer?
        func append(_ sample: CMSampleBuffer) throws {
            guard input.append(sample) else {
                throw RecordingFinisher.FinishError.writingFailed("Could not append a \(input.mediaType.rawValue) sample")
            }
        }
        self.init(output: output, input: input, label: label) { sample in
            guard let changed = try transform.map({ try $0(sample) }) ?? sample else { return }
            try append(changed)
            if ending != nil { last = changed }
            onSample?(changed.presentationTimeStamp)
        } end: {
            if let last, let final = try ending?(last) { try append(final) }
        }
    }

    /// The writer interleaves the tracks. A failure must cancel every sibling, even one waiting for more room.
    static func run(_ pumps: [Pump]) async throws {
        try await withThrowingDiscardingTaskGroup { group in
            for pump in pumps { group.addTask { try await pump.run() } }
        }
        try Task.checkCancellation()
    }

    private func run() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    self.continuation = continuation
                    guard !cancelled.withLock({ $0 }) else { return finish(.failure(CancellationError())) }
                    input.requestMediaDataWhenReady(on: queue) { [weak self] in self?.drain() }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            queue.async { [self] in finish(.failure(CancellationError())) }
        }
    }

    private func drain() {
        guard continuation != nil else { return }
        do {
            while !cancelled.withLock({ $0 }) {
                guard input.isReadyForMoreMediaData else { return }
                guard let sample = output.copyNextSampleBuffer() else {
                    try end()
                    input.markAsFinished()
                    return finish(.success(()))
                }
                // The reader also hands out markers that hold no media.
                guard sample.dataBuffer != nil || sample.imageBuffer != nil else { continue }
                try consume(sample)
            }
            throw CancellationError()
        } catch {
            finish(.failure(error))
        }
    }

    private func finish(_ result: Result<Void, any Error>) {
        let active = continuation
        continuation = nil
        active?.resume(with: result)
    }
}
