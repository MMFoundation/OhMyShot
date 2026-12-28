import Foundation
import Network
import Testing
@testable import OMSLive

struct LivePublishTransportTests {
    @Test func networkFailuresKeepSafeDistinctReasonsAndRetryPolicies() {
        let cases: [(NWError?, LivePublishFailure, Bool)] = [
            (nil, .network, true), (.posix(.ECONNRESET), .network, true),
            (.posix(.ETIMEDOUT), .timeout, true), (.posix(.EACCES), .network, false),
            (.tls(-9807), .tls, false), (.dns(-65538), .dns, false)
        ]
        for (error, expected, retriable) in cases {
            let decision = LivePublishFailure.classify(error)
            #expect(decision.reason == expected && decision.retry == retriable)
        }
    }

    @Test func quietPeerCanDrainThroughMultipleWatchdogPeriods() {
        var health = LivePublishHealth(at: 0)
        let policy = LivePublisher.Policy()
        for second in 1...195 {
            let now = Double(second)
            let stable = health.wroteMedia(at: now, complete: true, policy: policy)
            #expect(stable == (second >= 61))
            let action = health.check(at: now, oldestWrite: nil, timeout: 45)
            #expect(action == .none)
        }
        let gap = health.wroteMedia(at: 205, complete: true, policy: policy)
        #expect(!gap)
        let probe = health.check(at: 220, oldestWrite: nil, timeout: 45)
        #expect(probe == .ping)
        let stalled = health.check(at: 250, oldestWrite: nil, timeout: 45)
        #expect(stalled == .reconnect)
    }

    @Test func inboundActivityCannotMaskWriteOrCreditStalls() {
        var health = LivePublishHealth(at: 0)
        health.pending(media: true, blocked: true, at: 5)
        health.received(at: 25, acknowledged: false)
        let creditExpired = health.check(at: 26, oldestWrite: nil, timeout: 20)
        #expect(creditExpired == .reconnect)
        health = LivePublishHealth(at: 0)
        health.pending(media: false, blocked: true, at: 0)
        health.received(at: 19, acknowledged: true)
        health.pending(media: false, blocked: true, at: 19)
        let creditResumed = health.check(at: 22, oldestWrite: nil, timeout: 20)
        #expect(creditResumed == .none)
        let stuckWrite = health.check(at: 22, oldestWrite: 1, timeout: 20)
        #expect(stuckWrite == .reconnect)

        health = LivePublishHealth(at: 0)
        health.pending(media: true, blocked: false, at: 1)
        health.received(at: 20, acknowledged: true)
        let stuckMedia = health.check(at: 22, oldestWrite: nil, timeout: 20)
        #expect(stuckMedia == .reconnect)
    }

    @Test func sliceAccountingReservesAudioAndCountsEachPacketOnce() throws {
        var buffer = LivePublishBuffer()
        var outbound = RTMPOutbound()
        let audio = LivePacket(kind: .audio, timestampMS: 0, payload: Data([0xaf, 1]))
        let video = LivePacket(kind: .video, timestampMS: 0, payload: Data([0x27, 1]))
        outbound.enqueue(Data(count: 100), mediaBytes: 90, frame: true, now: 1)
        let firstSlice = outbound.next(maxBytes: 50)
        let first = buffer.submit(try #require(firstSlice), now: 2)
        #expect(buffer.bytes + outbound.queuedBytes == 100 && buffer.frames + outbound.queuedFrames == 1)
        #expect(buffer.oldestPacket == 1 && buffer.oldestWrite == 2)
        let lastSlice = outbound.next()
        let last = buffer.submit(try #require(lastSlice), now: 3)
        #expect(buffer.bytes == 100 && buffer.frames == 1 && buffer.packets == 1)
        let prefix = buffer.complete(first)
        #expect(prefix?.mediaBytes == 0 && buffer.frames == 1)
        let suffix = buffer.complete(last)
        #expect(suffix?.mediaBytes == 90 && buffer.frames == 0 && buffer.bytes == 0 && buffer.empty)

        for _ in 0..<LivePublishBuffer.videoPackets {
            outbound.enqueue(Data([1]), mediaBytes: 1, frame: true)
        }
        #expect(buffer.budget(for: video, outbound: outbound) == 0)
        #expect(buffer.budget(for: audio, outbound: outbound) > 0)
        for _ in LivePublishBuffer.videoPackets..<LivePublishBuffer.maxPackets {
            outbound.enqueue(Data([2]), mediaBytes: 1)
        }
        #expect(buffer.budget(for: audio, outbound: outbound) == 0)
    }

    @Test func aLargeDeltaPictureAfterACutUsesOneBoundedBurst() throws {
        var media = RTMPMedia()
        var buffer = LivePublishBuffer()
        var outbound = RTMPOutbound()
        let video = LivePacket(kind: .video, timestampMS: 0, payload: Data([0x17, 0]), isConfiguration: true)
        let first = LivePacket(kind: .video, timestampMS: 0, payload: Data([0x17, 1]), isKeyframe: true)
        _ = media.prepare(video, stream: 1, budget: 0)
        #expect(media.prepare(first, stream: 1, budget: 100) != nil)
        // Size observed from the software encoder during a 2160p30 flat-to-noise cut.
        let delta = LivePacket(kind: .video, timestampMS: 1867, payload: Data(count: 11_030_934))
        let budget = buffer.budget(for: delta, outbound: outbound)
        let transmission = media.prepare(delta, stream: 1, budget: budget)
        let batch = try #require(transmission)
        #expect(!media.needsVideoKeyframe && batch.wire.count <= LivePublishBuffer.burstBytes)
        outbound.enqueue(batch.wire, mediaBytes: batch.mediaBytes, frame: true)
        buffer.admittedVideo(wireBytes: batch.wire.count, outbound: outbound)
        #expect(buffer.budget(for: delta, outbound: outbound) < delta.payload.count)
        let audio = LivePacket(kind: .audio, timestampMS: 1867, payload: Data([0xaf, 1]))
        #expect(buffer.budget(for: audio, outbound: outbound) >= LivePublishBuffer.audioReserve)
    }

    @Test func allowOneOversizedSyncPictureWithRoomForHeadersAndAudio() {
        var buffer = LivePublishBuffer()
        var outbound = RTMPOutbound()
        let limit = 0xff_ffff
        let key = LivePacket(kind: .video, timestampMS: 0, payload: Data(count: limit), isKeyframe: true)
        let audio = LivePacket(kind: .audio, timestampMS: 0, payload: Data([0xaf, 1]))
        let video = LivePacket(kind: .video, timestampMS: 0, payload: Data([0x27, 1]))
        let framing = RTMPMessage.wireLength(payloadSize: limit, timestamp: .max)
        let header = RTMPMessage.wireLength(payloadSize: 65536, timestamp: .max)
        let full = framing + 2 * header + 1024
        #expect(buffer.budget(for: key, outbound: outbound) >= full)
        outbound.enqueue(key.payload, mediaBytes: limit, frame: true, keyframe: true)
        buffer.admittedVideo(wireBytes: key.payload.count, outbound: outbound)
        #expect(buffer.budget(for: key, outbound: outbound) < key.payload.count)
        #expect(buffer.budget(for: video, outbound: outbound) >= 4096)
        #expect(buffer.budget(for: audio, outbound: outbound) >= 4096)
        #expect(buffer.budget(for: audio, outbound: outbound) + outbound.queuedBytes <= LivePublishBuffer.burstBytes)
        while let piece = outbound.next() {
            let id = buffer.submit(piece, now: 0)
            _ = buffer.complete(id)
        }
        #expect(buffer.budget(for: audio, outbound: outbound) == LivePublishBuffer.normalBytes)
    }
}
