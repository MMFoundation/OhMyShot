import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import OMSRecording

struct ReplaySampleStorageTests {
    @Test func onlyAnExplicitNotSyncFlagExcludesAKeyFrame() {
        let sample = TestMedia.frame(at: 0)
        #expect(ReplayRingBuffer.isSyncFrame(sample))
        sample.sampleAttachments[0][.notSync] = kCFBooleanTrue
        #expect(!ReplayRingBuffer.isSyncFrame(sample))
        sample.sampleAttachments[0][.notSync] = kCFBooleanFalse
        #expect(ReplayRingBuffer.isSyncFrame(sample))
    }

    @Test func evictionReleasesPayloadsAndPreservesIndicesAcrossWrapAndGrowth() {
        final class Payload {
            let value: Int
            init(_ value: Int) { self.value = value }
        }
        var deque = ReplayDeque<Payload>()
        for i in 0..<32 { deque.append(Payload(i)) }
        let oldestIsAlive = { [weak oldest = deque.first] in oldest != nil }
        #expect(oldestIsAlive())
        let snapshot = Array(deque[12..<18])
        for _ in 0..<24 { deque.removeFirst() }
        #expect(!oldestIsAlive())
        for i in 32..<100 { deque.append(Payload(i)) }
        #expect(deque.indices == 24..<100)
        #expect(deque.map(\.value) == Array(24..<100))
        #expect(snapshot.map(\.value) == Array(12..<18))
        #expect(deque.lowerBound { $0.value >= 41 } == 41)
    }

    @Test func bothBudgetsEvictWholeGOPsButNeverTheLastOne() throws {
        let sample = TestMedia.frame(at: 0)
        var history = ReplayRingBuffer.VideoHistory()
        for i in 0..<25 {
            history.append(.init(sample: sample, pts: CMTime(value: Int64(i), timescale: 1),
                                 isKeyFrame: i > 0 && i.isMultiple(of: 5), byteCount: 10))
        }
        history.trim(before: 11, maxBytes: 1000)
        #expect(history.samples.first?.pts.seconds == 10)
        #expect(history.bytes == 150)
        let (before, after) = history.keyframes(around: CMTime(value: 15, timescale: 1))
        #expect(history.samples[try #require(before)].pts.seconds == 15)
        #expect(history.samples[try #require(after)].pts.seconds == 20)
        history.trim(before: 11, maxBytes: 40)
        #expect(history.samples.first?.pts.seconds == 20)
        #expect(history.bytes == 50)
        history.append(.init(sample: sample, pts: CMTime(value: 25, timescale: 1), isKeyFrame: true, byteCount: 10))
        history.trim(before: 11, maxBytes: 40)
        #expect(history.samples.count == 1)
        #expect(history.bytes == 10)
    }

    @Test func audioSnapshotUsesHalfOpenWindowAndSurvivesLiveTrimming() {
        var history = ReplayRingBuffer.AudioHistory()
        for index in 0..<96 {
            history.append(pcm(at: index * 8))
            if index > 10 { history.trim(before: time((index - 10) * 8).seconds) }
        }
        let snapshot = history.snapshot(from: time(89 * 8), until: time(91 * 8 + 1))
        #expect(snapshot.map(\.pts) == [time(89 * 8), time(90 * 8), time(91 * 8)])
        history.trim(before: 100)
        #expect(history.bytes == 0)
        #expect(history.snapshot(from: .zero, until: time(900)).isEmpty)
        #expect(snapshot.reduce(0) { $0 + $1.data.count } == 3 * 8 * 2 * 2)
    }

    @Test func pcmBatchesTrimAtSampleBoundariesWithoutBridgingAGapOrFormatChange() throws {
        let chunks = [pcm(at: 100), pcm(at: 108), pcm(at: 122), pcm(at: 130, channels: 1), pcm(at: 138, channels: 1)]
        var cursor = ReplayRingBuffer.AudioCursor(chunks: chunks, baseTime: time(103), end: time(141))
        for (range, channels) in [(103..<116, 2), (122..<130, 2), (130..<138, 1), (138..<141, 1)] {
            let sample = try #require(try cursor.next())
            #expect(sample.presentationTimeStamp == time(range.lowerBound - 103))
            #expect(sample.numSamples == range.count)
            let block = try #require(sample.dataBuffer)
            var values = [Int16](repeating: 0, count: range.count * channels)
            let status = values.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            #expect(status == noErr)
            #expect(values == valuesForPCM(range, channels: channels))
        }
        #expect(try cursor.next() == nil)
    }

    @Test(arguments: [1, 2, 4])
    func capturePacksTheFirstTwoChannelsAndMetersAllChannels(channels: Int) throws {
        let floats: [Float] = [-1.5, -0.5, 0.25, 1.25]
        let quantized: [Int16] = [-32767, -16384, 8192, 32767]
        let integers: [Int16] = [.min, -1234, 5678, .max]
        let tag = channels == 4 ? kAudioChannelLayoutTag_Quadraphonic : channels == 2 ? kAudioChannelLayoutTag_Stereo : kAudioChannelLayoutTag_Mono
        let layout = try #require(AVAudioChannelLayout(layoutTag: tag))
        for interleaved in [false, true] {
            for floating in [true, false] {
                let format = try #require(AVAudioFormat(
                    commonFormat: floating ? .pcmFormatFloat32 : .pcmFormatInt16, sampleRate: 48_000,
                    interleaved: interleaved, channelLayout: layout
                ))
                let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
                pcm.frameLength = 4
                for channel in 0..<channels {
                    for frame in 0..<4 {
                        let source = channel < 2 ? (frame + channel) % 4 : 2
                        if floating {
                            pcm.floatChannelData![channel][frame * pcm.stride] = floats[source]
                        } else {
                            pcm.int16ChannelData![channel][frame * pcm.stride] = integers[source]
                        }
                    }
                }
                let timing = CMSampleTimingInfo(duration: time(1), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
                let sample = try CMSampleBuffer(dataBuffer: nil, formatDescription: format.formatDescription, numSamples: 4, sampleTimings: [timing], sampleSizes: [])
                try sample.setDataBuffer(fromAudioBufferList: pcm.audioBufferList)
                let result = try #require(ReplayRingBuffer.convertToInterleavedInt16(sample, meter: true))
                #expect(result.chunk.channels == min(channels, 2))
                let values = floating ? quantized : integers
                let expected = (0..<4).flatMap { frame in (0..<min(channels, 2)).map { values[(frame + $0) % 4] } }
                #expect(result.chunk.data == expected.withUnsafeBytes { Data($0) })
                #expect(result.rms == AudioLevel.rms(of: sample))
            }
        }
    }

    @Test func staticLeadAndTailDecodeTheFrameThatWasOnScreen() async throws {
        let ring = try ReplayRingBuffer(format: .choose(width: 160, height: 96, framesPerSecond: 30), maxDuration: 30)
        defer { ring.close() }
        ring.appendVideoFrame(try frame(luma: 48), presentationTime: .zero, forceKeyFrame: true)
        ring.appendVideoFrame(try frame(luma: 170), presentationTime: CMTime(value: 12, timescale: 1), forceKeyFrame: true)
        let file = FileManager.default.temporaryDirectory.appending(path: "replay-pause-\(UUID()).mov")
        defer { try? FileManager.default.removeItem(at: file) }
        let lead = try await ring.export(to: file, duration: 5, now: CMTime(value: 15, timescale: 1))
        #expect(lead.duration == 5)
        let frames = try await decodedLuma(file)
        #expect(frames.map(\.pts.seconds) == [0, 2])
        #expect(frames.map(\.luma).elementsEqual([48, 170]) { abs($0 - $1) <= 3 })

        ring.appendVideoFrame(try frame(luma: 175), presentationTime: CMTime(value: 361, timescale: 30))
        let tail = try await ring.export(to: file, duration: 5, now: CMTime(value: 25, timescale: 1))
        #expect(tail.duration == 5)
        let still = try await decodedLuma(file)
        #expect(still.map(\.pts) == [.zero])
        #expect(abs(try #require(still.first).luma - 175) <= 3)
    }

    @Test func failedAudioFeedRemovesPartialMovieAndLeavesRingUsable() async throws {
        let ring = try ReplayRingBuffer(format: .choose(width: 160, height: 96, framesPerSecond: 30), maxDuration: 5)
        defer { ring.close() }
        ring.appendVideoFrame(try frame(luma: 100), presentationTime: .zero)
        ring.appendAudioChunk(.init(pts: .zero, duration: time(480), frameCount: 480, sampleRate: 48_000, channels: 1, data: Data()), to: .systemAudio)
        let file = FileManager.default.temporaryDirectory.appending(path: "replay-failed-\(UUID()).mov")
        defer { try? FileManager.default.removeItem(at: file) }
        let end = CMTime(value: 1, timescale: 1)
        await #expect(throws: ReplayRingBuffer.ExportError.writerFailed("Could not prepare replay PCM")) {
            try await ring.export(to: file, now: end)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        ring.appendVideoFrame(try frame(luma: 150), presentationTime: time(24_000))
        let outcome = try await ring.export(to: file, now: end, includeSystemAudio: false)
        #expect(outcome.audioTracks.isEmpty)
        #expect(try await TestMedia.frameCount(of: file) == 2)
    }

    private func time(_ tick: Int) -> CMTime { CMTime(value: Int64(tick), timescale: 48_000) }

    private func valuesForPCM(_ ticks: Range<Int>, channels: Int) -> [Int16] {
        ticks.flatMap { tick in (0..<channels).map { Int16(tick * 2 + $0) } }
    }

    private func pcm(at tick: Int, channels: Int = 2) -> ReplayRingBuffer.AudioChunk {
        let data = valuesForPCM(tick..<tick + 8, channels: channels).withUnsafeBytes { Data($0) }
        return .init(pts: time(tick), duration: time(8), frameCount: 8, sampleRate: 48_000, channels: channels, data: data)
    }

    private func frame(luma: UInt8) throws -> CVPixelBuffer {
        try #require(TestMedia.frame(at: 0, width: 160, height: 96, gray: luma).imageBuffer)
    }

    private func decodedLuma(_ url: URL) async throws -> [(pts: CMTime, luma: Int)] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        reader.add(output)
        try #require(reader.startReading())
        var frames: [(pts: CMTime, luma: Int)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let image = sample.imageBuffer else { continue }
            CVPixelBufferLockBaseAddress(image, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            let plane = try #require(CVPixelBufferGetBaseAddressOfPlane(image, 0))
            frames.append((sample.presentationTimeStamp, Int(plane.load(as: UInt8.self))))
        }
        #expect(reader.status == .completed)
        return frames
    }
}
