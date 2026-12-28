import Foundation

/// Keep the decoder configuration while offline, never the media. A new connection
/// requires a sync picture to establish its clock. Once that clock exists, video
/// resynchronization must not interrupt independently decodable AAC.
struct RTMPMedia {
    enum Rejection: Equatable {
        case offline, waitingForKeyframe, beforeOrigin, invalidTimestamp, capacity, invalidPacket
    }

    struct Transmission {
        var wire = Data()
        var mediaBytes = 0

        mutating func append(_ data: Data, as kind: LivePacket.Kind, timestamp: UInt32, stream: UInt32) {
            let message = RTMPMessage(channel: kind == .audio ? 4 : 6, type: kind.rawValue,
                                      stream: stream, timestamp: timestamp, payload: data)
            wire.append(message.encoded())
            mediaBytes += data.count
        }
    }

    private let metadata: Data?
    private var videoConfig: Data?
    private var audioConfig: Data?
    private var needsAudioHeader = true
    private(set) var needsVideoKeyframe = true
    private(set) var lastRejection: Rejection?
    private(set) var lastRequiredBytes = 0
    private var origin: UInt32?
    private var lastVideo: UInt32?
    private var lastAudio: UInt32?
    var isPrimed: Bool { origin != nil }

    /// Use only the technical description from the configured encoder. Never derive
    /// tags from the user's profile, source names, file paths or destination.
    init(format: LiveFormat? = nil, audio: Bool = false) {
        guard let format, format.isValid else { metadata = nil; return }
        var fields: [String: RTMPValue] = [
            "width": .number(Double(format.width)),
            "height": .number(Double(format.height)),
            "framerate": .number(Double(format.framesPerSecond)),
            "videodatarate": .number(Double(format.bitrateKbps)),
            "videocodecid": .number(7)
        ]
        if audio {
            fields["audiocodecid"] = .number(10)
            fields["audiosamplerate"] = .number(Double(LivePCM.rate))
            fields["audiodatarate"] = .number(160)
            fields["stereo"] = .boolean(true)
        }
        metadata = RTMPValue.encode([.string("@setDataFrame"), .string("onMetaData"), .object(fields)])
    }

    mutating func reconnect() {
        origin = nil
        lastAudio = nil
        lastVideo = nil
        lastRejection = nil
        lastRequiredBytes = 0
        needsAudioHeader = true
        needsVideoKeyframe = true
    }

    /// The budget includes all headers and RTMP framing. Only commit the clock and
    /// header changes once the caller can own the complete transmission.
    mutating func prepare(_ packet: LivePacket, stream: UInt32?, budget: Int) -> Transmission? {
        lastRejection = nil
        lastRequiredBytes = 0
        let video = packet.kind == .video
        if packet.isConfiguration {
            let valid = (1...65536).contains(packet.payload.count)
            if video {
                if videoConfig != packet.payload { needsVideoKeyframe = true }
                videoConfig = valid ? packet.payload : nil
            } else {
                if audioConfig != packet.payload { needsAudioHeader = true }
                audioConfig = valid ? packet.payload : nil
            }
            if !valid { lastRejection = .invalidPacket }
            return nil
        }
        guard let stream else { lastRejection = .offline; return nil }
        guard (1...0xff_ffff).contains(packet.payload.count) else {
            if video { needsVideoKeyframe = true }
            lastRejection = .invalidPacket
            return nil
        }
        let sendVideoHeader = video && needsVideoKeyframe
        guard video ? (videoConfig != nil && (!sendVideoHeader || packet.isKeyframe)) : isPrimed else {
            lastRejection = .waitingForKeyframe
            return nil
        }
        guard video || audioConfig != nil else { lastRejection = .invalidPacket; return nil }

        let base = origin ?? packet.timestampMS
        let time = packet.timestampMS &- base
        // Ignore delayed audio predating the first video frame and backwards
        // jumps on the same channel. Unsigned deltas allow RTMP clock rollover.
        let last = (video ? lastVideo : lastAudio) ?? base
        guard packet.timestampMS &- last <= Int32.max else {
            if video { needsVideoKeyframe = true }
            lastRejection = !video && lastAudio == nil ? .beforeOrigin : .invalidTimestamp
            return nil
        }

        // Video can lead the AAC encoder. Repeating an AAC header on a recovery
        // picture could put it ahead of the audio packet that is still in flight.
        let audioHeader = needsAudioHeader && (!isPrimed || !video) ? audioConfig : nil
        let videoHeader = sendVideoHeader ? videoConfig : nil
        let description = isPrimed ? nil : metadata
        func length(_ data: Data) -> Int { RTMPMessage.wireLength(payloadSize: data.count, timestamp: time) }
        lastRequiredBytes = length(packet.payload) + (videoHeader.map(length) ?? 0)
            + (audioHeader.map(length) ?? 0) + (description.map(length) ?? 0)
        guard lastRequiredBytes <= budget else {
            if video { needsVideoKeyframe = true }
            lastRejection = .capacity
            return nil
        }

        var result = Transmission()
        result.wire.reserveCapacity(lastRequiredBytes)
        if let description {
            result.wire.append(RTMPMessage(channel: 5, type: 18, stream: stream, payload: description).encoded())
        }
        if let videoHeader {
            result.append(videoHeader, as: .video, timestamp: time, stream: stream)
            needsVideoKeyframe = false
        }
        if let audioHeader {
            result.append(audioHeader, as: .audio, timestamp: time, stream: stream)
            needsAudioHeader = false
        }
        result.append(packet.payload, as: packet.kind, timestamp: time, stream: stream)
        assert(result.wire.count == lastRequiredBytes)
        origin = base
        if video { lastVideo = packet.timestampMS } else { lastAudio = packet.timestampMS }
        return result
    }
}
