import Foundation
import Network

public enum LivePublishState: Equatable, Sendable {
    case idle, connecting, publishing, reconnecting, failed, rejected
}

/// Safe categories only. Server descriptions and underlying errors may contain credentials.
public enum LivePublishFailure: Equatable, Sendable {
    case rejected, nameInUse, invalidApplication, serverClosed, serverError, protocolError
    case tls, dns, network, timeout, stalled, encoder, oversizedFrame, sourceChanged
}

public struct LivePublishStats: Equatable, Sendable {
    public fileprivate(set) var state: LivePublishState = .idle
    public fileprivate(set) var failure: LivePublishFailure?
    /// Sticky until a new start, even if a short-lived accepted link has already closed.
    public fileprivate(set) var accepted = false
    /// A sync picture completed on any connection in this authorized attempt.
    public fileprivate(set) var hasEverSentVideo = false
    /// The local transport has processed a complete sync picture on this connection.
    public fileprivate(set) var hasSentVideo = false
    /// FLV payload bytes processed by the local transport, excluding RTMP framing and controls.
    public fileprivate(set) var bytesSent: UInt64 = 0
    public fileprivate(set) var droppedFrames = 0
    public fileprivate(set) var audioDropMilliseconds = 0
    public fileprivate(set) var reconnects = 0
    public fileprivate(set) var retryStreak = 0
    public fileprivate(set) var pendingBytes = 0
    public fileprivate(set) var queueAgeMilliseconds = 0
    public fileprivate(set) var lastMediaAgeMilliseconds: Int?
    public fileprivate(set) var lastVideoAgeMilliseconds: Int?
    public fileprivate(set) var payloadKbps = 0
    /// Peer-reported cumulative wire bytes for this connection, including control traffic.
    public fileprivate(set) var acknowledgedWireBytes: UInt64?

    public init() {}
}

/// The queue owns every connection transition and write. The encoder offers a
/// complete packet synchronously so slow networks cannot accumulate pending tasks.
public final class LivePublisher: @unchecked Sendable {
    struct Policy: Sendable {
        var setupTimeout: TimeInterval = 12
        var idleTimeout: TimeInterval = 45
        var retries: [TimeInterval] = [1, 2, 4]
        var healthyInterval: TimeInterval = 60
    }

    private let policy: Policy
    private let clock: LivePublishClock
    private let queue = DispatchQueue(label: "OhMyShot.RTMP", qos: .userInitiated)
    private var snapshot = LivePublishStats()
    private var destination: RTMPDestination?
    private var connection: NWConnection?
    private var session = RTMPSession()
    private var media = RTMPMedia()
    private var health = LivePublishHealth(at: 0)
    private var rate = LiveBitrate()
    private var lastPicture: TimeInterval?
    private var buffer = LivePublishBuffer()
    private var requiredPacketID: UInt64 = 0
    private var lastKeyframeRequest: TimeInterval?
    private var oversizedFrames = 0
    private var droppedAudioPackets = 0
    private var lastAudioInput: UInt32?
    private var timer: DispatchWorkItem?
    private var timerID: UInt64 = 0
    private var drainDeadline: TimeInterval?
    private var deleting = false
    private var finishing: [CheckedContinuation<Void, Never>] = []

    public convenience init() { self.init(policy: Policy()) }
    init(policy: Policy, clock: LivePublishClock = LivePublishClock()) {
        self.policy = policy
        self.clock = clock
    }

    deinit {
        timer?.cancel()
        connection?.forceCancel()
    }

    public var stats: LivePublishStats {
        queue.sync {
            let now = clock.now()
            func elapsed(_ start: TimeInterval) -> Int { Int(max(0, now - start) * 1000) }
            var value = snapshot
            value.pendingBytes = buffer.bytes + session.outbound.queuedBytes
            let first = min(buffer.oldestPacket ?? now, session.outbound.oldestEnqueuedAt ?? now)
            value.queueAgeMilliseconds = elapsed(first)
            value.lastMediaAgeMilliseconds = health.lastCompleteMedia.map(elapsed)
            value.lastVideoAgeMilliseconds = lastPicture.map(elapsed)
            if value.state == .publishing, let age = value.lastMediaAgeMilliseconds, age < 1000 {
                value.payloadKbps = rate.kilobitsPerSecond
            }
            if session.outbound.acknowledged > 0 { value.acknowledgedWireBytes = session.outbound.acknowledged }
            return value
        }
    }

    /// Called immediately before submitting a frame. Coalesce requests while
    /// VideoToolbox responds, and wait for headroom when the uplink is saturated.
    public var needsKeyframe: Bool {
        queue.sync {
            guard session.publishing, drainDeadline == nil, media.needsVideoKeyframe,
                  !session.outbound.blocked, buffer.bytes + session.outbound.queuedBytes < LivePublishBuffer.normalBytes / 2,
                  buffer.packets + session.outbound.queuedCount < LivePublishBuffer.videoPackets / 2 else { return false }
            let now = clock.now()
            if let lastKeyframeRequest, now - lastKeyframeRequest < 0.25 { return false }
            lastKeyframeRequest = now
            return true
        }
    }

    public static func validate(server: URL, key: String) throws {
        _ = try RTMPDestination(server: server, key: key)
    }

    public func start(server: URL, key: String, format: LiveFormat? = nil, audio: Bool = false) throws {
        let target = try RTMPDestination(server: server, key: key)
        try queue.sync {
            guard destination == nil else { throw LivePublishError.alreadyActive }
            snapshot = LivePublishStats()
            snapshot.state = .connecting
            droppedAudioPackets = 0
            lastAudioInput = nil
            oversizedFrames = 0
            destination = target
            media = RTMPMedia(format: format, audio: audio)
            connect()
        }
    }

    public func send(_ packet: LivePacket) {
        queue.sync {
            guard destination != nil, finishing.isEmpty else { return }
            let video = packet.kind == .video
            let budget = buffer.budget(for: packet, outbound: session.outbound)
            let stream = session.publishing ? session.stream : nil
            let recovering = media.needsVideoKeyframe
            guard let data = media.prepare(packet, stream: stream, budget: budget) else {
                if media.needsVideoKeyframe { snapshot.hasSentVideo = false }
                guard !packet.isConfiguration else { return }
                if video {
                    snapshot.droppedFrames += 1
                    let limit = LivePublishBuffer.burstBytes
                    if packet.payload.count > 0xff_ffff || media.lastRequiredBytes > limit - LivePublishBuffer.audioReserve {
                        oversizedFrames += 1
                        if oversizedFrames >= 3 { fail(.oversizedFrame) }
                    }
                } else if media.lastRejection != .invalidTimestamp {
                    // A first-picture preroll isn't missing audio. On reconnect, however,
                    // the delayed mix can legitimately span the old and new origins.
                    // Report that lost tail once, ignoring duplicates and old callbacks.
                    if let last = lastAudioInput {
                        let delta = packet.timestampMS &- last
                        guard delta > 0 && delta <= Int32.max else { return }
                    }
                    lastAudioInput = packet.timestampMS
                    let beforeVideo = media.lastRejection == .beforeOrigin ||
                        (media.lastRejection == .waitingForKeyframe && !media.isPrimed)
                    if !beforeVideo || snapshot.droppedFrames > 0 ||
                        (snapshot.reconnects > 0 && snapshot.hasEverSentVideo) {
                        countAudioLoss(1)
                    }
                }
                return
            }
            if !video { lastAudioInput = packet.timestampMS }
            let keyframe = video && packet.isKeyframe
            guard session.outbound.enqueue(data.wire, mediaBytes: data.mediaBytes, frame: video,
                                           keyframe: keyframe, now: clock.now()) else { return fail(.stalled) }
            if video {
                // A previous sync picture may still be in flight when a new
                // recovery begins. Only the required picture or a later one
                // can restore readiness. Subsequent queued IDRs need not finish.
                if keyframe && recovering { requiredPacketID = session.outbound.enqueuedPackets }
                buffer.admittedVideo(wireBytes: data.wire.count, outbound: session.outbound)
                oversizedFrames = 0
            }
            pump()
        }
    }

    /// Latch the user's Stop before waiting for the render queue or encoder.
    /// Only a link already accepted at this instant may receive the eligible tail.
    public func beginGracefulStop() {
        queue.sync { beginDrain() }
    }

    private func beginDrain() {
        guard drainDeadline == nil else { return }
        guard session.publishing, connection != nil else { return terminate(.idle) }
        drainDeadline = clock.now() + 2
        schedule(after: 2) { $0.terminate(.idle) }
    }

    /// Privacy stop. Revoke the connection and every pending retry synchronously.
    public func stop() {
        queue.sync { terminate(.idle) }
    }

    /// Called once the encoder has supplied the last eligible packet. Allow up
    /// to one further second to drain and delete the stream on the original link.
    public func finish() async {
        await withCheckedContinuation { continuation in
            queue.sync {
                beginDrain()
                guard let drainDeadline else {
                    continuation.resume()
                    return
                }
                finishing.append(continuation)
                guard finishing.count == 1 else { return }
                schedule(after: min(1, max(0, drainDeadline - clock.now()))) { $0.terminate(.idle) }
                pump()
            }
        }
        withExtendedLifetime(self) {}
    }

    private func connect() {
        guard let destination, drainDeadline == nil else { return }
        let link = destination.connection()
        connection = link
        schedule(after: policy.setupTimeout) { $0.fail(.timeout, retry: true) }
        link.stateUpdateHandler = { [weak self, weak link] state in
            guard let self, let link, self.connection === link else { return }
            switch state {
            case .ready:
                let hello = self.session.hello()
                guard self.session.outbound.enqueue(hello, now: self.clock.now()) else { return self.fail(.protocolError) }
                self.pump()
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
            do {
                if let bytes, !bytes.isEmpty {
                    try self.receive(bytes, destination: destination)
                }
                guard self.connection === link else { return }
                if ended || error != nil { self.lost(error) } else { self.read(link) }
            } catch let error as RTMPError {
                switch error {
                case .malformed: self.fail(.protocolError)
                case .rejected: self.fail(.rejected)
                case .nameInUse: self.fail(.nameInUse)
                case .invalidApplication: self.fail(.invalidApplication)
                case .applicationShutdown, .connectionClosed, .streamEnded: self.fail(.serverClosed)
                case .serverFailure: self.fail(.serverError)
                }
            } catch {
                self.fail(.protocolError)
            }
        }
    }

    private func receive(_ bytes: Data, destination: RTMPDestination) throws {
        let messages = session.messagesReceived
        let ack = session.outbound.acknowledged
        let replies = try session.receive(bytes, destination: destination)
        let now = clock.now()
        if session.messagesReceived != messages {
            health.received(at: now, acknowledged: session.outbound.acknowledged > ack)
        }
        if !deleting {
            for reply in replies {
                guard session.outbound.queuedCount + buffer.packets < 192,
                      session.outbound.enqueue(reply, now: now) else { throw RTMPError.malformed }
            }
        }
        if session.publishing && snapshot.state != .publishing {
            snapshot.state = .publishing
            snapshot.accepted = true
            health = LivePublishHealth(at: now)
            rate = LiveBitrate()
            rate.measure(bytes: snapshot.bytesSent, now: now)
            watch()
        }
        // An ACK can unlock an outstanding slice even if no reply was generated.
        pump()
    }

    private func pump() {
        guard let link = connection else { return }
        let now = clock.now()
        if !finishing.isEmpty, !deleting, buffer.empty, session.outbound.queuedCount == 0 {
            deleting = true
            let command = session.deleteStream()
            guard session.outbound.enqueue(command, now: now) else { return terminate(.idle) }
        }
        while buffer.canWrite, let piece = session.outbound.next() {
            let id = buffer.submit(piece, now: now)
            let final = deleting && piece.isLast
            link.send(content: piece.data, contentContext: final ? .finalMessage : .defaultMessage,
                      completion: .contentProcessed { [weak self, weak link] error in
                guard let self, let link, self.connection === link else { return }
                if let error { return self.lost(error) }
                guard let sent = self.buffer.complete(id) else { return }
                if final {
                    self.connection = nil
                    link.cancel()
                    return self.terminate(.idle)
                }
                if sent.isMedia {
                    let completedAt = self.clock.now()
                    if self.health.wroteMedia(at: completedAt, complete: sent.isLast, policy: self.policy) {
                        self.snapshot.retryStreak = 0
                    }
                    self.snapshot.bytesSent &+= UInt64(sent.mediaBytes)
                    // A blocked render worker must not freeze the rate or allow
                    // continuing AAC packets to mask an absent picture.
                    if sent.isLast { self.rate.measure(bytes: self.snapshot.bytesSent, now: completedAt) }
                    if sent.frame { self.lastPicture = completedAt }
                    if sent.keyframe {
                        self.snapshot.hasEverSentVideo = true
                        if sent.packetID >= self.requiredPacketID && !self.media.needsVideoKeyframe {
                            self.snapshot.hasSentVideo = true
                        }
                    }
                }
                self.pump()
            })
        }
        let pending = session.outbound.queuedFrames + session.outbound.queuedAudio + buffer.frames + buffer.audio
        health.pending(media: pending > 0, blocked: session.outbound.blocked, at: now)
    }

    private func watch() {
        schedule(after: policy.idleTimeout / 3) { publisher in
            let now = publisher.clock.now()
            switch publisher.health.check(at: now, oldestWrite: publisher.buffer.oldestWrite,
                                          timeout: publisher.policy.idleTimeout) {
            case .reconnect:
                return publisher.fail(.stalled, retry: true)
            case .ping:
                guard publisher.session.outbound.enqueue(RTMPSession.ping(), now: now) else {
                    return publisher.fail(.stalled, retry: true)
                }
                publisher.pump()
            case .none:
                break
            }
            publisher.watch()
        }
    }

    private func schedule(after delay: TimeInterval, _ action: @escaping @Sendable (LivePublisher) -> Void) {
        timer?.cancel()
        timerID &+= 1
        let id = timerID
        timer = clock.schedule(queue, delay) { [weak self] in
            guard let self, self.timerID == id else { return }
            action(self)
        }
    }

    private func lost(_ error: NWError? = nil) {
        let decision = LivePublishFailure.classify(error)
        fail(decision.reason, retry: decision.retry)
    }

    private func fail(_ reason: LivePublishFailure, retry: Bool = false) {
        guard drainDeadline == nil else { return terminate(.idle) }
        guard retry, snapshot.retryStreak < policy.retries.count else {
            snapshot.failure = reason
            return terminate(reason == .rejected || reason == .nameInUse ? .rejected : .failed)
        }
        disconnect()
        snapshot.state = .reconnecting
        let delay = policy.retries[snapshot.retryStreak]
        schedule(after: delay) { publisher in
            publisher.snapshot.reconnects += 1
            publisher.snapshot.retryStreak += 1
            publisher.connect()
        }
    }

    private func countAudioLoss(_ packets: Int) {
        // AAC-LC uses 1024 samples per packet. Round only the aggregate duration.
        droppedAudioPackets += packets
        snapshot.audioDropMilliseconds = (droppedAudioPackets * 1024 * 1000 + LivePCM.rate / 2) / LivePCM.rate
    }

    private func terminate(_ state: LivePublishState) {
        disconnect()
        destination = nil
        media = RTMPMedia()
        snapshot.state = state
        drainDeadline = nil
        deleting = false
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
        snapshot.droppedFrames += buffer.frames + session.outbound.queuedFrames
        countAudioLoss(buffer.audio + session.outbound.queuedAudio)
        snapshot.hasSentVideo = false
        requiredPacketID = 0
        lastKeyframeRequest = nil
        lastPicture = nil
        buffer = LivePublishBuffer()
        health = LivePublishHealth(at: clock.now())
        session = RTMPSession()
        media.reconnect()
    }
}
