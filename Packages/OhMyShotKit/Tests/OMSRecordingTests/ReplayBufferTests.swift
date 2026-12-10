import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import OMSCore
import Testing
@testable import OMSRecording

struct ReplayBufferTests {
    @Test func displaysAreBufferedWithin4096() {
        // The ultrawide at 2x and the built-in display's scaled mode: both over H.264's 4096; one that fits.
        #expect(ReplayBuffer.size(fitting: 6880, 2880) == (4096, 1714))
        #expect(ReplayBuffer.size(fitting: 4112, 2658) == (4096, 2648))
        #expect(ReplayBuffer.size(fitting: 2880, 1800) == (2880, 1800))
        #expect(ReplayBuffer.size(fitting: 1365, 767) == (1364, 766))
    }

    @Test func resolutionAndHEVCSizing() {
        // 1080p caps a 5K display cleanly to 1920x1080.
        #expect(ReplayBuffer.size(fitting: 5120, 2880, resolution: .p1080, prefersHEVC: true) == (1920, 1080))
        // Native + HEVC preserves ultrawide past H.264's 4096 limit.
        #expect(ReplayBuffer.size(fitting: 6880, 2880, resolution: .native, prefersHEVC: true) == (6880, 2880))
        // Native + H.264 caps to 4096.
        #expect(ReplayBuffer.size(fitting: 6880, 2880, resolution: .native, prefersHEVC: false) == (4096, 1714))
        // 1080p never upscales a smaller display.
        #expect(ReplayBuffer.size(fitting: 1280, 720, resolution: .p1080, prefersHEVC: true) == (1280, 720))
    }

    @Test func ringBufferEncodesTrimsAndExportsPlayableMP4() async throws {
        let format = RecordingFormat.choose(width: 320, height: 180, framesPerSecond: 15, prefersHEVC: true)
        let ring = try ReplayRingBuffer(format: format, maxDuration: 5.0)
        defer { ring.close() }

        let base = CMTime(seconds: 100.0, preferredTimescale: 600)
        // Feed 11 seconds of 15 fps video (keyframes every 2s) + stereo Float32 non-interleaved system audio + mono mic audio.
        for frameIndex in 0 ..< 165 {
            let pts = CMTime(seconds: base.seconds + Double(frameIndex) / 15.0, preferredTimescale: 600)
            let pixelBuffer = try makeTestPixelBuffer(width: 320, height: 180, luma: UInt8((frameIndex * 7) % 200 + 25))
            ring.appendVideoFrame(pixelBuffer, presentationTime: pts, forceKeyFrame: frameIndex % 30 == 0)
        }
        for chunkIndex in 0 ..< 110 {
            let pts = CMTime(seconds: base.seconds + Double(chunkIndex) * 0.1, preferredTimescale: 48_000)
            if let sys = makeFloat32NonInterleavedAudio(pts: pts, frames: 4800, channels: 2, amplitude: 0.15) {
                ring.appendAudio(sys, to: .systemAudio)
            }
            if let mic = makeFloat32NonInterleavedAudio(pts: pts, frames: 4800, channels: 1, amplitude: 0.25) {
                ring.appendAudio(mic, to: .microphone)
            }
        }
        ring.flushPendingFrames()

        let now = CMTime(seconds: base.seconds + 11.0, preferredTimescale: 600)
        let stats = ring.stats(at: now)
        #expect(stats.hasVideo)
        #expect(stats.bufferedSeconds == 5.0)
        #expect(stats.estimatedBytes > 0)
        // Old GOPs beyond maxDuration (5s) + keyframe grace (3s) should be trimmed; total frames < all 165 submitted.
        #expect(stats.videoSampleCount < 165 && stats.videoSampleCount >= 75)

        // Export a 3-second slice from the 5-second rolling buffer and finish through RecordingFinisher.
        let tempDir = FileManager.default.temporaryDirectory
        let rawMov = tempDir.appending(path: "replay-ring-test-\(UUID().uuidString).mov")
        let finalMP4 = tempDir.appending(path: "replay-ring-test-\(UUID().uuidString).mp4")
        defer {
            try? FileManager.default.removeItem(at: rawMov)
            try? FileManager.default.removeItem(at: finalMP4)
        }

        let outcome = try await ring.export(to: rawMov, duration: 3.0, now: now, includeSystemAudio: true, includeMicrophone: true)
        #expect(outcome.audioTracks == [.systemAudio, .microphone])
        #expect(outcome.duration >= 2.5 && outcome.duration <= 6.5)

        let finished = try await RecordingFinisher.finish(rawMov, to: finalMP4, audio: .all)
        #expect(finished.pixelWidth == 320)
        #expect(finished.pixelHeight == 180)
        #expect(finished.hasAudio)
        #expect(finished.byteCount > 0)

        // Verify the resulting MP4 actually decodes a real frame cleanly.
        let asset = AVURLAsset(url: finalMP4)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(videoTracks.count == 1)
        #expect(audioTracks.count == 1)
        let generator = AVAssetImageGenerator(asset: asset)
        let decoded = try await generator.image(at: .zero).image
        #expect(decoded.width == 320 && decoded.height == 180)
    }

    @Test func ringBufferStillScreenExportsValidVideoWithoutFailing() async throws {
        let format = RecordingFormat.choose(width: 320, height: 180, framesPerSecond: 30, prefersHEVC: false)
        let ring = try ReplayRingBuffer(format: format, maxDuration: 15.0)
        defer { ring.close() }

        let start = CMTime(seconds: 50.0, preferredTimescale: 600)
        let staticFrame = try makeTestPixelBuffer(width: 320, height: 180, luma: 140)
        ring.appendVideoFrame(staticFrame, presentationTime: start, forceKeyFrame: true)
        ring.flushPendingFrames()

        // 20 seconds later with zero new screen frames (still screen!), plus audio.
        for chunkIndex in 0 ..< 50 {
            let pts = CMTime(seconds: start.seconds + 15.0 + Double(chunkIndex) * 0.1, preferredTimescale: 48_000)
            if let sys = makeFloat32NonInterleavedAudio(pts: pts, frames: 4800, channels: 2, amplitude: 0.1) {
                ring.appendAudio(sys, to: .systemAudio)
            }
        }
        let now = CMTime(seconds: start.seconds + 20.0, preferredTimescale: 600)

        let rawMov = FileManager.default.temporaryDirectory.appending(path: "replay-still-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: rawMov) }

        let outcome = try await ring.export(to: rawMov, duration: 5.0, now: now, includeSystemAudio: true, includeMicrophone: false)
        #expect(outcome.duration >= 4.5 && outcome.duration <= 5.5)
        #expect(outcome.audioTracks == [.systemAudio])

        let asset = AVURLAsset(url: rawMov)
        let generator = AVAssetImageGenerator(asset: asset)
        let image = try await generator.image(at: .zero).image
        #expect(image.width == 320 && image.height == 180)
    }

    @Test func liveMicrophoneMuteOmitsMicrophoneAudioAndLiveDurationTrims() async throws {
        let format = RecordingFormat.choose(width: 320, height: 180, framesPerSecond: 15, prefersHEVC: true)
        let ring = try ReplayRingBuffer(format: format, maxDuration: 30.0)
        defer { ring.close() }

        ring.isMicrophoneMuted = true
        let base = CMTime(seconds: 10.0, preferredTimescale: 600)
        for frameIndex in 0 ..< 60 {
            let pts = CMTime(seconds: base.seconds + Double(frameIndex) / 15.0, preferredTimescale: 600)
            let pb = try makeTestPixelBuffer(width: 320, height: 180, luma: UInt8(40 + frameIndex * 2))
            ring.appendVideoFrame(pb, presentationTime: pts, forceKeyFrame: frameIndex % 15 == 0)
        }
        for chunkIndex in 0 ..< 40 {
            let pts = CMTime(seconds: base.seconds + Double(chunkIndex) * 0.1, preferredTimescale: 48_000)
            if let sys = makeFloat32NonInterleavedAudio(pts: pts, frames: 4800, channels: 2, amplitude: 0.1) {
                ring.appendAudio(sys, to: .systemAudio)
            }
            if let mic = makeFloat32NonInterleavedAudio(pts: pts, frames: 4800, channels: 1, amplitude: 0.4) {
                ring.appendAudio(mic, to: .microphone)
            }
        }
        ring.flushPendingFrames()
        #expect(ring.takeMicrophoneLevel() == 0)

        // Live duration resize should take effect immediately.
        ring.maxDuration = 2.0
        #expect(ring.maxDuration == 2.0)

        let now = CMTime(seconds: base.seconds + 4.0, preferredTimescale: 600)
        let rawMov = FileManager.default.temporaryDirectory.appending(path: "replay-mute-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: rawMov) }

        let outcome = try await ring.export(to: rawMov, duration: 2.0, now: now, includeSystemAudio: true, includeMicrophone: true)
        // Microphone was muted live, so only system audio was written.
        #expect(outcome.audioTracks == [.systemAudio])
    }

    // MARK: - Synthetic Test Media Builders

    @MainActor @Test func quickSaveKeepsTheLastThirtySecondsAndLeavesTheFullBufferAvailable() async throws {
        let suite = "ReplayExport-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.replayDuration = .minutes5
        let format = RecordingFormat.choose(width: 160, height: 90, framesPerSecond: 2)
        let ring = try ReplayRingBuffer(format: format, maxDuration: settings.replayDuration.seconds)
        defer { ring.close() }
        let dir = FileManager.default.temporaryDirectory.appending(path: "ReplayExport-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appending(path: "ring.mov")
        let file = dir.appending(path: "clip.mp4")
        let base = CMTime(value: 100, timescale: 1)
        var firstQuickPixel: Data?
        for second in 0 ..< 83 {
            for half in 0 ..< 2 {
                let pts = base + CMTime(value: Int64(second * 2 + half), timescale: 2)
                ring.appendVideoFrame(try makeTestPixelBuffer(width: 160, height: 90, luma: UInt8(96 + (second % 12) * 7)), presentationTime: pts, forceKeyFrame: second.isMultiple(of: 2) && half == 0)
            }
            if let audio = makeFloat32NonInterleavedAudio(pts: base + CMTime(value: Int64(second), timescale: 1), frames: 48_000, channels: 1, amplitude: 0.1) {
                ring.appendAudio(audio, to: .systemAudio)
            }
            guard second == 6 || second == 82 else { continue }
            let now = base + CMTime(value: Int64(second + 1), timescale: 1)
            let quick = settings.effectiveReplayQuickSaveDuration.seconds
            let expected = min(quick, Double(second + 1))
            _ = try await ring.export(to: raw, duration: quick, now: now)
            let movie = try await RecordingFinisher.finish(raw, to: file, keepingLast: quick)
            let asset = AVURLAsset(url: file)
            #expect(abs((try await asset.load(.duration)).seconds - expected) < 0.02)
            #expect(abs(movie.duration - expected) < 0.02)
            #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let first = try await generator.image(at: .zero).image
            #expect(first.width == 160)
            if second == 82 { firstQuickPixel = try #require(first.dataProvider?.data as Data?).prefix(4) }
            #expect(try await generator.image(at: CMTime(seconds: expected - 0.5, preferredTimescale: 600)).image.height == 90)
        }
        let now = base + CMTime(value: 83, timescale: 1)
        let full = try await ring.export(to: raw, duration: nil, now: now)
        #expect(abs(full.duration - 83) < 0.02)
        #expect(ring.maxDuration == 300)
        func pixel(at second: Int64) async throws -> Data {
            let reference = AVAssetImageGenerator(asset: AVURLAsset(url: raw))
            reference.requestedTimeToleranceBefore = .zero
            reference.requestedTimeToleranceAfter = .zero
            let image = try await reference.image(at: CMTime(value: second, timescale: 1)).image
            return try #require(image.dataProvider?.data as Data?).prefix(4)
        }
        #expect(try await pixel(at: 53) == firstQuickPixel)
        #expect(try await pixel(at: 52) != firstQuickPixel)
    }

    private func makeTestPixelBuffer(width: Int, height: Int, luma: UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
        ]
        let status = CVPixelBufferCreate(
            nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs as CFDictionary, &buffer
        )
        let pixelBuffer = try #require(status == kCVReturnSuccess ? buffer : nil)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) {
            let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            memset(yBase, Int32(luma), bytesPerRow * height)
        }
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) {
            let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
            memset(uvBase, 128, bytesPerRow * (height / 2))
        }
        return pixelBuffer
    }

    private func makeFloat32NonInterleavedAudio(pts: CMTime, frames: Int, channels: Int, amplitude: Float) -> CMSampleBuffer? {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var formatDesc: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &formatDesc
        ) == noErr, let formatDesc else { return nil }

        let bytesPerChannel = frames * MemoryLayout<Float>.size
        let totalBytes = bytesPerChannel * channels
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: totalBytes, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: totalBytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else { return nil }

        var samples = [Float](repeating: 0, count: frames * channels)
        for ch in 0 ..< channels {
            for i in 0 ..< frames {
                samples[ch * frames + i] = sin(Float(i) * 0.05) * amplitude
            }
        }
        let copied = samples.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: totalBytes)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }

        var sample: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: formatDesc, sampleCount: frames,
            presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sample
        )
        return status == noErr ? sample : nil
    }
}
