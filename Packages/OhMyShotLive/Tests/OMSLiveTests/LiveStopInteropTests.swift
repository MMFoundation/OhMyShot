import Foundation
import Testing
@testable import OMSLive

/// A blocked input keeps the render worker occupied across Stop. FFmpeg decodes both outputs
/// so an old timestamp on a newly captured picture cannot disguise a late admission.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["OMSLIVE_TEST_INTEROP"] == "1"))
struct LiveStopInteropTests {
    enum Stop: CaseIterable, Sendable { case movie, stream, privacy }

    @Test(arguments: Stop.allCases)
    func stopDuringLongLookupPreservesOnlyEligibleMedia(_ mode: Stop) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LiveStop-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "movie.mov")
        let received = folder.appending(path: "stream.flv")
        let peer = PublisherInteropTests()
        let port = try peer.loopbackPort()
        let address = try #require(LiveDestination("rtmp://127.0.0.1:\(port)/live"))
        let listener = try peer.ffmpeg(["-listen", "1", "-timeout", "7", "-i", address.server.absoluteString,
                                        "-c", "copy", received.path])
        defer { if listener.isRunning { listener.terminate() } }
        let source = try LiveBoundarySource()
        let engine = source.makeEngine()
        let attempt = LiveStreamAttempt(requiredSourceIDs: [source.programID])
        defer { source.release(); engine.stopForPrivacy(); engine.clearPreview() }
        try await Task.sleep(for: .milliseconds(250))
        try await engine.record(to: file, audio: true)
        try await engine.publish(to: address, key: UUID().uuidString, audio: true, attempt: attempt)
        try await LiveBoundarySource.until {
            let state = engine.snapshot
            return state.streamAccepted && state.hasSentVideo && state.streamDuration > 0.75
        }

        source.pauseNextLookup(includePreview: true)
        try await LiveBoundarySource.until { source.isWaiting }
        switch mode {
        case .movie: engine.requestStopRecording()
        case .stream: engine.requestStopStreaming(attempt: attempt)
        case .privacy: engine.stopForPrivacy()
        }
        // Deliberately defer asynchronous teardown. The request on the caller's stack must suffice.
        try await Task.sleep(for: .milliseconds(60))
        let start = LiveEngine.now
        let marker = (0..<1_920).flatMap { index -> [Float] in
            let value = Float(0.5 * sin(2 * Double.pi * Double(index) / 48))
            return [value, value]
        }
        try await Task.sleep(for: .milliseconds(45))
        engine.mixer.push(LivePCM(samples: marker, hostTime: start), from: .microphone)
        source.changed.withLock { $0 = true }
        try await Task.sleep(for: .milliseconds(600))
        try #require(source.isWaiting)
        let stalled = engine.snapshot
        #expect(stalled.program == nil && stalled.preview == nil)
        if mode != .privacy { #expect(stalled.programBusy && stalled.previewBusy) }
        if mode == .movie { #expect(stalled.missedFrames >= 5) }
        source.release()
        if mode != .movie { try await engine.stopStreaming(attempt: attempt) }
        if mode != .stream { try await engine.stopRecording() }
        if mode != .privacy { try await Task.sleep(for: .milliseconds(450)) }
        if mode == .stream { try await engine.stopRecording() }
        if mode == .movie { try await engine.stopStreaming(attempt: attempt) }
        if mode != .privacy {
            let final = engine.snapshot
            #expect(final.streamAttemptID == attempt.id && final.connection == .idle)
            #expect(final.streamAccepted && final.hasEverSentVideo && !final.hasSentVideo)
        }
        try await peer.wait(listener)

        let movie = try await decode(file, peer: peer)
        let network = try await decode(received, peer: peer)
        #expect(movie.blue == (mode == .stream))
        #expect(movie.audible == (mode == .stream))
        #expect(network.blue == (mode == .movie))
        #expect(network.audible == (mode == .movie))
        // A live renderer blocked for >700 ms must not starve the surviving AAC worker.
        if mode == .movie {
            let audio = try peer.packets(in: received).filter { $0.kind == .audio && !$0.isConfiguration }
            try #require(audio.count > 60)
            let gaps = zip(audio, audio.dropFirst()).map { Int($1.timestampMS) - Int($0.timestampMS) }
            #expect(gaps.allSatisfy { (1...23).contains($0) })
        }
    }

    private func decode(_ url: URL, peer: PublisherInteropTests) async throws -> (blue: Bool, audible: Bool) {
        let video = url.appendingPathExtension("rgb")
        let audio = url.appendingPathExtension("pcm")
        try await peer.wait(peer.ffmpeg([
            "-xerror", "-i", url.path, "-map", "0:v:0", "-vf", "scale=1:1",
            "-fps_mode", "passthrough", "-pix_fmt", "rgb24", "-f", "rawvideo", video.path,
            "-map", "0:a:0", "-ac", "1", "-ar", "48000", "-f", "f32le", audio.path,
        ]))
        let pixels = try Data(contentsOf: video)
        let pcm = try Data(contentsOf: audio)
        try #require(pixels.count >= 30 && pixels.count.isMultiple(of: 3) && pcm.count > 16_000)
        let frames = stride(from: 0, to: pixels.count, by: 3)
        try #require(frames.contains { pixels[$0] > 195 && pixels[$0 + 2] < 40 })
        let blue = frames.contains { pixels[$0] < 40 && pixels[$0 + 2] > 195 }
        let audible = pcm.withUnsafeBytes { bytes in bytes.bindMemory(to: Float.self).contains { abs($0) > 0.05 } }
        return (blue, audible)
    }
}
