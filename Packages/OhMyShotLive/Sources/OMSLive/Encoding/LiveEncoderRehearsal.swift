import CoreGraphics
import CoreVideo
import Foundation
import Synchronization

/// Offline guidance only. Custom endpoints and custom settings are never rewritten.
public enum LiveRateAdvice: Equatable, Sendable {
    case youtubeMinimum(Int)
    case twitchTarget(Int)
    case twitchResolution

    /// H.264 ingest guidance, December 2026. See Docs/recording-roadmap.md for the service tables.
    public static func check(format: LiveFormat, destination: LiveDestination?) -> Self? {
        guard format.isValid, let destination else { return nil }
        let fast = format.framesPerSecond > 30
        if destination == .youtube {
            let minimum: Int
            switch format.height {
            case 2160: minimum = fast ? 14_000 : 11_000
            case 1440: minimum = fast ? 8_000 : 7_000
            case 1080: minimum = fast ? 6_000 : 5_000
            case 720: minimum = 3_000
            case 360, 480: minimum = 400
            default: return nil
            }
            return format.bitrateKbps < minimum ? .youtubeMinimum(minimum) : nil
        }
        guard destination == .twitch else { return nil }
        if format.height > 1080 || format.width > 1920 { return .twitchResolution }
        let target: Int
        switch format.height {
        case 1080: target = fast ? 6000 : 4500
        case 720: target = fast ? 4500 : 3000
        default: return nil
        }
        return format.bitrateKbps == target ? nil : .twitchTarget(target)
    }
}

/// This path has no destination, capture hub, file writer or publisher. A separate
/// encoder processes moving generated pixels and silent stereo PCM for two seconds.
public enum LiveEncoderRehearsal {
    public struct Result: Sendable {
        public let frames: Int
        public let expected: Int
        public let audioPackets: Int
        public let syncFrames: Int
        public var successful: Bool { frames == expected && audioPackets > 0 && syncFrames > 0 }
    }

    private struct Count {
        var video = 0
        var audio = 0
        var sync = 0
        mutating func observe(_ packet: LivePacket) {
            guard !packet.isConfiguration else { return }
            if packet.kind == .video {
                video += 1
                if packet.isKeyframe { sync += 1 }
            } else { audio += 1 }
        }
    }

    @concurrent public static func run(format: LiveFormat) async throws -> Result {
        try Task.checkCancellation()
        guard format.isValid else { throw LiveEncodingError.invalidFormat }
        let renderer = LiveCompositor()
        let card = try pattern()
        let id = UUID()
        var scene = LiveScene(name: "Test")
        scene.layers = [LiveLayer(sourceID: id)]
        let sources = [id: card]
        let count = Mutex(Count())
        let encoder = try LiveStreamEncoder(format: format, audio: true) { packet in
            count.withLock { $0.observe(packet) }
        }
        let rate = format.framesPerSecond
        let total = rate * 2
        do {
            // Warm up Core Image before measuring the two-second sample.
            _ = try renderer.render(scene, sources: sources, format: format)
            let start = ContinuousClock.now
            for frame in 0..<total {
                let time = Double(frame) / Double(rate)
                try await Task.sleep(until: start + .seconds(time), clock: .continuous)
                try Task.checkCancellation()
                if ContinuousClock.now < start + .seconds(time + 1.0 / Double(rate)) {
                    let position = abs(Double(frame - rate)) / Double(rate)
                    scene.layers[0].frame = CGRect(x: 0.16 * position, y: 0.08, width: 0.84, height: 0.84)
                    let image = try renderer.render(scene, sources: sources, format: format)
                    encoder.append(video: image, at: time)
                }
                let first = frame * LivePCM.rate / rate
                let length = (frame + 1) * LivePCM.rate / rate - first
                let silence = LivePCM(samples: .init(repeating: 0, count: 2 * length), hostTime: time)
                encoder.append(audio: silence, at: Double(first) / Double(LivePCM.rate))
                if encoder.failed { throw LiveEncodingError.videoEncoder }
            }
        } catch {
            try? await encoder.finish()
            throw error
        }
        try await encoder.finish()
        try Task.checkCancellation()
        return count.withLock { Result(frames: $0.video, expected: total, audioPackets: $0.audio, syncFrames: $0.sync) }
    }

    private static func pattern() throws -> LiveFrame {
        var pixels: CVPixelBuffer?
        let properties = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA, properties, &pixels) == kCVReturnSuccess,
              let pixels, CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess else {
            throw LiveEncodingError.invalidFrame
        }
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { throw LiveEncodingError.invalidFrame }
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        for y in 0..<360 {
            let line = base.advanced(by: stride * y).assumingMemoryBound(to: UInt32.self)
            for x in 0..<640 {
                line[x] = (x / 24 + y / 24).isMultiple(of: 2) ? 0xff2a_679c : 0xffd0_ede4
            }
        }
        return LiveFrame(pixels)
    }
}
