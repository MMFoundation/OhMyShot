import Foundation

/// A single RTMP connection. Reconnecting starts with fresh transaction IDs,
/// chunk sizes, byte acknowledgements, handshake and stream ID.
struct RTMPSession {
    private enum Phase { case serverHello, serverEcho, connect, createStream, publish, streaming }
    private var phase: Phase = .serverHello
    private var challenge = Data()
    private var handshake = Data()
    private var chunks = RTMPChunkReader()
    private var received: UInt64 = 0
    private var acknowledged: UInt64 = 0
    private var inboundWindow: UInt32 = 0
    private(set) var messagesReceived: UInt64 = 0
    private(set) var stream: UInt32 = 0
    var outbound = RTMPOutbound()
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

    mutating func receive(_ bytes: Data, destination: RTMPDestination) throws -> [RTMPReply] {
        guard !bytes.isEmpty else { return [] }
        var replies: [RTMPReply] = []
        received += UInt64(bytes.count)
        if phase == .serverHello || phase == .serverEcho {
            handshake.append(bytes)
            if phase == .serverHello {
                guard handshake.first == 3 else { throw RTMPError.malformed }
                guard handshake.count >= 1537 else { return [] }
                var echo = Data(handshake.dropFirst().prefix(4))
                echo.appendRTMP(Self.milliseconds)
                echo.append(handshake.dropFirst(9).prefix(1528))
                replies.append(RTMPReply(echo)) // Send C2 even when the server is waiting to send S2.
                handshake.removeFirst(1537)
                phase = .serverEcho
            }
            guard handshake.count >= 1536 else { return replies }
            guard handshake.dropFirst(8).prefix(1528) == challenge else { throw RTMPError.malformed }
            try chunks.append(handshake.dropFirst(1536))
            challenge = Data()
            handshake = Data()
            phase = .connect
            replies.append(RTMPReply(Self.control(1, value: UInt32(RTMPMessage.outboundChunkSize))))
            replies.append(RTMPReply(Self.connect(destination)))
        } else {
            try chunks.append(bytes)
        }
        while let message = try chunks.next() {
            if let response = try handle(message, destination: destination) {
                guard replies.count < 64 else { throw RTMPError.malformed }
                replies.append(response)
            }
            messagesReceived += 1
        }
        if inboundWindow > 0, received - acknowledged >= inboundWindow {
            replies.append(RTMPReply(Self.control(3, value: UInt32(truncatingIfNeeded: received))))
            acknowledged = received
        }
        return replies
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

    private mutating func handle(_ message: RTMPMessage, destination: RTMPDestination) throws -> RTMPReply? {
        let bytes = message.payload
        if (1...6).contains(message.type) { return try handleControl(message) }
        guard message.type == 20 || message.type == 17 else { return nil }
        guard message.stream == 0 || message.stream == stream else { return nil }
        if message.type == 17 && bytes.first != 0 { throw RTMPError.malformed }
        let values = try RTMPValue.decode(message.type == 17 ? bytes.dropFirst() : bytes)
        guard let name = values.first?.string else { throw RTMPError.malformed }
        guard ["_result", "_error", "onStatus"].contains(name) else { return nil }
        guard values.count >= 2, let transaction = values[1].uint else { throw RTMPError.malformed }
        let status = values.count >= 4 ? values[3] : .null

        // Match the envelope before interpreting the status, including failures.
        // RPC responses belong only to the outstanding transaction. onStatus is
        // asynchronous and either connection-wide (stream 0) or stream-specific.
        if name == "onStatus" {
            guard transaction == 0, let code = status["code"]?.string else { return nil }
            if message.stream == 0 && code.hasPrefix("NetConnection.Connect.") {
                try checkConnection(status)
            } else if stream != 0 && message.stream == stream && code.hasPrefix("NetStream.") {
                try checkStream(status)
                if phase == .publish && code == "NetStream.Publish.Start" { phase = .streaming }
            }
            return nil
        }
        switch (phase, transaction, message.stream) {
        case (.connect, 1, 0):
            try checkConnection(status)
            guard name == "_result" else { throw RTMPError.serverFailure }
            guard status["code"]?.string == "NetConnection.Connect.Success" else { throw RTMPError.malformed }
            phase = .createStream
            return RTMPReply(Self.command([.string("createStream"), .number(2), .null]))
        case (.createStream, 2, 0):
            try checkConnection(status)
            guard name == "_result" else { throw RTMPError.serverFailure }
            guard let id = status.uint, id > 0 else { throw RTMPError.malformed }
            stream = id
            phase = .publish
            let publish = Self.command([.string("publish"), .number(0), .null, .string(destination.key), .string("live")],
                                       stream: stream)
            return RTMPReply(publish)
        case (.publish, 0, stream) where name == "_error":
            try checkStream(status)
            throw RTMPError.serverFailure
        default: break // Unsolicited server notifications can't advance the session.
        }
        return nil
    }

    // Carry only typed, local reasons out of this layer. Descriptions from a
    // server can contain the submitted stream name or other credentials.
    private func checkConnection(_ status: RTMPValue) throws {
        switch status["code"]?.string {
        case "NetConnection.Connect.Rejected": throw RTMPError.rejected
        case "NetConnection.Connect.InvalidApp": throw RTMPError.invalidApplication
        case "NetConnection.Connect.AppShutdown": throw RTMPError.applicationShutdown
        case "NetConnection.Connect.Closed", "NetConnection.Connect.IdleTimeout": throw RTMPError.connectionClosed
        case "NetConnection.Connect.Failed": throw RTMPError.serverFailure
        default: if status["level"]?.string == "error" { throw RTMPError.serverFailure }
        }
    }

    private func checkStream(_ status: RTMPValue) throws {
        switch status["code"]?.string {
        case "NetStream.Publish.BadName": throw RTMPError.nameInUse
        case "NetStream.Publish.Denied", "NetStream.Publish.Unauthorized", "NetStream.Publish.Rejected":
            throw RTMPError.rejected
        case "NetStream.Unpublish.Success" where phase == .streaming: throw RTMPError.streamEnded
        case "NetStream.Failed", "NetStream.Publish.Failed": throw RTMPError.serverFailure
        default: if status["level"]?.string == "error" { throw RTMPError.serverFailure }
        }
    }

    private mutating func handleControl(_ message: RTMPMessage) throws -> RTMPReply? {
        let bytes = message.payload
        guard message.stream == 0 else { throw RTMPError.malformed }
        if message.type == 4 {
            guard bytes.count >= 2 else { throw RTMPError.malformed }
            guard bytes.rtmpField(0, 2) == 6 else { return nil }
            guard bytes.count == 6 else { throw RTMPError.malformed }
            return RTMPReply(Self.control(4, event: 7, value: bytes.rtmpField(2, 4)))
        }
        guard bytes.count == (message.type == 6 ? 5 : 4) else { throw RTMPError.malformed }
        let value = bytes.rtmpField(0, 4)
        switch message.type {
        case 1: try chunks.setChunkSize(value)
        case 2: chunks.abort(Int(value))
        case 3: outbound.acknowledge(value)
        case 5:
            guard value > 0 else { throw RTMPError.malformed }
            inboundWindow = value
        case 6:
            if let changed = try outbound.setPeerBandwidth(value, limit: bytes.rtmpField(4, 1)) {
                return RTMPReply(Self.control(5, value: changed), announcing: changed)
            }
        default: break
        }
        return nil
    }
}
