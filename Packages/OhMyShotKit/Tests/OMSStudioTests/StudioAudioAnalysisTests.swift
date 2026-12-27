import AVFoundation
import Foundation
import Testing
@testable import OMSStudio

@Suite(.serialized)
struct StudioAudioAnalysisTests {
    @Test func aLoudPartialWindowOrMissingTailKeepsTheSpeechPadding() {
        let windows = [Float](repeating: 0.25, count: 10) + [Float](repeating: 0, count: 20)
        for tail: [Float] in [[0.25], [], [.nan]] {
            let cuts = StudioSilenceDetector.findSilences(rmsWindows: windows + tail, duration: 1.52)
            #expect(cuts == [0.65...1.35])
        }
        #expect(StudioSilenceDetector.findSilences(rmsWindows: windows + [0], duration: 1.52) == [0.65...1.52])
    }

    @Test func pauseDetectionRequiresEveryTrackWhilePeaksUseReadableInputs() async throws {
        let folder = try StudioSoundTests.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let quiet = try audio(in: folder, level: { _ in 0 })
        let loud = try audio(in: folder, level: { _ in 0.5 })
        let missing = folder.appending(path: "missing.m4a")
        #expect(!(await StudioSilenceDetector.detectSilences(in: [quiet], duration: 2)).isEmpty)
        #expect(await StudioSilenceDetector.detectSilences(in: [quiet, loud], duration: 2).isEmpty)
        let peaks = await StudioWaveform.extract(from: loud, binCount: 8)
        #expect(peaks.count == 8 && peaks.max() == 1)
        for urls in [[quiet, missing], [missing, quiet]] {
            #expect(await StudioSilenceDetector.detectSilences(in: urls, duration: 2).isEmpty)
        }
        for urls in [[loud, missing], [missing, loud], [loud]] {
            #expect(await StudioWaveform.extract(from: urls, binCount: 8) == peaks)
        }
        let cancelled = Task {
            let cuts = await StudioSilenceDetector.detectSilences(in: [quiet], duration: 2)
            let waveform = await StudioWaveform.extract(from: loud)
            return (cuts, waveform)
        }
        cancelled.cancel()
        let (cuts, waveform) = await cancelled.value
        #expect(cuts.isEmpty && waveform.isEmpty)
    }

    @Test func waveformUsesAHalfOpenReferenceInterval() async throws {
        let folder = try StudioSoundTests.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let late = try audio(in: folder, level: { $0 == 8_000 || $0 == 12_000 ? 0.8 : 0 })
        #expect(await StudioWaveform.extract(from: late, binCount: 4, duration: 1) == [0, 0, 0, 0])
        #expect(await StudioWaveform.extract(from: late, binCount: 4, duration: 4) == [0, 1, 0, 0])
        let longer = await StudioSilenceDetector.detectSilences(in: [late], duration: 4)
        #expect(longer.allSatisfy { $0.upperBound <= 2 })
    }

    @Test func theReaderMixesMultipleTracksAndIgnoresVideoOnlyInputs() async throws {
        let mixed = try await StudioSoundTests.movie(seconds: 1, sounds: [(2, 0), (1, 0.4)])
        let video = try await StudioSoundTests.movie(seconds: 1, sounds: [])
        defer { [mixed, video].forEach { try? FileManager.default.removeItem(at: $0) } }
        #expect(await StudioWaveform.extract(from: mixed).max() == 1)
        #expect(await StudioSilenceDetector.detectSilences(in: [mixed], duration: 1).isEmpty)
        #expect(await StudioWaveform.extract(from: video).isEmpty)
        #expect(await StudioWaveform.extract(from: [video]).isEmpty)
        #expect(await StudioSilenceDetector.detectSilences(in: [video], duration: 1).isEmpty)
    }

    /// Exactly two seconds of uncompressed mono audio at the analysis sample rate.
    private func audio(in folder: URL, level: (Int) -> Float) throws -> URL {
        let url = folder.appending(path: "\(UUID()).caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        buffer.frameLength = buffer.frameCapacity
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<Int(buffer.frameLength) { samples[index] = level(index) }
        try file.write(from: buffer)
        return url
    }
}
