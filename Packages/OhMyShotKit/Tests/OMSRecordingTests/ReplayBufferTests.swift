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
