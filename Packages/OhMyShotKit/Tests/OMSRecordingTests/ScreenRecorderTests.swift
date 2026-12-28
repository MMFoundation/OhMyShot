import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import Testing
@testable import OMSRecording

private extension ScreenRecorder {
    convenience init(movieURL: URL, format: RecordingFormat, audio: RecordingAudio) throws {
        try self.init(Request(
            filter: SCContentFilter(), sourceRect: nil, format: format, audio: audio,
            showsCursor: false, showsClicks: false, movieURL: movieURL
        ))
    }
}

@MainActor
struct ScreenRecorderTests {
    private static let frameStatus = CMSampleBuffer.PerSampleAttachmentsDictionary.Key(
        rawValue: SCStreamFrameInfo.status.rawValue as CFString
    )

    @Test func recordingAndReplayUseOnlyTheStatusAttachment() throws {
        let sample = TestMedia.frame(at: 0)
        let image = try #require(sample.imageBuffer)
        let other = CMSampleBuffer.PerSampleAttachmentsDictionary.Key(rawValue: SCStreamFrameInfo.dirtyRects.rawValue as CFString)
        sample.sampleAttachments[0][other] = [NSValue(rect: CGRect(x: 4, y: 10, width: 30, height: 60))]
        sample.sampleAttachments[0][Self.frameStatus] = NSNumber(value: SCFrameStatus.complete.rawValue)
        #expect(sample.completedScreenImage === image)
        #expect((sample.sampleAttachments[0][other] as? [NSValue])?.count == 1)
    }

    @Test func recordingAndReplayRejectFramesWithoutACompletePicture() {
        let sample = TestMedia.frame(at: 1)
        #expect(sample.completedScreenImage == nil)
        for status in [SCFrameStatus.started, .idle, .blank, .suspended, .stopped] {
            sample.sampleAttachments[0][Self.frameStatus] = status.rawValue
            #expect(sample.completedScreenImage == nil)
        }
        sample.sampleAttachments[0][Self.frameStatus] = Int.max
        #expect(sample.completedScreenImage == nil)
        sample.sampleAttachments[0][Self.frameStatus] = "not a status"
        #expect(sample.completedScreenImage == nil)
        let audio = TestMedia.audio(at: 1)
        audio.sampleAttachments[0][Self.frameStatus] = SCFrameStatus.complete.rawValue
        #expect(audio.completedScreenImage == nil)
    }

    @Test func nativeClickCirclesRequestBGRAOnlyWhenEnabled() {
        var request = ScreenRecorder.Request(
            filter: SCContentFilter(), sourceRect: nil, format: .choose(width: 320, height: 240, framesPerSecond: 30),
            audio: .none, showsCursor: true, showsClicks: true, movieURL: TestMedia.temporaryMovie()
        )
        #expect(ScreenRecorder.configuration(for: request).pixelFormat == kCVPixelFormatType_32BGRA)
        request.showsClicks = false
        #expect(ScreenRecorder.configuration(for: request).pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    }

    @Test func screenAndSoundConfigureTheSameTracks() {
        for audio in [RecordingAudio.none, .init(system: false, microphone: .systemDefault), .init(system: true, microphone: .device("mic"))] {
            let request = ScreenRecorder.Request(
                filter: SCContentFilter(), sourceRect: nil, format: .choose(width: 320, height: 240, framesPerSecond: 30),
                audio: audio, showsCursor: false, showsClicks: false, movieURL: TestMedia.temporaryMovie()
            )
            for settings in [ScreenRecorder.configuration(for: request), ScreenRecorder.soundConfiguration(for: audio)] {
                #expect(settings.capturesAudio == audio.system)
                #expect(settings.captureMicrophone == (audio.microphone != nil))
                #expect(settings.microphoneCaptureDeviceID == audio.microphone?.deviceID)
                #expect(settings.excludesCurrentProcessAudio)
                #expect(settings.sampleRate == 48_000)
                #expect(settings.channelCount == 2)
            }
        }
    }

    @Test func displayBoundWindowFilterUsesDisplayShadowConfiguration() {
        var request = ScreenRecorder.Request(
            filter: SCContentFilter(), sourceRect: nil, format: .choose(width: 320, height: 240, framesPerSecond: 30),
            audio: .none, showsCursor: false, showsClicks: false, movieURL: TestMedia.temporaryMovie()
        )
        let independent = ScreenRecorder.configuration(for: request)
        #expect(independent.ignoreShadowsSingleWindow)
        #expect(!independent.ignoreShadowsDisplay)

        request.usesDisplayBoundWindowFilter = true
        let displayBound = ScreenRecorder.configuration(for: request)
        #expect(!displayBound.ignoreShadowsSingleWindow)
        #expect(displayBound.ignoreShadowsDisplay)
        #expect(!displayBound.includeChildWindows)
    }

    @Test func displayBoundWindowConfigurationIncludesItsSourceRect() {
        let crop = CGRect(x: 70, y: 90, width: 640, height: 360)
        let request = ScreenRecorder.Request(
            filter: SCContentFilter(), sourceRect: crop, format: .choose(width: 640, height: 360, framesPerSecond: 30),
            audio: .none, showsCursor: false, showsClicks: false, movieURL: TestMedia.temporaryMovie(),
            usesDisplayBoundWindowFilter: true
        )
        let configuration = ScreenRecorder.configuration(for: request)
        #expect(configuration.sourceRect == crop)
        #expect(configuration.ignoreShadowsDisplay)
        #expect(!configuration.ignoreShadowsSingleWindow)
    }

    @Test func streamInterruptionsPreserveTheirCauseIncludingDuringStartup() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = try ScreenRecorder(movieURL: url, format: .choose(width: 320, height: 240, framesPerSecond: 30), audio: .none)
        let error = NSError(domain: "stream", code: 17)
        var liveDelegate: (any SCStreamDelegate)?
        let stream = SCStream(filter: SCContentFilter(), configuration: SCStreamConfiguration(), delegate: nil)
        try await recorder.start { delegate in
            liveDelegate = delegate
            delegate.stream?(stream, didStopWithError: error)
            for _ in 0..<100 where recorder.pendingStreamInterruption == nil { await Task.yield() }
            #expect(recorder.pendingStreamInterruption != nil)
        }
        #expect(recorder.takePendingStreamInterruption() as NSError? === error)
        #expect(recorder.takePendingStreamInterruption() == nil)
        let delegate = try #require(liveDelegate)
        let received: NSError = await withCheckedContinuation { continuation in
            recorder.onStreamStopped = { continuation.resume(returning: $0 as NSError) }
            delegate.stream?(stream, didStopWithError: error)
        }
        #expect(received === error)
        await recorder.cancel()
    }

    @Test func aRecordingKeepsTheDisplayAwakeAndTheReplayBufferDoesNot() {
        #expect(ScreenRecorder.activityOptions.contains(.idleDisplaySleepDisabled))
        #expect(ScreenRecorder.activityOptions.contains(.userInitiated))
        guard #available(macOS 27, *) else { return }
        #expect(!ReplayBuffer.activityOptions.contains(.idleDisplaySleepDisabled))
        #expect(!ReplayBuffer.activityOptions.contains(.idleSystemSleepDisabled))
    }

    @Test func writerFailureDuringStartupIsNotLostBeforeSessionIsInstalled() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let format = RecordingFormat.choose(width: 320, height: 240, framesPerSecond: 30)
        let recorder = try ScreenRecorder(movieURL: url, format: format, audio: .none)

        // Mirrors RecordingCoordinator: the recording session is only installed once start() returns.
        var sessionInstalled = false
        var prematureCallbacks = 0
        var handledFailures: [RecordingWriter.Failure] = []
        recorder.onWriterFailed = { failure in
            guard sessionInstalled else {
                prematureCallbacks += 1
                return
            }
            handledFailures.append(failure)
        }

        try await recorder.start { _ in
            for index in 0..<5 {
                try await TestMedia.append(TestMedia.frame(at: Double(index) / 30), to: recorder.writer)
            }
            try await TestMedia.append(TestMedia.failingVideoFrame(at: 0.3), to: recorder.writer)
            var attempts = 0
            while recorder.pendingWriterFailure == nil, attempts < 200 {
                await recorder.writer.checkHealth()
                try await Task.sleep(for: .milliseconds(10))
                attempts += 1
            }
            #expect(recorder.pendingWriterFailure != nil)
        }

        #expect(prematureCallbacks == 0)
        #expect(recorder.state == .recording)

        // Install session right after start() returns, then drain any startup failure before showing chrome.
        sessionInstalled = true
        if let pending = recorder.takePendingWriterFailure() {
            handledFailures.append(pending)
            do {
                _ = try await recorder.stop()
            } catch RecordingWriter.WriterError.writerFailed {
                // Expected after a writer failure.
            }
        }

        #expect(handledFailures.count == 1)
        #expect(recorder.takePendingWriterFailure() == nil)
        #expect(recorder.state == .finished)
    }

    @Test func writerFailureAfterStartupReturnsStillDeliversToCallback() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let format = RecordingFormat.choose(width: 320, height: 240, framesPerSecond: 30)
        let recorder = try ScreenRecorder(movieURL: url, format: format, audio: .none)

        var handledFailures: [RecordingWriter.Failure] = []
        recorder.onWriterFailed = { failure in
            handledFailures.append(failure)
        }

        try await recorder.start { _ in }
        #expect(recorder.takePendingWriterFailure() == nil)
        #expect(recorder.state == .recording)

        for index in 0..<5 {
            try await TestMedia.append(TestMedia.frame(at: Double(index) / 30), to: recorder.writer)
        }
        try await TestMedia.append(TestMedia.failingVideoFrame(at: 0.3), to: recorder.writer)

        var attempts = 0
        while handledFailures.isEmpty, attempts < 200 {
            await recorder.checkWriterHealth()
            try await Task.sleep(for: .milliseconds(10))
            attempts += 1
        }
        #expect(handledFailures.count == 1)
        do {
            _ = try await recorder.stop()
        } catch RecordingWriter.WriterError.writerFailed {
            // Expected after a writer failure.
        }
        #expect(recorder.state == .finished)
    }

    @Test(arguments: [false, true], [false, true])
    func stopDuringStreamStartupUsesTheFirstCutoff(soundOnly: Bool, earlierSamples: Bool) async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let audio = RecordingAudio(system: true, microphone: .systemDefault)
        let recorder: ScreenRecorder
        if soundOnly {
            recorder = try ScreenRecorder(soundOf: audio, filter: SCContentFilter(), movieURL: url)
        } else {
            recorder = try ScreenRecorder(movieURL: url, format: .choose(width: 320, height: 240, framesPerSecond: 30),
                                          audio: audio)
        }
        let writer = recorder.writer
        let cutoff = TestMedia.time(1)
        try await recorder.start { _ in
            // startCapture hasn't returned. A late packet from before the click
            // is kept, but even the first frame must be refused if it is newer.
            #expect(recorder.state == .idle)
            #expect(recorder.requestStop(at: cutoff) == cutoff)
            #expect(recorder.requestStop(at: TestMedia.time(2)) == cutoff)
            for time in earlierSamples ? [0.0, 1.0, 1.5] : [1.0, 1.5] {
                if !soundOnly { try await TestMedia.append(TestMedia.frame(at: time), to: writer) }
                try await TestMedia.append(TestMedia.audio(at: time), to: .systemAudio, of: writer)
                try await TestMedia.append(TestMedia.audio(at: time, channels: 1), to: .microphone, of: writer)
            }
        }
        #expect(recorder.requestStop() == cutoff)
        if earlierSamples {
            let stats = try await recorder.stop()
            #expect(stats.framesWritten == (soundOnly ? 0 : 1))
            #expect(stats.audioBuffersWritten == 1 && stats.microphoneBuffersWritten == 1)
            #expect(abs(stats.duration.seconds - 1) < 0.001)
        } else {
            await #expect(throws: RecordingWriter.WriterError.noFrames) { try await recorder.stop() }
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
        #expect(recorder.state == .finished)
    }

    @Test func cancellingBeforeStartupClosesTheUnstartedWriter() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = try ScreenRecorder(movieURL: url, format: .choose(width: 320, height: 240, framesPerSecond: 30),
                                          audio: .none)
        await recorder.cancel()
        try await recorder.start { _ in Issue.record("A cancelled setup started recording") }
        #expect(recorder.state == .finished && !FileManager.default.fileExists(atPath: url.path))
    }

    @Test func stopKeepsDelayedPreStopSamplesAndRejectsLaterAudioAndVideo() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = try ScreenRecorder(
            movieURL: url, format: .choose(width: 320, height: 240, framesPerSecond: 30),
            audio: RecordingAudio(system: true, microphone: .systemDefault)
        )
        try await recorder.start { _ in }
        let writer = recorder.writer
        let start = ScreenRecorder.hostTime().seconds.rounded(.down) - TestMedia.origin - 1
        try await TestMedia.append(TestMedia.frame(at: start), to: writer)
        let stop = recorder.requestStop()
        let boundary = stop.seconds - TestMedia.origin
        // Simulate an asynchronous stream shutdown. The pre-stop data arrives
        // after the click and must make it into the completed recording.
        recorder.queue.sync {
            writer.assumeIsolated { writer in
                for time in [boundary - 0.15, boundary + 0.5] {
                    writer.appendFrame(TestMedia.frame(at: time))
                    writer.appendAudio(TestMedia.audio(at: time), to: .systemAudio)
                    writer.appendAudio(TestMedia.audio(at: time, channels: 1), to: .microphone)
                }
            }
        }
        #expect(recorder.requestStop() == stop)
        let statistics = try await recorder.stop()
        #expect(statistics.framesWritten == 2)
        #expect(statistics.audioBuffersWritten == 1 && statistics.microphoneBuffersWritten == 1)
        #expect(abs(statistics.duration.seconds - (boundary - start)) < 0.001)
    }

    @Test func transitionsPrecedeLaterSamplesWhileTheMainActorIsBusy() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = try ScreenRecorder(
            movieURL: url, format: .choose(width: 320, height: 240, framesPerSecond: 30),
            audio: RecordingAudio(system: true, microphone: nil)
        )
        try await recorder.start { _ in }
        let writer = recorder.writer
        // Align both clocks exactly. Rounding an arbitrary video PTS to 48 kHz can put sound before frame one.
        let start = ScreenRecorder.hostTime().seconds.rounded(.down) - TestMedia.origin - 1
        try await TestMedia.append(TestMedia.frame(at: start), to: writer)
        try await TestMedia.append(TestMedia.audio(at: start), to: .systemAudio, of: writer)

        // Feed the delivery queue without yielding the main actor to a deferred pause or resume.
        func deliver() -> (paused: Bool, stats: RecordingWriter.Statistics) {
            recorder.queue.sync {
                writer.assumeIsolated { writer in
                    let time = ScreenRecorder.hostTime().seconds - TestMedia.origin + 0.001
                    writer.appendFrame(TestMedia.frame(at: time))
                    writer.appendAudio(TestMedia.audio(at: time), to: .systemAudio)
                    return (writer.isPaused, writer.currentStatistics)
                }
            }
        }
        recorder.pause()
        let paused = deliver()
        recorder.resume()
        let resumed = deliver()
        #expect(paused.paused && !resumed.paused)
        #expect(paused.stats.framesWhilePaused == 1)
        #expect(paused.stats.framesWritten == 1)
        #expect(paused.stats.audioBuffersWritten == 1)
        #expect(paused.stats.audioBuffersDropped == 1)
        #expect(resumed.stats.framesWhilePaused == 1)
        #expect(resumed.stats.audioBuffersWritten == 2)
        #expect(resumed.stats.audioBuffersDropped == 1)
        await recorder.cancel()
    }

    @Test(arguments: [false, true], [false, true])
    func stopRemembersMissingSoundWithoutWaitingForAnotherTick(system: Bool, muted: Bool) async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = try ScreenRecorder(
            soundOf: RecordingAudio(system: system, microphone: .systemDefault), filter: SCContentFilter(), movieURL: url
        )
        try await recorder.start { _ in }
        recorder.isMicrophoneMuted = muted
        let cutoff = ScreenRecorder.hostTime() + CMTime(value: 6, timescale: 1)
        recorder.requestStop(at: cutoff)
        #expect(recorder.requestStop() == cutoff)
        let stats = await recorder.currentStatistics()
        #expect(stats.hadAudioInterruption == (system || !muted))
        await recorder.cancel()
    }

    @Test func mutingMicrophoneLivePropagatesToWriterAndZeroesMeter() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let format = RecordingFormat.choose(width: 320, height: 240, framesPerSecond: 30)
        let recorder = try ScreenRecorder(
            movieURL: url, format: format, audio: RecordingAudio(system: false, microphone: .systemDefault)
        )
        var sink: (any SCStreamOutput)?
        try await recorder.start { sink = $0 as? any SCStreamOutput }
        let output = try #require(sink)
        let stream = SCStream(filter: SCContentFilter(), configuration: SCStreamConfiguration(), delegate: nil)
        let beforeMute = ScreenRecorder.hostTime().seconds - TestMedia.origin - 1
        func deliverTone(at time: Double) {
            recorder.queue.sync {
                output.stream?(stream, didOutputSampleBuffer: TestMedia.audio(at: time, channels: 1), of: .microphone)
            }
        }
        #expect(!recorder.isMicrophoneMuted)
        #expect(!recorder.writer.isMicrophoneMuted)
        deliverTone(at: beforeMute)
        #expect(try #require(recorder.takeMicrophoneLevel()) > 0)
        deliverTone(at: beforeMute + 0.02)

        recorder.isMicrophoneMuted = true
        #expect(recorder.isMicrophoneMuted)
        #expect(recorder.writer.isMicrophoneMuted)
        #expect(recorder.takeMicrophoneLevel() == 0)
        let duringMute = ScreenRecorder.hostTime().seconds - TestMedia.origin
        deliverTone(at: duringMute)

        recorder.isMicrophoneMuted = false
        #expect(!recorder.isMicrophoneMuted)
        #expect(!recorder.writer.isMicrophoneMuted)
        #expect(recorder.takeMicrophoneLevel() == 0)
        deliverTone(at: duringMute)
        #expect(recorder.takeMicrophoneLevel() == 0)
        deliverTone(at: ScreenRecorder.hostTime().seconds - TestMedia.origin + 0.02)
        #expect(try #require(recorder.takeMicrophoneLevel()) > 0)
        await recorder.cancel()
    }
}
