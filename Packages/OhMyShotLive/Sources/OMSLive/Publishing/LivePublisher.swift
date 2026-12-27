import Foundation
import Network

public enum LivePublishState: Equatable, Sendable {
    case idle, connecting, publishing, reconnecting, failed, rejected
}

public struct LivePublishStats: Equatable, Sendable {
    public fileprivate(set) var state: LivePublishState = .idle
    /// FLV payload bytes successfully processed by the transport, excluding RTMP framing and control messages.
    public fileprivate(set) var bytesSent: UInt64 = 0
    /// Video frames lost waiting for the network or for a new random-access frame.
    public fileprivate(set) var droppedFrames = 0
    public fileprivate(set) var reconnects = 0

    public init() {}
}

/// All mutable state and Network.framework callbacks are serialized on one queue.
/// No operation waits for I/O. Sending applies backpressure before scheduling a
/// network write so an unavailable uplink cannot accumulate raw frames or tasks.
public final class LivePublisher: @unchecked Sendable {
    struct Policy: Sendable {
        var setupTimeout: TimeInterval = 12
        var idleTimeout: TimeInterval = 45
        var retries: [TimeInterval] = [1, 2, 4]
    }

    private let policy: Policy
    private let queue = DispatchQueue(label: "OhMyShot.RTMP", qos: .userInitiated)
    private var snapshot = LivePublishStats()
    private var destination: RTMPDestination?
    private var connection: NWConnection?
    private var timer: DispatchSourceTimer?
    private var session = RTMPSession()
    private var media = RTMPMedia()
    private var lastInbound: TimeInterval = 0
    private var lastWrite: TimeInterval = 0
    private var pingOutstanding = false
    private var inFlight = 0
    private var inFlightBytes = 0
    private var inFlightFrames = 0
    private var timerID: UInt64 = 0
    private var finishing: [CheckedContinuation<Void, Never>] = []

    public convenience init() { self.init(policy: Policy()) }
    init(policy: Policy) { self.policy = policy }

    deinit {
        timer?.cancel()
        connection?.forceCancel()
    }

    public var stats: LivePublishStats { queue.sync { snapshot } }

    public static func validate(server: URL, key: String) throws {
        _ = try RTMPDestination(server: server, key: key)
    }

    public func start(server: URL, key: String) throws {
        let target = try RTMPDestination(server: server, key: key)
        try queue.sync {
            guard destination == nil else { throw LivePublishError.alreadyActive }
            snapshot = LivePublishStats()
            snapshot.state = .connecting
            destination = target
            connect()
        }
    }

    public func send(_ packet: LivePacket) {
        queue.sync {
            guard destination != nil, finishing.isEmpty else { return }
            let budget = inFlight < 128 ? max(0, 8 * 1024 * 1024 - inFlightBytes) : 0
            let stream = session.publishing ? session.stream : nil
            guard let data = media.prepare(packet, stream: stream, budget: budget) else {
                if packet.kind == .video && !packet.isConfiguration { snapshot.droppedFrames += 1 }
                return
            }
            write(data.wire, mediaBytes: data.mediaBytes, frame: packet.kind == .video)
        }
    }

    /// Privacy stop or failure. Discard queued media and cancel any pending retry immediately.
    public func stop() {
        queue.sync { terminate(.idle) }
    }

    /// Normal stop after the encoder has emitted its last packets. Allow up to
    /// one second for queued writes and deleteStream. Never wait for a reconnect.
    public func finish() async {
        await withCheckedContinuation { continuation in
            queue.sync {
                guard session.publishing else {
                    terminate(.idle)
                    continuation.resume()
                    return
                }
                finishing.append(continuation)
                guard finishing.count == 1 else { return }
                schedule(after: 1) { $0.terminate(.idle) }
                closeWhenDrained()
            }
        }
        withExtendedLifetime(self) {}
    }

    private func closeWhenDrained() {
        guard !finishing.isEmpty, inFlight == 0, let link = connection else { return }
        link.send(content: session.deleteStream(), contentContext: .finalMessage,
                  completion: .contentProcessed { [weak self, weak link] _ in
            guard let self, let link, self.connection === link else { return }
            self.connection = nil
            link.cancel()
            self.terminate(.idle)
        })
    }

    private func connect() {
        guard let destination else { return }
        let link = destination.connection()
        connection = link
        lastInbound = ProcessInfo.processInfo.systemUptime
        schedule(after: policy.setupTimeout) { $0.lost() }
        link.stateUpdateHandler = { [weak self, weak link] state in
            guard let self, let link, self.connection === link else { return }
            switch state {
            case .ready:
                self.write(self.session.hello())
                self.read(link)
            case .waiting(let error), .failed(let error): self.lost(error)
            case .cancelled: self.lost()
            default: break
            }
        }
        link.start(queue: queue)
    }

    private func read(_ link: NWConnection) {
        link.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak link] bytes, _, ended, error in
            guard let self, let link, self.connection === link, let destination = self.destination else { return }
            if !self.finishing.isEmpty {
                if ended || error != nil { self.terminate(.idle) }
                return
            }
            do {
                if let bytes, !bytes.isEmpty {
                    self.lastInbound = ProcessInfo.processInfo.systemUptime
                    self.pingOutstanding = false
                    for reply in try self.session.receive(bytes, destination: destination) {
                        guard self.inFlight < 192 else { throw RTMPError.malformed }
                        self.write(reply)
                    }
                    if self.session.publishing && self.snapshot.state != .publishing {
                        self.snapshot.state = .publishing
                        self.watch()
                    }
                }
                if ended || error != nil { self.lost(error) } else { self.read(link) }
            } catch RTMPError.rejected {
                self.terminate(.rejected)
            } catch {
                self.terminate(.failed)
            }
        }
    }

    private func write(_ bytes: Data, mediaBytes: Int = 0, frame: Bool = false) {
        guard let link = connection else { return }
        let count = bytes.count
        if inFlight == 0 { lastWrite = ProcessInfo.processInfo.systemUptime }
        inFlight += 1
        inFlightBytes += count
        if frame { inFlightFrames += 1 }
        link.send(content: bytes, completion: .contentProcessed { [weak self, weak link] error in
            guard let self, let link, self.connection === link else { return }
            if let error { return self.lost(error) }
            self.inFlight -= 1
            self.inFlightBytes -= count
            if frame { self.inFlightFrames -= 1 }
            self.lastWrite = ProcessInfo.processInfo.systemUptime
            self.snapshot.bytesSent &+= UInt64(mediaBytes)
            self.closeWhenDrained()
        })
    }

    private func watch() {
        schedule(after: policy.idleTimeout / 3) { publisher in
            let now = ProcessInfo.processInfo.systemUptime
            let idle = now - publisher.lastInbound
            if idle >= publisher.policy.idleTimeout ||
                (publisher.inFlight > 0 && now - publisher.lastWrite >= publisher.policy.idleTimeout) {
                return publisher.lost()
            }
            if idle >= publisher.policy.idleTimeout / 3 && !publisher.pingOutstanding {
                publisher.pingOutstanding = true
                publisher.write(RTMPSession.ping())
            }
            publisher.watch()
        }
    }

    /// One cancellable timer covers negotiation, health checks and retry delays.
    /// Stale callbacks must not start a new connection after Stop or a later Start.
    private func schedule(after delay: TimeInterval, _ action: @escaping @Sendable (LivePublisher) -> Void) {
        timer?.cancel()
        timerID &+= 1
        let id = timerID
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + delay)
        source.setEventHandler { [weak self] in
            guard let self, self.timerID == id else { return }
            action(self)
        }
        timer = source
        source.resume()
    }

    private func lost(_ error: NWError? = nil) {
        guard finishing.isEmpty else { return terminate(.idle) }
        guard Self.transient(error), snapshot.reconnects < policy.retries.count else { return terminate(.failed) }
        disconnect()
        snapshot.state = .reconnecting
        let delay = policy.retries[snapshot.reconnects]
        schedule(after: delay) { publisher in
            publisher.snapshot.reconnects += 1
            publisher.connect()
        }
    }

    private static func transient(_ error: NWError?) -> Bool {
        guard let error else { return true }
        guard case let .posix(code) = error else { return false } // Never retry TLS failures or downgrade.
        switch code {
        case .ECONNABORTED, .ECONNREFUSED, .ECONNRESET, .EHOSTDOWN, .EHOSTUNREACH, .ENETDOWN,
             .ENETRESET, .ENETUNREACH, .EPIPE, .ETIMEDOUT, .ENOTCONN: return true
        default: return false
        }
    }

    private func terminate(_ state: LivePublishState) {
        disconnect()
        destination = nil
        media = RTMPMedia()
        snapshot.state = state
        let pending = finishing
        finishing.removeAll()
        for continuation in pending { continuation.resume() }
    }

    private func disconnect() {
        timerID &+= 1
        timer?.cancel()
        timer = nil
        connection?.forceCancel()
        connection = nil
        snapshot.droppedFrames += inFlightFrames
        inFlight = 0
        inFlightFrames = 0
        inFlightBytes = 0
        pingOutstanding = false
        session = RTMPSession()
        media.reconnect()
    }
}
