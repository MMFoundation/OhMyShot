import AVFoundation
import Foundation
import Testing
@testable import OMSStudio

/// One at a time, as the export tests are: each makes and encodes movies.
@Suite(.serialized)
struct StudioSoundTests {
    /// A movie of `seconds` at 30 fps, 320 × 200, its gray stepping up each second, with an AAC track for each of
    /// `sounds`: its channels and how loud its 440 Hz tone is (0 is silence). The recorder writes the system's sound
    /// in stereo first, then the microphone in mono. The track at `muLawTrack` is µ-law instead, which the recorder
    /// never writes and an M4A can't hold.
    static func movie(
        seconds: Double, sounds: [(channels: Int, loudness: Float)], muLawTrack: Int? = nil, microphoneStartFrame: Int = 0
    ) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "OMSStudioSoundTests-\(UUID().uuidString).mov")
        return try await StudioTestMedia.write(to: url, as: .mov) { writer in
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 200,
            ])
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320,
                kCVPixelBufferHeightKey as String: 200,
            ])
            // Taken as it comes, as the recorder's are: a writer waiting to interleave tracks fed one after another
            // would wait on each other.
            video.expectsMediaDataInRealTime = true
            try #require(writer.canAdd(video))
            writer.add(video)
            let audio = try sounds.enumerated().map { index, sound in
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: index == muLawTrack ? [
                    AVFormatIDKey: kAudioFormatULaw, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: sound.channels,
                ] : [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: sound.channels, AVEncoderBitRateKey: 64_000 * sound.channels,
                ])
                input.expectsMediaDataInRealTime = true
                try #require(writer.canAdd(input))
                writer.add(input)
                return input
            }
            try StudioTestMedia.start(writer)
            let pool = try #require(adaptor.pixelBufferPool)
            let deadline = ContinuousClock.now + .seconds(30)
            for frame in 0..<Int(seconds * 30) {
                try await StudioTestMedia.waitUntilReady(video, writer: writer, deadline: min(deadline, .now + .seconds(5)))
                let pixels = try StudioTestMedia.frame(in: pool) { base, row in
                    memset(base, Int32(60 + frame / 30 * 40), row * 200)
                }
                let time = CMTime(value: CMTimeValue(frame), timescale: 30)
                try StudioTestMedia.checkAppend(adaptor.append(pixels, withPresentationTime: time), writer: writer)
                // One thirtieth of a second of sound alongside this frame.
                for (input, sound) in zip(audio, sounds) where sound.channels != 1 || frame >= microphoneStartFrame {
                    try await StudioTestMedia.waitUntilReady(input, writer: writer, deadline: min(deadline, .now + .seconds(5)))
                    let sample = try studioSineAudioSample(
                        at: frame * 1600, frames: 1600, channels: sound.channels, sampleRate: 48_000, amplitude: sound.loudness
                    )
                    try StudioTestMedia.checkAppend(input.append(sample), writer: writer)
                }
            }
            video.markAsFinished()
            audio.forEach { $0.markAsFinished() }
        }
    }

    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "OMSStudioSoundTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func soundSources(in folder: URL) -> [StudioComposition.SoundSource] {
        StudioSound.files(in: folder).map { StudioComposition.SoundSource(sound: $0.sound, asset: AVURLAsset(url: $0.url)) }
    }

    static func renderer(_ project: StudioProject, duration: Double) -> StudioRenderer {
        StudioRenderer(
            telemetry: StudioTelemetry(width: 160, height: 100, pixelsPerPoint: 2), project: project, duration: duration,
            recordingSize: CGSize(width: 320, height: 200), background: nil
        )
    }

    /// The channels of each of the movie's audio tracks, and its length.
    static func audio(of url: URL) async throws -> [(channels: Int, seconds: Double)] {
        var tracks: [(Int, Double)] = []
        let asset = AVURLAsset(url: url)
        defer { withExtendedLifetime(asset) {} }
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let description = try await track.load(.formatDescriptions).first
            let channels = description.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame } ?? 0
            tracks.append((Int(channels), try await track.load(.timeRange).duration.seconds))
        }
        return tracks
    }

    /// RMS across every channel. An absent track, a failed read and a successful silent decode are distinct.
    private static func loudness(of url: URL, seconds: Double) async throws -> Double? {
        guard let audio = try await decodedAudio(of: url) else { return nil }
        return try rms(audio.values, channels: audio.channels, seconds: seconds)
    }

    private static func rms(_ values: [Float], channels: Int, seconds: Double) throws -> Double {
        guard channels > 0, !values.isEmpty, values.count.isMultiple(of: channels),
              abs(Double(values.count / channels) / 48_000 - seconds) < 0.1 else {
            throw StudioError.readingFailed("Unexpected decoded frame count")
        }
        return (values.reduce(0) { $0 + Double($1 * $1) } / Double(values.count)).squareRoot()
    }

    /// Pitch and timing probes use one sample per frame, from the first channel only.
    static func samples(of url: URL) async throws -> [Float]? {
        guard let audio = try await decodedAudio(of: url) else { return nil }
        return stride(from: 0, to: audio.values.count, by: audio.channels).map { audio.values[$0] }
    }

    private static func decodedAudio(of url: URL) async throws -> (values: [Float], channels: Int)? {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        try #require(reader.canAdd(output))
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? StudioError.readingFailed("Audio reader did not start") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var values: [Float] = []
        var channels = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let block = try #require(CMSampleBufferGetDataBuffer(sample))
            let format = try #require(sample.formatDescription.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee })
            let count = Int(format.mChannelsPerFrame)
            try #require(count > 0 && (channels == 0 || channels == count))
            channels = count
            let length = CMBlockBufferGetDataLength(block)
            let frameBytes = channels * MemoryLayout<Float>.stride
            try #require(length > 0 && length.isMultiple(of: frameBytes) && length / frameBytes == sample.numSamples)
            var decoded = [Float](repeating: 0, count: length / MemoryLayout<Float>.stride)
            let status = try decoded.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: try #require(bytes.baseAddress))
            }
            try #require(status == kCMBlockBufferNoErr)
            values.append(contentsOf: decoded)
        }
        guard reader.status == .completed, !values.isEmpty else {
            throw reader.error ?? StudioError.readingFailed("Audio track did not decode completely")
        }
        return (values, channels)
    }

    @Test func silenceRequiresCompleteSamplesAndIncludesTheRightChannel() throws {
        #expect(throws: StudioError.self) { try Self.rms([], channels: 2, seconds: 1) }
        #expect(throws: StudioError.self) { try Self.rms([0, 0], channels: 2, seconds: 1) }
        var samples = [Float](repeating: 0, count: 48_000 * 2)
        #expect(try Self.rms(samples, channels: 2, seconds: 1) == 0)
        for index in stride(from: 1, to: samples.count, by: 2) { samples[index] = 0.5 }
        #expect(try Self.rms(samples, channels: 2, seconds: 1) > 0.3)
    }

    static func exported(_ composition: StudioComposition) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "OMSStudioSoundTests-\(UUID().uuidString).mp4")
        _ = try await StudioExporter.export(composition, to: url)
        return url
    }

    // MARK: Keeping the sounds apart

    @Test func theSoundsAreToldApartByTheirChannels() {
        #expect(StudioSound.sounds(ofTracksWithChannels: []) == [])
        #expect(StudioSound.sounds(ofTracksWithChannels: [2]) == [.system])
        #expect(StudioSound.sounds(ofTracksWithChannels: [1]) == [.microphone])
        #expect(StudioSound.sounds(ofTracksWithChannels: [2, 1]) == [.system, .microphone])
        #expect(StudioSound.sounds(ofTracksWithChannels: [2, 1, 1]) == nil)
    }

    @Test func aRecordingKeepsEachOfItsSoundsInAFileOfItsOwn() async throws {
        let movie = try await Self.movie(seconds: 2, sounds: [(2, 0.2), (1, 0.2)])
        defer { try? FileManager.default.removeItem(at: movie) }
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let kept = try await StudioSound.keep(from: movie, in: folder)

        #expect(kept == [.system, .microphone])
        #expect(StudioSound.areKept(in: folder))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
        // Nothing half written is left beside them.
        #expect(names == [StudioFiles.microphone, StudioFiles.systemAudio])
        let system = try await Self.audio(of: folder.appending(path: StudioFiles.systemAudio))
        let microphone = try await Self.audio(of: folder.appending(path: StudioFiles.microphone))
        #expect(system.count == 1 && system[0].channels == 2 && abs(system[0].seconds - 2) < 0.1)
        #expect(microphone.count == 1 && microphone[0].channels == 1 && abs(microphone[0].seconds - 2) < 0.1)
    }

    @Test func aRecordingOfOneSoundKeepsThatOneAndOneWithoutSoundKeepsNone() async throws {
        let microphoneOnly = try await Self.movie(seconds: 1, sounds: [(1, 0.2)])
        defer { try? FileManager.default.removeItem(at: microphoneOnly) }
        let silent = try await Self.movie(seconds: 1, sounds: [])
        defer { try? FileManager.default.removeItem(at: silent) }
        let first = try Self.folder()
        defer { try? FileManager.default.removeItem(at: first) }
        let second = try Self.folder()
        defer { try? FileManager.default.removeItem(at: second) }

        #expect(try await StudioSound.keep(from: microphoneOnly, in: first) == [.microphone])
        #expect(StudioSound.files(in: first).map(\.sound) == [.microphone])
        #expect(try await StudioSound.keep(from: silent, in: second) == [])
        #expect(!StudioSound.areKept(in: second))
        #expect(try FileManager.default.contentsOfDirectory(atPath: second.path(percentEncoded: false)).isEmpty)
    }

    @Test func aLateMicrophoneStaysInStepWithTheSystemSound() async throws {
        let movie = try await Self.movie(seconds: 2, sounds: [(2, 0.1), (1, 0.3)], microphoneStartFrame: 30)
        defer { try? FileManager.default.removeItem(at: movie) }
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await StudioSound.keep(from: movie, in: folder)
        #expect(await StudioSound.areKept(in: folder, matching: movie))
        let system = await StudioWaveform.extract(from: folder.appending(path: StudioFiles.systemAudio), binCount: 8, duration: 2)
        let mic = await StudioWaveform.extract(from: folder.appending(path: StudioFiles.microphone), binCount: 8, duration: 2)
        #expect(system.count == 8 && system.allSatisfy { $0 > 0.5 })
        #expect(mic.count == 8 && mic.prefix(3).allSatisfy { $0 == 0 } && mic.suffix(4).allSatisfy { $0 > 0.5 })
    }

    @Test func aSoundThatCantBeKeptKeepsNoneApart() async throws {
        // The microphone in a form an M4A can't hold as it is: the system's sound, kept first, must not stay alone.
        let movie = try await Self.movie(seconds: 1, sounds: [(2, 0.2), (1, 0.2)], muLawTrack: 1)
        defer { try? FileManager.default.removeItem(at: movie) }
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }

        await #expect(throws: StudioError.self) { try await StudioSound.keep(from: movie, in: folder) }
        #expect(!StudioSound.areKept(in: folder))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).isEmpty)
    }

    @Test func interruptedPublicationUsesTheMixedMovieUntilThePairIsRepaired() async throws {
        let fm = FileManager.default
        let movie = try await Self.movie(seconds: 1, sounds: [(2, 0.1), (1, 0.3)])
        defer { try? FileManager.default.removeItem(at: movie) }
        let folder = try Self.folder()
        defer { try? fm.removeItem(at: folder) }
        let microphone = folder.appending(path: StudioFiles.microphone)
        try fm.createDirectory(at: microphone, withIntermediateDirectories: false)
        let sentinel = microphone.appending(path: "keep")
        try Data([42]).write(to: sentinel)
        await #expect(throws: CocoaError.self) { try await StudioSound.keep(from: movie, in: folder) }
        #expect(try Data(contentsOf: sentinel) == Data([42]))
        try fm.removeItem(at: microphone)
        #expect(!StudioSound.areKept(in: folder))
        #expect(!(await StudioSound.areKept(in: folder, matching: movie)))
        #expect(StudioSound.files(in: folder).isEmpty)
        let telemetry = StudioTelemetry(width: 320, height: 200, pixelsPerPoint: 1)
        try JSONEncoder().encode(telemetry).write(to: folder.appending(path: StudioFiles.telemetry))
        let package = folder.appending(path: "safe.omsstudio")
        try StudioPackage.export(sourceMovie: movie, studioFolder: folder, project: StudioProject(), to: package)
        #expect(!fm.fileExists(atPath: package.appending(path: StudioFiles.systemAudio).path))
        #expect(!fm.fileExists(atPath: package.appending(path: StudioFiles.microphone).path))
        #expect(try await StudioSound.keep(from: movie, in: folder) == [.system, .microphone])
        #expect(await StudioSound.areKept(in: folder, matching: movie))
        #expect(StudioSound.files(in: folder).map(\.sound) == [.system, .microphone])
        try Data().write(to: microphone)
        #expect(!StudioSound.areKept(in: folder))
        #expect(!(await StudioSound.areKept(in: folder, matching: movie)))
    }

    @Test func recoveryDistinguishesASingleSoundFromAnOlderInterruptedPair() async throws {
        let single = try await Self.movie(seconds: 1, sounds: [(2, 0.1)])
        defer { try? FileManager.default.removeItem(at: single) }
        let pair = try await Self.movie(seconds: 1, sounds: [(2, 0.1), (1, 0.3)])
        defer { try? FileManager.default.removeItem(at: pair) }
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await StudioSound.keep(from: single, in: folder)
        #expect(StudioSound.areKept(in: folder))
        #expect(await StudioSound.areKept(in: folder, matching: single))
        #expect(!(await StudioSound.areKept(in: folder, matching: pair)))
        let orphan = folder.appending(path: ".\(UUID()).m4a")
        try Data([1]).write(to: orphan)
        #expect(!StudioSound.areKept(in: folder))
        _ = try await StudioSound.keep(from: pair, in: folder)
        #expect(await StudioSound.areKept(in: folder, matching: pair))
        #expect(try Data(contentsOf: orphan) == Data([1]))
    }

    // MARK: Playing them

    @Test func theMovieCutsEachSoundAsItCutsThePicture() async throws {
        let movie = try await Self.movie(seconds: 2, sounds: [(2, 0.2), (1, 0.2)])
        defer { try? FileManager.default.removeItem(at: movie) }
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await StudioSound.keep(from: movie, in: folder)
        let sounds = Self.soundSources(in: folder)

        let apart = try await StudioComposition.make(
            source: AVURLAsset(url: movie), renderer: Self.renderer(StudioProject(), duration: 2), cuts: [0.5...1], sounds: sounds
        )
        #expect(apart.sounds == [.system, .microphone])
        let tracks = try await apart.asset.loadTracks(withMediaType: .audio)
        #expect(tracks.count == 2)
        for track in tracks {
            #expect(abs(try await track.load(.timeRange).duration.seconds - 1.5) < 0.05)
        }

        // Without them, the recording's own sound plays, as one.
        let asOne = try await StudioComposition.make(source: AVURLAsset(url: movie), renderer: Self.renderer(StudioProject(), duration: 2), cuts: [])
        #expect(asOne.sounds == [.recorded])
        let silent = try await Self.movie(seconds: 1, sounds: [])
        defer { try? FileManager.default.removeItem(at: silent) }
        let none = try await StudioComposition.make(source: AVURLAsset(url: silent), renderer: Self.renderer(StudioProject(), duration: 1), cuts: [])
        #expect(none.sounds.isEmpty)
    }

    @Test func eachSoundPlaysAsLoudAsTheProjectSetsIt() async throws {
        let movie = try await Self.movie(seconds: 1, sounds: [(2, 0.2), (1, 0.2)])
        defer { try? FileManager.default.removeItem(at: movie) }
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await StudioSound.keep(from: movie, in: folder)
        let sounds = Self.soundSources(in: folder)
        let composition = try await StudioComposition.make(
            source: AVURLAsset(url: movie), renderer: Self.renderer(StudioProject(), duration: 1), cuts: [], sounds: sounds
        )

        // As recorded, no mix is needed.
        #expect(composition.audioMix(for: StudioProject.Audio()) == nil)
        var audio = StudioProject.Audio()
        audio.system.volume = 0.5
        audio.microphone.isMuted = true
        let mix = try #require(composition.audioMix(for: audio))
        func volume(of sound: StudioSound) -> Float? {
            guard let id = composition.audioTracks.first(where: { $0.sound == sound })?.trackID,
                  let parameters = mix.inputParameters.first(where: { $0.trackID == id })
            else { return nil }
            return StudioProductivityTests.volumeAt(0, in: parameters)
        }
        #expect(volume(of: .system) == 0.5)
        #expect(volume(of: .microphone) == 0)
    }

    @Test func theExportPlaysEachSoundAsSetAndLeavesSoundOutWhenAllIsMuted() async throws {
        // The system's sound a tone, the microphone silent: what the movie plays is the system's sound alone.
        let movie = try await Self.movie(seconds: 2, sounds: [(2, 0.3), (1, 0)])
        defer { try? FileManager.default.removeItem(at: movie) }
        let folder = try Self.folder()
        var made: [URL] = []
        defer { ([folder] + made).forEach { try? FileManager.default.removeItem(at: $0) } }
        _ = try await StudioSound.keep(from: movie, in: folder)
        let sounds = Self.soundSources(in: folder)
        func export(_ audio: StudioProject.Audio) async throws -> URL {
            var project = StudioProject()
            project.audio = audio
            let composition = try await StudioComposition.make(
                source: AVURLAsset(url: movie), renderer: Self.renderer(project, duration: 2), cuts: [], sounds: sounds
            )
            let url = try await Self.exported(composition)
            made.append(url)
            return url
        }

        let full = try #require(try await Self.loudness(of: try await export(StudioProject.Audio()), seconds: 2))
        var half = StudioProject.Audio()
        half.system.volume = 0.5
        let halfLoudness = try #require(try await Self.loudness(of: try await export(half), seconds: 2))
        var systemMuted = StudioProject.Audio()
        systemMuted.system.isMuted = true
        let mutedLoudness = try #require(try await Self.loudness(of: try await export(systemMuted), seconds: 2))
        var allMuted = StudioProject.Audio()
        allMuted.system.isMuted = true
        allMuted.microphone.volume = 0

        #expect(full > 0.1)
        #expect((0.4...0.6).contains(halfLoudness / full))
        // The microphone, silent, is all that plays.
        #expect(mutedLoudness < 0.01)
        // Nothing to hear: no sound at all.
        let withoutSound = try await export(allMuted)
        #expect(try await Self.audio(of: withoutSound).isEmpty)
        #expect(try await Self.loudness(of: withoutSound, seconds: 2) == nil)
    }

    // MARK: Keeping the project

    @Test func aProjectFromBeforeSoundsWereSetPlaysThemAsRecorded() throws {
        let old = try JSONDecoder().decode(StudioProject.self, from: Data(#"{"padding": 0.1}"#.utf8))
        #expect(old.audio == StudioProject.Audio())
        #expect(old.audio[.system].gain == 1 && old.audio[.recorded].gain == 1)

        var project = StudioProject()
        project.audio.microphone.isMuted = true
        project.audio.system.volume = 0.4
        let read = try JSONDecoder().decode(StudioProject.self, from: JSONEncoder().encode(project))
        #expect(read.audio == project.audio)
        #expect(read.audio[.microphone].gain == 0 && read.audio[.system].gain == 0.4)
    }
}
