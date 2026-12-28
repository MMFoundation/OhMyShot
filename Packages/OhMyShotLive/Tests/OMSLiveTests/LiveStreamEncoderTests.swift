import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import Testing
@testable import OMSLive

@Suite(.serialized)
struct LiveStreamEncoderTests {
    @Test func avcTagBudgetAccountsForTheFLVHeaderBeforeCopying() throws {
        #expect(try LiveStreamEncoder.avcPacketSize(sampleBytes: 0xff_ffff - 5) == 0xff_ffff)
        for count in [0xff_ffff - 4, Int.max] {
            #expect(throws: LiveEncodingError.oversizedFrame) {
                try LiveStreamEncoder.avcPacketSize(sampleBytes: count)
            }
        }
        #expect(throws: LiveEncodingError.videoEncoder) {
            try LiveStreamEncoder.avcPacketSize(sampleBytes: 0)
        }
    }

    @Test func forceRequestsCoalesceAndRetryUntilAnActualSyncSample() {
        var schedule = LiveKeyframeSchedule()
        func time(_ milliseconds: Int64) -> CMTime { CMTime(value: milliseconds, timescale: 1000) }
        func force(_ milliseconds: Int64, request: Bool = false) -> Bool {
            schedule.shouldForce(at: time(milliseconds), requested: request)
        }

        #expect(force(0))
        #expect(!schedule.hasKeyframe)
        schedule.receivedSync(at: .zero)
        #expect(force(33, request: true))
        // A dropped or declined sync picture does not consume the request.
        #expect(!force(67, request: true))
        #expect(!force(232))
        #expect(force(233))
        schedule.receivedSync(at: time(233))
        #expect(!force(267, request: true))
        #expect(force(433))
        schedule.receivedSync(at: time(433))
        #expect(!force(2432))
        #expect(force(2433))
        schedule.receivedSync(at: time(2433))
        #expect(force(2466, request: true))
        schedule.receivedSync(at: time(2466))
        #expect(force(6100)) // Missed the normal two-second deadline while rendering.
    }

    @Test func recoveryProducesAnIDRBeforeTheNextPeriodicKeyframe() async throws {
        let format = LiveFormat(width: 320, height: 180, bitrateKbps: 1000)
        let image = try LiveCompositor().render(LiveScene(name: "Black"), sources: [:], format: format)
        let packets = EncoderPackets()
        let encoder = try LiveStreamEncoder(format: format, audio: false, emit: packets.receive)
        try await packets.append(image, at: 0, to: encoder)
        try await packets.append(image, at: 0.1, to: encoder)
        for _ in 0..<100 { encoder.requestKeyframe() }
        try await packets.append(image, at: 0.2, to: encoder)
        try await packets.append(image, at: 0.3, to: encoder)
        try await packets.append(image, at: 2.2, to: encoder)
        try await encoder.finish()
        let pictures = packets.snapshot.filter { !$0.isConfiguration }
        #expect(pictures.filter(\.isKeyframe).map(\.timestampMS) == [0, 200, 2200])
        for picture in pictures {
            var offset = 5
            var idr = false
            while offset < picture.payload.count {
                try #require(picture.payload.count - offset >= 4)
                let length = Int(picture.payload.rtmpField(offset, 4))
                offset += 4
                try #require(length > 0 && length <= picture.payload.count - offset)
                if picture.payload[offset] & 0x1f == 5 { idr = true }
                offset += length
            }
            #expect(idr == picture.isKeyframe)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMSLIVE_TEST_INTEROP"] == "1"))
    func h264SignalsTheCanvasTransferAndDecodesAccurateSDRColors() async throws {
        // FFprobe inspects the AVC bitstream. The FLV wrapper has no color metadata.
        let patches: [UInt32] = [0xff0000, 0x00ff00, 0x0000ff, 0x000000, 0x181818,
                                 0x808080, 0xf0f0f0, 0xffffff, 0x405080, 0x888833]
        for mode in [LiveEncoderMode.automatic, .software] {
            let format = LiveFormat(width: 640, height: 360, encoder: mode)
            let canvas = try frame(format) { x in patches[x / 64] }
            let packets = EncoderPackets()
            let encoder = try LiveStreamEncoder(format: format, audio: false, emit: packets.receive)
            encoder.append(video: canvas, at: 0)
            try await encoder.finish()
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = try packets.writeFLV(in: folder)
            let peer = PublisherInteropTests()
            let probe = Process()
            let result = Pipe()
            probe.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            probe.arguments = ["ffprobe", "-v", "error", "-show_entries",
                               "stream=color_range,color_space,color_transfer,color_primaries", "-of", "default", file.path]
            probe.standardOutput = result
            try probe.run()
            try await peer.wait(probe)
            let tags = String(decoding: result.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            for field in ["color_range=tv", "color_space=bt709", "color_transfer=iec61966-2-1", "color_primaries=bt709"] {
                #expect(tags.split(separator: "\n").contains(Substring(field)), "\(mode) missing \(field)")
            }
            let decoded = folder.appending(path: "decoded.rgb")
            try await peer.wait(peer.ffmpeg(["-xerror", "-i", file.path, "-frames:v", "1", "-f", "rawvideo",
                                             "-pix_fmt", "rgb24", decoded.path]))
            let rgb = try Data(contentsOf: decoded)
            try #require(rgb.count == format.width * format.height * 3)
            for (column, patch) in patches.enumerated() {
                let index = (format.height / 2 * format.width + column * 64 + 32) * 3
                for channel in 0..<3 {
                    let expected = Int(patch >> ((2 - channel) * 8) & 255)
                    let actual = Int(rgb[index + channel])
                    #expect(abs(actual - expected) <= 5, "\(mode) patch \(column), channel \(channel)")
                }
            }
        }
    }

    /// Mirror a 4K first IDR larger than the receiver's probe window with a
    /// deliberately small probe and a much cheaper synthetic picture.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMSLIVE_TEST_INTEROP"] == "1"))
    func firstPictureDoesNotHideALateAudioTrack() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let format = LiveFormat(width: 640, height: 360, bitrateKbps: 6000)
        var seed: UInt32 = 1234
        let image = try frame(format) { _ in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return seed >> 8
        }
        let packets = EncoderPackets()
        let encoder = try LiveStreamEncoder(format: format, audio: true, emit: packets.receive)
        try await packets.append(image, at: 0, to: encoder)
        // Audio is naturally delayed by the mixer. Its configuration must precede the picture.
        let sound = LivePCM(samples: [Float](repeating: 0.125, count: LivePCM.rate), hostTime: 0)
        encoder.append(audio: sound, at: 0)
        try await packets.append(image, at: 0.5, to: encoder)
        try await encoder.finish()
        let picture = try #require(packets.snapshot.first { !$0.isConfiguration })
        try #require(picture.kind == .video && picture.payload.count > 8192)

        let peer = PublisherInteropTests()
        let port = try peer.loopbackPort()
        let url = try #require(URL(string: "rtmp://127.0.0.1:\(port)/live"))
        let file = folder.appending(path: "tracks.flv")
        let receiver = try peer.ffmpeg(["-listen", "1", "-timeout", "6", "-probesize", "8192",
                                        "-i", url.absoluteString, "-c", "copy", file.path])
        defer { if receiver.isRunning { receiver.terminate() } }
        try await Task.sleep(for: .milliseconds(300))
        let publisher = LivePublisher()
        defer { publisher.stop() }
        try publisher.start(server: url, key: UUID().uuidString, format: format, audio: true)
        let deadline = ContinuousClock.now + .seconds(6)
        while publisher.stats.state != .publishing && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(publisher.stats.state == .publishing)
        for packet in packets.snapshot { publisher.send(packet) }
        await publisher.finish()
        try await peer.wait(receiver)
        let output = try peer.packets(in: file)
        #expect(output.filter { $0.kind == .audio && !$0.isConfiguration }.count > 20)
        #expect(output.filter { $0.kind == .video && !$0.isConfiguration }.count == 2)
        try await peer.wait(peer.ffmpeg(["-xerror", "-i", file.path, "-map", "0:v", "-map", "0:a", "-f", "null", "-"]))
    }

    /// Opt in on a Mac with both H.264 modes and FFmpeg. Deliberately use full-frame
    /// noise. A flat scene can leave the rate controller unprepared for a difficult IDR.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMSLIVE_TEST_ENCODER_STRESS"] == "1"))
    func fourKFirstPictureAndCutFitAnEmptyPublisherAndDecode() async throws {
        for mode in [LiveEncoderMode.hardware, .software] {
            let format = LiveFormat(width: 3840, height: 2160, bitrateKbps: 50_000, encoder: mode)
            let flat = try frame(format) { _ in 0x00ff00 }
            var seed: UInt32 = 1234
            let noise = try frame(format) { _ in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return seed >> 8
            }
            for cut in [false, true] {
                let packets = EncoderPackets()
                let encoder = try LiveStreamEncoder(format: format, audio: false, emit: packets.receive)
                if cut {
                    for index in 0..<60 {
                        try await packets.append(flat, at: Double(index) / 30, to: encoder)
                    }
                    encoder.requestKeyframe()
                }
                try await packets.append(noise, at: cut ? 2 : 0, to: encoder)
                try await encoder.finish()
                var media = RTMPMedia(format: format)
                for packet in packets.snapshot {
                    let budget = LivePublishBuffer().budget(for: packet, outbound: RTMPOutbound())
                    let batch = media.prepare(packet, stream: 1, budget: budget)
                    if !packet.isConfiguration { #expect(batch != nil && media.lastRequiredBytes <= budget) }
                }
                let last = try #require(packets.snapshot.last)
                #expect(last.isKeyframe)
                let folder = try temporaryFolder()
                defer { try? FileManager.default.removeItem(at: folder) }
                let file = try packets.writeFLV(in: folder)
                let peer = PublisherInteropTests()
                // One byte per decoded frame. Detect an omitted final IDR even if
                // the decoder can play the entire preceding flat scene.
                let samples = folder.appending(path: "frames.gray")
                try await peer.wait(peer.ffmpeg(["-xerror", "-threads", "2", "-i", file.path, "-vf", "scale=1:1",
                                                 "-fps_mode", "passthrough", "-pix_fmt", "gray", "-f", "rawvideo",
                                                 samples.path]))
                let pictureCount = try Data(contentsOf: samples).count
                #expect(pictureCount == (cut ? 61 : 1))
            }
        }
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func frame(_ format: LiveFormat, color: (Int) -> UInt32) throws -> LiveFrame {
        var image: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        let status = CVPixelBufferCreate(nil, format.width, format.height, kCVPixelFormatType_32BGRA, attributes, &image)
        let buffer = try #require(status == kCVReturnSuccess ? image : nil)
        do {
            try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt32.self)
            let stride = CVPixelBufferGetBytesPerRow(buffer) / 4
            for y in 0..<format.height {
                for x in 0..<format.width { base[y * stride + x] = 0xff00_0000 | color(x) }
            }
        }
        let source = UUID()
        var scene = LiveScene(name: "Generated")
        scene.layers = [LiveLayer(sourceID: source)]
        return try LiveCompositor().render(scene, sources: [source: LiveFrame(buffer)], format: format)
    }
}

private final class EncoderPackets: Sendable {
    private let packets = Mutex<[LivePacket]>([])
    func receive(_ packet: LivePacket) { packets.withLock { $0.append(packet) } }
    var snapshot: [LivePacket] { packets.withLock { $0 } }

    /// Keep exactly one submission in flight so the fixture measures the codec
    /// independently of the admission queue and the scheduler's wall-clock jitter.
    func append(_ image: LiveFrame, at seconds: Double, to encoder: LiveStreamEncoder) async throws {
        let timestamp = UInt32((seconds * 1000).rounded())
        encoder.append(video: image, at: seconds)
        let limit = ContinuousClock.now + .seconds(5)
        func ready() -> Bool { packets.withLock { $0.last?.timestampMS == timestamp && $0.last?.isConfiguration == false } }
        while !ready() && !encoder.failed && encoder.droppedFrames == 0 && ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(ready())
    }

    func writeFLV(in folder: URL) throws -> URL {
        var file = Data([0x46, 0x4c, 0x56, 1, 1, 0, 0, 0, 9, 0, 0, 0, 0])
        for packet in snapshot {
            file.append(packet.kind.rawValue)
            file.appendRTMP24(UInt32(packet.payload.count))
            file.appendRTMP24(packet.timestampMS)
            file.append(UInt8(truncatingIfNeeded: packet.timestampMS >> 24))
            file.appendRTMP24(0)
            file.append(packet.payload)
            file.appendRTMP(UInt32(packet.payload.count + 11))
        }
        let url = folder.appending(path: "stream.flv")
        try file.write(to: url)
        return url
    }
}
