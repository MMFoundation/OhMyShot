import Foundation
import Network
import Testing
@testable import OMSLive

struct LivePublisherTests {
    private let policy = LivePublisher.Policy(setupTimeout: 3, idleTimeout: 5, retries: [0.08])
    private let header = LivePacket(kind: .video, timestampMS: 0, payload: Data([0x17, 0]), isConfiguration: true)

    private func frame(_ time: UInt32, key: Bool) -> LivePacket {
        LivePacket(kind: .video, timestampMS: time, payload: Data([key ? 0x17 : 0x27, 1]), isKeyframe: key)
    }

    @Test func waitsForAcceptanceRespondsToPingAndReconnectsWithFreshHeaders() async throws {
        let server = try RTMPTestReceiver(.accept)
        defer { server.stop() }
        let url = try await server.listen()
        let publisher = LivePublisher(policy: policy)
        defer { publisher.stop() }
        try publisher.start(server: url, key: "fixture")
        #expect(throws: LivePublishError.alreadyActive) { try publisher.start(server: url, key: "fixture") }
        publisher.send(header)
        try await eventually { publisher.stats.state == .publishing && server.stats.pongs == 1 }
        #expect(publisher.stats.bytesSent == 0)
        publisher.send(frame(200, key: false))
        publisher.send(frame(500, key: true))
        publisher.send(frame(540, key: false))
        try await eventually { server.stats.videoTimes == [0, 0, 40] && publisher.stats.bytesSent == 6 }
        #expect(publisher.stats.droppedFrames == 1)
        #expect(server.stats.headers == 1 && server.stats.acknowledgements > 0)
        server.drop()
        try await eventually { publisher.stats.state == .publishing && publisher.stats.reconnects == 1 }
        publisher.send(frame(800, key: false))
        publisher.send(frame(1020, key: true))
        try await eventually { server.stats.videoTimes == [0, 0, 40, 0, 0] && publisher.stats.bytesSent == 10 }
        #expect(server.stats.headers == 2 && server.stats.pongs == 2)
        #expect(publisher.stats.droppedFrames == 2)
        server.drop()
        try await eventually { publisher.stats.state == .failed }
        #expect(server.stats.connections == 2 && publisher.stats.reconnects == 1)
        #expect(!server.stats.invalid)
    }

    @Test func normalStopFlushesTailBeforeDeletingTheStream() async throws {
        let server = try RTMPTestReceiver(.accept)
        defer { server.stop() }
        let url = try await server.listen()
        let publisher = LivePublisher(policy: policy)
        defer { publisher.stop() }
        try publisher.start(server: url, key: "fixture")
        try await eventually { publisher.stats.state == .publishing }
        publisher.send(header)
        for index in 0..<50 { publisher.send(frame(UInt32(index * 40), key: index == 0)) }
        await publisher.finish()
        #expect(publisher.stats.state == .idle && publisher.stats.bytesSent == 102)
        try await eventually { server.stats.closed == 1 && server.stats.deleted == 1 }
        #expect(server.stats.videoTimes.count == 51 && server.stats.videoTimes.last == 1960)
        #expect(publisher.stats.droppedFrames == 0)
    }

    @Test func finishNeverWaitsForAConnectionOrAnUnresponsiveReader() async throws {
        for mode in [RTMPTestReceiver.Mode.stall, .stopReading] {
            let server = try RTMPTestReceiver(mode)
            defer { server.stop() }
            let publisher = LivePublisher(policy: policy)
            defer { publisher.stop() }
            let url = try await server.listen()
            try publisher.start(server: url, key: "fixture")
            if mode == .stopReading {
                try await eventually { publisher.stats.state == .publishing }
                publisher.send(header)
                publisher.send(LivePacket(kind: .video, timestampMS: 0, payload: Data(count: 7 * 1024 * 1024),
                                          isKeyframe: true))
            }
            let started = ContinuousClock.now
            async let first: Void = publisher.finish()
            async let second: Void = publisher.finish()
            _ = await (first, second)
            let elapsed = ContinuousClock.now - started
            #expect(elapsed < (mode == .stall ? .milliseconds(500) : .milliseconds(1600)))
            #expect(publisher.stats.state == .idle && publisher.stats.reconnects == 0)
        }
    }

    @Test func stopCancelsBothConnectedAndPendingRetries() async throws {
        let server = try RTMPTestReceiver(.accept)
        defer { server.stop() }
        let url = try await server.listen()
        let publisher = LivePublisher(policy: .init(retries: [0.25]))
        defer { publisher.stop() }
        try publisher.start(server: url, key: "fixture")
        try await eventually { publisher.stats.state == .publishing }
        publisher.stop()
        #expect(publisher.stats.state == .idle)
        try await eventually { server.stats.closed == 1 }
        try publisher.start(server: url, key: "fixture")
        try await eventually { publisher.stats.state == .publishing }
        server.drop()
        try await eventually { publisher.stats.state == .reconnecting }
        publisher.stop()
        publisher.send(header)
        try await Task.sleep(for: .milliseconds(400))
        #expect(server.stats.connections == 2 && publisher.stats.reconnects == 0)
        #expect(publisher.stats.state == .idle)
    }

    @Test func distinguishesRejectedKeysFromMalformedRepliesAndTimeouts() async throws {
        for behavior in [RTMPTestReceiver.Mode.denyConnect, .denyPublish, .badHandshake, .stall, .unresponsive] {
            let server = try RTMPTestReceiver(behavior)
            defer { server.stop() }
            let url = try await server.listen()
            let shouldRetry = behavior == .stall || behavior == .unresponsive
            let publisher = LivePublisher(policy: .init(setupTimeout: behavior == .stall ? 0.25 : 3,
                                                        idleTimeout: 0.4, retries: [0.05]))
            defer { publisher.stop() }
            try publisher.start(server: url, key: "fixture")
            let rejected = behavior == .denyPublish || behavior == .denyConnect
            try await eventually { publisher.stats.state == (rejected ? .rejected : .failed) }
            #expect(publisher.stats.reconnects == (shouldRetry ? 1 : 0))
            #expect(publisher.stats.bytesSent == 0)
            if behavior == .denyConnect { #expect(server.stats.publishAttempts == 0) }
            if behavior == .denyPublish { #expect(server.stats.publishAttempts == 1) }
            #expect(!server.stats.invalid)
        }
    }

    @Test func connectionRefusalIsNotAnAuthenticationFailure() async throws {
        let server = try RTMPTestReceiver(.accept)
        let url = try await server.listen()
        server.stop()
        let publisher = LivePublisher(policy: policy)
        defer { publisher.stop() }
        try publisher.start(server: url, key: "fixture")
        try await eventually { publisher.stats.state == .failed }
        #expect(publisher.stats.reconnects == 1 && publisher.stats.bytesSent == 0)
    }
}

private func eventually(_ predicate: () -> Bool) async throws {
    let limit = ContinuousClock.now + .seconds(6)
    while !predicate() && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
    try #require(predicate())
}

/// A single local TCP peer. C2 must arrive before S2, and a server-issued
/// non-default stream ID must be used for both publish and media packets.
private final class RTMPTestReceiver: @unchecked Sendable {
    enum Mode { case accept, denyConnect, denyPublish, badHandshake, stall, unresponsive, stopReading }
    struct Stats {
        var connections = 0
        var closed = 0
        var deleted = 0
        var acknowledgements = 0
        var pongs = 0
        var publishAttempts = 0
        var headers = 0
        var videoTimes: [UInt32] = []
        var invalid = false
    }

    private let queue = DispatchQueue(label: "OhMyShot.RTMPLoopback")
    private let listener: NWListener
    private let mode: Mode
    private var peer: NWConnection?
    private var record = Stats()
    private var handshake = Data()
    private var echo: Data?
    private var ready = false
    private var chunks = RTMPChunkReader()
    private let stream: UInt32 = 0x1234
    var stats: Stats { queue.sync { record } }

    init(_ mode: Mode) throws {
        self.mode = mode
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: params)
    }

    func listen() async throws -> URL {
        listener.newConnectionHandler = { [weak self] peer in
            guard let self else { peer.cancel(); return }
            self.peer?.forceCancel()
            self.record.connections += 1
            self.peer = peer
            self.handshake = Data()
            self.echo = nil
            self.ready = false
            self.chunks = RTMPChunkReader()
            peer.start(queue: self.queue)
            if self.mode != .stall { self.receive(peer) }
        }
        listener.start(queue: queue)
        try await eventually { self.listener.state == .ready }
        let port = try #require(listener.port)
        return URL(string: "rtmp://127.0.0.1:\(port.rawValue)/app")!
    }

    func drop() {
        queue.sync {
            peer?.forceCancel()
            peer = nil
        }
    }

    func stop() {
        listener.cancel()
        drop()
    }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak connection] bytes, _, done, error in
            guard let self, let connection, self.peer === connection else { return }
            do {
                if let bytes, !bytes.isEmpty { try self.read(bytes) }
                if done || error != nil {
                    self.record.closed += 1
                    connection.cancel()
                } else if self.mode != .stopReading || self.record.publishAttempts == 0 {
                    self.receive(connection)
                }
            } catch {
                self.record.invalid = true
                connection.forceCancel()
            }
        }
    }

    private func send(_ data: Data) {
        peer?.send(content: data, completion: .contentProcessed { _ in })
    }

    private func read(_ data: Data) throws {
        if !ready {
            handshake.append(data)
            if echo == nil {
                guard handshake.count >= 1537 else { return }
                guard handshake.first == 3 else { throw RTMPError.malformed }
                if mode == .badHandshake { send(Data([255])); return }
                echo = Data(handshake.dropFirst().prefix(1536))
                handshake.removeFirst(1537)
                send(Data([3]))
                send(Data(count: 1536))
            }
            guard handshake.count >= 1536, let echo else { return }
            handshake.removeFirst(1536)
            send(echo)
            try chunks.append(handshake)
            ready = true
        } else {
            try chunks.append(data)
        }
        while let message = try chunks.next() { try handle(message) }
    }

    private func reply(_ values: [RTMPValue], stream: UInt32 = 0) {
        send(RTMPMessage(channel: 3, type: 20, stream: stream, payload: RTMPValue.encode(values)).encoded(chunkSize: 128))
    }

    private func handle(_ message: RTMPMessage) throws {
        switch message.type {
        case 1:
            guard message.payload.count == 4 else { throw RTMPError.malformed }
            try chunks.setChunkSize(message.payload.rtmpField(0, 4))
        case 3: record.acknowledgements += 1
        case 4:
            if message.payload == Data([0, 7, 1, 2, 3, 4]) { record.pongs += 1 }
        case 9:
            guard message.stream == stream else { throw RTMPError.malformed }
            if message.payload == Data([0x17, 0]) { record.headers += 1 }
            record.videoTimes.append(message.timestamp)
        case 20:
            let values = try RTMPValue.decode(message.payload)
            switch values.first?.string {
            case "connect":
                guard values.count == 3, values[2]["app"] == .string("app"),
                      values[2]["tcUrl"]?.string?.hasSuffix("/app") == true,
                      message.payload.range(of: Data("fixture".utf8)) == nil else { throw RTMPError.malformed }
                if mode == .denyConnect {
                    reply([.string("_error"), .number(1), .null, .object(["code": .string("NetConnection.Connect.Rejected")])])
                    return
                }
                send(RTMPMessage(channel: 2, type: 5, payload: Data([0, 0, 0, 1])).encoded())
                send(RTMPMessage(channel: 2, type: 4, payload: Data([0, 6, 1, 2, 3, 4])).encoded())
                reply([.string("_result"), .number(1), .null, .object(["code": .string("NetConnection.Connect.Success")])])
            case "createStream":
                reply([.string("_result"), .number(2), .null, .number(Double(stream))])
            case "publish":
                record.publishAttempts += 1
                guard message.stream == stream, values.count == 5,
                      values[3] == .string("fixture"), values[4] == .string("live") else { throw RTMPError.malformed }
                let success = "NetStream.Publish.Start"
                let code = mode == .denyPublish ? "NetStream.Publish.BadName" : success
                // The description deliberately says success even on failure.
                reply([.string("onStatus"), .number(0), .null, .object(["code": .string(code),
                      "description": .string(success)])], stream: stream)
            case "deleteStream": record.deleted += 1
            default: throw RTMPError.malformed
            }
        default: break
        }
    }
}
