import Foundation
import Testing
@testable import OMSLive

struct RTMPCreditTests {
    private let window = 16384
    private let configuration = Data([0x17, 0])

    private func waitFor(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !predicate() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(predicate())
    }

    private func sendPicture(_ body: Data, to publisher: LivePublisher) {
        publisher.send(LivePacket(kind: .video, timestampMS: 500, payload: configuration, isConfiguration: true))
        publisher.send(LivePacket(kind: .video, timestampMS: 500, payload: body, isKeyframe: true))
    }

    @Test func onlyMatchingNotificationsCanStopAnAcceptedConnection() async throws {
        let examples: [(String, LivePublishFailure)] = [
            ("NetConnection.Connect.AppShutdown", .serverClosed),
            ("NetConnection.Connect.Closed", .serverClosed),
            ("NetStream.Unpublish.Success", .serverClosed),
            ("NetStream.Publish.BadName", .nameInUse),
            ("NetStream.Publish.Denied", .rejected),
            ("NetStream.Failed", .serverError)
        ]
        for (code, reason) in examples {
            let receiver = try RTMPCreditReceiver(window: nil)
            defer { receiver.stop() }
            let publisher = LivePublisher()
            defer { publisher.stop() }
            try publisher.start(server: try await receiver.listen(), key: "fixture")
            try await waitFor { publisher.stats.state == .publishing }
            let stream = code.hasPrefix("NetStream.") ? receiver.stream : 0
            let level = code.hasSuffix("Closed") || code.hasSuffix("Success") ? "status" : "error"
            receiver.sendStatus(code, level: level, stream: receiver.stream + 1)
            receiver.sendStatus(code, level: level, stream: stream, transaction: 99)
            receiver.ping()
            try await waitFor { receiver.stats.pingReplies == 1 }
            #expect(publisher.stats.state == .publishing)
            receiver.sendStatus(code, level: level, stream: stream)
            try await waitFor { publisher.stats.state != .publishing }
            #expect(publisher.stats.failure == reason && publisher.stats.reconnects == 0)
            sendPicture(Data([0x17, 1]), to: publisher)
            try await waitFor { receiver.stats.closed == 1 }
            #expect(publisher.stats.bytesSent == 0 && receiver.stats.connections == 1)
        }
    }

    @Test func largeFrameAndGracefulStopCrossManyHardWindows() async throws {
        let receiver = try RTMPCreditReceiver(window: UInt32(window), holdAcks: true)
        defer { receiver.stop() }
        let publisher = LivePublisher()
        defer { publisher.stop() }
        try publisher.start(server: try await receiver.listen(), key: "fixture")
        try await waitFor { publisher.stats.state == .publishing }
        let body = Data([0x17, 1]) + Data(repeating: 0x51, count: 1024 * 1024 - 2)
        sendPicture(body, to: publisher)
        try await waitFor { receiver.stats.receivedBytes >= window }
        try await Task.sleep(for: .milliseconds(30))
        #expect(receiver.stats.receivedBytes == window)
        #expect(receiver.stats.acknowledgements == 1) // Baseline at the end of publish.
        #expect(publisher.stats.pendingBytes > 1_000_000)
        #expect(publisher.stats.bytesSent == 0 && !publisher.stats.hasSentVideo)

        // Finish must keep processing ACKs and send deleteStream only after
        // the final media slice. Release the window after the drain begins.
        publisher.beginGracefulStop()
        async let finish: Void = publisher.finish()
        try await Task.sleep(for: .milliseconds(25))
        receiver.resumeAcks()
        await finish
        try await waitFor { receiver.stats.closed == 1 }
        let stream = receiver.stream
        var expected = RTMPMessage(channel: 2, type: 5, payload: Data([0, 0, 0x40, 0])).encoded()
        expected.append(RTMPMessage(channel: 6, type: 9, stream: stream, payload: configuration).encoded())
        expected.append(RTMPMessage(channel: 6, type: 9, stream: stream, payload: body).encoded())
        let end = RTMPValue.encode([.string("deleteStream"), .number(0), .null, .number(Double(stream))])
        expected.append(RTMPMessage(channel: 3, type: 20, payload: end).encoded())
        let result = receiver.stats
        #expect(!result.invalid && result.connections == 1 && result.acknowledgements == 65)
        #expect(result.receivedBytes == expected.count)
        #expect(result.wire == expected)
        #expect(publisher.stats.state == .idle && publisher.stats.pendingBytes == 0)
        #expect(publisher.stats.bytesSent == body.count + configuration.count && publisher.stats.droppedFrames == 0)
    }

    @Test func firstWindowCanBeSmallerThanTheHandshake() async throws {
        // The peer cannot know when to ACK until the type-5 reply arrives.
        let receiver = try RTMPCreditReceiver(window: 2048, followWindowChanges: true, baselineAck: false)
        defer { receiver.stop() }
        let publisher = LivePublisher()
        defer { publisher.stop() }
        try publisher.start(server: try await receiver.listen(), key: "fixture")
        try await waitFor { publisher.stats.state == .publishing }
        sendPicture(Data(count: 32768), to: publisher)
        try await waitFor { publisher.stats.hasSentVideo }
        #expect(receiver.stats.announcedWindows == [2048] && receiver.stats.acknowledgements >= 16)
        #expect(!receiver.stats.invalid && publisher.stats.bytesSent == 32770)
    }

    @Test(arguments: [12288, 16332, 40000])
    func shrinkAfterOutstandingBytesBeforeFirstAck(pictureBytes: Int) async throws {
        // Exercise an outstanding packet over the new threshold, seven bytes
        // of remaining old credit, and a packet spanning several old windows.
        let fragmented = pictureBytes > window
        let receiver = try RTMPCreditReceiver(window: UInt32(window), holdAcks: fragmented,
                                              followWindowChanges: true)
        defer { receiver.stop() }
        let publisher = LivePublisher()
        defer { publisher.stop() }
        try publisher.start(server: try await receiver.listen(), key: "fixture")
        try await waitFor { publisher.stats.state == .publishing }
        sendPicture(Data(count: pictureBytes), to: publisher)
        try await waitFor { receiver.stats.receivedBytes >= min(pictureBytes, window) }
        #expect(receiver.stats.acknowledgements == 1)
        if fragmented {
            // An additional pending message cannot jump ahead of the window
            // announcement, which must itself leave the current chunk intact.
            publisher.send(LivePacket(kind: .video, timestampMS: 520, payload: Data(count: 16384)))
        }
        receiver.limit(8192, type: 1)
        if fragmented {
            let pending = RTMPMessage.wireLength(payloadSize: pictureBytes, timestamp: 0)
                + RTMPMessage.wireLength(payloadSize: 16384, timestamp: 20)
                + 2 * 16 + 14 - window // Two announcements and the AVC configuration.
            try await waitFor { publisher.stats.pendingBytes == pending }
            receiver.resumeAcks()
        }
        try await waitFor { receiver.stats.announcedWindows == [16384, 8192] }
        if fragmented {
            let announcement = RTMPMessage(channel: 2, type: 5, payload: Data([0, 0, 0x20, 0])).encoded()
            let start = receiver.stats.wire.range(of: announcement)?.lowerBound
            // Four full video chunks after the initial announcement and AVC header.
            #expect(start == 16 + 14 + 12 + 4096 + 3 * 4097)
        }
        publisher.send(LivePacket(kind: .video, timestampMS: 540, payload: Data(count: 65536)))
        await publisher.finish()
        try await waitFor { receiver.stats.closed == 1 }
        #expect(!receiver.stats.invalid && receiver.stats.acknowledgements >= 9)
        let bytes = pictureBytes + 2 + 65536 + (fragmented ? 16384 : 0)
        #expect(publisher.stats.bytesSent == bytes && publisher.stats.droppedFrames == 0)
    }

    @Test func privacyStopDiscardsPartialPictureAndWaitingAudioExactlyOnce() async throws {
        let receiver = try RTMPCreditReceiver(window: UInt32(window), holdAcks: true)
        defer { receiver.stop() }
        let publisher = LivePublisher()
        defer { publisher.stop() }
        let url = try await receiver.listen()
        try publisher.start(server: url, key: "fixture")
        try await waitFor { publisher.stats.state == .publishing }
        sendPicture(Data(repeating: 1, count: 4 * window), to: publisher)
        publisher.send(LivePacket(kind: .audio, timestampMS: 500, payload: Data([0xaf, 0]), isConfiguration: true))
        publisher.send(LivePacket(kind: .audio, timestampMS: 501, payload: Data([0xaf, 1])))
        try await waitFor { receiver.stats.receivedBytes >= window }
        publisher.stop()
        try await waitFor { receiver.stats.closed == 1 }
        #expect(publisher.stats.state == .idle && publisher.stats.pendingBytes == 0)
        #expect(publisher.stats.droppedFrames == 1 && publisher.stats.audioDropMilliseconds == 21)
        #expect(receiver.stats.receivedBytes == window)

        try publisher.start(server: url, key: "fixture")
        try await waitFor { publisher.stats.state == .publishing }
        sendPicture(Data([0x17, 1]), to: publisher)
        try await waitFor { publisher.stats.hasSentVideo }
        await publisher.finish()
        try await waitFor { receiver.stats.closed == 2 }
        #expect(publisher.stats.bytesSent == 4 && publisher.stats.droppedFrames == 0)
        #expect(receiver.stats.receivedBytes < window + 256 && receiver.stats.publishAttempts == 2)
    }

    @Test func controlAnnouncementsCannotMakeAnOlderPictureRestoreReadiness() async throws {
        let receiver = try RTMPCreditReceiver(window: UInt32(window), holdAcks: true, followWindowChanges: true)
        defer { receiver.stop() }
        let publisher = LivePublisher()
        defer { publisher.stop() }
        try publisher.start(server: try await receiver.listen(), key: "fixture")
        try await waitFor { publisher.stats.state == .publishing }

        // Two 16-byte window announcements will put the end of the first IDR
        // exactly at the second credit boundary, beyond the original wire end
        // of the much smaller replacement picture.
        let size = 2 * window - 3 * 16 - 14 - 12 - 7
        sendPicture(Data(count: size), to: publisher)
        try await waitFor { receiver.stats.receivedBytes == window }
        publisher.send(LivePacket(kind: .video, timestampMS: 520, payload: Data([0x17, 0, 1]), isConfiguration: true))
        publisher.send(LivePacket(kind: .video, timestampMS: 520, payload: Data([0x17, 1]), isKeyframe: true))
        receiver.limit(8192, type: 1)
        receiver.limit(UInt32(window))
        try await waitFor { publisher.stats.pendingBytes == window + 29 }
        receiver.acknowledgeOnce()
        try await waitFor { publisher.stats.bytesSent == size + 2 && receiver.stats.receivedBytes == 2 * window }
        #expect(!publisher.stats.hasSentVideo && publisher.stats.pendingBytes == 29)
        receiver.resumeAcks()
        try await waitFor { publisher.stats.hasSentVideo }
        #expect(publisher.stats.bytesSent == size + 7 && !receiver.stats.invalid)
    }
}
