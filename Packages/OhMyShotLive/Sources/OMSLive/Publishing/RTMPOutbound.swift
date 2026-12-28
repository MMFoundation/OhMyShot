import Foundation

/// Keep window announcements typed until their last byte reaches the transport.
struct RTMPReply {
    let data: Data
    let announcing: UInt32?
    var count: Int { data.count }

    init(_ data: Data, announcing: UInt32? = nil) {
        self.data = data
        self.announcing = announcing
    }
}

/// Connection-local RTMP flow control. The publisher serializes calls and owns
/// the separate limit on writes already handed to Network.framework.
struct RTMPOutbound {
    struct Piece {
        let data: Data
        let packetID: UInt64
        let enqueuedAt: TimeInterval
        let isMedia: Bool
        let isLast: Bool

        // Attribute an entire packet exactly once, on its final write. A partly
        // sent packet still belongs to the queue if the connection disappears.
        let mediaBytes: Int
        let frame: Bool
        let keyframe: Bool
    }

    private struct Pending {
        let data: Data
        let mediaBytes: Int
        let frame: Bool
        let keyframe: Bool
        let enqueuedAt: TimeInterval
        let announcing: UInt32?
        var packetID: UInt64 = 0
        var offset = 0
        var pauseAt: Int?
    }

    private var queue: [Pending] = []
    private var previousHard = false
    private var announcedWindow: UInt32?
    private var pendingAnnouncements = 0
    private(set) var queuedBytes = 0
    private(set) var queuedFrames = 0
    private(set) var queuedAudio = 0
    private(set) var enqueuedPackets: UInt64 = 0
    private(set) var window: UInt32?
    private(set) var sent: UInt64 = 0
    private(set) var acknowledged: UInt64 = 0

    var queuedCount: Int { queue.count }
    var oldestEnqueuedAt: TimeInterval? { queue.lazy.map(\.enqueuedAt).min() }
    var blocked: Bool { !queue.isEmpty && credit == 0 }

    private var credit: Int {
        guard var window else { return .max }
        // A smaller threshold cannot apply until the peer knows to ACK sooner.
        // Otherwise even the Window Acknowledgement Size reply can get stuck
        // behind the limit it announces. A first limit may be below the bytes
        // already exchanged during negotiation. Increases can apply immediately.
        if pendingAnnouncements > 0 {
            guard let announcedWindow else { return .max }
            window = max(window, announcedWindow)
        }
        let outstanding = sent - acknowledged
        return outstanding >= window ? 0 : Int(UInt64(window) - outstanding)
    }

    /// RTMP §5.4.5. Only announce a change in the effective window. A common
    /// initial Dynamic message imposes no limit without a preceding Hard one.
    mutating func setPeerBandwidth(_ size: UInt32, limit: UInt32) throws -> UInt32? {
        guard size > 0 else { throw RTMPError.malformed }
        let previous = window
        switch limit {
        case 0:
            previousHard = true
            window = size
        case 1:
            previousHard = false
            window = min(previous ?? size, size)
        case 2:
            guard previousHard else { return nil }
            window = size
        default: throw RTMPError.malformed
        }
        return window == previous ? nil : window
    }

    /// Match the peer's 32-bit cumulative byte count to the most recent epoch
    /// at or below the number of wire bytes handed to the transport. A duplicate,
    /// stale or future ACK cannot grant credit or reset the progress timer.
    mutating func acknowledge(_ sequence: UInt32) {
        let distance = UInt64(UInt32(truncatingIfNeeded: sent) &- sequence)
        guard distance < sent - acknowledged else { return }
        acknowledged = sent - distance
    }

    /// The regular media budget is applied before framing. These absolute caps
    /// also cover control replies queued behind a blocked packet.
    @discardableResult
    mutating func enqueue(_ data: Data, mediaBytes: Int = 0, frame: Bool = false,
                          keyframe: Bool = false, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        enqueue(Pending(data: data, mediaBytes: mediaBytes, frame: frame, keyframe: keyframe,
                        enqueuedAt: now, announcing: nil))
    }

    mutating func enqueue(_ reply: RTMPReply, now: TimeInterval) -> Bool {
        enqueue(Pending(data: reply.data, mediaBytes: 0, frame: false, keyframe: false,
                        enqueuedAt: now, announcing: reply.announcing))
    }

    private mutating func enqueue(_ item: Pending) -> Bool {
        guard !item.data.isEmpty, queue.count < 256, item.data.count <= 32 * 1024 * 1024 - queuedBytes else {
            return false
        }
        // Keep packet identity stable when a control announcement changes the
        // final wire position of a picture already waiting for credit.
        var item = item
        enqueuedPackets += 1
        item.packetID = enqueuedPackets
        if item.announcing != nil {
            // Finish at most one in-progress chunk at the previous rate. Never
            // split a chunk header or payload with an out-of-band control header.
            var start = 0
            if let current = queue.first, current.offset > 0 {
                start = 1
                if current.mediaBytes > 0 {
                    let boundary = RTMPMessage.nextChunkBoundary(in: current.data, atOrAfter: current.offset)
                    if current.offset == boundary { start = 0 }
                    else if boundary < current.data.count { queue[0].pauseAt = boundary }
                }
            }
            let index = queue[start...].firstIndex { $0.mediaBytes > 0 } ?? queue.endIndex
            queue.insert(item, at: index)
            pendingAnnouncements += 1
        } else {
            queue.append(item)
        }
        queuedBytes += item.data.count
        if item.frame { queuedFrames += 1 }
        else if item.mediaBytes > 0 { queuedAudio += 1 }
        return true
    }

    /// Resume the exact byte following the last write, even inside an extended
    /// timestamp or a chunk payload. No other packet can interleave those bytes.
    mutating func next(maxBytes: Int = 65536) -> Piece? {
        guard let item = queue.first else { return nil }
        let remaining = (item.pauseAt ?? item.data.count) - item.offset
        let count = min(remaining, credit, maxBytes)
        guard count > 0 else { return nil }
        let start = item.data.startIndex + item.offset
        let bytes = item.data[start..<(start + count)]
        let last = item.offset + count == item.data.count
        sent += UInt64(count)
        queuedBytes -= count
        if last {
            queue.removeFirst()
            if let size = item.announcing {
                announcedWindow = size
                pendingAnnouncements -= 1
            }
            if item.frame { queuedFrames -= 1 }
            else if item.mediaBytes > 0 { queuedAudio -= 1 }
        } else if count == remaining {
            var paused = queue.removeFirst()
            paused.offset += count
            paused.pauseAt = nil
            let head = queue.firstIndex { $0.mediaBytes > 0 } ?? queue.endIndex
            queue.insert(paused, at: head)
        } else {
            queue[0].offset += count
        }
        return Piece(data: bytes, packetID: item.packetID, enqueuedAt: item.enqueuedAt, isMedia: item.mediaBytes > 0,
                     isLast: last, mediaBytes: last ? item.mediaBytes : 0, frame: last && item.frame,
                     keyframe: last && item.keyframe)
    }
}
