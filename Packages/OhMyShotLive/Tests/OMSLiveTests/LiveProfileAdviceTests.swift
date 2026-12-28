import Foundation
import Testing
@testable import OMSLive

struct LiveProfileAdviceTests {
    @Test func guidanceIsAdvisoryAndSpecificToThePreset() {
        var format = LiveFormat(width: 1920, height: 1080, framesPerSecond: 60)
        #expect(LiveRateAdvice.check(format: format, destination: .youtube) == .youtubeMinimum(6000))
        #expect(LiveRateAdvice.check(format: format, destination: .twitch) == .twitchTarget(6000))
        #expect(LiveRateAdvice.check(format: format, destination: nil) == nil)
        #expect(LiveRateAdvice.check(format: format, destination: LiveDestination("rtmps://example.test/live")) == nil)
        #expect(format.bitrateKbps == 4500)
        format.bitrateKbps = 6000
        #expect(LiveRateAdvice.check(format: format, destination: .youtube) == nil)
        #expect(LiveRateAdvice.check(format: format, destination: .twitch) == nil)
        format.width = 3840
        format.height = 2160
        #expect(LiveRateAdvice.check(format: format, destination: .youtube) == .youtubeMinimum(14000))
        #expect(LiveRateAdvice.check(format: format, destination: .twitch) == .twitchResolution)
        format.framesPerSecond = 30
        #expect(LiveRateAdvice.check(format: format, destination: .youtube) == .youtubeMinimum(11000))
    }
}
