import Foundation
import Testing
@testable import OMSLive

@Suite(.serialized)
struct LiveEncoderRehearsalTests {
    @Test func rehearsalUsesOnlyGeneratedMediaAndHonorsCancellation() async throws {
        let format = LiveFormat(width: 640, height: 360, framesPerSecond: 24, bitrateKbps: 2400)
        let run = Task { try await LiveEncoderRehearsal.run(format: format) }
        try await Task.sleep(for: .milliseconds(100))
        run.cancel()
        await #expect(throws: CancellationError.self) { _ = try await run.value }
        let report = try await LiveEncoderRehearsal.run(format: format)
        #expect(report.expected == 48 && report.frames > 10 && report.frames <= 48)
        #expect(report.audioPackets > 75 && report.syncFrames >= 1)
        await #expect(throws: LiveEncodingError.invalidFormat) {
            _ = try await LiveEncoderRehearsal.run(format: LiveFormat(width: 0))
        }
    }
}
