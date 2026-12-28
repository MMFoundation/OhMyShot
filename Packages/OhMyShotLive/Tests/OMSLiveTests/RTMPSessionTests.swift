import Foundation
import Testing
@testable import OMSLive

struct RTMPSessionTests {
    private enum Phase: CaseIterable { case connect, create, publish, live }

    private struct Peer {
        var session = RTMPSession()
        let target: RTMPDestination
        let stream: UInt32 = 19
        var wireReceived = 0

        init(_ phase: Phase) throws {
            target = try RTMPDestination(server: URL(string: "rtmp://127.0.0.1/live")!, key: "fixture")
            let hello = session.hello()
            let response = Data([3]) + Data(count: 1536) + hello.dropFirst()
            _ = try receive(response)
            guard phase != .connect else { return }
            _ = try command("_result", 1, status("NetConnection.Connect.Success"))
            guard phase != .create else { return }
            _ = try command("_result", 2, .number(Double(stream)))
            guard phase != .publish else { return }
            _ = try command("onStatus", 0, status("NetStream.Publish.Start"), stream: stream)
        }

        func status(_ code: String, level: String = "status") -> RTMPValue {
            .object(["code": .string(code), "level": .string(level),
                     "description": .string("NetConnection.Connect.Rejected fixture")])
        }

        mutating func receive(_ bytes: Data) throws -> [Data] {
            wireReceived += bytes.count
            return try session.receive(bytes, destination: target).map(\.data)
        }

        @discardableResult
        mutating func command(_ name: String, _ transaction: Int, _ value: RTMPValue, stream: UInt32 = 0,
                              flex: Bool = false) throws -> [Data] {
            var payload = flex ? Data([0]) : Data()
            payload.append(RTMPValue.encode([.string(name), .number(Double(transaction)), .null, value]))
            let message = RTMPMessage(channel: 3, type: flex ? 17 : 20, stream: stream, payload: payload)
            return try receive(message.encoded(chunkSize: 128))
        }

        func control(_ type: UInt8, _ size: UInt32, limit: UInt8? = nil) -> Data {
            var payload = Data()
            payload.appendRTMP(size)
            if let limit { payload.append(limit) }
            return RTMPMessage(channel: 2, type: type, payload: payload).encoded()
        }
    }

    @Test func transactionAndStreamMustMatchBeforeAnyRpcResultChangesTheSession() throws {
        var peer = try Peer(.connect)
        let denial = peer.status("NetConnection.Connect.Rejected", level: "error")
        try peer.command("_error", 2, denial)
        try peer.command("_error", 1, denial, stream: 42)
        try peer.command("_result", 1, denial, stream: 42)
        try peer.command("onStatus", 1, denial)
        try peer.command("onStatus", 0, peer.status("NetStream.Publish.Start"), stream: peer.stream)
        #expect(peer.session.stream == 0 && !peer.session.publishing)
        let create = try peer.command("_result", 1, peer.status("NetConnection.Connect.Success"), flex: true)
        #expect(create.count == 1)
        try peer.command("_error", 1, denial)
        try peer.command("_error", 2, denial, stream: 42)
        try peer.command("_result", 2, .number(777), stream: 42)
        #expect(peer.session.stream == 0)
        let publish = try peer.command("_result", 2, .number(Double(peer.stream)))
        #expect(publish.count == 1 && peer.session.stream == peer.stream)
        try peer.command("_error", 2, denial)
        try peer.command("_error", 0, denial, stream: 42)
        let success = peer.status("NetStream.Publish.Start")
        try peer.command("onStatus", 0, success, stream: 42)
        try peer.command("onStatus", 1, success, stream: peer.stream)
        #expect(!peer.session.publishing)
        try peer.command("onStatus", 0, success, stream: peer.stream, flex: true)
        try peer.command("_error", 0, denial, stream: peer.stream)
        #expect(peer.session.publishing)
    }

    @Test func connectionStatusAppliesOnlyToTheConnection() throws {
        let codes: [(String, RTMPError)] = [
            ("Rejected", .rejected), ("InvalidApp", .invalidApplication), ("AppShutdown", .applicationShutdown),
            ("Closed", .connectionClosed), ("IdleTimeout", .connectionClosed), ("Failed", .serverFailure)
        ]
        for phase in Phase.allCases {
            for (suffix, error) in codes {
                var peer = try Peer(phase)
                let status = peer.status("NetConnection.Connect." + suffix, level: suffix == "Closed" ? "status" : "error")
                try peer.command("onStatus", 0, status, stream: peer.stream)
                try peer.command("onStatus", 99, status)
                #expect(throws: error) { try peer.command("onStatus", 0, status) }
                if phase == .connect || phase == .create {
                    #expect(throws: error) { try peer.command("_error", phase == .connect ? 1 : 2, status) }
                }
            }
        }
    }

    @Test func streamStatusIsScopedToTheAssignedStreamAndItsLifetime() throws {
        let codes: [(String, RTMPError)] = [
            ("Publish.BadName", .nameInUse), ("Publish.Unauthorized", .rejected),
            ("Publish.Denied", .rejected), ("Publish.Rejected", .rejected),
            ("Publish.Failed", .serverFailure), ("Failed", .serverFailure),
            ("Unpublish.Success", .streamEnded)
        ]
        for phase in Phase.allCases {
            for (suffix, error) in codes {
                var peer = try Peer(phase)
                let status = peer.status("NetStream." + suffix, level: error == .streamEnded ? "status" : "error")
                try peer.command("onStatus", 0, status, stream: 42)
                try peer.command("onStatus", 0, status)
                try peer.command("onStatus", 99, status, stream: peer.stream)
                let matches = phase == .live || (phase == .publish && error != .streamEnded)
                if matches {
                    #expect(throws: error) { try peer.command("onStatus", 0, status, stream: peer.stream) }
                    if phase == .publish {
                        #expect(throws: error) { try peer.command("_error", 0, status, stream: peer.stream) }
                    }
                } else {
                    try peer.command("onStatus", 0, status, stream: peer.stream)
                }
            }
        }
    }

    @Test func unknownFailuresNeverImplyARejectedCredential() throws {
        var peer = try Peer(.connect)
        #expect(throws: RTMPError.serverFailure) { try peer.command("_error", 1, .null) }
        peer = try Peer(.publish)
        let unexpected = peer.status("NetStream.Publish.Unknown", level: "error")
        #expect(throws: RTMPError.serverFailure) { try peer.command("onStatus", 0, unexpected, stream: peer.stream) }
        let contradictory = peer.status("NetStream.Publish.Start", level: "error")
        #expect(throws: RTMPError.serverFailure) { try peer.command("onStatus", 0, contradictory, stream: peer.stream) }
        #expect(!peer.session.publishing)
    }

    @Test func inboundAndOutboundWindowsStayIndependentAndResetOnReconnect() throws {
        var peer = try Peer(.live)
        let before = peer.session.messagesReceived
        let dynamic = peer.control(6, 128, limit: 2)
        let partial = try peer.receive(dynamic.dropLast())
        #expect(partial.isEmpty && peer.session.messagesReceived == before)
        let ignored = try peer.receive(dynamic.suffix(1))
        #expect(ignored.isEmpty && peer.session.messagesReceived == before + 1 && peer.session.outbound.window == nil)
        let hard = peer.control(6, 16384, limit: 0)
        let soft = peer.control(6, 32768, limit: 1)
        let replies = try peer.receive(hard + soft + dynamic)
        #expect(replies == [peer.control(5, 16384)])
        peer.session.outbound.enqueue(Data(count: 20000))
        #expect(peer.session.outbound.next()?.data.count == 16384)
        #expect(peer.session.outbound.blocked)
        let inbound = try peer.receive(peer.control(5, 1))
        #expect(inbound == [peer.control(3, UInt32(peer.wireReceived))])
        #expect(peer.session.outbound.blocked)
        let progress = try peer.receive(peer.control(3, 100))
        #expect(progress == [peer.control(3, UInt32(peer.wireReceived))])
        #expect(peer.session.outbound.next()?.data.count == 100)
        #expect(peer.session.outbound.blocked)
        peer.session = RTMPSession()
        #expect(peer.session.outbound.queuedCount == 0 && peer.session.outbound.sent == 0)
        #expect(peer.session.outbound.acknowledged == 0 && peer.session.outbound.window == nil)
        #expect(peer.session.messagesReceived == 0 && !peer.session.publishing && peer.session.stream == 0)
    }
}
