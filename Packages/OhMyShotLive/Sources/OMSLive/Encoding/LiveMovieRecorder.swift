import AVFoundation
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import Synchronization
import VideoToolbox

/// Records the program independently of the network connection. The caller owns the destination URL.
public final class LiveMovieRecorder: Sendable {
    private let queue: LiveEncodingQueue
    private let output: MovieOutput

    public init(url: URL, format: LiveFormat, audio: Bool) throws {
        guard format.isValid else { throw LiveEncodingError.invalidFormat }
        let target = try MovieOutput(url: url, format: format, audio: audio)
        output = target
        queue = LiveEncodingQueue(label: "org.ohmyshot.live.movie", target: target, format: format, audio: audio)
    }

    public var droppedFrames: Int { queue.droppedFrames }
    /// The subset of droppedFrames caused by the movie writer retaining its entire surface pool.
    public var surfaceDrops: Int { output.surfaceDrops }
    public var failed: Bool { queue.failed }

    public func append(video: LiveFrame, at seconds: Double) { queue.append(video: video, at: seconds) }
    public func append(audio: LivePCM, at seconds: Double) { queue.append(audio: audio, at: seconds) }
    public func finish() async throws { try await queue.finish() }
}

// The encoding queue owns the inputs and transfer session. Cross-queue statistics use the
// writer's atomic status and an independent counter.
private final class MovieOutput: LiveEncodingTarget, @unchecked Sendable {
    private let writer: AVAssetWriter
    private let destination: URL
    private let original: MovieIdentity
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput?
    private let pcm: CMAudioFormatDescription?
    private let frameInterval: CMTime
    private let surfaces: LiveMovieSurfaces
    private let busyFrames = Mutex(0)
    private var wroteVideo = false
    private var videoDescription: CMVideoFormatDescription?

    init(url: URL, format: LiveFormat, audio: Bool) throws {
        // Check symlinks too, including a dangling link. AVAssetWriter also refuses a file that
        // appears between this check and startWriting. Never remove an existing file to retry.
        var info = stat()
        guard url.isFileURL, url.withUnsafeFileSystemRepresentation({ path in
            guard let path else { return false }
            return lstat(path, &info) != 0 && errno == ENOENT
        }) else { throw LiveEncodingError.invalidDestination }
        surfaces = try LiveMovieSurfaces(format: format)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(value: 2, timescale: 1)
        frameInterval = format.frameInterval
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: format.bitrateKbps * 1_000,
            AVVideoExpectedSourceFrameRateKey: format.framesPerSecond,
            AVVideoMaxKeyFrameIntervalKey: 2 * format.framesPerSecond,
            AVVideoMaxKeyFrameIntervalDurationKey: 2.0,
            AVVideoAllowFrameReorderingKey: false,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            kVTCompressionPropertyKey_RealTime as String: true,
        ]
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: format.width, AVVideoHeightKey: format.height,
            AVVideoCompressionPropertiesKey: compression, AVVideoEncoderSpecificationKey: format.encoderSpecification,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: kCVImageBufferTransferFunction_sRGB as String,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        video = try Self.add(.video, to: writer, settings: settings)
        if audio {
            var layout = AudioChannelLayout()
            layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
            self.audio = try Self.add(.audio, to: writer, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: LivePCM.rate,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000,
                AVChannelLayoutKey: Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size),
            ])
            guard let input = LivePCM.encoderInputFormat else { throw LiveEncodingError.invalidAudio }
            pcm = input.formatDescription
        } else {
            self.audio = nil
            pcm = nil
        }
        guard writer.startWriting() else { throw LiveEncodingError.writer }
        writer.startSession(atSourceTime: .zero)
        guard let identity = MovieIdentity(url) else { throw LiveEncodingError.invalidDestination }
        original = identity
        destination = url
    }

    private static func add(_ type: AVMediaType, to writer: AVAssetWriter, settings: [String: Any]) throws -> AVAssetWriterInput {
        guard writer.canApply(outputSettings: settings, forMediaType: type) else { throw LiveEncodingError.writer }
        let input = AVAssetWriterInput(mediaType: type, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw LiveEncodingError.writer }
        writer.add(input)
        return input
    }

    var failed: Bool { writer.status == .failed }
    var surfaceDrops: Int { busyFrames.withLock { $0 } }

    func write(_ frame: LiveFrame, at time: CMTime) throws(LiveEncodingError) -> Bool {
        guard try ready(video, timeout: wroteVideo ? .milliseconds(10) : .milliseconds(500)) else {
            guard wroteVideo else { throw .videoEncoder }
            return false
        }
        guard let picture = try surfaces.copy(frame.buffer) else {
            busyFrames.withLock { $0 += 1 }
            return false
        }
        if videoDescription.map({ CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: picture) }) != true {
            guard CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: nil, imageBuffer: picture, formatDescriptionOut: &videoDescription
            ) == noErr else { throw .invalidFrame }
        }
        guard let videoDescription else { throw .invalidFrame }
        var timing = CMSampleTimingInfo(duration: frameInterval, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: picture, formatDescription: videoDescription,
            sampleTiming: &timing, sampleBufferOut: &sample
        ) == noErr, let sample, video.append(sample) else { throw .writer }
        wroteVideo = true
        return true
    }

    func write(_ samples: ArraySlice<Float>, at startFrame: Int64) throws(LiveEncodingError) {
        guard let audio, let pcm else { return }
        guard try ready(audio, timeout: .milliseconds(100)) else { throw .audioOverrun }
        let size = samples.count * MemoryLayout<Float>.stride
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == noErr, let block else { throw .audioEncoder }
        let status = samples.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: size)
        }
        var sample: CMSampleBuffer?
        let timestamp = CMTime(value: startFrame, timescale: CMTimeScale(LivePCM.rate))
        guard status == noErr, CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: pcm, sampleCount: samples.count / 2,
            presentationTimeStamp: timestamp, packetDescriptions: nil, sampleBufferOut: &sample
        ) == noErr, let sample, audio.append(sample) else { throw .writer }
    }

    // Permit short codec start-up and fragment flushes on this output's private worker only.
    private func ready(_ input: AVAssetWriterInput, timeout: Duration) throws(LiveEncodingError) -> Bool {
        let deadline = ContinuousClock.now + timeout
        while writer.status == .writing {
            if input.isReadyForMoreMediaData { return true }
            if ContinuousClock.now >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.001)
        }
        throw .writer
    }

    func close(_ completion: @escaping @Sendable (LiveEncodingError?) -> Void) {
        guard writer.status == .writing else { return completion(.writer) }
        video.markAsFinished()
        audio?.markAsFinished()
        let empty = !wroteVideo
        writer.finishWriting { [self] in
            if empty { return completion(.noVideo) }
            guard writer.status == .completed else { return completion(.writer) }
            // The writer keeps the open file descriptor after a rename. A successful flush
            // alone cannot tell us that the URL still points to the recording.
            completion(MovieIdentity(destination) == original ? nil : .invalidDestination)
        }
    }
}

private struct MovieIdentity: Equatable {
    let device: dev_t
    let inode: ino_t

    init?(_ url: URL) {
        var info = stat()
        guard url.withUnsafeFileSystemRepresentation({ path in
            guard let path else { return false }
            return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
        }) else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }
}

extension LivePCM {
    static var encoderInputFormat: AVAudioFormat? {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: 2, interleaved: true)
    }
}
