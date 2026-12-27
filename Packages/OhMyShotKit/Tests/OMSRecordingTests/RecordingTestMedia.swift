import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import OMSRecording

/// Synthetic samples as the stream would deliver them, with host-clock-like times.
enum TestMedia {
    /// Where the fake host clock starts, so times never begin at zero as real ones never do.
    static let origin = 5_000.0

    static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: origin + seconds, preferredTimescale: 1_000_000_000)
    }

    /// A 420v frame of one gray level, presented at `seconds`, with `squares` of other grays on it.
    static func frame(
        at seconds: Double, width: Int = 320, height: Int = 240, gray: UInt8 = 128, squares: [(x: Int, y: Int, size: Int, gray: UInt8)] = []
    ) -> CMSampleBuffer {
        let pixels = try! pixelBuffer(width: width, height: height, gray: gray, squares: squares)
        return try! videoSample(pixels, at: seconds)
    }

    static func pixelBuffer(
        width: Int, height: Int, gray: UInt8, squares: [(x: Int, y: Int, size: Int, gray: UInt8)] = []
    ) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary, &buffer)
        let pixels = try #require(status == kCVReturnSuccess ? buffer : nil)
        try #require(CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(pixels, 0))
        let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(pixels, 1))
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
        memset(luma, Int32(gray), lumaRow * CVPixelBufferGetHeightOfPlane(pixels, 0))
        for square in squares {
            try #require((0..<width).contains(square.x) && (0..<height).contains(square.y) && square.size >= 0)
            for row in square.y..<(square.y + min(square.size, height - square.y)) {
                memset(luma + row * lumaRow + square.x, Int32(square.gray), min(square.size, width - square.x))
            }
        }
        memset(chroma, 128, CVPixelBufferGetBytesPerRowOfPlane(pixels, 1) * CVPixelBufferGetHeightOfPlane(pixels, 1))
        return pixels
    }

    /// A depth image is a valid Core Media sample that the H.264 writer cannot encode.
    nonisolated static func failingVideoFrame(at seconds: Double) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_DepthFloat32, nil, &buffer)
        let pixels = try #require(status == kCVReturnSuccess ? buffer : nil)
        return try videoSample(pixels, at: seconds)
    }

    private static func videoSample(_ pixels: CVPixelBuffer, at seconds: Double) throws -> CMSampleBuffer {
        var description: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &description)
        let format = try #require(description)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time(seconds), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: pixels, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample
        )
        return try #require(sample)
    }

    /// `frames` frames of interleaved float stereo at 48 kHz (a quiet tone), presented at `seconds`.
    static func audio(at seconds: Double, frames: Int = 960, channels: Int = 2) -> CMSampleBuffer {
        var format = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0
        )
        var description: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &format, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
            formatDescriptionOut: &description
        )
        let byteCount = frames * channels * 4
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: byteCount, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        var samples = [Float](repeating: 0, count: frames * channels)
        for index in 0..<frames {
            let value = Float(sin(Double(index) / 48_000 * 440 * 2 * .pi) * 0.1)
            for channel in 0..<channels { samples[index * channels + channel] = value }
        }
        samples.withUnsafeBytes { bytes in
            _ = CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: byteCount)
        }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: description!, sampleCount: frames,
            presentationTimeStamp: CMTime(seconds: origin + seconds, preferredTimescale: 48_000), packetDescriptions: nil, sampleBufferOut: &sample
        )
        return sample!
    }

    static func temporaryMovie() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "OMSRecordingTests-\(UUID().uuidString).mov")
    }

    static func temporaryMP4() -> URL {
        temporaryMovie().deletingPathExtension().appendingPathExtension("mp4")
    }

    /// A recording whose gray steps every half second, with an optional tone.
    static func recording(seconds: Int, audio: Bool) async throws -> URL {
        let writer = try writer(url: temporaryMovie(), audio: audio ? RecordingAudio(system: true, microphone: nil) : .none)
        for step in 0..<(seconds * 2) {
            let start = Double(step) / 2
            try await append(frame(at: start, gray: UInt8(40 + step * 30)), to: writer)
            if audio {
                for chunk in 0..<25 {
                    try await append(Self.audio(at: start + Double(chunk) / 50), to: .systemAudio, of: writer)
                }
            }
        }
        return try await finished(writer, seconds: seconds)
    }

    static func finished(_ writer: RecordingWriter, seconds: Int) async throws -> URL {
        defer { try? FileManager.default.removeItem(at: writer.url) }
        try await writer.finish(at: time(Double(seconds)))
        let finished = writer.url.deletingPathExtension().appendingPathExtension("mp4")
        _ = try await RecordingFinisher.finish(writer.url, to: finished)
        return finished
    }

    /// A QuickTime movie of a second of `frame` (320 by 240), encoded with `codec` as it is and shown through
    /// `transform`, as a phone's movie held upright is.
    static func movie(
        of frame: CMSampleBuffer, codec: AVVideoCodecType = .h264, shownThrough transform: CGAffineTransform = .identity
    ) async throws -> URL {
        let url = temporaryMovie()
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: codec, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        input.expectsMediaDataInRealTime = false
        input.transform = transform
        writer.add(input)
        try #require(writer.startWriting(), "\(String(describing: writer.error))")
        writer.startSession(atSourceTime: time(0))
        // The encoder takes the frame once it has started, unless the writer has failed.
        let deadline = ContinuousClock.now + .seconds(10)
        while !input.isReadyForMoreMediaData {
            try #require(writer.status == .writing && ContinuousClock.now < deadline, "\(String(describing: writer.error))")
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(input.append(frame), "\(String(describing: writer.error))")
        input.markAsFinished()
        writer.endSession(atSourceTime: time(1))
        await writer.finishWriting()
        try #require(writer.status == .completed, "\(String(describing: writer.error))")
        return url
    }

    static func writer(url: URL, audio: RecordingAudio = .none, framesPerSecond: Int = 30) throws -> RecordingWriter {
        let format = RecordingFormat.choose(width: 320, height: 240, framesPerSecond: framesPerSecond)
        return try RecordingWriter(url: url, format: format, audio: audio, queue: DispatchSerialQueue(label: "test.recording"))
    }

    /// Appends a frame once the encoder takes one, as a stream's pace would allow.
    static func append(_ sample: CMSampleBuffer, to writer: isolated RecordingWriter) async throws {
        var waited = 0
        while !writer.isReadyForFrame, waited < 2_000 {
            try await Task.sleep(for: .milliseconds(1))
            waited += 1
        }
        writer.appendFrame(sample)
    }

    static func append(_ frames: sending [CMSampleBuffer], to writer: isolated RecordingWriter) async throws {
        for frame in frames { try await append(frame, to: writer) }
    }

    /// Appends sound to `track` once the encoder would take it, so none is dropped for coming faster than a stream's.
    static func append(_ sample: sending CMSampleBuffer, to track: RecordingWriter.Track, of writer: RecordingWriter) async throws {
        var waited = 0
        while !(await writer.isReady(for: track)), waited < 2_000 {
            try await Task.sleep(for: .milliseconds(1))
            waited += 1
        }
        await writer.appendAudio(sample, to: track)
    }

    /// The movie's duration and each track's time range, in seconds.
    static func timing(of url: URL) async throws -> (duration: Double, video: ClosedRange<Double>, audio: [ClosedRange<Double>]) {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let videoTrack = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let videoRange = try await videoTrack.load(.timeRange)
        var audio: [ClosedRange<Double>] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let range = try await track.load(.timeRange)
            audio.append(range.start.seconds...range.end.seconds)
        }
        return (duration, videoRange.start.seconds...videoRange.end.seconds, audio)
    }

    /// Read stored samples or decoded PCM to completion. A marker has zero samples.
    @discardableResult
    static func readSamples(
        of asset: AVAsset, from output: AVAssetReaderOutput, in range: CMTimeRange? = nil,
        _ consume: (CMSampleBuffer, CMBlockBuffer) throws -> Void
    ) throws -> Int {
        let reader = try AVAssetReader(asset: asset)
        if let range { reader.timeRange = range }
        try #require(reader.canAdd(output))
        reader.add(output)
        try #require(reader.startReading(), "\(String(describing: reader.error))")
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            guard sample.numSamples > 0 else { continue }
            let block = try #require(sample.dataBuffer)
            try #require(CMBlockBufferGetDataLength(block) > 0)
            try consume(sample, block)
            count += sample.numSamples
        }
        try #require(reader.status == .completed, "\(String(describing: reader.error))")
        try #require(count > 0)
        return count
    }

    static func videoSamples(of url: URL) async throws -> (count: Int, lastTime: Double) {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        var last = -Double.infinity
        let count = try readSamples(of: asset, from: output) { sample, _ in
            for index in 0..<sample.numSamples {
                let time = try sample.sampleTimingInfo(at: index).presentationTimeStamp
                try #require(time.isNumeric)
                last = max(last, time.seconds)
            }
        }
        return (count, last)
    }

    static func frameCount(of url: URL) async throws -> Int {
        try await videoSamples(of: url).count
    }
}
