import Foundation
import Network

extension LivePublishFailure {
    /// An orderly EOF can also represent a transient loss. TLS and DNS failures
    /// must reach the operator without fallbacks to a different destination.
    static func classify(_ error: NWError?) -> (reason: Self, retry: Bool) {
        guard let error else { return (.network, true) }
        switch error {
        case .tls: return (.tls, false)
        case .dns: return (.dns, false)
        case .posix(let code):
            switch code {
            case .ECONNABORTED, .ECONNREFUSED, .ECONNRESET, .EHOSTDOWN, .EHOSTUNREACH, .ENETDOWN,
                 .ENETRESET, .ENETUNREACH, .EPIPE, .ENOTCONN: return (.network, true)
            case .ETIMEDOUT: return (.timeout, true)
            default: return (.network, false)
            }
        default: return (.network, false)
        }
    }
}

/// Deadlines are installed and delivered on the publisher queue. Tests can
/// advance this clock across the retry boundary, including a cancelled callback.
struct LivePublishClock: Sendable {
    var now: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var schedule: @Sendable (DispatchQueue, TimeInterval, @escaping @Sendable () -> Void) -> DispatchWorkItem = {
        queue, delay, action in
        let item = DispatchWorkItem(block: action)
        queue.asyncAfter(deadline: .now() + delay, execute: item)
        return item
    }
}

/// Measure three independent ways a connection can stop making progress.
/// Pings cannot extend a stuck write or an exhausted peer credit window.
struct LivePublishHealth {
    private var lastInbound: TimeInterval
    private var lastMediaProgress: TimeInterval?
    private(set) var lastCompleteMedia: TimeInterval?
    private var waitingForMedia: TimeInterval?
    private var waitingForCredit: TimeInterval?
    private var healthySince: TimeInterval?
    private var pingOutstanding = false

    init(at now: TimeInterval) { lastInbound = now }

    mutating func received(at now: TimeInterval, acknowledged: Bool) {
        lastInbound = now
        pingOutstanding = false
        if acknowledged { waitingForCredit = nil }
    }

    mutating func pending(media: Bool, blocked: Bool, at now: TimeInterval) {
        waitingForMedia = media ? waitingForMedia ?? now : nil
        waitingForCredit = blocked ? waitingForCredit ?? now : nil
    }

    /// A brief successful negotiation or a single late flush must not replenish retries.
    mutating func wroteMedia(at now: TimeInterval, complete: Bool, policy: LivePublisher.Policy) -> Bool {
        lastMediaProgress = now
        guard complete else { return false }
        if let lastCompleteMedia, now - lastCompleteMedia > min(5, policy.idleTimeout) { healthySince = nil }
        lastCompleteMedia = now
        let start = healthySince ?? now
        healthySince = start
        return now - start >= policy.healthyInterval
    }

    enum Action { case none, ping, reconnect }

    mutating func check(at now: TimeInterval, oldestWrite: TimeInterval?, timeout: TimeInterval) -> Action {
        if let oldestWrite, now - oldestWrite >= timeout { return .reconnect }
        if let waitingForCredit, now - waitingForCredit >= timeout { return .reconnect }
        if let waitingForMedia, now - max(waitingForMedia, lastMediaProgress ?? waitingForMedia) >= timeout {
            return .reconnect
        }
        // Several real ingest servers drain media without answering a client ping.
        // With no media, still require a response to keep an idle socket alive.
        let idle = now - max(lastInbound, lastMediaProgress ?? lastInbound)
        if idle >= timeout { return .reconnect }
        if idle >= timeout / 3 && !pingOutstanding {
            pingOutstanding = true
            return .ping
        }
        return .none
    }
}

/// The total includes unsent wire data and slices already submitted to TCP.
/// Each frame or audio packet counts once, at its last slice.
struct LivePublishBuffer {
    static let normalBytes = 8 * 1024 * 1024
    static let burstBytes = 17 * 1024 * 1024
    static let audioReserve = 128 * 1024
    static let maxPackets = 128
    static let videoPackets = maxPackets - 8
    static let maxWrites = 8

    private struct Write {
        let piece: RTMPOutbound.Piece
        let sentAt: TimeInterval
    }

    private var writes: [UInt64: Write] = [:]
    private var serial: UInt64 = 0
    private var burstPacketID: UInt64 = 0
    private var burstRemaining = 0
    private(set) var bytes = 0
    private(set) var frames = 0
    private(set) var audio = 0
    private(set) var packets = 0

    var canWrite: Bool { writes.count < Self.maxWrites }
    var empty: Bool { writes.isEmpty }
    var oldestWrite: TimeInterval? { writes.values.lazy.map(\.sentAt).min() }
    var oldestPacket: TimeInterval? { writes.values.lazy.map(\.piece.enqueuedAt).min() }

    mutating func submit(_ piece: RTMPOutbound.Piece, now: TimeInterval) -> UInt64 {
        serial &+= 1
        writes[serial] = Write(piece: piece, sentAt: now)
        bytes += piece.data.count
        if piece.packetID == burstPacketID { burstRemaining -= piece.data.count }
        if piece.isLast { packets += 1 }
        if piece.frame { frames += 1 }
        else if piece.mediaBytes > 0 { audio += 1 }
        return serial
    }

    mutating func complete(_ id: UInt64) -> RTMPOutbound.Piece? {
        guard let piece = writes.removeValue(forKey: id)?.piece else { return nil }
        bytes -= piece.data.count
        if piece.isLast { packets -= 1 }
        if piece.frame { frames -= 1 }
        else if piece.mediaBytes > 0 { audio -= 1 }
        return piece
    }

    /// The unsliced part of a single large picture gets a temporary
    /// allowance. Reduce it as the cursor advances so following small pictures
    /// can still use the normal queue without opening a second burst.
    mutating func admittedVideo(wireBytes: Int, outbound: RTMPOutbound) {
        if wireBytes > Self.normalBytes - Self.audioReserve {
            burstPacketID = outbound.enqueuedPackets
            burstRemaining = wireBytes
        }
    }

    func budget(for packet: LivePacket, outbound: RTMPOutbound) -> Int {
        let count = packets + outbound.queuedCount
        let used = bytes + outbound.queuedBytes
        let limit = min(Self.burstBytes, Self.normalBytes + burstRemaining)
        if packet.kind == .audio {
            guard count < Self.maxPackets else { return 0 }
            return max(0, limit - used)
        }
        guard count < Self.videoPackets else { return 0 }
        // A scene cut can also produce a large non-IDR picture before the next
        // sync request. A single AVC packet, headers and framing must fit without
        // opening the full burst allowance to ordinary queued pictures.
        let burst = packet.payload.count > 7 * 1024 * 1024 &&
            frames + outbound.queuedFrames == 0 && used <= Self.audioReserve
        return max(0, (burst ? Self.burstBytes : limit) - Self.audioReserve - used)
    }
}
