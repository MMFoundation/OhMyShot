import Foundation
import Testing
@testable import OMSLive

struct RTMPFlowTests {
    private func nextPiece(_ sender: inout RTMPOutbound) throws -> RTMPOutbound.Piece {
        let piece = sender.next()
        return try #require(piece)
    }

    @Test func wireBudgetCountsOnlyActualContinuationHeaders() {
        for timestamp: UInt32 in [0, 0xff_fffe, 0xff_ffff, .max] {
            for length in [0, 1, 127, 128, 129, 4095, 4096, 4097, 8192] {
                let message = RTMPMessage(channel: 6, type: 9, timestamp: timestamp, payload: Data(count: length))
                for chunkSize in [128, 4096] {
                    let size = RTMPMessage.wireLength(payloadSize: length, timestamp: timestamp, chunkSize: chunkSize)
                    #expect(size == message.encoded(chunkSize: chunkSize).count)
                }
            }
        }
    }

    @Test func hardSoftAndDynamicWindowsFollowTheLastLimitType() throws {
        var sender = RTMPOutbound()
        #expect(try sender.setPeerBandwidth(1, limit: 2) == nil)
        #expect(sender.window == nil)
        #expect(try sender.setPeerBandwidth(500, limit: 1) == 500)
        #expect(try sender.setPeerBandwidth(200, limit: 2) == nil)
        #expect(try sender.setPeerBandwidth(400, limit: 0) == 400)
        #expect(try sender.setPeerBandwidth(600, limit: 2) == 600)
        #expect(try sender.setPeerBandwidth(700, limit: 2) == 700)
        #expect(try sender.setPeerBandwidth(800, limit: 1) == nil)
        #expect(try sender.setPeerBandwidth(900, limit: 2) == nil)
        #expect(sender.window == 700)
        #expect(try sender.setPeerBandwidth(300, limit: 1) == 300)
        #expect(try sender.setPeerBandwidth(300, limit: 0) == nil)
        #expect(try sender.setPeerBandwidth(400, limit: 2) == 400)
        #expect(throws: RTMPError.malformed) { try sender.setPeerBandwidth(1, limit: 3) }
        #expect(throws: RTMPError.malformed) { try sender.setPeerBandwidth(0, limit: 0) }
        #expect(sender.window == 400)
    }

    @Test func windowAnnouncementsMayInterruptMediaOnlyOnACompleteChunkBoundary() throws {
        let header = RTMPMessage(channel: 6, type: 9, timestamp: .max, payload: Data([0x17, 0]))
        let frame = RTMPMessage(channel: 6, type: 9, timestamp: .max, payload: Data(repeating: 0xaa, count: 9000))
        let wire = header.encoded() + frame.encoded()
        let update = RTMPMessage(channel: 2, type: 5, payload: Data([0, 0, 8, 0])).encoded()
        let boundaries = [0, 18, 18 + 16 + 4096, 18 + 16 + 4096 + 5 + 4096, wire.count]
        for split in [1, 15, 18, 19, 33, 4129, 4130, 4131, 4134, 4135, 8200, 8231, 8232, 9000] {
            var sender = RTMPOutbound()
            sender.enqueue(wire, mediaBytes: 9002, frame: true, keyframe: true, now: 1)
            var delivered = try #require(sender.next(maxBytes: split)?.data)
            _ = try sender.setPeerBandwidth(2048, limit: 0)
            let queued = sender.enqueue(RTMPReply(update, announcing: 2048), now: 2)
            #expect(queued && sender.oldestEnqueuedAt == 1)
            var frames = 0
            while sender.queuedCount > 0 {
                sender.acknowledge(UInt32(sender.sent))
                let piece = try nextPiece(&sender)
                delivered.append(piece.data)
                if piece.frame {
                    #expect(piece.packetID == 1 && sender.enqueuedPackets == 2)
                    frames += 1
                }
            }
            let boundary = try #require(boundaries.first { $0 >= split })
            #expect(delivered == wire.prefix(boundary) + update + wire.dropFirst(boundary))
            #expect(frames == 1 && sender.queuedBytes == 0)
        }
    }

    @Test func fragmentsStayInOrderAndOnlyTheLastPieceOwnsThePacket() throws {
        var sender = RTMPOutbound()
        let video = Data([200, 201, 0, 1, 2, 3, 4, 5, 6, 7, 8]).dropFirst(2)
        let audio = Data([9, 10])
        let control = Data([11])
        _ = try sender.setPeerBandwidth(4, limit: 0)
        sender.enqueue(video, mediaBytes: 7, frame: true, keyframe: true, now: 1)
        sender.enqueue(audio, mediaBytes: 1, now: 2)
        sender.enqueue(control, now: 3)
        #expect(sender.queuedCount == 3 && sender.queuedBytes == 12 && sender.oldestEnqueuedAt == 1)
        #expect(sender.next(maxBytes: 0) == nil)
        let first = try nextPiece(&sender)
        #expect(first.data == video.prefix(4))
        #expect(first.isMedia && !first.isLast && first.mediaBytes == 0 && !first.frame && !first.keyframe)
        #expect(sender.queuedFrames == 1 && sender.queuedAudio == 1 && sender.queuedBytes == 8)
        #expect(sender.blocked && sender.next() == nil)
        sender.acknowledge(5) // Future
        sender.acknowledge(.max) // Impossible before the first rollover
        #expect(sender.blocked && sender.acknowledged == 0)
        sender.acknowledge(3)
        sender.acknowledge(3)
        sender.acknowledge(2)
        #expect(sender.acknowledged == 3)
        let second = try nextPiece(&sender)
        #expect(second.data == Data([4, 5, 6]) && !second.isLast)
        _ = try sender.setPeerBandwidth(2, limit: 1)
        sender.acknowledge(5)
        #expect(sender.blocked)
        sender.acknowledge(7)
        let last = try nextPiece(&sender)
        #expect(last.data == Data([7, 8]) && last.frame && last.keyframe && last.mediaBytes == 7)
        #expect(last.isLast && last.enqueuedAt == 1 && sender.oldestEnqueuedAt == 2)
        #expect(sender.queuedFrames == 0 && sender.queuedAudio == 1)
        sender.acknowledge(9)
        let sound = try nextPiece(&sender)
        #expect(sound.data == audio && sound.isMedia && sound.isLast && !sound.frame && sound.mediaBytes == 1)
        #expect(sender.queuedAudio == 0 && sender.blocked)
        sender.acknowledge(11)
        let reply = try nextPiece(&sender)
        #expect(reply.data == control && !reply.isMedia && reply.isLast)
        #expect(sender.sent == 12 && sender.queuedBytes == 0 && sender.oldestEnqueuedAt == nil && !sender.blocked)
    }

    @Test func cumulativeAcksSurviveRolloverWithoutStaleCredit() throws {
        var sender = RTMPOutbound()
        // Reuse a single buffer. There is no need to allocate or write four GiB.
        let block = Data(count: 4 * 1024 * 1024)
        for _ in 0..<1023 {
            sender.enqueue(block)
            _ = sender.next(maxBytes: block.count)
        }
        sender.enqueue(block.dropLast(32))
        _ = sender.next(maxBytes: block.count)
        let wrap = UInt64(UInt32.max) + 1
        #expect(sender.sent == wrap - 32)
        sender.acknowledge(.max - 32)
        _ = try sender.setPeerBandwidth(64, limit: 0)
        sender.enqueue(Data(count: 160))
        #expect(sender.next()?.data.count == 63)
        #expect(sender.sent == wrap + 31 && sender.blocked)
        sender.acknowledge(32) // One byte beyond what was actually sent.
        #expect(sender.blocked)
        sender.acknowledge(0)
        sender.acknowledge(.max)
        #expect(sender.acknowledged == wrap)
        #expect(sender.next()?.data.count == 33)
        sender.acknowledge(64)
        #expect(sender.next()?.data.count == 64)
        #expect(sender.sent == wrap + 128 && sender.queuedBytes == 0)
    }

    @Test func interleavedWindowRepliesDoNotConsumePictureBurstAllowance() throws {
        var buffer = LivePublishBuffer()
        var sender = RTMPOutbound()
        let audio = LivePacket(kind: .audio, timestampMS: 0, payload: Data([0xaf, 1]))
        let body = Data(count: LivePublishBuffer.normalBytes)
        let wire = RTMPMessage(channel: 6, type: 9, payload: body).encoded()
        sender.enqueue(wire, mediaBytes: body.count, frame: true, keyframe: true)
        buffer.admittedVideo(wireBytes: wire.count, outbound: sender)
        let initial = buffer.budget(for: audio, outbound: sender)
        #expect(initial == LivePublishBuffer.normalBytes)
        _ = try sender.setPeerBandwidth(16384, limit: 0)
        let update = RTMPMessage(channel: 2, type: 5, payload: Data([0, 0, 0x40, 0])).encoded()
        _ = sender.enqueue(RTMPReply(update, announcing: 16384), now: 0)
        let control = try nextPiece(&sender)
        #expect(!control.isMedia)
        let announcement = buffer.submit(control, now: 0)
        _ = buffer.complete(announcement)
        #expect(buffer.budget(for: audio, outbound: sender) == initial)
        let picture = try nextPiece(&sender)
        let submitted = buffer.submit(picture, now: 0)
        #expect(buffer.budget(for: audio, outbound: sender) == initial - picture.data.count)
        _ = buffer.complete(submitted)
        #expect(buffer.budget(for: audio, outbound: sender) == initial)
    }

    @Test func bothControlFloodsAndMediaQueuesAreBounded() throws {
        var sender = RTMPOutbound()
        let tiny = Data([42])
        for _ in 0..<256 { sender.enqueue(tiny) }
        #expect(sender.enqueue(tiny) == false)
        #expect(sender.queuedCount == 256 && sender.queuedBytes == 256)
        sender = RTMPOutbound()
        let block = Data(count: 1024 * 1024)
        for _ in 0..<32 { sender.enqueue(block, mediaBytes: block.count, frame: true) }
        #expect(sender.enqueue(tiny) == false)
        #expect(sender.queuedFrames == 32 && sender.queuedBytes == 32 * 1024 * 1024)
    }
}
