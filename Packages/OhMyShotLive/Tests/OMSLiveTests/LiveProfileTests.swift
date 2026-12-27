import Foundation
import Testing
import OMSLive

struct LiveProfileTests {
    @Test(arguments: [
        "https://host/live", "rtmps://user:password@host/app", "rtmp://host/live/key",
        "rtmp://host/live?secret", "rtmp://host:0/live", "rtmp://host:65536/live",
        "rtmp://host/live#fragment", "rtmps://host/", "rtmps://host//", "rtmp://host/../",
        "rtmps://ingest..example.test/app", "rtmps://-ingest.example.test/app", "rtmp://host:/app",
        "rtmp://host/live%2Fsecret", "rtmps:///app", "rtmp://host/live key",
    ])
    func rejectsEmbeddedSecretsAndInvalidDestinations(_ text: String) {
        #expect(LiveDestination(text) == nil)
    }

    @Test func persistsProfilesWithoutCredentialsAndBindsKeysToTheExactServer() throws {
        let a = try #require(LiveDestination("  RTMPS://HOST:443/live2/ "))
        let b = try #require(LiveDestination("rtmps://host:443/live"))
        #expect(a.server.absoluteString == "rtmps://host:443/live2")
        #expect(a.encrypted)
        let key = "private-key+?name=hidden"
        let value = try LiveStreamCredential.storedValue(key: key, for: a)
        #expect(LiveStreamCredential.read(value, for: a) == key)
        #expect(LiveStreamCredential.read(value, for: b) == nil)
        #expect(LiveStreamCredential.read(value, for: .twitch) == nil)
        #expect(LiveStreamCredential.read("invalid", for: a) == nil)
        let profile = LiveProfile(name: "Screen", format: LiveFormat(framesPerSecond: 60, encoder: .hardware), destination: a)
        let data = try JSONEncoder().encode(profile)
        #expect(!String(decoding: data, as: UTF8.self).contains(key))
        #expect(try JSONDecoder().decode(LiveProfile.self, from: data) == profile)
        #expect(profile.duplicate(name: "Copy").id != profile.id)
        #expect(LiveDestination.youtube.encrypted && LiveDestination.twitch.encrypted)
        #expect(LiveDestination("rtmp://127.0.0.1:1935/live")?.encrypted == false)
    }

    @Test func measuresThroughputAcrossStallsAndCounterResets() {
        var meter = LiveBitrate()
        meter.measure(bytes: 0, now: 10)
        meter.measure(bytes: 50_000, now: 10.5)
        #expect(meter.kilobitsPerSecond == 0)
        meter.measure(bytes: 1_000_000, now: 12)
        #expect(meter.kilobitsPerSecond == 4000)
        meter.measure(bytes: 1_000_000, now: 13)
        #expect(meter.kilobitsPerSecond == 0)
        meter.measure(bytes: 0, now: 13.5)
        meter.measure(bytes: 250_000, now: 15.5)
        #expect(meter.kilobitsPerSecond == 1000)
    }
}
