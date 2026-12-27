import Darwin
import Foundation
import Testing
@testable import OMSLive

/// Run with OMSLIVE_TEST_INTEROP=1 swift test --package-path Packages/OhMyShotLive --filter PublisherInteropTests
/// Uses local ffmpeg with libx264 and OpenSSL 3. No production server, stream key, screen or microphone.
struct PublisherInteropTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMSLIVE_TEST_INTEROP"] == "1"))
    func publishesDecodableVideoAndAudioToLoopback() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "OMSLive-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "source.flv")
        let copy = folder.appending(path: "received.flv")
        try await wait(ffmpeg([
            "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=10",
            "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo",
            "-t", "1.5", "-c:v", "libx264", "-preset", "ultrafast", "-bf", "0", "-threads", "1",
            "-g", "10", "-c:a", "aac", source.path
        ]))
        let input = try packets(in: source)
        let port = try loopbackPort()
        let url = URL(string: "rtmp://127.0.0.1:\(port)/live/")!
        let receiver = try ffmpeg(["-listen", "1", "-timeout", "5", "-i", url.absoluteString, "-c", "copy", copy.path])
        defer { if receiver.isRunning { receiver.terminate() } }
        let publisher = LivePublisher(policy: .init(idleTimeout: 1.5))
        defer { publisher.stop() }
        try await Task.sleep(for: .milliseconds(250))
        try publisher.start(server: url, key: UUID().uuidString)
        let deadline = ContinuousClock.now + .seconds(8)
        while [.connecting, .reconnecting].contains(publisher.stats.state) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(publisher.stats.state == .publishing)
        // Keep the link through a complete idle interval. FFmpeg must be able to answer the ping.
        try await Task.sleep(for: .milliseconds(2250))
        #expect(publisher.stats.state == .publishing)
        for packet in input { publisher.send(packet) }
        await publisher.finish()
        #expect(publisher.stats.bytesSent > 0)
        #expect(publisher.stats.droppedFrames == 0)
        try await wait(receiver)
        let output = try packets(in: copy)
        let video = output.filter { $0.kind == .video && !$0.isConfiguration }
        #expect(video.count == 15)
        #expect(video.first?.isKeyframe == true)
        #expect(output.filter { $0.kind == .audio && !$0.isConfiguration }.count > 50)
        try await wait(ffmpeg(["-xerror", "-i", copy.path, "-f", "null", "-"]))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMSLIVE_TEST_INTEROP"] == "1"))
    func refusesAnUntrustedTLSCertificateWithoutRetryOrDowngrade() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "OMSLiveTLS-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let certificate = folder.appending(path: "test.crt").path
        let key = folder.appending(path: "test.pem").path
        try await wait(run("openssl", [
            "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
            "-days", "1", "-subj", "/CN=localhost", "-addext", "subjectAltName=IP:127.0.0.1,DNS:localhost",
            "-keyout", key, "-out", certificate
        ]))
        let port = try loopbackPort()
        let peer = try run("openssl", [
            "s_server", "-quiet", "-accept", "127.0.0.1:\(port)", "-cert", certificate, "-key", key
        ])
        defer { if peer.isRunning { peer.terminate() } }
        try await Task.sleep(for: .milliseconds(300))
        try #require(peer.isRunning)
        let publisher = LivePublisher(policy: .init(setupTimeout: 2, retries: [0.1]))
        defer { publisher.stop() }
        try publisher.start(server: URL(string: "rtmps://127.0.0.1:\(port)/app")!, key: UUID().uuidString)
        let deadline = ContinuousClock.now + .seconds(5)
        while publisher.stats.state == .connecting && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(publisher.stats.state == .failed)
        #expect(publisher.stats.reconnects == 0 && publisher.stats.bytesSent == 0)
    }

    /// Ask the kernel for a free loopback port before handing it to the external listener.
    func loopbackPort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        var size = socklen_t(address.sin_len)
        let assigned = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, size) == 0 && getsockname(descriptor, $0, &size) == 0
            }
        }
        try #require(assigned)
        return UInt16(bigEndian: address.sin_port)
    }

    func ffmpeg(_ arguments: [String]) throws -> Process {
        try run("ffmpeg", ["-nostdin", "-v", "error"] + arguments)
    }

    private func run(_ executable: String, _ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [executable] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    func wait(_ process: Process) async throws {
        defer { if process.isRunning { process.terminate() } }
        let deadline = ContinuousClock.now + .seconds(12)
        while process.isRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!process.isRunning)
        try #require(process.terminationStatus == 0)
    }

    func packets(in url: URL) throws -> [LivePacket] {
        let data = try Data(contentsOf: url)
        try #require(data.count >= 13)
        var cursor = Int(data.rtmpField(5, 4)) + 4
        var packets: [LivePacket] = []
        while cursor + 15 <= data.count {
            let length = Int(data.rtmpField(cursor + 1, 3))
            let time = data.rtmpField(cursor + 4, 3) | (data.rtmpField(cursor + 7, 1) << 24)
            let start = cursor + 11
            try #require(start + length + 4 <= data.count)
            if let kind = LivePacket.Kind(rawValue: data[cursor]), length > 1, data[start + 1] < 2 {
                packets.append(LivePacket(kind: kind, timestampMS: time, payload: data[start..<(start + length)],
                                          isConfiguration: data[start + 1] == 0,
                                          isKeyframe: kind == .video && data[start] >> 4 == 1))
            }
            cursor = start + length + 4
        }
        return packets
    }
}
