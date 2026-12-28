import AVFoundation
import CoreMedia
import Foundation
import Testing
import VideoToolbox
@testable import OMSRecording

struct RecordingFormatTests {
    @Test func h264WhileTheFrameFitsTheHardwareEncoder() {
        #expect(RecordingFormat.choose(width: 1920, height: 1080, framesPerSecond: 60).codec == .h264)
        #expect(RecordingFormat.choose(width: 4096, height: 2304, framesPerSecond: 60).codec == .h264)
        #expect(RecordingFormat.choose(width: 2304, height: 4096, framesPerSecond: 60).codec == .h264)
    }

    @Test func hevcBeyondIt() {
        // The built-in XDR's own framebuffer in its scaled mode is already too wide for H.264.
        #expect(RecordingFormat.choose(width: 4112, height: 2658, framesPerSecond: 60).codec == .hevc)
        #expect(RecordingFormat.choose(width: 6880, height: 2880, framesPerSecond: 60).codec == .hevc)
        #expect(RecordingFormat.choose(width: 2000, height: 4098, framesPerSecond: 60).codec == .hevc)
    }

    @Test func hevcWhenPreferred() {
        #expect(RecordingFormat.choose(width: 1920, height: 1080, framesPerSecond: 60, prefersHEVC: true).codec == .hevc)
    }

    @Test func realtimeRecordingKeepsTheRequestedQualityAndHardwareProfile() throws {
        for codec in [RecordingFormat.Codec.h264, .hevc] {
            let profile = codec == .h264 ? AVVideoProfileLevelH264HighAutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel as String
            for quality in [0.45, 0.6, 0.8] {
                let format = RecordingFormat(codec: codec, width: 1920, height: 1080, framesPerSecond: 60, quality: quality)
                let settings = format.videoSettings
                #expect(settings[AVVideoWidthKey] as? Int == 1920)
                #expect(settings[AVVideoHeightKey] as? Int == 1080)
                #expect(settings[AVVideoCodecKey] as? AVVideoCodecType == codec.avCodec)
                let properties = try #require(settings[AVVideoCompressionPropertiesKey] as? [String: Any])
                #expect(properties[AVVideoProfileLevelKey] as? String == profile)
                #expect(properties[AVVideoQualityKey] as? Double == quality)
                #expect(properties[AVVideoExpectedSourceFrameRateKey] as? Int == 60)
                #expect(properties[AVVideoMaxKeyFrameIntervalDurationKey] as? Int == 2)
                #expect(properties[AVVideoAllowFrameReorderingKey] as? Bool == false)
                #expect(properties[kVTCompressionPropertyKey_RealTime as String] as? Bool == true)
                let encoder = try #require(settings[AVVideoEncoderSpecificationKey] as? [String: Bool])
                #expect(encoder[kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String] == true)
            }
        }
    }

    @Test func sidesAreMadeEvenNeverLarger() {
        let format = RecordingFormat.choose(width: 1001, height: 701, framesPerSecond: 30)
        #expect(format.width == 1000)
        #expect(format.height == 700)
        // An odd side just over the limit comes back under it.
        #expect(RecordingFormat.choose(width: 4097, height: 2000, framesPerSecond: 30).codec == .h264)
        #expect(RecordingFormat.choose(width: 1, height: 1, framesPerSecond: 30).width == 2)
    }
}

@Suite(.serialized)
struct RecordingWriterTests {
    @Test func aStillScreenLastsUntilTheEnd() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url)
        // Half a second of change, then nothing: the stream sends no more frames.
        for index in 0..<15 {
            try await TestMedia.append(TestMedia.frame(at: Double(index) / 30, gray: UInt8(40 + index * 8)), to: writer)
        }
        let statistics = try await writer.finish(at: TestMedia.time(3))
        #expect(statistics.framesWritten == 15)
        #expect(abs(statistics.duration.seconds - 3) < 0.001)
        let timing = try await TestMedia.timing(of: url)
        #expect(abs(timing.duration - 3) < 0.05)
        #expect(abs(timing.video.upperBound - timing.video.lowerBound - 3) < 0.05)
    }

    @Test func pausesAreCutOut() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url)
        for index in 0..<30 {
            try await TestMedia.append(TestMedia.frame(at: Double(index) / 30), to: writer)
        }
        await writer.pause(at: TestMedia.time(1))
        for index in 0..<60 {
            try await TestMedia.append(TestMedia.frame(at: 1 + Double(index) / 30, gray: 200), to: writer)
        }
        await writer.resume(at: TestMedia.time(3))
        for index in 1..<30 {
            try await TestMedia.append(TestMedia.frame(at: 3 + Double(index) / 30, gray: 60), to: writer)
        }
        let statistics = try await writer.finish(at: TestMedia.time(4))
        #expect(statistics.framesWhilePaused == 60)
        // The 30 before, the newest held back during the pause, and 29 after.
        #expect(statistics.framesWritten == 60)
        #expect(abs(statistics.duration.seconds - 2) < 0.001)
        let timing = try await TestMedia.timing(of: url)
        #expect(abs(timing.duration - 2) < 0.05)
        // Those 60, and the last once more a frame before the end.
        #expect(statistics.framesRepeated == 1)
        #expect(try await TestMedia.frameCount(of: url) == 61)
    }

    @Test func delayedSamplesUseOnlyThePausesThatPrecedeThem() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url, audio: RecordingAudio(system: true, microphone: nil), framesPerSecond: 60)
        try await TestMedia.append(TestMedia.frame(at: 0), to: writer)
        let initial = await writer.currentStatistics
        #expect(abs(initial.duration.seconds - 1.0 / 60) < 0.0001)
        for (start, end) in [(1.0, 2.0), (3.0, 4.5)] {
            await writer.pause(at: TestMedia.time(start))
            await writer.resume(at: TestMedia.time(end))
        }
        for time in [0.5, 1.8, 2.1, 4.2, 4.5, 5.0] {
            try await TestMedia.append(TestMedia.frame(at: time), to: writer)
            try await TestMedia.append(TestMedia.audio(at: time), to: .systemAudio, of: writer)
        }
        let live = await writer.currentStatistics
        #expect(live.framesWhilePaused == 2)
        #expect(live.framesWritten == 5)
        #expect(live.framesDropped == 0)
        #expect(live.audioBuffersWritten == 4)
        #expect(live.audioBuffersDropped == 2)
        #expect(abs(live.duration.seconds - (2.5 + 1.0 / 60)) < 0.0001)
        let finished = try await writer.finish(at: TestMedia.time(6))
        #expect(finished.pauses == live.pauses)
        #expect(finished.pauses.map(\.duration.seconds) == [1, 1.5])
        #expect(abs(finished.duration.seconds - 3.5) < 0.0001)
        #expect(await writer.currentStatistics == finished)
        #expect(abs(try await TestMedia.timing(of: url).duration - 3.5) < 0.05)
    }

    @Test func stoppingWhilePausedEndsWhereThePauseBegan() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url)
        for index in 0..<30 {
            try await TestMedia.append(TestMedia.frame(at: Double(index) / 30), to: writer)
        }
        await writer.pause(at: TestMedia.time(1.5))
        try await TestMedia.append(TestMedia.frame(at: 2), to: writer)
        let statistics = try await writer.finish(at: TestMedia.time(5))
        #expect(abs(statistics.duration.seconds - 1.5) < 0.001)
        #expect(statistics.pauses.map(\.start) == [TestMedia.time(1.5)])
        #expect(statistics.pauses.map(\.end) == [TestMedia.time(5)])
        #expect(abs(try await TestMedia.timing(of: url).duration - 1.5) < 0.05)
    }

    @Test func framesTakenBeforeAPauseButDeliveredAfterItAreKept() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url)
        try await TestMedia.append(TestMedia.frame(at: 0), to: writer)
        await writer.pause(at: TestMedia.time(1))
        // Taken just before the pause, delivered a moment after it was asked for.
        try await TestMedia.append(TestMedia.frame(at: 0.99), to: writer)
        await writer.resume(at: TestMedia.time(2))
        let statistics = try await writer.finish(at: TestMedia.time(3))
        #expect(statistics.framesWritten == 2)
        #expect(statistics.framesWhilePaused == 0)
    }

    @Test func pausedBeforeTheFirstFrameStartsWhenResumed() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url)
        await writer.pause(at: TestMedia.time(0))
        try await TestMedia.append(TestMedia.frame(at: 0.1), to: writer)
        await writer.resume(at: TestMedia.time(2))
        try await TestMedia.append(TestMedia.frame(at: 2.5), to: writer)
        let statistics = try await writer.finish(at: TestMedia.time(3))
        #expect(statistics.framesWritten == 2)
        #expect(abs(statistics.duration.seconds - 1) < 0.001)
    }

    @Test func framesOutOfOrderAreLeftOutWithoutFailingTheMovie() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url)
        try await TestMedia.append(TestMedia.frame(at: 0), to: writer)
        try await TestMedia.append(TestMedia.frame(at: 0.5), to: writer)
        try await TestMedia.append(TestMedia.frame(at: 0.4), to: writer)
        try await TestMedia.append(TestMedia.frame(at: 0.5), to: writer)
        let statistics = try await writer.finish(at: TestMedia.time(1))
        #expect(statistics.framesWritten == 2)
        #expect(statistics.framesDropped == 2)
    }

    @Test func noFramesMeansNothingToKeep() async throws {
        let url = TestMedia.temporaryMovie()
        let writer = try TestMedia.writer(url: url)
        await #expect(throws: RecordingWriter.WriterError.noFrames) {
            try await writer.finish(at: TestMedia.time(1))
        }
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    @Test func cancellingRemovesTheFile() async throws {
        let url = TestMedia.temporaryMovie()
        let writer = try TestMedia.writer(url: url)
        try await TestMedia.append(TestMedia.frame(at: 0), to: writer)
        await writer.cancel()
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    @Test func audioFollowsTheFramesAndItsPauses() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url, audio: RecordingAudio(system: true, microphone: .systemDefault))
        // Audio before the first frame is left out.
        await writer.appendAudio(TestMedia.audio(at: -0.04), to: .systemAudio)
        try await TestMedia.append(TestMedia.frame(at: 0), to: writer)
        var seconds = 0.0
        await writer.pause(at: TestMedia.time(1))
        while seconds < 3 {
            if seconds >= 2 { await writer.resume(at: TestMedia.time(2)) }
            await writer.appendAudio(TestMedia.audio(at: seconds), to: .systemAudio)
            await writer.appendAudio(TestMedia.audio(at: seconds, channels: 1), to: .microphone)
            seconds += 0.02
        }
        let statistics = try await writer.finish(at: TestMedia.time(3))
        #expect(abs(statistics.duration.seconds - 2) < 0.001)
        // 50 buffers a second over the two seconds kept, give or take one at each edge.
        #expect((98...101).contains(statistics.audioBuffersWritten))
        #expect((98...101).contains(statistics.microphoneBuffersWritten))
        let timing = try await TestMedia.timing(of: url)
        #expect(timing.audio.count == 2)
        for track in timing.audio {
            #expect(abs(track.upperBound - track.lowerBound - 2) < 0.1)
        }
        // With audio beside it, the video still reaches the end although its only frame came first.
        #expect(abs(timing.video.upperBound - timing.video.lowerBound - 2) < 0.05)
    }

    @Test func stopKeepsWholePCMFramesFromEachPlane() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        pcm.frameLength = 960
        let channels = try #require(pcm.floatChannelData)
        for frame in 0..<960 {
            channels[0][frame] = 0.25
            channels[1][frame] = -0.5
        }
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000), presentationTimeStamp: TestMedia.time(0), decodeTimeStamp: .invalid)
        let planar = try CMSampleBuffer(dataBuffer: nil, formatDescription: format.formatDescription, numSamples: 960, sampleTimings: [timing], sampleSizes: [])
        try planar.setDataBuffer(fromAudioBufferList: pcm.audioBufferList)
        for sample in [planar, TestMedia.audio(at: 0)] {
            let start = sample.presentationTimeStamp
            let stop = start + CMTime(value: 481, timescale: 96_000) // 240 complete frames and half a frame.
            let prefix = try #require(RecordingWriter.audioPrefix(sample, before: stop))
            #expect(prefix.numSamples == 240)
            #expect(prefix.presentationTimeStamp == start)
            #expect(prefix.duration == CMTime(value: 240, timescale: 48_000))
            #expect(RecordingWriter.audioPrefix(sample, before: start) == nil)
            #expect(RecordingWriter.audioPrefix(sample, before: start + CMTime(value: 1, timescale: 96_000)) == nil)
            #expect(RecordingWriter.audioPrefix(sample, before: start + sample.duration) === sample)
            #expect(sample.numSamples == 960)
        }
        let trimmed = try #require(RecordingWriter.audioPrefix(planar, before: TestMedia.time(0.005)))
        try trimmed.withAudioBufferList { buffers, _ in
            try #require(buffers.count == 2)
            for channel in 0..<2 {
                #expect(buffers[channel].mDataByteSize == 240 * MemoryLayout<Float>.size)
                let data = try #require(buffers[channel].mData).assumingMemoryBound(to: Float.self)
                #expect(data[239] == channels[channel][239])
            }
        }
    }

    @Test func audioOnlyStopsInsideTheFinalDelayedPacket() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try RecordingWriter(
            url: url, format: nil, audio: RecordingAudio(system: true, microphone: .systemDefault),
            queue: DispatchSerialQueue(label: "test.recording.stop")
        )
        let stop = TestMedia.time(0.025)
        writer.isMicrophoneMuted = true
        for start in [0.0, 0.02] {
            if start > 0 { await writer.stopAcceptingSamples(at: stop) }
            try await TestMedia.append(TestMedia.audio(at: start), to: .systemAudio, of: writer)
            try await TestMedia.append(TestMedia.audio(at: start, channels: 1), to: .microphone, of: writer)
        }
        let stats = try await writer.finish(at: stop)
        #expect(stats.audioBuffersWritten == 2 && stats.microphoneBuffersWritten == 2)
        #expect(stats.audioBuffersDropped == 0)
        #expect(stats.duration == stop - TestMedia.time(0))
    }

    @Test func aWriterFailureReportsOnceWithWrittenDurationAndFailsFinish() async throws {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            var firstFrames: [CMTime] = []
            var failures: [RecordingWriter.Failure] = []
            func recordFirstFrame(_ time: CMTime) { lock.withLock { firstFrames.append(time) } }
            func recordFailure(_ failure: RecordingWriter.Failure) { lock.withLock { failures.append(failure) } }
            func snapshot() -> ([CMTime], [RecordingWriter.Failure]) { lock.withLock { (firstFrames, failures) } }
        }
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = Recorder()
        let format = RecordingFormat.choose(width: 320, height: 240, framesPerSecond: 30)
        let writer = try RecordingWriter(
            url: url, format: format, audio: RecordingAudio(system: true, microphone: nil),
            queue: DispatchSerialQueue(label: "test.recording.failure"),
            onFirstFrame: { recorder.recordFirstFrame($0) },
            onFailure: { recorder.recordFailure($0) }
        )
        for index in 0..<10 {
            try await TestMedia.append(TestMedia.frame(at: Double(index) / 30), to: writer)
        }
        // Feeding a DepthFloat32 video frame to an H.264 writer causes AVAssetWriterInput.append to fail
        // and transition AVAssetWriter to .failed without throwing an Objective-C exception.
        try await TestMedia.append(TestMedia.failingVideoFrame(at: 0.5), to: writer)
        // AVAssetWriter may transition to .failed synchronously on append or asynchronously while encoding.
        var deadline = 0
        while recorder.snapshot().1.isEmpty, deadline < 200 {
            await writer.checkHealth()
            if !recorder.snapshot().1.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
            deadline += 1
        }
        // Subsequent frames, audio, and health checks must not trigger duplicate failure notifications.
        for index in 16..<22 {
            await writer.appendFrame(TestMedia.frame(at: Double(index) / 30))
            await writer.appendAudio(TestMedia.audio(at: Double(index) / 30), to: .systemAudio)
            await writer.checkHealth()
        }

        let (recordedFirstFrames, recordedFailures) = recorder.snapshot()
        try #require(recordedFirstFrames.count == 1)
        #expect(abs(recordedFirstFrames[0].seconds - TestMedia.origin) < 0.001)
        #expect(recordedFailures.count == 1)
        #expect((recordedFailures.first?.writtenDuration.seconds ?? 0) > 0.25)

        do {
            _ = try await writer.finish(at: TestMedia.time(2))
            Issue.record("Expected finish(at:) to throw writerFailed after a mid-recording failure")
        } catch RecordingWriter.WriterError.writerFailed {
            // Expected.
        }
        let stats = await writer.currentStatistics
        #expect(stats.start != nil)
        #expect(stats.framesWritten >= 10)
    }

    @Test func mutingMicrophoneLiveSilencesMicWhilePreservingSystemAudio() async throws {
        let sample = TestMedia.audio(at: 0, channels: 1)
        #expect((AudioLevel.rms(of: sample) ?? 0) > 0.01)
        let silent = try #require(RecordingWriter.silenced(sample, at: TestMedia.time(0)))
        #expect(AudioLevel.rms(of: silent) == 0)
        #expect(CMSampleBufferGetNumSamples(silent) == CMSampleBufferGetNumSamples(sample))

        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url, audio: RecordingAudio(system: true, microphone: .systemDefault))
        try await TestMedia.append(TestMedia.frame(at: 0), to: writer)

        for index in 0..<150 {
            let seconds = Double(index) / 50
            if index == 50 { writer.setMicrophoneMuted(true, at: TestMedia.time(1)) }
            // Queue a half-second of microphone packets across Unmute. Their
            // timestamps, not the state when delivered, control what is audible.
            if index == 75 { writer.setMicrophoneMuted(false, at: TestMedia.time(2)) }
            try await TestMedia.append(TestMedia.audio(at: seconds, channels: 2), to: .systemAudio, of: writer)
            try await TestMedia.append(TestMedia.audio(at: seconds, channels: 1), to: .microphone, of: writer)
        }
        let statistics = try await writer.finish(at: TestMedia.time(3))
        #expect(abs(statistics.duration.seconds - 3) < 0.001)
        #expect(statistics.microphoneBuffersWritten == 150)
        #expect(statistics.audioBuffersDropped == 0)

        // Read back decoded PCM from both tracks in the muted second [1.2, 1.8) and unmuted [0.1, 0.8).
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        try #require(audioTracks.count == 2)
        func peakRMS(of track: AVAssetTrack, in range: ClosedRange<Double>) throws -> Float {
            let interval = CMTimeRange(
                start: CMTime(seconds: range.lowerBound, preferredTimescale: 48_000),
                end: CMTime(seconds: range.upperBound, preferredTimescale: 48_000)
            )
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false,
            ])
            var peak: Float = 0
            var coveredUntil = interval.start
            let tick = CMTime(value: 1, timescale: 48_000)
            try TestMedia.readSamples(of: asset, from: output, in: interval) { buffer, _ in
                let start = buffer.presentationTimeStamp
                try #require(start.isNumeric && start <= coveredUntil + tick)
                coveredUntil = max(coveredUntil, start + CMTime(value: Int64(buffer.numSamples), timescale: 48_000))
                let rms = try #require(AudioLevel.rms(of: buffer))
                try #require(rms.isFinite)
                peak = max(peak, rms)
            }
            try #require(coveredUntil >= interval.end - tick)
            return peak
        }
        let systemMutedWindow = try peakRMS(of: audioTracks[0], in: 1.2...1.8)
        let micUnmutedWindow = try peakRMS(of: audioTracks[1], in: 0.1...0.8)
        let micMutedWindow = try peakRMS(of: audioTracks[1], in: 1.2...1.8)
        let micResumedWindow = try peakRMS(of: audioTracks[1], in: 2.1...2.8)
        #expect(systemMutedWindow > 0.01)
        #expect(micUnmutedWindow > 0.01)
        #expect(micMutedWindow < 0.001)
        #expect(micResumedWindow > 0.01)
    }
}
