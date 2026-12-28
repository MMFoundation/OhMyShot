import CoreMedia
import Foundation
import OMSCore
import ScreenCaptureKit
import Testing
@testable import OMSRecording

@MainActor
struct ReplayStartupTests {
    @Test func streamFailureBeforeStartReturnsDoesNotPublishADeadBuffer() async throws {
        let buffer = ReplayBuffer(request(fps: 30))
        let failure = NSError(domain: "ReplayStartupTest", code: 41)
        var previous: (any SCStreamDelegate)?
        do {
            try await buffer.start(whileWanted: { true }) { stream, delegate in
                previous = delegate
                delegate.stream?(stream, didStopWithError: failure)
                await Task.yield()
            }
            Issue.record("A stopped stream was published as ready")
        } catch {
            #expect(error as NSError === failure)
        }
        #expect(!buffer.isRunning && !buffer.stats.hasVideo)
        try await buffer.start(whileWanted: { true }) { stream, _ in
            previous?.stream?(stream, didStopWithError: failure)
            await Task.yield()
        }
        #expect(buffer.isRunning)
        await buffer.stop()
    }

    @Test func unpluggingWhileSavingRetainsTheExportUntilItFinishes() async throws {
        let exports = ReplayExports()
        let (gate, release) = AsyncStream<Void>.makeStream()
        var events: [String] = []
        let clip = URL(fileURLWithPath: "/synthetic/replay.mov")
        let saving = exports.begin {
            events.append("export")
            for await _ in gate {}
            events.append("saved")
            return ReplayRingBuffer.ExportOutcome(url: clip, audioTracks: [.systemAudio, .microphone], duration: 8)
        }
        let closing = Task {
            await exports.finish()
            events.append("release")
        }
        await Task.yield()
        #expect(!events.contains("release"))
        release.finish()
        await closing.value
        #expect(events == ["export", "saved", "release"])
        #expect(try await saving.value.audioTracks == [.systemAudio, .microphone])
    }

    @Test func displayReplacementDuringPreparationWithdrawsTheStart() async throws {
        let identity = DisplayIdentity(uuid: UUID(), vendor: 1, model: 2, serial: 3, isBuiltIn: false)
        let screen = DisplayInfo(id: 7, name: "Test", frame: .zero, pixelSize: .zero, backingScale: 1,
                                 maximumPotentialEDR: 1, identity: identity)
        let other = DisplayInfo(id: 7, name: "Test", frame: .zero, pixelSize: .zero, backingScale: 1, maximumPotentialEDR: 1,
                                identity: .init(uuid: UUID(), vendor: 1, model: 2, serial: 4, isBuiltIn: false))
        var selection = ReplayDisplaySelection()
        selection.toggle(screen, in: .init(displays: [screen]), revision: 0)
        let buffer = ReplayBuffer(request(fps: 30))
        var current = screen
        try await buffer.start {
            defer { current = other }
            return ReplayCapturePlan(
                layout: .init(displays: [current]), revision: 0, mode: .selectedDisplays, selection: selection,
                focused: current.id, armed: true, sleeping: false, pausedForPower: false, hasPermission: true
            ).stillWants(screen)
        }
        #expect(!buffer.isRunning)
        #expect(!buffer.stats.hasVideo)
    }

    @Test(arguments: [30, 60])
    func captureAndEncoderUseTheChosenCadence(fps: Int) {
        let request = request(fps: fps)
        let interval = CMTime(value: 1, timescale: CMTimeScale(fps))
        #expect(ReplayBuffer.configuration(for: request).minimumFrameInterval == interval)
        #expect(ReplayBuffer(request).encodingFormat.frameInterval == interval)
    }

    @Test func aCancelledTaskDoesNotArmTheStream() async {
        let buffer = ReplayBuffer(request(fps: 30))
        let start = Task { try await buffer.start() }
        start.cancel()
        await #expect(throws: CancellationError.self) { try await start.value }
        #expect(!buffer.isRunning)
        #expect(!buffer.stats.hasVideo)
    }

    @Test func aWithdrawnDisplayDoesNotStartCapturingAfterPreparation() async throws {
        let buffer = ReplayBuffer(request(fps: 30))
        var calls = 0
        try await buffer.start {
            calls += 1
            return calls == 1
        }
        #expect(calls == 2)
        #expect(!buffer.isRunning)
        #expect(!buffer.stats.hasVideo)
    }

    private func request(fps: Int) -> ReplayBuffer.Request {
        .init(filter: SCContentFilter(), width: 320, height: 180, framesPerSecond: fps,
              showsCursor: false, capturesSystemAudio: false, microphone: nil)
    }
}
