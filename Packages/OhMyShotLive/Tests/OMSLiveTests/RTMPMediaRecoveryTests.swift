import Foundation
import Testing
@testable import OMSLive

struct RTMPMediaRecoveryTests {
    private let videoConfig = LivePacket(kind: .video, timestampMS: 0, payload: Data([0x17, 0]), isConfiguration: true)
    private let audioConfig = LivePacket(kind: .audio, timestampMS: 0, payload: Data([0xaf, 0]), isConfiguration: true)

    private func video(_ time: UInt32, sync: Bool = false) -> LivePacket {
        LivePacket(kind: .video, timestampMS: time, payload: Data([sync ? 0x17 : 0x27, 1]), isKeyframe: sync)
    }

    private func audio(_ time: UInt32) -> LivePacket {
        LivePacket(kind: .audio, timestampMS: time, payload: Data([0xaf, 1]))
    }

    private func messages(_ transmission: RTMPMedia.Transmission?) throws -> [RTMPMessage] {
        var reader = RTMPChunkReader()
        try reader.setChunkSize(4096)
        let batch = try #require(transmission)
        try reader.append(batch.wire)
        var result = [RTMPMessage]()
        while let next = try reader.next() { result.append(next) }
        return result
    }

    @Test func aSingleDroppedReferenceMustNotMuteAACOrUnblockDependentVideo() throws {
        var media = RTMPMedia()
        _ = media.prepare(videoConfig, stream: 3, budget: 0)
        _ = media.prepare(audioConfig, stream: 3, budget: 0)
        #expect(media.prepare(audio(190), stream: 3, budget: 64) == nil)
        #expect(media.lastRejection == .waitingForKeyframe)
        let first = try messages(media.prepare(video(200, sync: true), stream: 3, budget: 42))
        #expect(first.map(\.type) == [9, 8, 9])
        #expect(first.map(\.timestamp) == [0, 0, 0])
        #expect(media.isPrimed && !media.needsVideoKeyframe)
        #expect(media.prepare(video(240), stream: 3, budget: 13) == nil)
        #expect(media.lastRejection == .capacity && media.lastRequiredBytes == 14)
        for offset in 0..<92 {
            let stamp = UInt32(200 + offset * 1024 / 48)
            let sound = try messages(media.prepare(audio(stamp), stream: 3, budget: 14))
            #expect(sound.count == 1 && sound[0].type == 8 && sound[0].timestamp == stamp - 200)
        }
        #expect(media.needsVideoKeyframe)
        #expect(media.prepare(video(2160), stream: 3, budget: 4096) == nil)
        #expect(media.lastRejection == .waitingForKeyframe)
        let resumed = try messages(media.prepare(video(2200, sync: true), stream: 3, budget: 28))
        #expect(resumed.map(\.type) == [9, 9] && resumed.map(\.timestamp) == [2000, 2000])
        #expect(!media.needsVideoKeyframe)
        let delta = try messages(media.prepare(video(2240), stream: 3, budget: 14))
        #expect(delta.map(\.timestamp) == [2040])
        media.reconnect()
        #expect(!media.isPrimed && media.needsVideoKeyframe)
        #expect(media.prepare(audio(2270), stream: 4, budget: 64) == nil)
        #expect(media.prepare(video(2280), stream: 4, budget: 64) == nil)
        let next = try messages(media.prepare(video(2300, sync: true), stream: 4, budget: 42))
        #expect(next.map(\.stream) == [4, 4, 4] && next.map(\.timestamp) == [0, 0, 0])
    }

    @Test(arguments: [false, true])
    func onlyTechnicalMetadataPrecedesEachConnectionsFirstKeyframe(withAudio: Bool) throws {
        let format = LiveFormat(width: 640, height: 360, framesPerSecond: 25, bitrateKbps: 2600)
        var media = RTMPMedia(format: format, audio: withAudio)
        _ = media.prepare(videoConfig, stream: nil, budget: 0)
        if withAudio { _ = media.prepare(audioConfig, stream: nil, budget: 0) }
        for streamID in [UInt32(1), 77] {
            media.reconnect()
            #expect(media.prepare(video(200, sync: true), stream: streamID, budget: 0) == nil)
            let required = media.lastRequiredBytes
            #expect(required > 42 && !media.isPrimed)
            #expect(media.prepare(video(220, sync: true), stream: streamID, budget: required - 1) == nil)
            let batch = media.prepare(video(240, sync: true), stream: streamID, budget: required)
            #expect(batch?.wire.count == required)
            #expect(batch?.mediaBytes == (withAudio ? 6 : 4))
            let tags = try messages(batch)
            #expect(tags.map(\.type) == (withAudio ? [18, 9, 8, 9] : [18, 9, 9]))
            #expect(tags.allSatisfy { $0.timestamp == 0 && $0.stream == streamID })
            let amf = try RTMPValue.decode(tags[0].payload)
            try #require(amf.count == 3 && amf[0] == .string("@setDataFrame") && amf[1] == .string("onMetaData"))
            guard case .object(let fields) = amf[2] else { Issue.record("Missing technical metadata"); return }
            #expect(fields["width"] == .number(640) && fields["height"] == .number(360))
            #expect(fields["framerate"] == .number(25) && fields["videodatarate"] == .number(2600))
            #expect(fields["videocodecid"] == .number(7))
            #expect(fields["audiosamplerate"] == (withAudio ? .number(48_000) : nil))
            #expect(fields["stereo"] == (withAudio ? .boolean(true) : nil))
            #expect(fields.count == (withAudio ? 9 : 5))
            let subsequent = try messages(media.prepare(video(280, sync: true), stream: streamID, budget: 14))
            #expect(subsequent.map(\.type) == [9])
        }
    }

    @Test func extendedTimestampBudgetIncludesEveryContinuation() throws {
        var media = RTMPMedia()
        _ = media.prepare(videoConfig, stream: 1, budget: 0)
        _ = media.prepare(video(0, sync: true), stream: 1, budget: 28)
        let stamp: UInt32 = 0xff_ffff
        let packet = LivePacket(kind: .video, timestampMS: stamp, payload: Data(repeating: 1, count: 8193),
                                isKeyframe: true)
        let size = 8193 + 16 + 2 * 5
        let accepted = media.prepare(packet, stream: 1, budget: size)
        #expect(accepted?.wire.count == size && accepted?.mediaBytes == 8193)
        #expect(media.prepare(packet, stream: 1, budget: size - 1) == nil)
        #expect(media.lastRequiredBytes == size && media.lastRejection == .capacity)
        #expect(media.prepare(packet, stream: 1, budget: size) == nil) // After loss, the AVC config must fit too.
        #expect(media.lastRequiredBytes == size + 18)
        let retry = media.prepare(packet, stream: 1, budget: size + 18)
        #expect(retry?.wire.count == size + 18)
        let tags = try messages(retry)
        #expect(tags.map(\.timestamp) == [stamp, stamp])
    }

    @Test(arguments: ["rtmps://localhost", "rtmp://[::1]", "rtmps://[2001:db8::1]", "rtmp://127.0.0.1"])
    func explicitPortsNeverFallBackToAnExistingCredential(_ authority: String) throws {
        let normal = try #require(LiveDestination(authority + "/app"))
        let stored = try LiveStreamCredential.storedValue(key: "fixture", for: normal)
        for suffix in ["", "0", "65536", "18446744073709551616", String(repeating: "9", count: 110)] {
            let address = "\(authority):\(suffix)/app"
            #expect(LiveDestination(address) == nil)
            if let input = URL(string: address) {
                #expect(throws: LivePublishError.invalidServer) { try LivePublisher.validate(server: input, key: "fixture") }
            }
            let json = try JSONEncoder().encode(address)
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(LiveDestination.self, from: json) }
        }
        for tag in [1, 443, 1935, 65535] {
            let explicit = try #require(LiveDestination("\(authority):00\(tag)/app/"))
            #expect(explicit.server.absoluteString == "\(authority):\(tag)/app")
            #expect(LiveStreamCredential.read(stored, for: explicit) == nil)
        }
    }
}
