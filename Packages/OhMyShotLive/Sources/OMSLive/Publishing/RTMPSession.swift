import Foundation

/// A single RTMP connection. Reconnecting starts with fresh transaction IDs,
/// chunk sizes, byte acknowledgements, handshake and stream ID.
struct RTMPSession {
    private enum Phase { case serverHello, serverEcho, connect, createStream, publish, streaming }
    private var phase: Phase = .serverHello
    private var challenge = Data()
    private var handshake = Data()
    private var chunks = RTMPChunkReader()
    private var received: UInt32 = 0
    private var acknowledged: UInt32 = 0
    private var window: UInt32 = 0
    private(set) var stream: UInt32 = 0
    var publishing: Bool { phase == .streaming }

    mutating func hello() -> Data {
        // Simple handshake C0+C1. Setting the version bytes to zero requests the
        // unencrypted RTMP handshake on top of the already established transport.
        var bytes = Data([3])
        bytes.appendRTMP(Self.milliseconds)
        bytes.appendRTMP(UInt32.zero)
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<191 { challenge.appendRTMP(generator.next() as UInt64) }
        bytes.append(challenge)
        return bytes
    }

    private static var milliseconds: UInt32 {
        UInt32(truncatingIfNeeded: DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }

    mutating func receive(_ bytes: Data, destination: RTMPDestination) throws -> [Data] {
        guard !bytes.isEmpty else { return [] }
        var outbound: [Data] = []
        received &+= UInt32(truncatingIfNeeded: bytes.count)
        if phase == .serverHello || phase == .serverEcho {
            handshake.append(bytes)
            if phase == .serverHello {
                guard handshake.first == 3 else { throw RTMPError.malformed }
                guard handshake.count >= 1537 else { return [] }
                var echo = Data(handshake.dropFirst().prefix(4))
                echo.appendRTMP(Self.milliseconds)
                echo.append(handshake.dropFirst(9).prefix(1528))
                outbound.append(echo) // Send C2 even when the server is waiting to send S2.
                handshake.removeFirst(1537)
                phase = .serverEcho
            }
            guard handshake.count >= 1536 else { return outbound }
            guard handshake.dropFirst(8).prefix(1528) == challenge else { throw RTMPError.malformed }
            try chunks.append(handshake.dropFirst(1536))
            challenge = Data()
            handshake = Data()
            phase = .connect
            outbound.append(Self.control(1, value: 4096))
            outbound.append(Self.connect(destination))
        } else {
            try chunks.append(bytes)
        }
        while let message = try chunks.next() {
            if let response = try handle(message, destination: destination) {
                guard outbound.count < 64 else { throw RTMPError.malformed }
                outbound.append(response)
            }
        }
        if window > 0, received &- acknowledged >= window {
            outbound.append(Self.control(3, value: received))
            acknowledged = received
        }
        return outbound
    }

    private static func connect(_ destination: RTMPDestination) -> Data {
        command([.string("connect"), .number(1), .object([
            "app": .string(destination.application), "tcUrl": .string(destination.tcURL),
            "flashVer": .string("FMLE/3.0 (compatible; OhMyShot)"),
            "fpad": .boolean(false), "capabilities": .number(15),
            "audioCodecs": .number(1024), "videoCodecs": .number(128),
            "objectEncoding": .number(0)
        ])])
    }

    private static func command(_ values: [RTMPValue], stream: UInt32 = 0) -> Data {
        RTMPMessage(channel: stream == 0 ? 3 : 5, type: 20, stream: stream,
                    payload: RTMPValue.encode(values)).encoded()
    }

    private static func control(_ type: UInt8, event: UInt16? = nil, value: UInt32) -> Data {
        var payload = Data()
        if let event { payload.appendRTMP(event) }
        payload.appendRTMP(value)
        return RTMPMessage(channel: 2, type: type, payload: payload).encoded()
    }

    static func ping() -> Data { control(4, event: 6, value: milliseconds) }

    func deleteStream() -> Data {
        Self.command([.string("deleteStream"), .number(0), .null, .number(Double(stream))])
    }

    private mutating func handle(_ message: RTMPMessage, destination: RTMPDestination) throws -> Data? {
        let bytes = message.payload
        if (1...6).contains(message.type) { return try handleControl(message) }
        guard message.type == 20 || message.type == 17 else { return nil }
        if message.type == 17 && bytes.first != 0 { throw RTMPError.malformed }
        let values = try RTMPValue.decode(message.type == 17 ? bytes.dropFirst() : bytes)
        guard let name = values.first?.string else { throw RTMPError.malformed }
        guard ["_result", "_error", "onStatus"].contains(name) else { return nil }
        guard values.count >= 2, let transaction = values[1].uint else { throw RTMPError.malformed }
        if name == "_error" { throw RTMPError.rejected }
        guard values.count >= 4 else { throw RTMPError.malformed }
        let status = values[3]
        let code = status["code"]?.string
        if status["level"]?.string == "error" || code == "NetConnection.Connect.Rejected"
            || code == "NetStream.Publish.BadName" || code == "NetStream.Publish.Denied" {
            throw RTMPError.rejected
        }
        switch (phase, name, transaction) {
        case (.connect, "_result", 1):
            guard message.stream == 0 && code == "NetConnection.Connect.Success" else { throw RTMPError.malformed }
            phase = .createStream
            return Self.command([.string("createStream"), .number(2), .null])
        case (.createStream, "_result", 2):
            guard message.stream == 0, let id = status.uint, id > 0 else { throw RTMPError.malformed }
            stream = id
            phase = .publish
            return Self.command([.string("publish"), .number(0), .null, .string(destination.key), .string("live")],
                                stream: stream)
        case (.publish, "onStatus", 0) where code == "NetStream.Publish.Start":
            guard message.stream == stream else { throw RTMPError.malformed }
            phase = .streaming
        case (.streaming, "onStatus", _) where code == "NetStream.Unpublish.Success":
            throw RTMPError.rejected
        default: break // Unsolicited server notifications can't advance the session.
        }
        return nil
    }

    private mutating func handleControl(_ message: RTMPMessage) throws -> Data? {
        let bytes = message.payload
        guard message.stream == 0 else { throw RTMPError.malformed }
        if message.type == 4 {
            guard bytes.count >= 2 else { throw RTMPError.malformed }
            guard bytes.rtmpField(0, 2) == 6 else { return nil }
            guard bytes.count == 6 else { throw RTMPError.malformed }
            return Self.control(4, event: 7, value: bytes.rtmpField(2, 4))
        }
        guard bytes.count == (message.type == 6 ? 5 : 4) else { throw RTMPError.malformed }
        let value = bytes.rtmpField(0, 4)
        switch message.type {
        case 1: try chunks.setChunkSize(value)
        case 2: chunks.abort(Int(value))
        case 5:
            guard value > 0 else { throw RTMPError.malformed }
            window = value
        case 6:
            guard value > 0 && bytes.rtmpField(4, 1) <= 2 else { throw RTMPError.malformed }
            return Self.control(5, value: value)
        default: break // The peer's byte acknowledgement.
        }
        return nil
    }
}
