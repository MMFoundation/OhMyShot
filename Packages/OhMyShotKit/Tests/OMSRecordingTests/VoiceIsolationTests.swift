import AVFoundation
import CoreMedia
import Foundation
import Synchronization
import Testing
@testable import OMSRecording

/// Voice Isolation over a recording's microphone: the voice kept, the noise around it taken away, and the voice in step
/// with everything else to the sample.
struct VoiceIsolationTests {
    static let rate = 48_000.0

    /// A voice, made up: a pitch's pulses through the three resonances of an "ah", in syllables a quarter of a second
    /// long with a little silence between them, which the effect takes for a voice and keeps.
    static func voice(seconds: Double) -> [Float] {
        let count = Int(seconds * rate)
        var out = [Float](repeating: 0, count: count)
        let formants: [(frequency: Double, bandwidth: Double, gain: Double)] = [(700, 130, 1), (1_220, 70, 0.5), (2_600, 160, 0.5)]
        var states = formants.map { _ in (0.0, 0.0) }
        var phase = 0.0
        for index in 0..<count {
            let time = Double(index) / rate
            phase += (120 + 20 * sin(2 * .pi * 0.7 * time)) / rate
            var pulse = 0.0
            if phase >= 1 {
                phase -= 1
                pulse = 1
            }
            let cycle = time.truncatingRemainder(dividingBy: 0.4)
            let envelope = cycle < 0.25 ? sin(.pi * cycle / 0.25) : 0
            var value = 0.0
            for (formant, (frequency, bandwidth, gain)) in formants.enumerated() {
                let radius = exp(-.pi * bandwidth / rate)
                let next = pulse + 2 * radius * cos(2 * .pi * frequency / rate) * states[formant].0 - radius * radius * states[formant].1
                states[formant] = (next, states[formant].0)
                value += next * gain
            }
            out[index] = Float(value * envelope * 0.02)
        }
        return out
    }

    /// White noise at about -44 dBFS, the same each time.
    static func noise(count: Int) -> [Float] {
        var seed: UInt64 = 9
        return (0..<count).map { _ in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return 0.01 * (Float(Int64(bitPattern: seed >> 11) % 2_000_000) / 1_000_000 - 1)
        }
    }

    /// Whether `sample` (of 48 kHz) falls in the silence between two syllables, away from the first half second.
    static func isBetweenSyllables(_ sample: Int) -> Bool {
        let time = Double(sample) / rate
        let cycle = time.truncatingRemainder(dividingBy: 0.4)
        return time > 0.5 && cycle > 0.27 && cycle < 0.38
    }

    static func decibels(_ samples: ArraySlice<Float>) -> Double {
        let energy = samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(samples.count, 1))
        return 10 * log10(max(energy, 1e-20))
    }

    /// The lag, in samples from -`range` to `range`, at which `b` best matches `a`.
    static func lag(of b: [Float], against a: [Float], within range: Int) -> Int {
        let count = min(a.count, b.count) - 2 * range
        var best = 0
        var bestScore = -Double.infinity
        for lag in -range...range {
            var score = 0.0
            for index in stride(from: range, to: range + count, by: 2) { score += Double(a[index] * b[index + lag]) }
            if score > bestScore {
                bestScore = score
                best = lag
            }
        }
        return best
    }

    /// Everything that comes out of the isolator for `samples`, given in pieces of `piece`.
    static func isolate(_ samples: [Float], in piece: Int = 1_000) throws -> (out: [Float], latency: Int) {
        let isolator = try VoiceIsolator()
        var out: [Float] = []
        var offset = 0
        while offset < samples.count {
            let end = min(offset + piece, samples.count)
            out += try samples[offset..<end].withUnsafeBufferPointer { try isolator.process($0) }
            offset = end
        }
        out += try isolator.finish()
        return (out, isolator.latency)
    }

    @Test func theEffectIsThere() {
        #expect(VoiceIsolation.isAvailable)
    }

    @Test func theMicrophoneIsTheTrackInMono() {
        #expect(VoiceIsolation.microphoneIndex(ofTracksWithChannels: [2, 1]) == 1)
        #expect(VoiceIsolation.microphoneIndex(ofTracksWithChannels: [1]) == 0)
        #expect(VoiceIsolation.microphoneIndex(ofTracksWithChannels: [2]) == nil)
        #expect(VoiceIsolation.microphoneIndex(ofTracksWithChannels: []) == nil)
    }

    /// As many samples come out as went in, each where it went in: the effect's delay is taken off.
    @Test(.enabled(if: VoiceIsolation.isAvailable)) func theVoiceComesOutInStep() throws {
        let voice = Self.voice(seconds: 3)
        let (out, latency) = try Self.isolate(voice)
        // About 90 ms: had it not been taken off, the voice would be that late.
        #expect(latency > 2_400 && latency < 9_600)
        #expect(out.count == voice.count)
        #expect(Self.lag(of: out, against: voice, within: 6_000) == 0)
        // The voice is kept, about as loud.
        #expect(abs(Self.decibels(out[...]) - Self.decibels(voice[...])) < 3)
    }

    /// The pieces the microphone comes in make no difference.
    @Test(.enabled(if: VoiceIsolation.isAvailable)) func thePiecesMakeNoDifference() throws {
        let voice = Self.voice(seconds: 1)
        let small = try Self.isolate(voice, in: 480).out
        let large = try Self.isolate(voice, in: 10_000).out
        #expect(small.count == large.count)
        let largest = zip(small, large).map { abs($0 - $1) }.max() ?? 1
        #expect(largest < 1e-4)
    }

    @Test(.enabled(if: VoiceIsolation.isAvailable)) func theNoiseAroundTheVoiceIsTakenAway() throws {
        let voice = Self.voice(seconds: 3)
        let noisy = zip(voice, Self.noise(count: voice.count)).map { $0 + $1 }
        let out = try Self.isolate(noisy).out
        try #require(out.count == noisy.count)
        let gaps = noisy.indices.filter(Self.isBetweenSyllables)
        let before = Self.decibels(ArraySlice(gaps.map { noisy[$0] }))
        let after = Self.decibels(ArraySlice(gaps.map { out[$0] }))
        #expect(before > -50)
        #expect(after < before - 20)
    }

    /// A movie of sound alone, as the recorder writes it: what the Mac plays (a tone, in stereo) and the microphone (a
    /// voice with noise around it, in mono), from `seconds` on.
    static func recordedMovie(seconds: Double) async throws -> (url: URL, microphone: [Float]) {
        let url = TestMedia.temporaryMovie()
        let writer = try RecordingWriter(
            url: url, format: nil, audio: RecordingAudio(system: true, microphone: .systemDefault),
            queue: DispatchSerialQueue(label: "test.voice")
        )
        let voice = Self.voice(seconds: seconds)
        let microphone = zip(voice, Self.noise(count: voice.count)).map { $0 + $1 }
        var offset = 0
        while offset < microphone.count {
            let end = min(offset + 960, microphone.count)
            let at = Double(offset) / rate
            try await TestMedia.append(TestMedia.audio(at: at, frames: end - offset), to: .systemAudio, of: writer)
            let samples = Array(microphone[offset..<end])
            let buffer = try #require(IsolatedStream.sampleBuffer(of: samples, at: TestMedia.time(at)))
            try await TestMedia.append(buffer, to: .microphone, of: writer)
            offset = end
        }
        let statistics = try await writer.finish(at: TestMedia.time(seconds))
        #expect(statistics.audioBuffersDropped == 0)
        return (url, microphone)
    }

    /// The samples of an audio track of the movie at `url`, decoded, one channel at 48 kHz.
    static func decoded(track index: Int, of url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        try #require(tracks.indices.contains(index))
        let track = tracks[index]
        let settings = RecordingAudio.pcmSettings(channels: 1, sampleRate: Self.rate)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: settings)
        var samples: [Float] = []
        try TestMedia.readSamples(of: asset, from: output) { buffer, _ in
            samples += try #require(IsolatedStream.floats(of: buffer))
        }
        return samples
    }

    @Test(.enabled(if: VoiceIsolation.isAvailable))
    func invalidInputAfterLatencyStopsTheWholeStream() throws {
        let stream = IsolatedStream(isolator: try VoiceIsolator())
        #expect(stream.isolate(TestMedia.audio(at: 0, channels: 1)) == nil)
        #expect(stream.isolate(TestMedia.audio(at: 0.02, frames: 14_400, channels: 1)) != nil)
        #expect(stream.problem == nil)
        // The effect accepts only mono floats. A malformed middle buffer must not be skipped as latency.
        #expect(stream.isolate(TestMedia.audio(at: 0.32, channels: 2)) == nil)
        #expect(stream.problem == "could not read microphone samples")
        #expect(stream.isolate(TestMedia.audio(at: 0.34, channels: 1)) == nil)
        #expect(stream.finish() == nil)
    }

    @Test(.enabled(if: VoiceIsolation.isAvailable))
    func failedMiddleOutputPreservesTheOriginalAndRemovesScratch() async throws {
        let (url, _) = try await Self.recordedMovie(seconds: 1)
        let scratch = TestMedia.temporaryMovie()
        defer { [url, scratch].forEach { try? FileManager.default.removeItem(at: $0) } }
        let original = try Data(contentsOf: url)
        let attempts = Mutex(0)
        await #expect(throws: VoiceIsolation.IsolationError.renderingFailed("could not create isolated microphone samples")) {
            _ = try await VoiceIsolation.isolate(movieAt: url, using: scratch, progress: nil) { samples, time in
                let attempt = attempts.withLock { $0 += 1; return $0 }
                guard attempt != 2 else { return nil }
                return IsolatedStream.sampleBuffer(of: samples, at: time)
            }
        }
        #expect(attempts.withLock { $0 } == 2)
        #expect(try Data(contentsOf: url) == original)
        #expect(!FileManager.default.fileExists(atPath: scratch.path(percentEncoded: false)))
    }

    /// The microphone's track of a recording, isolated: the voice in step with the Mac's sound and where it was to within a
    /// sample or two, its noise gone, and every other track as it was, in its place.
    @Test(.enabled(if: VoiceIsolation.isAvailable)) func aRecordingsMicrophoneIsIsolatedInPlace() async throws {
        let (url, microphone) = try await Self.recordedMovie(seconds: 3)
        let original = url.deletingPathExtension().appendingPathExtension("original.mov")
        let scratch = url.deletingPathExtension().appendingPathExtension("voice.mov")
        defer { [url, original, scratch].forEach { try? FileManager.default.removeItem(at: $0) } }
        try FileManager.default.copyItem(at: url, to: original)
        let durationBefore = try await AVURLAsset(url: url).load(.duration)

        let progress = Mutex<Double?>(nil)
        let outcome = try await VoiceIsolation.isolate(movieAt: url, using: scratch) { value in
            progress.withLock { $0 = value }
        }
        #expect(outcome == .isolated)
        #expect(!FileManager.default.fileExists(atPath: scratch.path(percentEncoded: false)))
        #expect(progress.withLock { $0 } == 1)

        let asset = AVURLAsset(url: url)
        #expect(try await asset.load(.duration) == durationBefore)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        var channels: [UInt32] = []
        for track in tracks {
            let format = try #require(try await track.load(.formatDescriptions).first)
            channels.append(CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mChannelsPerFrame ?? 0)
            #expect(abs(try await track.load(.timeRange).duration.seconds - durationBefore.seconds) < 0.05)
        }
        try #require(channels == [2, 1])

        // What the Mac played is copied as it was.
        let systemBefore = try await Self.decoded(track: 0, of: original)
        let systemAfter = try await Self.decoded(track: 0, of: url)
        try #require(abs(systemBefore.count - microphone.count) < 1_100)
        #expect(systemBefore == systemAfter)

        // The voice is where it was.
        let before = try await Self.decoded(track: 1, of: original)
        let after = try await Self.decoded(track: 1, of: url)
        try #require(abs(before.count - microphone.count) < 1_100)
        try #require(abs(before.count - after.count) < 1_100)
        #expect(abs(Self.lag(of: after, against: before, within: 6_000)) <= 2)
        let gaps = before.indices.filter { Self.isBetweenSyllables($0) && $0 < after.count }
        let noiseBefore = Self.decibels(ArraySlice(gaps.map { before[$0] }))
        let noiseAfter = Self.decibels(ArraySlice(gaps.map { after[$0] }))
        #expect(noiseAfter < noiseBefore - 15)
    }

    /// Without a microphone there is nothing to isolate, and the movie is left as it was.
    @Test func aRecordingWithoutAMicrophoneIsLeftAsItWas() async throws {
        let url = TestMedia.temporaryMovie()
        let scratch = url.deletingPathExtension().appendingPathExtension("voice.mov")
        defer { [url, scratch].forEach { try? FileManager.default.removeItem(at: $0) } }
        let writer = try RecordingWriter(
            url: url, format: nil, audio: RecordingAudio(system: true, microphone: nil), queue: DispatchSerialQueue(label: "test.voice")
        )
        var seconds = 0.0
        while seconds < 1 {
            await writer.appendAudio(TestMedia.audio(at: seconds), to: .systemAudio)
            seconds += 0.02
        }
        try await writer.finish(at: TestMedia.time(1))
        let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        #expect(try await VoiceIsolation.isolate(movieAt: url, using: scratch) == .noMicrophone)
        #expect(try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == modified)
        #expect(!FileManager.default.fileExists(atPath: scratch.path(percentEncoded: false)))
    }

    /// A draft left by a crash after its voice was isolated, before that was noted, is not isolated again: the movie
    /// carries the mark it was written with.
    @Test(.enabled(if: VoiceIsolation.isAvailable)) func aMovieIsIsolatedOnce() async throws {
        let (url, _) = try await Self.recordedMovie(seconds: 1)
        let scratch = url.deletingPathExtension().appendingPathExtension("voice.mov")
        defer { [url, scratch].forEach { try? FileManager.default.removeItem(at: $0) } }
        #expect(!(await VoiceIsolation.isMarkedIsolated(AVURLAsset(url: url))))
        #expect(try await VoiceIsolation.isolate(movieAt: url, using: scratch) == .isolated)
        #expect(await VoiceIsolation.isMarkedIsolated(AVURLAsset(url: url)))
        let isolated = try Data(contentsOf: url)
        #expect(try await VoiceIsolation.isolate(movieAt: url, using: scratch) == .alreadyIsolated)
        #expect(try Data(contentsOf: url) == isolated)
        #expect(!FileManager.default.fileExists(atPath: scratch.path(percentEncoded: false)))
    }
}
