import Foundation

/// RTMP 1.0 §§5.3–5.4. Only the message stream ID and a three-byte basic header's
/// stream number are little endian. Everything else on the wire is big endian.
enum RTMPError: Error, Equatable {
    case malformed, rejected, nameInUse, invalidApplication
    case connectionClosed, applicationShutdown, streamEnded, serverFailure
}

extension Data {
    mutating func appendRTMP<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    mutating func appendRTMP24(_ value: UInt32) {
        append(UInt8(truncatingIfNeeded: value >> 16))
        appendRTMP(UInt16(truncatingIfNeeded: value))
    }

    /// Callers check the length before reading a field. Positions are relative to this slice.
    func rtmpField(_ offset: Int, _ width: Int) -> UInt32 {
        let index = startIndex + offset
        return self[index..<(index + width)].reduce(0) { ($0 << 8) | UInt32($1) }
    }
}

struct RTMPMessage {
    static let outboundChunkSize = 4096
    var channel: Int
    var type: UInt8
    var stream: UInt32 = 0
    var timestamp: UInt32 = 0
    var payload: Data

    /// Encoded size for the one-byte chunk stream IDs used by the publisher.
    /// The final full chunk never requires a trailing continuation header.
    static func wireLength(payloadSize: Int, timestamp: UInt32, chunkSize: Int = outboundChunkSize) -> Int {
        let continuations = payloadSize > 0 ? (payloadSize - 1) / chunkSize : 0
        let extended = timestamp >= 0xff_ffff
        return payloadSize + (extended ? 16 : 12) + continuations * (extended ? 5 : 1)
    }

    /// Find a legal place to interleave a control message in one of our already
    /// framed media transmissions. Skip entire messages (metadata and codec headers
    /// may precede the picture) and compute the relevant chunk directly.
    static func nextChunkBoundary(in wire: Data, atOrAfter offset: Int) -> Int {
        var start = 0
        while start < offset && wire.count - start >= 12 {
            guard (2...63).contains(wire.rtmpField(start, 1)) else { return wire.count }
            let timestamp = wire.rtmpField(start + 1, 3)
            let length = Int(wire.rtmpField(start + 4, 3))
            let end = start + wireLength(payloadSize: length, timestamp: timestamp)
            guard end <= wire.count else { return wire.count }
            if offset <= end {
                let extra = timestamp == 0xff_ffff ? 4 : 0
                let first = start + 12 + extra + outboundChunkSize
                let step = 1 + extra + outboundChunkSize
                let continuations = (max(0, offset - first) + step - 1) / step
                return min(end, first + continuations * step)
            }
            start = end
        }
        return start == offset ? offset : wire.count
    }

    /// Send a full header for each new message. A continuation repeats the extended
    /// timestamp even though its basic header is already type 3.
    func encoded(chunkSize: Int = outboundChunkSize) -> Data {
        precondition((2...63).contains(channel) && payload.count <= 0xff_ffff && chunkSize > 0)
        let extended = timestamp >= 0xff_ffff
        var result = Data()
        result.reserveCapacity(Self.wireLength(payloadSize: payload.count, timestamp: timestamp, chunkSize: chunkSize))
        result.append(UInt8(channel))
        result.appendRTMP24(min(timestamp, 0xff_ffff))
        result.appendRTMP24(UInt32(payload.count))
        result.append(type)
        result.appendRTMP(stream.byteSwapped)
        if extended { result.appendRTMP(timestamp) }
        var start = payload.startIndex
        while start < payload.endIndex {
            if start != payload.startIndex {
                result.append(0xc0 | UInt8(channel))
                if extended { result.appendRTMP(timestamp) }
            }
            let end = min(start + chunkSize, payload.endIndex)
            result.append(payload[start..<end])
            start = end
        }
        return result
    }
}

/// The server sends acknowledgements, control messages and AMF commands, never
/// a movie. Limit both each assembly and the total across interleaved channels.
struct RTMPChunkReader {
    private struct Header {
        var type: UInt8
        var length: Int
        var stream: UInt32
        var timestamp: UInt32
        var delta: UInt32
        var extended: Bool
    }

    private struct Channel {
        var header: Header
        var data = Data()
    }

    private static let maxMessage = 512 * 1024
    private var channels: [Int: Channel] = [:]
    private var partialBytes = 0
    private var buffer = Data()
    private(set) var chunkSize = 128

    mutating func append(_ data: Data) throws {
        guard data.count <= 2 * Self.maxMessage - buffer.count else { throw RTMPError.malformed }
        buffer.append(data)
    }

    mutating func setChunkSize(_ size: UInt32) throws {
        guard size > 0 && size <= 0x7fff_ffff else { throw RTMPError.malformed }
        chunkSize = Int(size)
    }

    mutating func abort(_ channel: Int) {
        guard let count = channels[channel]?.data.count else { return }
        partialBytes -= count
        channels[channel]?.data = Data()
    }

    /// Only advance once a complete chunk is available. Return control messages
    /// before decoding any following bytes in case the peer changes its chunk size.
    mutating func next() throws -> RTMPMessage? {
        while let first = buffer.first {
            let format = Int(first >> 6)
            let low = Int(first & 63)
            let basic = low == 0 ? 2 : (low == 1 ? 3 : 1)
            let headerSize = basic + [11, 7, 3, 0][format]
            guard buffer.count >= headerSize else { return nil }
            var id = low
            if low < 2 {
                id = 64 + Int(buffer.rtmpField(1, 1))
                if low == 1 { id += Int(buffer.rtmpField(2, 1)) << 8 }
            }
            let previous = channels[id]?.header
            let filled = channels[id]?.data.count ?? 0
            guard (format == 0 || previous != nil), (filled == 0 || format == 3) else { throw RTMPError.malformed }
            let time = format == 3 ? 0 : buffer.rtmpField(basic, 3)
            let extended = format == 3 ? previous?.extended == true : time == 0xff_ffff
            let start = headerSize + (extended ? 4 : 0)
            guard buffer.count >= start else { return nil }
            let field = extended ? buffer.rtmpField(headerSize, 4) : time
            let header: Header
            if format == 0 {
                header = Header(type: UInt8(buffer.rtmpField(basic + 6, 1)),
                                length: Int(buffer.rtmpField(basic + 3, 3)),
                                stream: buffer.rtmpField(basic + 7, 4).byteSwapped,
                                timestamp: field, delta: field, extended: extended)
            } else if var inherited = previous {
                if format == 1 {
                    inherited.length = Int(buffer.rtmpField(basic + 3, 3))
                    inherited.type = UInt8(buffer.rtmpField(basic + 6, 1))
                }
                if format < 3 { inherited.delta = field }
                if filled == 0 { inherited.timestamp &+= inherited.delta }
                inherited.extended = extended
                header = inherited
            } else {
                throw RTMPError.malformed
            }
            guard header.length <= Self.maxMessage, channels[id] != nil || channels.count < 32 else {
                throw RTMPError.malformed
            }
            let count = min(header.length - filled, chunkSize)
            guard buffer.count >= start + count else { return nil }
            guard partialBytes + count <= 4 * Self.maxMessage else { throw RTMPError.malformed }
            if filled == 0 { channels[id] = Channel(header: header) }
            let body = buffer.startIndex + start
            channels[id]?.data.append(buffer[body..<(body + count)])
            buffer.removeFirst(start + count)
            partialBytes += count
            if filled + count == header.length, let payload = channels[id]?.data {
                abort(id)
                return RTMPMessage(channel: id, type: header.type, stream: header.stream,
                                   timestamp: header.timestamp, payload: payload)
            }
        }
        return nil
    }
}
