import Foundation
import Testing
@testable import OMSLive

struct RTMPWireTests {
    @Test func targetValidationKeepsCredentialsOutOfURLs() throws {
        let local = try RTMPDestination(server: URL(string: "rtmp://[::1]/live/")!, key: "fixture")
        #expect(local.host == "::1" && local.port.rawValue == 1935 && !local.tls)
        #expect(local.application == "live" && local.tcURL == "rtmp://[::1]/live")
        #expect(!String(reflecting: local).contains("fixture"))
        let encrypted = try RTMPDestination(server: URL(string: "rtmps://ingest.example/app")!, key: "fixture")
        #expect(encrypted.tls && encrypted.port.rawValue == 443)
        let custom = try RTMPDestination(server: URL(string: "rtmps://localhost:8443/abc_12")!, key: "fixture")
        #expect(custom.port.rawValue == 8443 && custom.tcURL == "rtmps://localhost:8443/abc_12")
        for text in ["https://localhost/a", "rtmps://user:p@localhost/app", "rtmp://localhost",
                     "rtmp://localhost/", "rtmp://localhost/live/secret", "rtmp://localhost/app?sign=token",
                     "rtmp://localhost/live#fragment", "rtmp://localhost:0/live", "rtmp://localhost:65536/live",
                     "rtmp://localhost/../", "rtmp://localhost:/live", "rtmp://a..b/live",
                     "rtmp://localhost/%2F", "rtmp://localhost/%00"] {
            let url = try #require(URL(string: text))
            #expect(throws: LivePublishError.invalidServer) { try LivePublisher.validate(server: url, key: "fixture") }
        }
        for key in ["", "a b", "\n", "bad\0key", String(repeating: "x", count: 4097)] {
            #expect(throws: LivePublishError.invalidKey) {
                try LivePublisher.validate(server: URL(string: "rtmps://localhost/live")!, key: key)
            }
        }
    }

    @Test func acceptsFragmentedAndInterleavedExtendedTimestamps() throws {
        let payload = Data((0...255).map(UInt8.init))
        let video = RTMPMessage(channel: 6, type: 9, stream: 0x12345678, timestamp: 0xabcdefff, payload: payload)
        let interleaved = RTMPMessage(channel: 4, type: 8, stream: 3, timestamp: 7, payload: Data([1, 2]))
        let wire = video.encoded(chunkSize: 128)
        #expect(wire[8..<12] == Data([0x78, 0x56, 0x34, 0x12]))
        #expect(wire[144..<149] == Data([0xc6, 0xab, 0xcd, 0xef, 0xff]))
        let bytes = wire.prefix(144) + interleaved.encoded() + wire.dropFirst(144)
        var chunks = RTMPChunkReader()
        var messages: [RTMPMessage] = []
        for byte in bytes {
            try chunks.append(Data([byte]))
            if let message = try chunks.next() { messages.append(message) }
        }
        try #require(messages.count == 2)
        #expect(messages[0].type == 8 && messages[0].payload == interleaved.payload)
        #expect(messages[1].timestamp == 0xabcdefff && messages[1].stream == 0x12345678)
        #expect(messages[1].payload == payload)
    }

    @Test func compressedHeadersAndExtendedChannelIDs() throws {
        var chunks = RTMPChunkReader()
        let first = RTMPMessage(channel: 3, type: 20, stream: 42, timestamp: 10, payload: Data([1]))
        var wire = Data([1, 1, 2]) + first.encoded().dropFirst() // channel 64 + 1 + 512
        wire.append(contentsOf: [0x41, 1, 2, 0, 0, 7, 0, 0, 1, 18, 2])
        wire.append(contentsOf: [0x81, 1, 2, 0, 0, 4, 3])
        wire.append(contentsOf: [0xc1, 1, 2, 4])
        try chunks.append(wire)
        for (index, time) in [10, 17, 21, 25].enumerated() {
            let value = try #require(try chunks.next())
            #expect(value.channel == 577 && value.stream == 42)
            #expect(value.type == (index == 0 ? 20 : 18))
            #expect(value.timestamp == UInt32(time) && value.payload.first == UInt8(index + 1))
        }
        #expect(try chunks.next() == nil)
    }

    @Test func malformedOrUnboundedResponsesAreRejected() throws {
        for bytes in [[0xc3], [3, 0, 0, 0, 0xff, 0xff, 0xff, 20, 0, 0, 0, 0]] as [[UInt8]] {
            var chunks = RTMPChunkReader()
            try chunks.append(Data(bytes))
            #expect(throws: RTMPError.malformed) { _ = try chunks.next() }
        }
        var reader = RTMPChunkReader()
        #expect(throws: RTMPError.malformed) { try reader.setChunkSize(0) }
        #expect(throws: RTMPError.malformed) { try reader.setChunkSize(0x80000000) }
        #expect(throws: RTMPError.malformed) { try reader.append(Data(count: 1024 * 1024 + 1)) }
        for length in 1...32 {
            try reader.append(RTMPMessage(channel: length + 2, type: 20, payload: Data([0])).encoded())
            _ = try reader.next()
        }
        try reader.append(RTMPMessage(channel: 35, type: 20, payload: Data([0])).encoded())
        #expect(throws: RTMPError.malformed) { _ = try reader.next() }
    }

    @Test func typedAMFRejectsTruncationDuplicateKeysAndBogusLengths() throws {
        let values: [RTMPValue] = [.string("onStatus"), .number(2), .null,
                                   .object(["code": .string("已连接"), "ok": .boolean(true)])]
        #expect(try RTMPValue.decode(RTMPValue.encode(values)) == values)
        #expect(RTMPValue.number(.infinity).uint == nil)
        #expect(RTMPValue.number(.nan).uint == nil)
        #expect(RTMPValue.number(-1).uint == nil)
        #expect(RTMPValue.number(1.5).uint == nil)
        let duplicate = Data([3, 0, 1, 97, 5, 0, 1, 97, 5, 0, 0, 9])
        for data in [Data([0]), Data([2, 0, 1, 0xff]), Data([3, 0, 0]), duplicate, Data([10, 255, 255, 255, 255]),
                     Data([12, 255, 255, 255, 255]), Data(repeating: 5, count: 1025),
                     Data(Array(repeating: [UInt8(3), 0, 1, 97], count: 13).joined())] {
            #expect(throws: RTMPError.malformed) { _ = try RTMPValue.decode(data) }
        }
    }

    @Test func congestionRequiresNewKeyframeAndReconnectRebasesClock() throws {
        var media = RTMPMedia()
        let config = LivePacket(kind: .video, timestampMS: 0, payload: Data([0x17, 0]), isConfiguration: true)
        let audio = LivePacket(kind: .audio, timestampMS: 0, payload: Data([0xaf, 0]), isConfiguration: true)
        func frame(_ timestamp: UInt32, key: Bool = false) -> LivePacket {
            LivePacket(kind: .video, timestampMS: timestamp, payload: Data([key ? 0x17 : 0x27, 1]), isKeyframe: key)
        }
        #expect(media.prepare(config, stream: nil, budget: 0) == nil)
        #expect(media.prepare(audio, stream: nil, budget: 0) == nil)
        #expect(media.prepare(frame(100), stream: 1, budget: 42) == nil)
        // Three two-byte media payloads, each with a 12-byte RTMP header.
        let startBatch = media.prepare(frame(300, key: true), stream: 1, budget: 42)
        let start = try #require(startBatch)
        #expect(start.mediaBytes == 6)
        #expect(media.prepare(frame(400), stream: 1, budget: 0) == nil)
        #expect(media.prepare(frame(500), stream: 1, budget: 42) == nil)
        let resumedBatch = media.prepare(frame(600, key: true), stream: 1, budget: 28)
        let resumed = try #require(resumedBatch)
        #expect(resumed.wire.rtmpField(1, 3) == 300)
        media.reconnect()
        #expect(media.prepare(frame(700), stream: 2, budget: 42) == nil)
        let reconnectedBatch = media.prepare(frame(900, key: true), stream: 2, budget: 42)
        let reconnected = try #require(reconnectedBatch)
        var chunks = RTMPChunkReader()
        try chunks.append(reconnected.wire)
        for payload in [config.payload, audio.payload, frame(900, key: true).payload] {
            let message = try #require(try chunks.next())
            #expect(message.payload == payload && message.timestamp == 0 && message.stream == 2)
        }
        #expect(try chunks.next() == nil)
    }

    @Test func videoRecoveryDoesNotAdvanceTheAudioClock() throws {
        var media = RTMPMedia()
        var chunks = RTMPChunkReader()
        func send(_ kind: LivePacket.Kind, _ time: UInt32, config: Bool = false,
                  key: Bool = false, budget: Int = 100) throws {
            let bytes = Data([kind == .audio ? 0xaf : 0x17, config ? 0 : 1])
            let packet = LivePacket(kind: kind, timestampMS: time, payload: bytes, isConfiguration: config, isKeyframe: key)
            if let batch = media.prepare(packet, stream: 1, budget: budget) { try chunks.append(batch.wire) }
        }
        try send(.video, 0, config: true)
        try send(.audio, 0, config: true)
        try send(.video, 0, key: true)
        try send(.audio, 0)
        try send(.audio, 650)
        try send(.video, 1000, budget: 0)
        try send(.video, 2000, key: true)
        try send(.audio, 1880)
        try send(.audio, 1901)

        var audio: [RTMPMessage] = []
        var video: [RTMPMessage] = []
        while let message = try chunks.next() {
            if message.type == 8 { audio.append(message) } else { video.append(message) }
        }
        #expect(audio.map(\.timestamp) == [0, 0, 650, 1880, 1901])
        #expect(audio.map { $0.payload.last } == [0, 1, 1, 1, 1])
        #expect(video.map(\.timestamp) == [0, 0, 2000, 2000])
        #expect(video.map { $0.payload.last } == [0, 1, 0, 1])
    }

    @Test func audioArrivingAfterVideoGetsItsOwnHeaderWithoutWraparound() throws {
        var media = RTMPMedia()
        func video(_ time: UInt32, header: Bool = false) -> LivePacket {
            LivePacket(kind: .video, timestampMS: time, payload: Data([0x17, header ? 0 : 1]),
                       isConfiguration: header, isKeyframe: true)
        }
        func audio(_ time: UInt32, header: Bool = false) -> LivePacket {
            LivePacket(kind: .audio, timestampMS: time, payload: Data([0xaf, header ? 0 : 1]), isConfiguration: header)
        }
        _ = media.prepare(video(0, header: true), stream: 3, budget: 42)
        let first = media.prepare(video(UInt32.max - 10), stream: 3, budget: 28)
        #expect(first?.mediaBytes == 4)
        _ = media.prepare(audio(0, header: true), stream: 3, budget: 42)
        #expect(media.prepare(audio(UInt32.max - 11), stream: 3, budget: 42) == nil)
        let afterWrap = media.prepare(audio(4), stream: 3, budget: 28)
        var chunks = RTMPChunkReader()
        try chunks.append(try #require(afterWrap?.wire))
        let config = try #require(try chunks.next())
        let content = try #require(try chunks.next())
        #expect(config.type == 8 && config.timestamp == 15 && config.payload == Data([0xaf, 0]))
        #expect(content.type == 8 && content.timestamp == 15 && content.payload == Data([0xaf, 1]))
        #expect(media.prepare(audio(3), stream: 3, budget: 42) == nil)
    }

    @Test func rejectsAnIncorrectHandshakeEchoBeforePublishing() throws {
        let target = try RTMPDestination(server: URL(string: "rtmp://localhost/live")!, key: "fixture")
        var session = RTMPSession()
        let client = session.hello()
        #expect(client.count == 1537 && client.first == 3)
        let echo = try session.receive(Data([3]) + Data(count: 1536), destination: target)
        #expect(echo.count == 1 && echo.first?.count == 1536)
        var corrupted = Data(client.dropFirst())
        corrupted[1535] ^= 1
        #expect(throws: RTMPError.malformed) { _ = try session.receive(corrupted, destination: target) }
        #expect(!session.publishing && session.stream == 0)
    }
}
