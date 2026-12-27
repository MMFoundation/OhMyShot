import Foundation

/// Cache decoder configuration, never media, while offline. Every new RTMP
/// stream begins with fresh headers and a decodable video frame at time zero.
struct RTMPMedia {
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

    private var videoConfig: Data?
    private var audioConfig: Data?
    private var needsAudioHeader = true
    private var needsKeyframe = true
    private var origin: UInt32?
    private var lastVideo: UInt32?
    private var lastAudio: UInt32?

    mutating func reconnect() {
        origin = nil
        lastAudio = nil
        lastVideo = nil
        needsAudioHeader = true
        needsKeyframe = true
    }

    mutating func prepare(_ packet: LivePacket, stream: UInt32?, budget: Int) -> Transmission? {
        let video = packet.kind == .video
        if packet.isConfiguration {
            let valid = (1...65536).contains(packet.payload.count)
            if video {
                if videoConfig != packet.payload { needsKeyframe = true }
                videoConfig = valid ? packet.payload : nil
            } else {
                if audioConfig != packet.payload { needsAudioHeader = true }
                audioConfig = valid ? packet.payload : nil
            }
            return nil
        }
        guard let stream, let videoConfig, video || audioConfig != nil else { return nil }
        guard !needsKeyframe || (video && packet.isKeyframe) else { return nil }

        let base = origin ?? packet.timestampMS
        let time = packet.timestampMS &- base
        // Ignore delayed audio predating the first video frame and backwards
        // jumps on the same channel. Unsigned deltas allow RTMP clock rollover.
        let last = (video ? lastVideo : lastAudio) ?? base
        guard packet.timestampMS &- last <= Int32.max else { return nil }

        // Video can lead the AAC encoder. After a video-only drop, resending
        // the audio header at the next keyframe would put it ahead of delayed
        // audio. Only the first frame of a new connection primes both codecs.
        let withAudioConfig = needsAudioHeader && (origin == nil || !video)
        let headerBytes = (needsKeyframe ? videoConfig.count : 0) + (withAudioConfig ? audioConfig?.count ?? 0 : 0)
        guard !packet.payload.isEmpty, packet.payload.count <= min(0xff_ffff, budget - headerBytes) else {
            // Losing a reference frame invalidates dependent pictures. Keep the
            // connection's clock when waiting for the next self-contained frame.
            if video { needsKeyframe = true }
            return nil
        }
        var result = Transmission()
        if needsKeyframe {
            result.append(videoConfig, as: .video, timestamp: time, stream: stream)
            needsKeyframe = false
        }
        if withAudioConfig, let audioConfig {
            result.append(audioConfig, as: .audio, timestamp: time, stream: stream)
            needsAudioHeader = false
        }
        result.append(packet.payload, as: packet.kind, timestamp: time, stream: stream)
        origin = base
        if video { lastVideo = packet.timestampMS } else { lastAudio = packet.timestampMS }
        return result
    }
}
