import Foundation
import Testing
@testable import OMSLive

/// Only transport delivery runs on real time. The test controls setup,
/// backoff, drain, retry recovery and connection health deadlines directly.
@Suite(.serialized)
struct LivePublisherLifecycleTests {
    private let config = LivePacket(kind: .video, timestampMS: 0, payload: Data([0x17, 0]), isConfiguration: true)
    private func frame(_ time: UInt32 = 0, key: Bool = true) -> LivePacket {
        LivePacket(kind: .video, timestampMS: time, payload: Data([key ? 0x17 : 0x27, 1]), isKeyframe: key)
    }

    private func until(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(predicate())
    }

    @Test(arguments: [false, true])
    func delayedAACBeforeANewOriginCountsLossOnlyAfterReconnect(_ reconnect: Bool) async throws {
        let clock = ManualPublishClock()
        let server = try RTMPCreditReceiver(window: nil)
        defer { server.stop() }
        let publisher = LivePublisher(policy: .init(), clock: clock.source)
        defer { publisher.stop() }
        try publisher.start(server: try await server.listen(), key: "fixture")
        try await until { publisher.stats.state == .publishing }
        publisher.send(config)
        publisher.send(LivePacket(kind: .audio, timestampMS: 0, payload: Data([0xaf, 0]), isConfiguration: true))
        func audio(_ time: UInt32) {
            publisher.send(LivePacket(kind: .audio, timestampMS: time, payload: Data([0xaf, 1])))
        }
        publisher.send(frame(21))
        audio(0) // Preroll on the initial connection.
        audio(1851)
        try await until { publisher.stats.bytesSent == 8 && publisher.stats.hasSentVideo }
        #expect(publisher.stats.audioDropMilliseconds == 0)
        if reconnect {
            server.drop()
            try await until { publisher.stats.state == .reconnecting }
            clock.advance(1)
            try await until { publisher.stats.state == .publishing && publisher.stats.reconnects == 1 }
        }
        let before = publisher.stats.bytesSent
        publisher.send(frame(2000))
        if reconnect { audio(1851) } // Already delivered on the first connection.
        for time: UInt32 in [1872, 1893, 1915, 1936, 1957, 1979, 2000] { audio(time) }
        audio(1936) // A backwards timestamp is not an additional missing packet.
        try await until { publisher.stats.pendingBytes == 0 }
        #expect(publisher.stats.bytesSent - before == (reconnect ? 8 : 16))
        #expect(publisher.stats.audioDropMilliseconds == (reconnect ? 128 : 0))
    }

    @Test(arguments: [0, 1, 2])
    func stopJustBeforeEachRetryRevokesTheTimerAndCannotRestart(_ deadline: Int) async throws {
        let clock = ManualPublishClock()
        let policy = LivePublisher.Policy()
        let server = try RTMPCreditReceiver(window: nil)
        defer { server.stop() }
        let publisher = LivePublisher(policy: policy, clock: clock.source)
        defer { publisher.stop() }
        let url = try await server.listen()
        try publisher.start(server: url, key: "fixture")
        publisher.send(config)
        for index in 0...deadline {
            try await until { publisher.stats.state == .publishing }
            #expect(publisher.stats.accepted && !publisher.stats.hasSentVideo)
            publisher.send(frame())
            try await until { publisher.stats.hasSentVideo }
            server.drop()
            try await until { publisher.stats.state == .reconnecting }
            #expect(publisher.stats.accepted && !publisher.stats.hasSentVideo)
            #expect(publisher.stats.hasEverSentVideo)
            if index < deadline { clock.advance(policy.retries[index]) }
        }
        clock.advance(policy.retries[deadline] - 0.001)
        publisher.beginGracefulStop()
        publisher.beginGracefulStop()
        #expect(publisher.stats.state == .idle)
        // Deliver the already-cancelled retry while a fresh authorization is live.
        try publisher.start(server: url, key: "fixture")
        try await until { publisher.stats.state == .publishing }
        #expect(!publisher.stats.hasEverSentVideo)
        clock.advance(0.5)
        #expect(publisher.stats.reconnects == 0)
        await publisher.finish()
        clock.advance(120)
        #expect(publisher.stats.state == .idle)
        #expect(server.stats.connections == deadline + 2)
        #expect(server.stats.publishAttempts == deadline + 2)
    }

    @Test func stopDuringNegotiationNeverPublishesOrConsumesAnotherAttempt() async throws {
        let clock = ManualPublishClock()
        let server = try RTMPCreditReceiver(window: nil, stallHandshake: true)
        defer { server.stop() }
        let publisher = LivePublisher(policy: .init(), clock: clock.source)
        defer { publisher.stop() }
        try publisher.start(server: try await server.listen(), key: "fixture")
        try await until { server.stats.connections == 1 }
        publisher.beginGracefulStop()
        clock.advance(120)
        await publisher.finish()
        #expect(server.stats.connections == 1 && server.stats.publishAttempts == 0)
        #expect(!publisher.stats.accepted && publisher.stats.state == .idle)
    }

    @Test func acceptedSocketAloneCanDrainAndDeleteOnce() async throws {
        let clock = ManualPublishClock()
        let server = try RTMPCreditReceiver(window: nil)
        defer { server.stop() }
        let publisher = LivePublisher(policy: .init(), clock: clock.source)
        defer { publisher.stop() }
        let url = try await server.listen()
        try publisher.start(server: url, key: "fixture")
        try await until { publisher.stats.state == .publishing }
        #expect(publisher.needsKeyframe)
        #expect(!publisher.needsKeyframe)
        clock.advance(0.25)
        #expect(publisher.needsKeyframe)
        publisher.send(config)
        publisher.send(frame())
        try await until { publisher.stats.hasSentVideo }
        #expect(!publisher.needsKeyframe)
        publisher.beginGracefulStop()
        publisher.beginGracefulStop()
        publisher.send(frame(40, key: false))
        async let a: Void = publisher.finish()
        async let b: Void = publisher.finish()
        _ = await (a, b)
        try await until { server.stats.closed >= 1 }
        #expect(publisher.stats.bytesSent == 6 && publisher.stats.droppedFrames == 0)
        #expect(publisher.stats.state == .idle && publisher.stats.accepted)
        let marker = Data("deleteStream".utf8)
        let wire = server.stats.wire
        let range = try #require(wire.range(of: marker))
        #expect(wire[range.upperBound...].range(of: marker) == nil)

        try publisher.start(server: url, key: "fixture")
        try await until { publisher.stats.state == .publishing }
        publisher.beginGracefulStop()
        server.drop()
        try await until { publisher.stats.state == .idle }
        await publisher.finish()
        clock.advance(120)
        #expect(server.stats.publishAttempts == 2 && publisher.stats.reconnects == 0)
    }

    @Test func stableMediaResetsOnlyTheRetryStreakAndQuietLinksRemainHealthy() async throws {
        let clock = ManualPublishClock()
        let server = try RTMPCreditReceiver(window: nil, respondToPing: false)
        defer { server.stop() }
        let publisher = LivePublisher(policy: .init(retries: [1]), clock: clock.source)
        defer { publisher.stop() }
        try publisher.start(server: try await server.listen(), key: "fixture")
        publisher.send(config)
        try await until { publisher.stats.state == .publishing }
        server.drop()
        try await until { publisher.stats.state == .reconnecting }
        for i in 0..<3 {
            publisher.send(LivePacket(kind: .audio, timestampMS: UInt32(i * 21), payload: Data([0xaf, 1])))
        }
        #expect(publisher.stats.audioDropMilliseconds == 64)
        clock.advance(1)
        try await until { publisher.stats.state == .publishing }
        #expect(publisher.stats.retryStreak == 1)
        for index in 0...65 {
            if index > 0 { clock.advance(3) }
            publisher.send(frame(UInt32(index * 3000), key: index == 0))
            try await until { publisher.stats.pendingBytes == 0 }
            #expect(publisher.stats.retryStreak == (index >= 20 ? 0 : 1))
        }
        #expect(publisher.stats.hasSentVideo && publisher.stats.lastMediaAgeMilliseconds == 0)
        #expect(publisher.stats.reconnects == 1 && server.stats.connections == 2)
        server.drop()
        try await until { publisher.stats.state == .reconnecting }
        clock.advance(1)
        try await until { publisher.stats.state == .publishing }
        #expect(publisher.stats.reconnects == 2 && publisher.stats.retryStreak == 1)
        server.drop()
        try await until { publisher.stats.state == .failed }
        #expect(publisher.stats.failure == .network)
        #expect(server.stats.connections == 3)
    }

    @Test(arguments: [false, true])
    func outstandingMediaStallsEvenWithInboundControlTraffic(blockedByCredit: Bool) async throws {
        let clock = ManualPublishClock()
        let server = try RTMPCreditReceiver(window: blockedByCredit ? 16384 : nil, holdAcks: true,
                                             stallMedia: !blockedByCredit)
        defer { server.stop() }
        let publisher = LivePublisher(policy: .init(idleTimeout: 3, retries: []), clock: clock.source)
        defer { publisher.stop() }
        try publisher.start(server: try await server.listen(), key: "fixture")
        try await until { publisher.stats.state == .publishing }
        publisher.send(config)
        publisher.send(LivePacket(kind: .video, timestampMS: 0, payload: Data(count: 7 * 1024 * 1024), isKeyframe: true))
        try await until { publisher.stats.pendingBytes > 0 }
        for _ in 0..<5 where publisher.stats.state == .publishing {
            server.ping()
            try await Task.sleep(for: .milliseconds(20))
            clock.advance(1)
        }
        #expect(publisher.stats.state == .failed && publisher.stats.failure == .stalled)
        #expect(publisher.stats.droppedFrames == 1 && publisher.stats.pendingBytes == 0)
        #expect(publisher.stats.reconnects == 0)
    }

    @Test func privacyStopRevokesAnAcceptedSocketWhileWaitingForCredit() async throws {
        let clock = ManualPublishClock()
        let server = try RTMPCreditReceiver(holdAcks: true)
        defer { server.stop() }
        let publisher = LivePublisher(policy: .init(), clock: clock.source)
        defer { publisher.stop() }
        try publisher.start(server: try await server.listen(), key: "fixture")
        try await until { publisher.stats.state == .publishing }
        publisher.send(config)
        publisher.send(LivePacket(kind: .video, timestampMS: 0, payload: Data(count: 100_000), isKeyframe: true))
        try await until { publisher.stats.pendingBytes > 0 }
        #expect(!publisher.stats.hasSentVideo && publisher.stats.bytesSent == 0)
        publisher.beginGracefulStop()
        clock.advance(0.1)
        #expect(publisher.stats.queueAgeMilliseconds == 100)
        publisher.stop()
        server.resumeAcks()
        await publisher.finish()
        clock.advance(100)
        #expect(publisher.stats.state == .idle && publisher.stats.pendingBytes == 0)
        #expect(server.stats.connections == 1 && publisher.stats.droppedFrames == 1)
    }

    @Test func encoderThatNeverFinishesCannotKeepADrainingLinkOpen() async throws {
        let clock = ManualPublishClock()
        let server = try RTMPCreditReceiver(window: nil)
        defer { server.stop() }
        let publisher = LivePublisher(policy: .init(), clock: clock.source)
        defer { publisher.stop() }
        try publisher.start(server: try await server.listen(), key: "fixture")
        try await until { publisher.stats.state == .publishing }
        publisher.beginGracefulStop()
        clock.advance(1.9)
        #expect(publisher.stats.state == .publishing)
        publisher.beginGracefulStop()
        clock.advance(0.2)
        try await until { server.stats.closed == 1 }
        #expect(publisher.stats.state == .idle)
        await publisher.finish()
        #expect(server.stats.connections == 1 && publisher.stats.reconnects == 0)
    }

    @Test(arguments: [false, true])
    func readinessFollowsTheRequiredPictureAcrossTwoQueuedIDRs(configChanged: Bool) async throws {
        let server = try RTMPCreditReceiver(holdAcks: true)
        defer { server.stop() }
        let publisher = LivePublisher()
        defer { publisher.stop() }
        try publisher.start(server: try await server.listen(), key: "fixture")
        try await until { publisher.stats.state == .publishing }
        publisher.send(config)
        publisher.send(LivePacket(kind: .video, timestampMS: 0, payload: Data(count: 20000), isKeyframe: true))
        if configChanged {
            publisher.send(LivePacket(kind: .video, timestampMS: 40, payload: Data([0x17, 0, 1]), isConfiguration: true))
        }
        publisher.send(LivePacket(kind: .video, timestampMS: 40, payload: Data(count: 20000), isKeyframe: true))
        try await until { server.stats.receivedBytes == 16384 }
        #expect(!publisher.stats.hasEverSentVideo && !publisher.stats.hasSentVideo)
        server.acknowledgeOnce()
        try await until { server.stats.receivedBytes == 32768 && publisher.stats.hasEverSentVideo }
        #expect(publisher.stats.hasSentVideo == !configChanged)
        #expect(publisher.stats.bytesSent == 20002 && publisher.stats.pendingBytes > 0)
        server.resumeAcks()
        try await until { publisher.stats.pendingBytes == 0 && publisher.stats.hasSentVideo }
        await publisher.finish()
        #expect(publisher.stats.hasEverSentVideo && !publisher.stats.hasSentVideo)
    }

    @Test func exceptionalIDRCanStartButImpossiblePicturesProduceAnActionableFailure() async throws {
        let server = try RTMPCreditReceiver(window: 131072, holdAcks: true)
        defer { server.stop() }
        let publisher = LivePublisher()
        defer { publisher.stop() }
        try publisher.start(server: try await server.listen(), key: "fixture")
        try await until { publisher.stats.state == .publishing }
        publisher.send(LivePacket(kind: .audio, timestampMS: 0, payload: Data([0xaf, 1])))
        #expect(publisher.stats.audioDropMilliseconds == 0)
        publisher.send(config)
        let size = 13_430_960
        publisher.send(LivePacket(kind: .video, timestampMS: 21, payload: Data(count: size), isKeyframe: true))
        publisher.send(frame(54, key: false))
        #expect(publisher.stats.pendingBytes > LivePublishBuffer.normalBytes)
        #expect(publisher.stats.droppedFrames == 0)
        try await until { server.stats.receivedBytes == 131072 }
        server.resumeAcks()
        try await until { publisher.stats.hasSentVideo && server.stats.receivedBytes > size }
        try await until { publisher.stats.pendingBytes == 0 }
        #expect(publisher.stats.bytesSent == UInt64(size + 4) && publisher.stats.droppedFrames == 0)
        let impossible = LivePacket(kind: .video, timestampMS: 1000, payload: Data(count: 0x100_0000), isKeyframe: true)
        publisher.send(impossible)
        #expect(publisher.stats.state == .publishing && !publisher.stats.hasSentVideo)
        publisher.send(impossible)
        publisher.send(impossible)
        #expect(publisher.stats.state == .failed && publisher.stats.failure == .oversizedFrame)
        #expect(publisher.stats.droppedFrames == 3 && publisher.stats.reconnects == 0)
    }
}

private final class ManualPublishClock: @unchecked Sendable {
    private struct Deadline {
        let time: TimeInterval
        let queue: DispatchQueue
        let action: @Sendable () -> Void
    }

    private let lock = NSLock()
    private var time: TimeInterval = 0
    private var jobs: [Deadline] = []

    var source: LivePublishClock {
        LivePublishClock(now: { self.lock.withLock { self.time } }, schedule: { queue, delay, action in
            self.lock.withLock { self.jobs.append(Deadline(time: self.time + delay, queue: queue, action: action)) }
            // Intentionally deliver cancelled events too, simulating callbacks
            // that are already enqueued at the instant the operator clicks Stop.
            return DispatchWorkItem(block: action)
        })
    }

    func advance(_ interval: TimeInterval) {
        let due = lock.withLock {
            time += interval
            let ready = jobs.filter { $0.time <= time }
            jobs.removeAll { $0.time <= time }
            return ready
        }
        for job in due.sorted(by: { $0.time < $1.time }) { job.queue.sync(execute: job.action) }
    }
}
