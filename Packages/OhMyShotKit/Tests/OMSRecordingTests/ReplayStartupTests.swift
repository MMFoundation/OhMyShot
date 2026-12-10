import CoreMedia
import ScreenCaptureKit
import Testing
@testable import OMSRecording

@MainActor
struct ReplayStartupTests {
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
