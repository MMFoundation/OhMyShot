import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import OMSLive

/// Capture-independent checks across the renderer, two output clocks, mixer, muxer and publisher.
@Suite(.serialized)
struct LiveEngineTests {
    private let format = LiveFormat(width: 320, height: 180, framesPerSecond: 24, bitrateKbps: 600)
    private let red = UUID()
    private let blue = UUID()

    private func scene(_ id: UUID) -> LiveScene {
        var scene = LiveScene(name: id == red ? "Red" : "Blue")
        scene.layers = [LiveLayer(sourceID: id)]
        return scene
    }

    private func solid(blue: Bool) throws -> LiveFrame {
        var buffer: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        let result = CVPixelBufferCreate(nil, 32, 18, kCVPixelFormatType_32BGRA, attrs, &buffer)
        try #require(result == kCVReturnSuccess)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let pointer = try #require(CVPixelBufferGetBaseAddress(pixels))
        for y in 0..<18 {
            let row = pointer.advanced(by: y * CVPixelBufferGetBytesPerRow(pixels)).assumingMemoryBound(to: UInt32.self)
            row.initialize(repeating: blue ? 0xff00_00ff : 0xffff_0000, count: 32)
        }
        return LiveFrame(pixels)
    }

    private func firstPixel(_ frame: LiveFrame?) throws -> (blue: Int, red: Int) {
        let buffer = try #require(frame?.buffer)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let address = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        return (Int(address[0]), Int(address[2]))
    }

    private func prepare() throws -> LiveEngine {
        let sources = [red: try solid(blue: false), blue: try solid(blue: true)]
        let engine = LiveEngine(frames: { keys in sources.filter { keys.contains($0.key) } })
        var program = LiveProgram()
        program.take(scene(red), duration: 0, at: LiveEngine.now)
        engine.update(preview: scene(blue), program: program, format: format, hasAudio: true)
        return engine
    }

    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition())
    }

    private func audio(_ engine: LiveEngine) -> Task<Void, Never> {
        Task.detached {
            let start = LiveEngine.now
            var index = 0
            while !Task.isCancelled {
                let time = start + Double(index) * 0.02
                if time <= LiveEngine.now {
                    let block = LivePCM(samples: [Float](repeating: index.isMultiple(of: 2) ? 0.2 : -0.2,
                                                         count: 1920), hostTime: time)
                    engine.mixer.push(block, from: .computer)
                    engine.mixer.push(block, from: .microphone)
                    index += 1
                } else {
                    try? await Task.sleep(for: .milliseconds(5))
                }
            }
        }
    }

    private func checkMovie(_ file: URL, minimumSeconds: Double) async throws {
        let asset = AVURLAsset(url: file)
        let tracks = try await asset.load(.tracks)
        let video = try #require(tracks.first { $0.mediaType == .video })
        let audio = try #require(tracks.first { $0.mediaType == .audio })
        let picture = try await video.load(.timeRange)
        let sound = try await audio.load(.timeRange)
        #expect(picture.duration.seconds >= minimumSeconds)
        #expect(abs(sound.start.seconds - picture.start.seconds) < 0.05)
        #expect(abs(sound.end.seconds - picture.end.seconds) < 0.1)
        let generator = AVAssetImageGenerator(asset: asset)
        let (first, _) = try await generator.image(at: .zero)
        #expect(first.width == format.width && first.height == format.height)
    }

    @Test func thePrivatePreviewNeverReachesTheMovieAndClosingRevokesOutput() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = try prepare()
        let feed = audio(engine)
        defer { feed.cancel(); engine.clearPreview() }
        try await until { engine.snapshot.preview != nil && engine.snapshot.program != nil }
        #expect(try firstPixel(engine.snapshot.program).red > 250)
        #expect(try firstPixel(engine.snapshot.preview).blue > 250)
        try await engine.record(to: url, audio: true)
        try await until { engine.snapshot.movieDuration > 0.6 }
        try await engine.stopRecording()
        try await checkMovie(url, minimumSeconds: 0.45)
        // Verify the decoded file, not just the two monitor surfaces.
        let asset = AVURLAsset(url: url)
        let (image, _) = try await AVAssetImageGenerator(asset: asset).image(at: .zero)
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rgba = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        #expect(rgba[0] > 220 && rgba[2] < 25)
        engine.stopForPrivacy()
        let blocked = url.appendingPathExtension("blocked")
        await #expect(throws: LiveEngineError.noProgram) { try await engine.record(to: blocked, audio: false) }
        #expect(!FileManager.default.fileExists(atPath: blocked.path))
    }

    @Test func openingAnOfflineLayoutDoesNotStartAFrameClock() async throws {
        let engine = LiveEngine(frames: { _ in
            Issue.record("No input is connected.")
            return [:]
        })
        var program = LiveProgram()
        program.take(scene(red), duration: 0, at: LiveEngine.now)
        engine.update(preview: scene(blue), program: program, format: format, hasAudio: false, connected: [])
        try await Task.sleep(for: .milliseconds(250))
        #expect(engine.snapshot.renderedFrames == 0)
        #expect(engine.snapshot.program == nil && engine.snapshot.preview == nil)
        engine.clearPreview()
    }

    @Test func cancellingDuringTheHandshakeDoesNotReportAVideoEncoderFailure() async throws {
        let engine = try prepare()
        defer { engine.stopForPrivacy(); engine.clearPreview() }
        let port = try PublisherInteropTests().loopbackPort()
        let destination = try #require(LiveDestination("rtmp://127.0.0.1:\(port)/live"))
        try await engine.publish(to: destination, key: UUID().uuidString, audio: true)
        try await engine.stopStreaming()
        #expect(engine.snapshot.connection == .idle)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMSLIVE_TEST_INTEROP"] == "1"))
    func publishAndRecordIndependentlyThroughARealReceiver() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LiveEngine-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "local.mov")
        let received = folder.appending(path: "network.flv")
        let peer = PublisherInteropTests()
        let port = try peer.loopbackPort()
        let destination = try #require(LiveDestination("rtmp://127.0.0.1:\(port)/live"))
        let receiver = try peer.ffmpeg(["-listen", "1", "-timeout", "6", "-i", destination.server.absoluteString,
                                          "-c", "copy", received.path])
        defer { if receiver.isRunning { receiver.terminate() } }
        let engine = try prepare()
        let feed = audio(engine)
        defer { feed.cancel(); engine.stopForPrivacy(); engine.clearPreview() }
        try await engine.record(to: file, audio: true)
        try await until { engine.snapshot.movieDuration > 0.35 }
        try await engine.publish(to: destination, key: UUID().uuidString, audio: true)
        try await until { engine.snapshot.connection == .publishing && engine.snapshot.streamDuration > 1.2 }
        #expect(engine.snapshot.kbps > 0)
        #expect(engine.snapshot.networkDrops == 0)
        try await engine.stopRecording()
        try await checkMovie(file, minimumSeconds: 1.4)
        let time = engine.snapshot.streamDuration
        // A second writer cannot overwrite that file. The stream has to keep going.
        await #expect(throws: LiveEncodingError.invalidDestination) { try await engine.record(to: file, audio: false) }
        try await until { engine.snapshot.streamDuration >= time + 0.4 }
        #expect(engine.snapshot.connection == .publishing)
        try await engine.stopStreaming()
        try await peer.wait(receiver)
        try await peer.wait(peer.ffmpeg(["-xerror", "-i", received.path, "-f", "null", "-"]))
        let packets = try peer.packets(in: received)
        let sound = packets.filter { $0.kind == .audio && !$0.isConfiguration }
        let video = packets.filter { $0.kind == .video && !$0.isConfiguration }
        #expect(video.count > 15 && video.first?.isKeyframe == true)
        #expect(sound.count > 30)
        #expect(sound.map(\.timestampMS) == sound.map(\.timestampMS).sorted())
        let videoEnd = try #require(video.last?.timestampMS)
        let soundEnd = try #require(sound.last?.timestampMS)
        #expect(abs(Int(videoEnd) - Int(soundEnd)) < 120)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMSLIVE_TEST_INTEROP"] == "1"))
    func lossOfTheNetworkLeavesTheMovieRecordingAndPlayable() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LiveLoss-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "local.mov")
        let peer = PublisherInteropTests()
        let port = try peer.loopbackPort()
        let destination = try #require(LiveDestination("rtmp://127.0.0.1:\(port)/live"))
        let receiver = try peer.ffmpeg(["-listen", "1", "-timeout", "6", "-i", destination.server.absoluteString,
                                          "-c", "copy", "-f", "null", "-"])
        defer { if receiver.isRunning { receiver.terminate() } }
        let engine = try prepare()
        let feed = audio(engine)
        defer { feed.cancel(); engine.stopForPrivacy(); engine.clearPreview() }
        try await Task.sleep(for: .milliseconds(300))
        try await engine.publish(to: destination, key: UUID().uuidString, audio: true)
        try await until { engine.snapshot.connection == .publishing && engine.snapshot.streamDuration > 0.35 }
        try await engine.record(to: file, audio: true)
        try await until { engine.snapshot.movieDuration > 0.45 }
        receiver.terminate()
        try await until { !receiver.isRunning && engine.snapshot.connection == .reconnecting }
        let disconnected = engine.snapshot.movieDuration
        try await engine.stopStreaming()
        try await until { engine.snapshot.movieDuration > disconnected + 0.45 }
        #expect(!engine.snapshot.movieFailed && engine.snapshot.connection == .idle)
        try await engine.stopRecording()
        try await checkMovie(file, minimumSeconds: disconnected + 0.25)
        try await peer.wait(peer.ffmpeg(["-xerror", "-i", file.path, "-f", "null", "-"]))
    }
}
