import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import Testing
import VideoToolbox
@testable import OMSLive

@Suite(.serialized)
struct LiveEncodingTests {
    private let format = LiveFormat(width: 320, height: 180, framesPerSecond: 30, bitrateKbps: 600)

    @Test func movieAndStreamKeepTheirOwnClocksAndFlushTheAudioTail() async throws {
        let url = temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let movie = try LiveMovieRecorder(url: url, format: format, audio: true)
        let collector = EncodedPackets()
        let stream = try LiveStreamEncoder(format: format, audio: true, emit: collector.receive)
        // Exactly four submissions, within the queue limit even on a loaded machine.
        for index in 0..<4 {
            let frame = try image(value: UInt8(16 + 64 * index))
            let time = Double(index) / 30
            movie.append(video: frame, at: time)
            stream.append(video: frame, at: time)
        }
        // Deliver the audio later, with deliberately unrelated host times. The overlap must
        // be trimmed exactly once, and the final partial AAC packet must reach the receiver.
        for (offset, frames) in [(0, 2_400), (2_300, 2_500), (4_800, 1_600)] {
            let sound = tone(start: offset, frames: frames)
            let time = Double(offset) / 48_000
            movie.append(audio: sound, at: time)
            stream.append(audio: sound, at: time)
        }
        async let firstStop: Void = movie.finish()
        async let secondStop: Void = movie.finish()
        try await stream.finish()
        _ = try await (firstStop, secondStop)
        #expect(!movie.failed && !stream.failed)
        #expect(movie.droppedFrames == 0 && stream.droppedFrames == 0)
        try await checkMovie(url, frames: 4, hasAudio: true)
        let packets = collector.snapshot
        let configuration = try #require(packets.first { $0.kind == .video && $0.isConfiguration })
        #expect(configuration.payload.starts(with: [0x17, 0, 0, 0, 0, 1]))
        let video = packets.filter { $0.kind == .video && !$0.isConfiguration }
        #expect(video.map(\.timestampMS) == [0, 33, 67, 100])
        #expect(video.first?.isKeyframe == true)
        for unit in video { try checkNALUnits(unit) }
        // The first picture may be larger than an ingest's initial probe limit.
        // Both track descriptions must already be on the wire when it arrives.
        #expect(packets.prefix(2).map(\.kind) == [.video, .audio])
        #expect(packets.prefix(2).allSatisfy { $0.isConfiguration })
        let headers = packets.filter { $0.kind == .audio && $0.isConfiguration }
        #expect(headers.map(\.payload) == [Data([0xaf, 0, 0x11, 0x90])])
        let audio = packets.filter { $0.kind == .audio && !$0.isConfiguration }
        #expect(audio.count == 7)
        #expect(audio.first?.timestampMS == 0)
        #expect(audio.allSatisfy { $0.payload.count > 2 && $0.payload.starts(with: [0xaf, 1]) })
        #expect(zip(audio, audio.dropFirst()).allSatisfy { $0.timestampMS < $1.timestampMS })
        let last = try #require(audio.last)
        #expect((125...129).contains(last.timestampMS))
        // A late producer or a second stop may not emit another packet or rewrite the movie.
        let late = try image(value: 255)
        stream.append(video: late, at: 9)
        movie.append(video: late, at: 9)
        try await stream.finish()
        try await movie.finish()
        #expect(collector.snapshot.count == packets.count)
    }

    @Test func aGapForcesAFreshKeyframeAndDisabledAudioMakesNoTrack() async throws {
        let url = temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let movie = try LiveMovieRecorder(url: url, format: format, audio: false)
        let collector = EncodedPackets()
        let stream = try LiveStreamEncoder(format: format, audio: false, emit: collector.receive)
        let frame = try image(value: 80)
        for time: Double in [0, 0, .nan, -1, .infinity, 0.1, 2.2, 2.3] {
            movie.append(video: frame, at: time)
            stream.append(video: frame, at: time)
        }
        let audio = tone(start: 0, frames: 1_600)
        movie.append(audio: audio, at: 0)
        stream.append(audio: audio, at: 0)
        try await stream.finish()
        try await movie.finish()
        #expect(movie.droppedFrames == 4)
        #expect(stream.droppedFrames == 4)
        #expect(collector.snapshot.allSatisfy { $0.kind == .video })
        let keys = collector.snapshot.filter(\.isKeyframe)
        #expect(keys.first?.timestampMS == 0)
        #expect(keys.contains { $0.timestampMS == 2_200 })
        try await checkMovie(url, frames: 4, hasAudio: false)
    }

    @Test func invalidDestinationsAndProfilesCannotReplaceAnExistingFile() throws {
        let url = temporaryMovie()
        let link = temporaryMovie()
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.removeItem(at: url)
        }
        let sentinel = Data("keep".utf8)
        try sentinel.write(to: url, options: .withoutOverwriting)
        #expect(throws: LiveEncodingError.invalidDestination) {
            try LiveMovieRecorder(url: url, format: format, audio: false)
        }
        #expect(try Data(contentsOf: url) == sentinel)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: temporaryMovie())
        #expect(throws: LiveEncodingError.invalidDestination) {
            try LiveMovieRecorder(url: link, format: format, audio: false)
        }
        #expect(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
        let invalid = LiveFormat(width: .max, bitrateKbps: .max)
        #expect(throws: LiveEncodingError.invalidFormat) {
            try LiveMovieRecorder(url: url, format: invalid, audio: true)
        }
        #expect(throws: LiveEncodingError.invalidFormat) {
            try LiveStreamEncoder(format: invalid, audio: false) { _ in }
        }
        #expect(try Data(contentsOf: url) == sentinel)
    }

    @Test func aMovedMovieCannotBeMistakenForItsReplacement() async throws {
        let url = temporaryMovie()
        let moved = temporaryMovie()
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: moved)
        }
        let movie = try LiveMovieRecorder(url: url, format: format, audio: false)
        movie.append(video: try image(value: 130), at: 0)
        try FileManager.default.moveItem(at: url, to: moved)
        let replacement = Data("unrelated file".utf8)
        try replacement.write(to: url, options: .withoutOverwriting)
        await #expect(throws: LiveEncodingError.invalidDestination) { try await movie.finish() }
        #expect(movie.failed)
        #expect(try Data(contentsOf: url) == replacement)
        try await checkMovie(moved, frames: 1, hasAudio: false)
    }

    @Test func emptyOrInvalidOutputsCannotReportSuccess() async throws {
        let url = temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let movie = try LiveMovieRecorder(url: url, format: format, audio: false)
        await #expect(throws: LiveEncodingError.noVideo) { try await movie.finish() }
        await #expect(throws: LiveEncodingError.noVideo) { try await movie.finish() }
        #expect(movie.failed)
        let stream = try LiveStreamEncoder(format: format, audio: true) { _ in }
        let invalid = try image(value: 0, width: 160)
        stream.append(video: invalid, at: 0)
        #expect(stream.failed)
        await #expect(throws: LiveEncodingError.invalidFrame) { try await stream.finish() }
        let invalidSound = try LiveStreamEncoder(format: format, audio: true) { _ in }
        invalidSound.append(audio: LivePCM(samples: [.nan, 0], hostTime: 2), at: 0)
        await #expect(throws: LiveEncodingError.invalidAudio) { try await invalidSound.finish() }
    }

    @Test func bothEncoderPreferencesSurviveTheChoiceOfRateControl() {
        let hardwareKey = kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String
        let preferenceKey = kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String
        #expect(LiveFormat(encoder: .hardware).encoderSpecification == [hardwareKey: true])
        #expect(LiveFormat(encoder: .software).encoderSpecification == [preferenceKey: false])
        #expect(LiveFormat(encoder: .automatic).encoderSpecification.isEmpty)
    }

    @Test func aSlowDestinationCannotAccumulateUnboundedSurfacesOrBlockAnotherOutput() async throws {
        let target = SlowLiveDestination()
        let queue = LiveEncodingQueue(label: "test.live.blocked", target: target, format: format, audio: true)
        let frame = try image(value: 77)
        for index in 0..<100 { queue.append(video: frame, at: Double(index) / 30) }
        #expect(queue.droppedFrames == 96)
        let healthy = EncodedPackets()
        let other = try LiveStreamEncoder(format: format, audio: false, emit: healthy.receive)
        other.append(video: frame, at: 0)
        try await other.finish()
        #expect(healthy.snapshot.contains { $0.isKeyframe })
        target.unblock.signal()
        try await queue.finish()
        #expect(target.frameCount.withLock { $0 } == 4)
    }

    private func temporaryMovie() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "OMSLiveEncoding-\(UUID().uuidString).mov")
    }

    private func image(value: UInt8, width: Int = 320) throws -> LiveFrame {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        let status = CVPixelBufferCreate(nil, width, format.height, kCVPixelFormatType_32BGRA, attributes, &buffer)
        let pixels = try #require(status == kCVReturnSuccess ? buffer : nil)
        try #require(CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let address = try #require(CVPixelBufferGetBaseAddress(pixels))
        let count = CVPixelBufferGetBytesPerRow(pixels) * format.height / 4
        let color = 0xff00_0000 | UInt32(value) * 0x0001_0101
        address.assumingMemoryBound(to: UInt32.self).update(repeating: color, count: count)
        return LiveFrame(pixels)
    }

    private func tone(start: Int, frames: Int) -> LivePCM {
        var samples = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            samples[2 * i] = Float(0.25 * sin(Double(i + start) * 2 * .pi * 440 / 48_000))
        }
        return LivePCM(samples: samples, hostTime: 45_000 + Double(start))
    }

    private func checkMovie(_ url: URL, frames: Int, hasAudio: Bool) async throws {
        let asset = AVURLAsset(url: url)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let description = try #require(try await video.load(.formatDescriptions).first)
        #expect(description.mediaSubType.rawValue == kCMVideoCodecType_H264)
        #expect(try await video.load(.naturalSize) == CGSize(width: format.width, height: format.height))
        let reader = try AVAssetReader(asset: asset)
        let picture = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        reader.add(picture)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        #expect(audio.count == (hasAudio ? 1 : 0))
        if let track = audio.first {
            let description = try #require(try await track.load(.formatDescriptions).first)
            let asbd = try #require(description.audioStreamBasicDescription)
            #expect(asbd.mFormatID == kAudioFormatMPEG4AAC)
            #expect(asbd.mChannelsPerFrame == 2 && asbd.mSampleRate == 48_000)
            let duration = try await track.load(.timeRange).duration.seconds
            #expect(abs(duration - 6_400 / 48_000.0) < 0.01)
        }
        try #require(reader.startReading())
        var count = 0
        while let sample = picture.copyNextSampleBuffer() {
            try #require(sample.imageBuffer != nil)
            count += 1
        }
        #expect(reader.status == .completed)
        #expect(count == frames)
    }

    private func checkNALUnits(_ packet: LivePacket) throws {
        let bytes = packet.payload
        try #require(bytes.starts(with: [packet.isKeyframe ? 0x17 : 0x27, 1, 0, 0, 0]))
        var offset = 5
        var containsIDR = false
        while offset < bytes.count {
            try #require(bytes.count - offset >= 4)
            let length = bytes[offset..<(offset + 4)].reduce(0) { $0 * 256 + Int($1) }
            offset += 4
            try #require(length > 0 && bytes.count - offset >= length)
            if bytes[offset] & 0x1f == 5 { containsIDR = true }
            offset += length
        }
        #expect(containsIDR == packet.isKeyframe)
    }
}

private final class EncodedPackets: Sendable {
    private let values = Mutex<[LivePacket]>([])
    func receive(_ packet: LivePacket) { values.withLock { $0.append(packet) } }
    var snapshot: [LivePacket] { values.withLock { $0 } }
}

private final class SlowLiveDestination: LiveEncodingTarget {
    let unblock = DispatchSemaphore(value: 0)
    let frameCount = Mutex(0)
    var failed: Bool { false }

    func write(_ frame: LiveFrame, at time: CMTime) throws(LiveEncodingError) -> Bool {
        if time == .zero && unblock.wait(timeout: .now() + 10) != .success { throw .writer }
        frameCount.withLock { $0 += 1 }
        return true
    }

    func write(_ samples: ArraySlice<Float>, at startFrame: Int64) {}
    func close(_ completion: @escaping @Sendable (LiveEncodingError?) -> Void) { completion(nil) }
}
