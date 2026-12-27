import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import OMSRecording

@Suite(.serialized)
struct RecordingPauseTimingTests {
    @Test func retimingTranslatesPCMWithoutChangingTheFrameCadence() throws {
        let audio = TestMedia.audio(at: 1)
        let time = CMTime(value: 7, timescale: 10)
        let shifted = try #require(RecordingWriter.retimed(audio, to: time))
        let tick = CMTime(value: 1, timescale: 48_000)
        #expect(shifted.numSamples == 960)
        #expect(shifted.presentationTimeStamp == time)
        #expect(shifted.duration == CMTime(value: 20, timescale: 1_000))
        #expect(try shifted.sampleTimingInfo(at: 0).duration == tick)
        #expect(try shifted.sampleTimingInfo(at: 959).presentationTimeStamp == time + CMTime(value: 959, timescale: 48_000))

        let video = try #require(RecordingWriter.retimed(TestMedia.frame(at: 1), to: time, duration: CMTime(value: 1, timescale: 30)))
        #expect(video.presentationTimeStamp == time)
        #expect(video.duration == CMTime(value: 1, timescale: 30))
    }

    @Test func earlyResumeRejectsDelayedSoundOnBothTracks() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try RecordingWriter(
            url: url, format: nil, audio: .init(system: true, microphone: .systemDefault),
            queue: DispatchSerialQueue(label: "test.early-resume")
        )
        await writer.pause(at: TestMedia.time(0))
        await writer.resume(at: TestMedia.time(1))
        await writer.appendAudio(TestMedia.audio(at: 0.98), to: .systemAudio)
        await writer.appendAudio(TestMedia.audio(at: 0.99, channels: 1), to: .microphone)
        #expect(await writer.currentStatistics.start == nil)
        for index in 0..<25 {
            let time = 1 + Double(index) / 50
            try await TestMedia.append(TestMedia.audio(at: time), to: .systemAudio, of: writer)
            try await TestMedia.append(TestMedia.audio(at: time, channels: 1), to: .microphone, of: writer)
        }
        let stats = try await writer.finish(at: TestMedia.time(1.5))
        #expect(stats.start == TestMedia.time(1))
        #expect(stats.pauses.isEmpty)
        #expect(stats.audioBuffersDropped == 2)
        #expect(stats.audioBuffersWritten == 25 && stats.microphoneBuffersWritten == 25)
        #expect(abs(try await AVURLAsset(url: url).load(.duration).seconds - 0.5) < 0.01)
    }

    @Test(arguments: [false, true])
    func earlyResumeKeepsOnlyTheHeldFrameOrTheFirstNewFrame(held: Bool) async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url)
        await writer.pause(at: TestMedia.time(0))
        if held { try await TestMedia.append(TestMedia.frame(at: 0.4), to: writer) }
        await writer.resume(at: TestMedia.time(1))
        try await TestMedia.append(TestMedia.frame(at: 0.98), to: writer)
        try await TestMedia.append(TestMedia.frame(at: 1.1), to: writer)
        let stats = try await writer.finish(at: TestMedia.time(1.5))
        #expect(stats.start == TestMedia.time(held ? 1 : 1.1))
        #expect(stats.framesWritten == (held ? 2 : 1))
        #expect(stats.framesWhilePaused == (held ? 2 : 1))
        #expect(stats.pauses.isEmpty)
    }

    @Test func aPauseInsideADelayedBufferDropsOnlyTheCrossingBuffer() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url, audio: .init(system: true, microphone: nil))
        try await TestMedia.append(TestMedia.frame(at: 0), to: writer)
        await writer.pause(at: TestMedia.time(1.005))
        await writer.resume(at: TestMedia.time(1.010))
        try await TestMedia.append(TestMedia.audio(at: 0.98), to: .systemAudio, of: writer)
        try await TestMedia.append(TestMedia.audio(at: 1), to: .systemAudio, of: writer)
        let crossing = await writer.currentStatistics
        #expect(crossing.audioBuffersWritten == 1 && crossing.audioBuffersDropped == 1)
        try await TestMedia.append(TestMedia.audio(at: 1.02), to: .systemAudio, of: writer)
        let stats = try await writer.finish(at: TestMedia.time(1.5))
        #expect(stats.audioBuffersWritten == 2 && stats.audioBuffersDropped == 1)
        #expect(abs(stats.duration.seconds - 1.495) < 0.001)
    }

    @Test func decodedSoundContinuesAcrossThePauseAndTrim() async throws {
        let url = TestMedia.temporaryMovie()
        let trimmed = TestMedia.temporaryMovie()
        defer { [url, trimmed].forEach { try? FileManager.default.removeItem(at: $0) } }
        let writer = try TestMedia.writer(url: url, audio: .init(system: true, microphone: nil))
        for index in 0..<60 {
            if index == 30 {
                await writer.pause(at: TestMedia.time(0.6))
                await writer.resume(at: TestMedia.time(1))
            }
            let time = Double(index) / 50 + (index < 30 ? 0 : 0.4)
            if index.isMultiple(of: 5) { try await TestMedia.append(TestMedia.frame(at: time), to: writer) }
            try await TestMedia.append(TestMedia.audio(at: time), to: .systemAudio, of: writer)
        }
        let stats = try await writer.finish(at: TestMedia.time(1.6))
        #expect(stats.audioBuffersWritten == 60 && stats.audioBuffersDropped == 0)
        let range = CMTimeRange(start: CMTime(value: 1, timescale: 5), duration: CMTime(value: 4, timescale: 5))
        _ = try await RecordingFinisher.export(url, to: trimmed, edits: .init(timeRange: range))
        for (movie, frames) in [(url, 57_600), (trimmed, 38_400)] {
            let samples = try await VoiceIsolationTests.decoded(track: 0, of: movie)
            try #require(abs(samples.count - frames) < 1_100)
            for offset in [frames / 2 - 4_800, frames / 2 + 2_400] {
                #expect(VoiceIsolationTests.decibels(samples[offset..<(offset + 2_400)]) > -40)
            }
        }
    }
}
