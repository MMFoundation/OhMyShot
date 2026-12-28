import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import Testing
import VideoToolbox
@testable import OMSRecording

struct ReplayResilienceTests {
    @Test(arguments: [false, true])
    func aDependentFrameAndSoundSurviveALongStillInterval(hevc: Bool) async throws {
        let format = RecordingFormat.choose(width: 320, height: 240, framesPerSecond: 30, prefersHEVC: hevc)
        let ring = try ReplayRingBuffer(format: format, maxDuration: 15)
        defer { ring.close() }
        let initial = TestMedia.frame(at: 0, gray: 48)
        let changed = TestMedia.frame(at: 1, gray: 48, squares: [(0, 0, 24, 200)])
        let next = TestMedia.frame(at: 20, gray: 112)
        for frame in [initial, changed, next] {
            ring.appendVideoFrame(try #require(frame.imageBuffer), presentationTime: frame.presentationTimeStamp,
                                  forceKeyFrame: frame.presentationTimeStamp != changed.presentationTimeStamp)
        }
        for index in 0..<210 {
            ring.appendAudio(TestMedia.audio(at: Double(index) / 10, frames: 4_800), to: .systemAudio)
        }
        let raw = TestMedia.temporaryMovie()
        let clip = raw.deletingPathExtension().appendingPathExtension("mp4")
        defer {
            try? FileManager.default.removeItem(at: raw)
            try? FileManager.default.removeItem(at: clip)
        }
        let outcome = try await ring.export(to: raw, duration: 15, now: TestMedia.time(21))
        #expect(outcome.audioTracks == [.systemAudio])
        let movie = try await RecordingFinisher.finish(raw, to: clip, keepingLast: 15)
        #expect(abs(movie.duration - 15) < 0.02)
        let timing = try await TestMedia.timing(of: clip)
        let audio = try #require(timing.audio.first)
        #expect(audio.lowerBound < 0.05 && audio.upperBound > 14.95)
        let asset = AVURLAsset(url: clip)
        let reader = try AVAssetReader(asset: asset)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: RecordingAudio.pcmSettings(channels: 2, sampleRate: 48_000))
        reader.add(output)
        try #require(reader.startReading())
        var audibleSeconds = Set<Int>()
        while let packet = output.copyNextSampleBuffer() {
            if packet.presentationTimeStamp.isNumeric, (AudioLevel.rms(of: packet) ?? 0) > 0.01 {
                audibleSeconds.insert(Int(packet.presentationTimeStamp.seconds))
            }
        }
        #expect(reader.status == .completed)
        #expect(Set(0..<15).isSubset(of: audibleSeconds))

        func firstPixel(at time: Double) async throws -> UInt8 {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: clip))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let image = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
            let patch = try #require(image.cropping(to: CGRect(x: 4, y: 4, width: 8, height: 8)))
            let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(patch, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return try #require(context.data).load(as: UInt8.self)
        }
        #expect(try await firstPixel(at: 0) > 170)
        #expect(try await firstPixel(at: 13.5) > 170)
        #expect(try await firstPixel(at: 14.5) < 150)
    }

    @MainActor @Test func persistentEncoderFailureStopsOnceAndFinishesAReservedExport() async throws {
        let ring = try ReplayRingBuffer(format: .choose(width: 320, height: 240, framesPerSecond: 30), maxDuration: 15)
        defer { ring.close() }
        let exports = ReplayExports()
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var errors: [OSStatus] = []
        ring.observeEncoderFailure { status in
            errors.append(status)
            await exports.finish()
            ring.close()
        }

        ring.appendVideoFrame(try #require(TestMedia.frame(at: 0).imageBuffer), presentationTime: TestMedia.time(0))
        ring.flushPendingFrames()
        ring.receiveEncodedFrame(noErr, .frameDropped, nil)
        ring.receiveEncodedFrame(kVTVideoEncoderNotAvailableNowErr, [], nil)
        ring.appendVideoFrame(try #require(TestMedia.frame(at: 1).imageBuffer), presentationTime: TestMedia.time(1))
        ring.flushPendingFrames()
        #expect(ring.stats().hasVideo)
        let file = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: file) }
        let saving = exports.begin {
            for await _ in gate {}
            return try await ring.export(to: file, now: TestMedia.time(2))
        }
        for _ in 0..<2 { ring.receiveEncodedFrame(kVTVideoEncoderNotAvailableNowErr, [], nil) }
        #expect(ring.encoderFailure == nil)
        ring.receiveEncodedFrame(kVTVideoEncoderNotAvailableNowErr, [], nil)
        ring.receiveEncodedFrame(kVTInvalidSessionErr, [], nil)
        #expect(!ring.stats().hasVideo)
        let deadline = ContinuousClock.now + .seconds(2)
        while errors.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        #expect(errors == [kVTVideoEncoderNotAvailableNowErr])
        #expect(ring.stats().videoSampleCount == 2)
        release.finish()
        #expect(try await saving.value.duration == 2)
        #expect(try await TestMedia.frameCount(of: file) == 2)
        let closing = ContinuousClock.now + .seconds(2)
        while ring.stats().videoSampleCount > 0 && ContinuousClock.now < closing { await Task.yield() }
        #expect(ring.stats().videoSampleCount == 0)
        #expect(errors.count == 1)
    }

    @Test func invalidEncoderSessionIsImmediatelyTerminal() throws {
        let ring = try ReplayRingBuffer(format: .choose(width: 320, height: 240, framesPerSecond: 30), maxDuration: 15)
        defer { ring.close() }
        ring.receiveEncodedFrame(kVTInvalidSessionErr, [], nil)
        #expect(ring.encoderFailure == kVTInvalidSessionErr)
        ring.appendVideoFrame(try #require(TestMedia.frame(at: 0).imageBuffer), presentationTime: TestMedia.time(0))
        ring.flushPendingFrames()
        #expect(!ring.stats().hasVideo)
        #expect(ring.stats().videoSampleCount == 0)
    }

    @Test func muteClearsTheMeterUntilANewUnmutedSampleArrives() throws {
        let ring = try ReplayRingBuffer(format: .choose(width: 320, height: 240, framesPerSecond: 30), maxDuration: 15)
        defer { ring.close() }
        ring.appendAudio(TestMedia.audio(at: 0, channels: 1), to: .microphone)
        let bytes = ring.stats().estimatedBytes
        ring.setMicrophoneMuted(true, at: TestMedia.time(0.5))
        ring.appendAudio(TestMedia.audio(at: 1, channels: 1), to: .microphone)
        #expect(ring.takeMicrophoneLevel() == 0)
        ring.setMicrophoneMuted(false, at: TestMedia.time(2))
        // These packets arrived late. The second one crosses the click.
        ring.appendAudio(TestMedia.audio(at: 1.5, channels: 1), to: .microphone)
        ring.appendAudio(TestMedia.audio(at: 1.99, channels: 1), to: .microphone)
        #expect(ring.takeMicrophoneLevel() == 0)
        #expect(ring.stats().estimatedBytes == bytes)
        ring.appendAudio(TestMedia.audio(at: 2, channels: 1), to: .microphone)
        #expect(ring.stats().estimatedBytes > bytes)
        #expect(ring.takeMicrophoneLevel() > 0)
        #expect(ring.takeMicrophoneLevel() == 0)
    }
}
