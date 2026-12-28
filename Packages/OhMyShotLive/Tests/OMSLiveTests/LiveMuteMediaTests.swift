import Foundation
import Testing
@testable import OMSLive

/// Decode both outputs of one synthetic mix. All marker times use the media clock,
/// independently of how long the encoders or the loopback receiver take to run.
struct LiveMuteMediaTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMSLIVE_TEST_INTEROP"] == "1"))
    func privateMarkersStayOutOfDecodedMovieAndLoopbackStream() async throws {
        let peer = PublisherInteropTests()
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mov = folder.appending(path: "saved.mov")
        let flv = folder.appending(path: "received.flv")
        let port = try peer.loopbackPort()
        let url = try #require(URL(string: "rtmp://127.0.0.1:\(port)/live"))
        let receiver = try peer.ffmpeg(["-listen", "1", "-timeout", "6", "-i", url.absoluteString, "-c", "copy", flv.path])
        defer { if receiver.isRunning { receiver.terminate() } }
        let client = LivePublisher()
        defer { client.stop() }
        let format = LiveFormat(width: 320, height: 180, framesPerSecond: 10, bitrateKbps: 600)
        let picture = try LiveCompositor().render(LiveScene(name: "Black"), sources: [:], format: format)
        try client.start(server: url, key: UUID().uuidString)
        let deadline = ContinuousClock.now + .seconds(8)
        while [.connecting, .reconnecting].contains(client.stats.state), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(client.stats.state == .publishing)
        let movie = try LiveMovieRecorder(url: mov, format: format, audio: true)
        let stream = try LiveStreamEncoder(format: format, audio: true) { client.send($0) }
        let mixer = LiveMixer()
        let marker = (0..<960).flatMap { frame -> [Float] in
            let value = Float(0.5 * sin(2 * Double.pi * Double(frame) / 48))
            return [value, value]
        }
        var microphone = LiveChannel()
        let origin = 200.0
        for index in 0..<4 {
            let time = Double(index) / 10
            let start = origin + time
            movie.append(video: picture, at: time)
            stream.append(video: picture, at: time)
            microphone.muted = true
            mixer.set(microphone, for: .microphone)
            if index < 2 {
                // First callback entirely predates unmute. Second spans it with a silent suffix.
                microphone.muted = false
                mixer.set(microphone, for: .microphone, at: start + 0.045)
                let suffix = index == 0 ? [] : Array(repeating: Float.zero, count: marker.count)
                mixer.push(LivePCM(samples: marker + suffix, hostTime: start + 0.020), from: .microphone)
            } else if index == 2 {
                mixer.push(LivePCM(samples: marker, hostTime: start + 0.020), from: .computer)
            } else {
                microphone.muted = false
                mixer.set(microphone, for: .microphone, at: start + 0.010)
                mixer.push(LivePCM(samples: marker, hostTime: start + 0.020), from: .microphone)
            }
            let block = mixer.render(hostTime: start, frames: 4_800)
            movie.append(audio: block, at: time)
            stream.append(audio: block, at: time)
        }
        try await movie.finish()
        try await stream.finish()
        await client.finish()
        try await peer.wait(receiver)

        for output in [mov, flv] {
            let mono = output.appendingPathExtension("f32")
            try await peer.wait(peer.ffmpeg(["-xerror", "-i", output.path, "-map", "0:a:0",
                                             "-ar", "48000", "-ac", "1", "-f", "f32le", mono.path]))
            let samples = try Data(contentsOf: mono).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            try #require(samples.count >= 17_280)
            // Allow AAC priming/padding around each window. The other source and
            // the unmuted microphone are positive controls for the two silent intervals.
            #expect(samples[..<8_640].allSatisfy { abs($0) < 0.01 }, "\(output.pathExtension) contained muted audio")
            #expect(samples[9_600..<12_480].contains { abs($0) > 0.1 }, "Computer audio disappeared")
            #expect(samples[14_400..<17_280].contains { abs($0) > 0.1 }, "Unmuted microphone disappeared")
        }
    }
}
