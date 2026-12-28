import Foundation
import Network
import Testing
@testable import OMSLive

/// An isolated RTMP ingress for exercising transport stalls. Acknowledgements
/// are based on raw TCP reads, including reads that end partway through a chunk.
final class RTMPCreditReceiver: @unchecked Sendable {
    struct Stats {
        var connections = 0
        var publishAttempts = 0
        var closed = 0
        var acknowledgements = 0
        var pingRequests = 0
        var pingReplies = 0
        var announcedWindows: [UInt32] = []
        var receivedBytes = 0
        var wire = Data()
        var invalid = false
    }

    let stream: UInt32 = 19
    private let queue = DispatchQueue(label: "OhMyShot.RTMPCreditReceiver")
    private let listener: NWListener
    private let window: UInt32?
    private let respondToPing: Bool
    private let stallHandshake: Bool
    private let stallMedia: Bool
    private let followWindowChanges: Bool
    private let baselineAck: Bool
    private var holdAcks: Bool
    private var peer: NWConnection?
    private var report = Stats()
    private var received: UInt32 = 0
    private var lastAck: UInt32 = 0
    private var threshold: UInt32?
    private var handshake = Data()
    private var echoed = false
    private var connected = false
    private var published = false
    private var chunks = RTMPChunkReader()

    var stats: Stats { queue.sync { report } }

    init(window: UInt32? = 16384, holdAcks: Bool = false, respondToPing: Bool = true,
         stallHandshake: Bool = false, stallMedia: Bool = false,
         followWindowChanges: Bool = false, baselineAck: Bool = true) throws {
        self.window = window
        self.holdAcks = holdAcks
        self.respondToPing = respondToPing
        self.stallHandshake = stallHandshake
        self.stallMedia = stallMedia
        self.followWindowChanges = followWindowChanges
        self.baselineAck = baselineAck
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func listen() async throws -> URL {
        listener.newConnectionHandler = { [weak self] link in
            guard let self else { link.cancel(); return }
            self.peer?.forceCancel()
            self.peer = link
            self.report.connections += 1
            self.received = 0
            self.lastAck = 0
            self.threshold = self.followWindowChanges ? nil : self.window
            self.handshake = Data()
            self.echoed = false
            self.connected = false
            self.published = false
            self.chunks = RTMPChunkReader()
            link.start(queue: self.queue)
            if !self.stallHandshake { self.read(link) }
        }
        listener.start(queue: queue)
        let deadline = ContinuousClock.now + .seconds(3)
        while listener.state != .ready && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let port = try #require(listener.port)
        return URL(string: "rtmp://127.0.0.1:\(port.rawValue)/live")!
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

    func resumeAcks() {
        queue.sync {
            holdAcks = false
            if published && received != lastAck { acknowledge() }
        }
    }

    func acknowledgeOnce() {
        queue.sync {
            if published && received != lastAck { acknowledge() }
        }
    }

    func ping() { queue.sync { send(RTMPSession.ping()) } }

    func limit(_ size: UInt32, type: UInt8 = 0) {
        queue.sync { sendLimit(size, type: type) }
    }

    func sendStatus(_ code: String, level: String = "status", stream: UInt32 = 0, transaction: Int = 0) {
        queue.sync {
            reply("onStatus", transaction, .object(["level": .string(level), "code": .string(code)]), stream: stream)
        }
    }

    private func read(_ link: NWConnection) {
        link.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak link] bytes, _, ended, error in
            guard let self, let link, self.peer === link else { return }
            do {
                if let bytes, !bytes.isEmpty { try self.accept(bytes) }
                if ended || error != nil {
                    self.report.closed += 1
                    link.cancel()
                    self.peer = nil
                } else if !self.stallMedia || !self.published {
                    self.read(link)
                }
            } catch {
                self.report.invalid = true
                link.forceCancel()
            }
        }
    }

    private func accept(_ bytes: Data) throws {
        received &+= UInt32(bytes.count)
        if published {
            report.receivedBytes += bytes.count
            report.wire.append(bytes.prefix(max(0, 2 * 1024 * 1024 - report.wire.count)))
            if let threshold, !holdAcks, received &- lastAck >= threshold { acknowledge() }
            // Windowed tests compare raw chunks, including messages larger than
            // the publisher's intentionally small inbound control-message limit.
            if window != nil && !followWindowChanges { return }
        }
        if !connected {
            handshake.append(bytes)
            if !echoed {
                guard handshake.count >= 1537 else { return }
                send(Data([3]) + Data(count: 1536) + handshake.dropFirst().prefix(1536))
                handshake.removeFirst(1537)
                echoed = true
            }
            guard handshake.count >= 1536 else { return }
            connected = true
            try chunks.append(handshake.dropFirst(1536))
            handshake = Data()
        } else {
            try chunks.append(bytes)
        }
        while let packet = try chunks.next() {
            switch packet.type {
            case 1: try chunks.setChunkSize(packet.payload.rtmpField(0, 4))
            case 4 where packet.payload.count == 6 && packet.payload.rtmpField(0, 2) == 6:
                report.pingRequests += 1
                if respondToPing {
                    send(RTMPMessage(channel: 2, type: 4, payload: Data([0, 7]) + packet.payload.dropFirst(2)).encoded())
                }
            case 4 where packet.payload.count == 6 && packet.payload.rtmpField(0, 2) == 7:
                report.pingReplies += 1
            case 5 where followWindowChanges:
                let size = packet.payload.rtmpField(0, 4)
                threshold = size
                report.announcedWindows.append(size)
                if !holdAcks, received &- lastAck >= size { acknowledge() }
            case 20:
                switch try RTMPValue.decode(packet.payload).first?.string {
                case "connect": reply("_result", 1, .object(["code": .string("NetConnection.Connect.Success")]))
                case "createStream": reply("_result", 2, .number(Double(stream)))
                case "publish":
                    report.publishAttempts += 1
                    published = true
                    if let window {
                        if baselineAck { acknowledge() }
                        sendLimit(window, type: 0)
                    }
                    reply("onStatus", 0, .object(["code": .string("NetStream.Publish.Start")]), stream: stream)
                default: break
                }
            default: break
            }
        }
    }

    private func acknowledge() {
        lastAck = received
        report.acknowledgements += 1
        var count = Data()
        count.appendRTMP(received)
        send(RTMPMessage(channel: 2, type: 3, payload: count).encoded())
    }

    private func sendLimit(_ window: UInt32, type: UInt8) {
        var bandwidth = Data()
        bandwidth.appendRTMP(window)
        bandwidth.append(type)
        send(RTMPMessage(channel: 2, type: 6, payload: bandwidth).encoded())
    }

    private func reply(_ name: String, _ transaction: Int, _ value: RTMPValue, stream: UInt32 = 0) {
        let payload = RTMPValue.encode([.string(name), .number(Double(transaction)), .null, value])
        send(RTMPMessage(channel: 3, type: 20, stream: stream, payload: payload).encoded(chunkSize: 128))
    }

    private func send(_ data: Data) {
        peer?.send(content: data, completion: .contentProcessed { _ in })
    }
}
