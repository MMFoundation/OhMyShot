import AVFoundation
import Foundation
import Testing
@testable import OMSCore

/// A recording of sound alone, as its card and Capture History show it: its loudness along its length.
struct AudioWaveformTests {
    /// Half a second of a tone at half of full scale, then half a second of silence.
    private static func toneThenSilence() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "waveform-\(UUID().uuidString).caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = 48_000
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<48_000 {
            samples[index] = index < 24_000 ? 0.5 * sin(2 * .pi * 440 * Float(index) / 48_000) : 0
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }

    @Test func theBarsFollowTheLoudness() async throws {
        let url = try Self.toneThenSilence()
        defer { try? FileManager.default.removeItem(at: url) }
        let peaks = try #require(await AudioWaveform.peaks(of: url, count: 10))
        #expect(peaks.count == 10)
        // The bar where the tone stops is left out: it holds some of each.
        #expect(peaks[0..<5].allSatisfy { abs($0 - AudioWaveform.level(0.5)) < 0.05 }, "\(peaks)")
        #expect(peaks[6...].allSatisfy { $0 == 0 }, "\(peaks)")
    }

    @Test func levelsRunFromTheFloorToFullScale() {
        #expect(AudioWaveform.level(0) == 0)
        #expect(AudioWaveform.level(0.0001) == 0)
        #expect(abs(AudioWaveform.level(pow(10, AudioWaveform.floor / 40)) - 0.5) < 0.001)
        #expect(AudioWaveform.level(1) == 1)
        #expect(AudioWaveform.level(2) == 1)
    }

    @Test func aSoundIsDrawnTwiceAsWideAsItIsTall() async throws {
        let url = try Self.toneThenSilence()
        defer { try? FileManager.default.removeItem(at: url) }
        let picture = try #require(await AudioWaveform.picture(of: url, maxPixels: 400))
        #expect(picture.width == 400)
        #expect(picture.height == 200)
    }

    @Test func aFileWithoutSoundHasNoPicture() async {
        #expect(await AudioWaveform.picture(of: URL(filePath: "/nonexistent/Recording.m4a"), maxPixels: 200) == nil)
    }
}
