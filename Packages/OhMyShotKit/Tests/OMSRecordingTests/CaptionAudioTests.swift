import AVFoundation
import CoreMedia
import Dispatch
import Foundation
import OMSCore
import Testing
@testable import OMSRecording

@Suite(.serialized)
struct CaptionAudioTests {
    @Test func captionsOnlyReceiveTheSelectedPostMuteTrackWithoutPausedOrLateAudio() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url, audio: .init(system: true, microphone: .systemDefault))
        let stream = await writer.captionAudio(for: .microphone)
        try await TestMedia.append(TestMedia.frame(at: 0), to: writer)
        try await TestMedia.append(TestMedia.audio(at: 0.1), to: .systemAudio, of: writer)
        try await TestMedia.append(TestMedia.audio(at: 0.2, channels: 1), to: .microphone, of: writer)
        writer.setMicrophoneMuted(true, at: TestMedia.time(0.3))
        try await TestMedia.append(TestMedia.audio(at: 0.4, channels: 1), to: .microphone, of: writer)
        await writer.pause(at: TestMedia.time(0.5))
        try await TestMedia.append(TestMedia.audio(at: 0.6, channels: 1), to: .microphone, of: writer)
        writer.setMicrophoneMuted(false, at: TestMedia.time(0.8))
        await writer.resume(at: TestMedia.time(1.5))
        await writer.stopAcceptingSamples(at: TestMedia.time(2.01))
        try await TestMedia.append(TestMedia.audio(at: 2.0, channels: 1), to: .microphone, of: writer)
        try await TestMedia.append(TestMedia.audio(at: 2.2, channels: 1), to: .microphone, of: writer)
        _ = try await writer.finish(at: TestMedia.time(2.01))
        var packets: [CaptionAudio] = []
        for await packet in stream { packets.append(packet) }
        try #require(packets.count == 3)
        #expect(packets[0].samples.contains { abs($0) > 0.01 })
        #expect(packets[1].samples.allSatisfy { $0 == 0 })
        #expect(abs(packets[2].time - 1) < 0.001)
        #expect((479...480).contains(packets[2].samples.count))
        #expect(packets[2].samples.contains { abs($0) > 0.01 })
    }

    @Test(.timeLimit(.minutes(1))) func audioOnlyCaptionsBeginAtZeroAndDetachWithoutInterruptingTheRecording() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try RecordingWriter(url: url, format: nil, audio: .init(system: true, microphone: nil),
                                         queue: DispatchSerialQueue(label: "test.caption.audio"))
        let unavailable = await writer.captionAudio(for: .microphone)
        for await _ in unavailable { Issue.record("An unselected input produced a caption sample") }
        let system = await writer.captionAudio(for: .systemAudio)
        try await TestMedia.append(TestMedia.audio(at: 2), to: .systemAudio, of: writer)
        await writer.finishCaptions()
        try await TestMedia.append(TestMedia.audio(at: 2.02), to: .systemAudio, of: writer)
        let stats = try await writer.finish(at: TestMedia.time(2.04))
        var packets: [CaptionAudio] = []
        for await item in system { packets.append(item) }
        try #require(packets.count == 1)
        #expect(packets[0].time == 0 && packets[0].rate == 48_000)
        #expect(packets[0].samples.count == 960 && packets[0].samples.contains { abs($0) > 0.01 })
        #expect(stats.audioBuffersWritten == 2)
    }

    @Test func speechCannotUseAnUnselectedSource() {
        typealias Input = RecordingCaptionSettings.Input
        #expect(Input.automatic.track(microphone: true, system: true) == .microphone)
        #expect(Input.automatic.track(microphone: false, system: true) == .systemAudio)
        #expect(Input.automatic.track(microphone: false, system: false) == nil)
        #expect(Input.microphone.track(microphone: false, system: true) == nil)
        #expect(Input.system.track(microphone: true, system: false) == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_CAPTION_SPEECH_FIXTURE"] != nil), .timeLimit(.minutes(1)))
    func installedEnglishSpeechRecognizesTheSyntheticFixture() async throws {
        guard #available(macOS 26, *), let path = ProcessInfo.processInfo.environment["OMS_CAPTION_SPEECH_FIXTURE"] else { return }
        let file = try AVAudioFile(forReading: URL(filePath: path))
        let (input, send) = AsyncStream<CaptionAudio>.makeStream()
        let format = file.processingFormat
        while file.framePosition < file.length {
            let frame = file.framePosition
            let audio = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048))
            try file.read(into: audio)
            guard audio.frameLength > 0 else { break }
            let samples = Array(UnsafeBufferPointer(start: audio.floatChannelData![0], count: Int(audio.frameLength)))
            send.yield(.init(time: Double(frame) / format.sampleRate, rate: format.sampleRate, samples: samples))
        }
        send.finish()
        let (phrases, output) = AsyncStream<CaptionPhrase>.makeStream()
        try await CaptionSpeech.transcribe(input, locale: Locale(identifier: "en-US")) { phrase in
            output.yield(phrase)
        }
        output.finish()
        var words: [String] = []
        for await phrase in phrases where phrase.isFinal {
            #expect(phrase.end > phrase.start && phrase.start >= 0)
            words.append(phrase.text)
        }
        let transcript = words.joined(separator: " ").lowercased()
        #expect(transcript.contains("bicycle") && transcript.contains("train"))
    }
}
