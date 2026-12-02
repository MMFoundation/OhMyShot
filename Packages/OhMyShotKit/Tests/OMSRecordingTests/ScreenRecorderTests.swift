import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import Testing
@testable import OMSRecording

@MainActor private final class SessionGeneration {
    var value = 1
}

@MainActor
struct ScreenRecorderTests {
    @Test func nativeClickCirclesRequestBGRAOnlyWhenEnabled() {
        var request = ScreenRecorder.Request(
            filter: SCContentFilter(), sourceRect: nil, format: .choose(width: 320, height: 240, framesPerSecond: 30),
            audio: .none, showsCursor: true, showsClicks: true, movieURL: TestMedia.temporaryMovie()
        )
        #expect(ScreenRecorder.configuration(for: request).pixelFormat == kCVPixelFormatType_32BGRA)
        request.showsClicks = false
        #expect(ScreenRecorder.configuration(for: request).pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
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
    }

    @Test func windowFrameTrackerDetectsMovesAndResizes() {
        var tracker = WindowFrameTracker()
        let frame = CGRect(x: 40, y: 50, width: 600, height: 400)
        let firstFrameChanged = tracker.record(frame)
        #expect(!firstFrameChanged)
        let unchangedFrame = tracker.record(frame)
        #expect(!unchangedFrame)
        let moved = frame.offsetBy(dx: 80, dy: 0)
        let movedFrameChanged = tracker.record(moved)
        #expect(movedFrameChanged)
        let resizedFrameChanged = tracker.record(CGRect(x: 120, y: 50, width: 700, height: 400))
        #expect(resizedFrameChanged)
    }

    @Test func windowBoundsDecoderAcceptsSupportedMetadataRepresentations() {
        let frame = CGRect(x: 40, y: 50, width: 600, height: 400)
        #expect(WindowFrameTracker.decodeBounds(frame) == frame)
        #expect(WindowFrameTracker.decodeBounds(NSValue(rect: frame)) == frame)
        #expect(WindowFrameTracker.decodeBounds(frame.dictionaryRepresentation as NSDictionary) == frame)
        #expect(WindowFrameTracker.decodeBounds(NSNumber(value: 17)) == nil)
        #expect(WindowFrameTracker.decodeBounds(NSDictionary()) == nil)
    }

    @Test func windowCaptureUpdatesCoalesceWithoutStarvingPendingChanges() async {
        var updateCount = 0
        var releaseInitial: CheckedContinuation<Void, Never>?
        var releaseSecond: CheckedContinuation<Void, Never>?
        let queue = WindowCaptureUpdateQueue { _ in
            updateCount += 1
            if updateCount == 1 {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    releaseInitial = continuation
                }
            } else if updateCount == 2 {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    releaseSecond = continuation
                }
            }
        }
        let initialUpdate = Task { await queue.runInitialUpdate() }
        while updateCount == 0 { await Task.yield() }
        queue.request()
        queue.request()
        releaseInitial?.resume()
        while updateCount < 2 { await Task.yield() }
        queue.request()
        releaseSecond?.resume()
        while updateCount < 3 { await Task.yield() }
        queue.cancel()
        _ = await initialUpdate.value
        #expect(updateCount == 3)
    }

    @Test func cancellingInitialWindowCaptureUpdateDropsQueuedChanges() async {
        var updateCount = 0
        var releaseInitial: CheckedContinuation<Void, Never>?
        var staleRefreshes = 0
        let queue = WindowCaptureUpdateQueue { isCurrent in
            updateCount += 1
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                releaseInitial = continuation
            }
            if isCurrent() { staleRefreshes += 1 }
        }
        let initialUpdate = Task { await queue.runInitialUpdate() }
        while updateCount == 0 { await Task.yield() }
        queue.request()
        queue.cancel()
        releaseInitial?.resume()
        let updateWasStillActive = await initialUpdate.value
        #expect(updateCount == 1)
        #expect(!updateWasStillActive)
        #expect(staleRefreshes == 0)
    }

    @Test func cancellingInFlightWindowCaptureUpdateCannotTouchReplacementSession() async {
        var updateCount = 0
        var releaseUpdate: CheckedContinuation<Void, Never>?
        var updateFinished = false
        var staleMutations = 0
        let sessionGeneration = SessionGeneration()
        let queue = WindowCaptureUpdateQueue { isCurrent in
            updateCount += 1
            guard updateCount == 2 else { return }
            let startingSession = sessionGeneration.value
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                releaseUpdate = continuation
            }
            if isCurrent(), sessionGeneration.value == startingSession { staleMutations += 1 }
            updateFinished = true
        }
        #expect(await queue.runInitialUpdate())
        queue.request()
        while updateCount < 2 { await Task.yield() }
        queue.cancel()
        sessionGeneration.value += 1
        releaseUpdate?.resume()
        while !updateFinished { await Task.yield() }
        #expect(staleMutations == 0)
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
    private nonisolated static func failingVideoFrame(at seconds: Double) -> CMSampleBuffer {
        var badPixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_DepthFloat32, nil, &badPixels)
        var badDescription: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: badPixels!, formatDescriptionOut: &badDescription
        )
        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: TestMedia.time(seconds), decodeTimeStamp: .invalid
        )
        var badSample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: badPixels!, formatDescription: badDescription!,
            sampleTiming: &timing, sampleBufferOut: &badSample
        )
        return badSample!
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
            try await TestMedia.append(Self.failingVideoFrame(at: 0.3), to: recorder.writer)
            var attempts = 0
            while !recorder.hasPendingWriterFailure, attempts < 200 {
                await recorder.writer.checkHealth()
                try await Task.sleep(for: .milliseconds(10))
                attempts += 1
            }
            #expect(recorder.hasPendingWriterFailure)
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
        try await TestMedia.append(Self.failingVideoFrame(at: 0.3), to: recorder.writer)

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

    @Test func mutingMicrophoneLivePropagatesToWriterAndZeroesMeter() throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let format = RecordingFormat.choose(width: 320, height: 240, framesPerSecond: 30)
        let recorder = try ScreenRecorder(
            movieURL: url, format: format, audio: RecordingAudio(system: false, microphone: .systemDefault)
        )
        #expect(!recorder.isMicrophoneMuted)
        #expect(!recorder.writer.isMicrophoneMuted)

        recorder.isMicrophoneMuted = true
        #expect(recorder.isMicrophoneMuted)
        #expect(recorder.writer.isMicrophoneMuted)
        #expect(recorder.takeMicrophoneLevel() == 0)

        recorder.isMicrophoneMuted = false
        #expect(!recorder.isMicrophoneMuted)
        #expect(!recorder.writer.isMicrophoneMuted)
    }
}
