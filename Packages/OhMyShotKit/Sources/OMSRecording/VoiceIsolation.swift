import AudioToolbox
import AVFoundation
import CoreMedia
import Foundation

/// Apple's voice isolation, the effect behind Mic Mode's Voice Isolation, run over a recording's microphone once it is
/// recorded: the voice is kept, and what is around it (a fan, typing, a room's hum) is taken away. The Mac's own sound is
/// left as it was.
///
/// It is the system's sound isolation effect (`kAudioUnitSubType_AUSoundIsolation`, macOS 13) set to isolate a voice at
/// its highest quality (`kAUSoundIsolationSoundType_HighQualityVoice`, macOS 15), run offline, many times faster than
/// the sound plays. Run live instead, through voice processing on the microphone, the app would take the microphone from
/// the stream and change how it sounds in every other app meanwhile. The effect hands each sample back `latency` later
/// (about 90 ms): that much at its start is dropped, and its end drawn out of it with silence, so the voice stays in
/// step with the picture and the Mac's sound to the sample.
public enum VoiceIsolation {
    static let description = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0
    )

    /// Whether this Mac has the effect.
    public static var isAvailable: Bool {
        !AVAudioUnitComponentManager.shared().components(matching: description).isEmpty
    }

    public enum IsolationError: Error, Equatable {
        case unavailable
        case renderingFailed(String)
        case readingFailed(String)
        case writingFailed(String)
    }

    /// The channels of each of a recording's audio tracks, in order, tell which is the microphone: the recorder writes
    /// the Mac's sound in stereo and the microphone in mono. Nil when none is.
    static func microphoneIndex(ofTracksWithChannels channels: [Int]) -> Int? {
        channels.lastIndex(of: 1)
    }

    /// Isolates the voice in the microphone's track of the movie at `url`, the movie written while recording, keeping its
    /// other tracks as they were, in their order. The movie is written again at `scratch` and put in place of the old one
    /// once whole; on failure `url` is left as it was. Returns false, changing nothing, when the movie has no microphone.
    @concurrent
    public static func isolate(movieAt url: URL, using scratch: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> Bool {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        var channels: [Int] = []
        for track in audioTracks {
            let description = try await track.load(.formatDescriptions).first
            channels.append(Int(description.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame } ?? 0))
        }
        guard let microphoneIndex = microphoneIndex(ofTracksWithChannels: channels) else { return false }
        guard isAvailable else { throw IsolationError.unavailable }
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let duration = try await asset.load(.duration)

        let reader = try AVAssetReader(asset: asset)
        try? FileManager.default.removeItem(at: scratch)
        let writer = try AVAssetWriter(outputURL: scratch, fileType: .mov)
        var pumps: [Pump] = []
        for track in videoTracks {
            pumps.append(try await copying(track, from: reader, to: writer))
        }
        var isolated: IsolatedStream?
        for (index, track) in audioTracks.enumerated() {
            if index == microphoneIndex {
                let (pump, stream) = try isolating(track, from: reader, to: writer, duration: duration, progress: progress)
                pumps.append(pump)
                isolated = stream
            } else {
                pumps.append(try await copying(track, from: reader, to: writer))
            }
        }

        guard reader.startReading() else { throw IsolationError.readingFailed(String(describing: reader.error)) }
        guard writer.startWriting() else { throw IsolationError.writingFailed(String(describing: writer.error)) }
        writer.startSession(atSourceTime: .zero)
        // All at once: the writer interleaves the tracks and waits for whichever is behind.
        let running = pumps
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                for pump in running { group.addTask { await pump.run() } }
            }
        } onCancel: {
            running.forEach { $0.cancel() }
        }
        if Task.isCancelled {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: scratch)
            throw CancellationError()
        }
        guard reader.status != .failed else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: scratch)
            throw IsolationError.readingFailed(String(describing: reader.error))
        }
        // An effect that failed part of the way left the rest of the voice out: the movie stays as it was recorded.
        if let failure = isolated?.problem {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: scratch)
            throw IsolationError.renderingFailed(failure)
        }
        writer.endSession(atSourceTime: duration)
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: scratch)
            throw IsolationError.writingFailed(String(describing: writer.error))
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: scratch)
        progress?(1)
        return true
    }

    /// A pump copying `track` as it was encoded.
    private static func copying(_ track: AVAssetTrack, from reader: AVAssetReader, to writer: AVAssetWriter) async throws -> Pump {
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        let input = AVAssetWriterInput(
            mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: try await track.load(.formatDescriptions).first
        )
        if track.mediaType == .video { input.transform = try await track.load(.preferredTransform) }
        try RecordingFinisher.add(input, to: writer)
        return Pump(output: output, input: input, label: "voice.copy")
    }

    /// A pump reading the microphone's `track` as samples from the movie's start, isolating the voice in them, and
    /// encoding them again as the recorder does.
    private static func isolating(
        _ track: AVAssetTrack, from reader: AVAssetReader, to writer: AVAssetWriter, duration: CMTime,
        progress: (@Sendable (Double) -> Void)?
    ) throws -> (Pump, IsolatedStream) {
        // A mix of the one track renders silence where it has none, so the samples run on from the movie's start.
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: VoiceIsolator.readingSettings)
        reader.add(output)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: RecordingAudio.settings(channels: 1))
        try RecordingFinisher.add(input, to: writer)
        let isolator = try VoiceIsolator()
        let stream = IsolatedStream(isolator: isolator)
        let pump = Pump(
            output: output, input: input, label: "voice.isolate",
            transform: { stream.isolate($0) },
            ending: { _ in stream.finish() },
            onSample: RecordingFinisher.sampleProgress(totalSeconds: duration.seconds, report: progress)
        )
        return (pump, stream)
    }
}

/// The effect run offline: given a recording's microphone in order, as many samples as it is given come back, each from
/// the effect `latency` after it went in, so what comes out lines up with what went in.
final class VoiceIsolator {
    static let sampleRate = Double(RecordingAudio.sampleRate)
    static let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
    /// What the movie's microphone is read as: the effect's own format, samples of one channel as floats.
    static var readingSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
    }
    private static let slice: AVAudioFrameCount = 4_096

    private let engine = AVAudioEngine()
    private let effect: AVAudioUnitEffect
    /// How many samples later the effect hands each one back.
    let latency: Int
    private let rendered: AVAudioPCMBuffer
    private let feed: Feed
    /// What comes out before the first sample given, still to be dropped.
    private var leading: Int

    init() throws {
        effect = AVAudioUnitEffect(audioComponentDescription: VoiceIsolation.description)
        guard let sound = effect.auAudioUnit.parameterTree?.parameter(withAddress: AUParameterAddress(kAUSoundIsolationParam_SoundToIsolate)) else {
            throw VoiceIsolation.IsolationError.unavailable
        }
        sound.value = AUValue(kAUSoundIsolationSoundType_HighQualityVoice)
        guard let rendered = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: Self.slice),
              let supplied = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: Self.slice) else {
            throw VoiceIsolation.IsolationError.renderingFailed("no room for the samples")
        }
        self.rendered = rendered
        let feed = Feed(buffer: supplied)
        self.feed = feed
        engine.attach(effect)
        try engine.enableManualRenderingMode(.offline, format: Self.format, maximumFrameCount: Self.slice)
        // Asked for samples while rendering, on this thread; the effect never asks for more than it renders.
        let accepted = engine.inputNode.setManualRenderingInputPCMFormat(Self.format) { frames in feed.supply(Int(frames)) }
        guard accepted else { throw VoiceIsolation.IsolationError.renderingFailed("the input refused the format") }
        engine.connect(engine.inputNode, to: effect, format: Self.format)
        engine.connect(effect, to: engine.mainMixerNode, format: Self.format)
        try engine.start()
        // Known once the effect is ready to render.
        latency = max(0, Int((effect.auAudioUnit.latency * Self.sampleRate).rounded()))
        leading = latency
    }

    deinit {
        engine.stop()
    }

    /// Runs `samples` through the effect, and returns what comes out of it for the samples given so far, its delay taken off.
    func process(_ samples: UnsafeBufferPointer<Float>) throws -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(samples.count)
        var offset = 0
        while offset < samples.count {
            let count = min(Int(Self.slice), samples.count - offset)
            feed.give(samples[offset..<(offset + count)])
            try render(count, into: &out)
            offset += count
        }
        return out
    }

    /// What the effect still holds of the samples given, drawn out of it with silence.
    func finish() throws -> [Float] {
        var out: [Float] = []
        var remaining = latency
        while remaining > 0 {
            let count = min(Int(Self.slice), remaining)
            feed.give(repeatElement(0, count: count))
            try render(count, into: &out)
            remaining -= count
        }
        return out
    }

    private func render(_ count: Int, into out: inout [Float]) throws {
        let status = try engine.renderOffline(AVAudioFrameCount(count), to: rendered)
        guard status == .success else { throw VoiceIsolation.IsolationError.renderingFailed("status \(status.rawValue)") }
        let frames = Int(rendered.frameLength)
        let dropped = min(leading, frames)
        leading -= dropped
        if frames > dropped, let channel = rendered.floatChannelData?[0] {
            out.append(contentsOf: UnsafeBufferPointer(start: channel + dropped, count: frames - dropped))
        }
    }

    /// The samples given to the effect and not yet taken by it. Touched only while rendering, on the thread rendering.
    private final class Feed: @unchecked Sendable {
        private let buffer: AVAudioPCMBuffer
        private var waiting: [Float] = []
        private var start = 0

        init(buffer: AVAudioPCMBuffer) {
            self.buffer = buffer
        }

        func give(_ samples: some Collection<Float>) {
            if start == waiting.count {
                waiting.removeAll(keepingCapacity: true)
                start = 0
            }
            waiting.append(contentsOf: samples)
        }

        /// The next `frames` samples given, for the effect; silence past them, which it never asks for.
        func supply(_ frames: Int) -> UnsafePointer<AudioBufferList>? {
            let count = min(frames, Int(buffer.frameCapacity))
            guard let channel = buffer.floatChannelData?[0] else { return nil }
            let available = min(count, waiting.count - start)
            waiting.withUnsafeBufferPointer { samples in
                if available > 0 { channel.update(from: samples.baseAddress! + start, count: available) }
            }
            if count > available { (channel + available).update(repeating: 0, count: count - available) }
            start += available
            buffer.frameLength = AVAudioFrameCount(count)
            return UnsafePointer(buffer.audioBufferList)
        }
    }
}

/// The microphone's samples as the movie's reader hands them over, through a `VoiceIsolator`, as sample buffers placed
/// one after another from the first one's time: a gap between two is filled with silence, so none moves.
final class IsolatedStream {
    private let isolator: VoiceIsolator
    /// Where the next sample in goes, and the next out, in samples from the movie's start.
    private var nextIn: Int64?
    private var nextOut: Int64 = 0
    /// Why the effect failed, when it did.
    private var failure: String?
    /// How many samples have come out.
    private var written = 0

    /// Why the voice could not be isolated, once the samples have all gone through: the effect failed, or the microphone
    /// ended before anything came out of it.
    var problem: String? {
        failure ?? (nextIn != nil && written == 0 ? "shorter than the effect's delay" : nil)
    }

    init(isolator: VoiceIsolator) {
        self.isolator = isolator
    }

    /// The isolated samples for `sample` (one channel of floats); nil when there are none yet, or the effect failed, when
    /// the rest is passed over and `problem` says why.
    func isolate(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
        guard failure == nil, let samples = Self.floats(of: sample) else { return nil }
        let start = Self.position(of: sample.presentationTimeStamp)
        do {
            var out: [Float] = []
            if let nextIn, start > nextIn {
                let silence = [Float](repeating: 0, count: Int(start - nextIn))
                out += try silence.withUnsafeBufferPointer { try isolator.process($0) }
            }
            if nextIn == nil { nextOut = start }
            nextIn = max(nextIn ?? start, start) + Int64(samples.count)
            out += try samples.withUnsafeBufferPointer { try isolator.process($0) }
            return buffer(of: out)
        } catch {
            failure = String(describing: error)
            return nil
        }
    }

    /// The effect's last samples, once the microphone's have all gone in.
    func finish() -> CMSampleBuffer? {
        guard failure == nil, nextIn != nil else { return nil }
        do {
            return buffer(of: try isolator.finish())
        } catch {
            failure = String(describing: error)
            return nil
        }
    }

    private func buffer(of samples: [Float]) -> CMSampleBuffer? {
        guard !samples.isEmpty else { return nil }
        let time = CMTime(value: nextOut, timescale: CMTimeScale(VoiceIsolator.sampleRate))
        nextOut += Int64(samples.count)
        written += samples.count
        return Self.sampleBuffer(of: samples, at: time)
    }

    private static func position(of time: CMTime) -> Int64 {
        guard time.isNumeric else { return 0 }
        return Int64((time.seconds * VoiceIsolator.sampleRate).rounded())
    }

    /// The samples of one channel of floats `sample` holds.
    static func floats(of sample: CMSampleBuffer) -> [Float]? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let count = CMSampleBufferGetNumSamples(sample)
        let length = CMBlockBufferGetDataLength(block)
        guard count > 0, length >= count * MemoryLayout<Float>.size else { return nil }
        var samples = [Float](repeating: 0, count: count)
        let status = samples.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: bytes.baseAddress!)
        }
        return status == kCMBlockBufferNoErr ? samples : nil
    }

    /// One channel of float samples at the recorder's rate, presented at `time`.
    static func sampleBuffer(of samples: [Float], at time: CMTime) -> CMSampleBuffer? {
        var format = AudioStreamBasicDescription(
            mSampleRate: VoiceIsolator.sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        var description: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &format, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
            formatDescriptionOut: &description
        ) == noErr, let description else { return nil }
        let length = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else { return nil }
        let copied = samples.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }
        var sample: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: description, sampleCount: samples.count,
            presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &sample
        )
        return status == noErr ? sample : nil
    }
}
