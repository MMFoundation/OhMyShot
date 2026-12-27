import AVFoundation
import CoreMedia
import Foundation
import OMSCore
import ScreenCaptureKit
import Testing
@testable import OMSRecording

/// Recordings of sound alone: what the Mac plays, the microphone, or both, with no picture, kept as an M4A.
struct SoundRecordingTests {
    private static func soundWriter(url: URL, audio: RecordingAudio) throws -> RecordingWriter {
        try RecordingWriter(url: url, format: nil, audio: audio, queue: DispatchSerialQueue(label: "test.sound"))
    }

    /// Sound in 20 ms buffers from `from` up to `to` seconds, on each track `audio` records.
    private static func appendSound(_ audio: RecordingAudio, from: Double, to: Double, to writer: RecordingWriter) async throws {
        var seconds = from
        while seconds < to - 0.0001 {
            if audio.system { try await TestMedia.append(TestMedia.audio(at: seconds), to: .systemAudio, of: writer) }
            if audio.microphone != nil { try await TestMedia.append(TestMedia.audio(at: seconds, channels: 1), to: .microphone, of: writer) }
            seconds += 0.02
        }
    }

    private static func record(_ audio: RecordingAudio) async throws -> URL {
        let url = TestMedia.temporaryMovie()
        let writer = try soundWriter(url: url, audio: audio)
        try await appendSound(audio, from: 0, to: 2, to: writer)
        try await writer.finish(at: TestMedia.time(2))
        return url
    }

    @Test func soundAloneBeginsAtItsFirstSoundAndHasNoPicture() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let audio = RecordingAudio(system: true, microphone: .systemDefault)
        let writer = try Self.soundWriter(url: url, audio: audio)
        try await Self.appendSound(audio, from: 0.5, to: 2.5, to: writer)
        let statistics = try await writer.finish(at: TestMedia.time(2.5))
        #expect(statistics.start == TestMedia.time(0.5))
        #expect(abs(statistics.duration.seconds - 2) < 0.01)
        #expect(statistics.framesWritten == 0)
        #expect(statistics.audioBuffersWritten == 100)
        #expect(statistics.microphoneBuffersWritten == 100)
        let asset = AVURLAsset(url: url)
        #expect(try await asset.loadTracks(withMediaType: .video).isEmpty)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 2)
        #expect(abs(try await asset.load(.duration).seconds - 2) < 0.03)
    }

    @Test func soundAloneLeavesItsPausesOut() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let audio = RecordingAudio(system: false, microphone: .systemDefault)
        let writer = try Self.soundWriter(url: url, audio: audio)
        try await Self.appendSound(audio, from: 0, to: 1, to: writer)
        await writer.pause(at: TestMedia.time(1))
        try await Self.appendSound(audio, from: 1, to: 2, to: writer)
        await writer.resume(at: TestMedia.time(2))
        try await Self.appendSound(audio, from: 2, to: 3, to: writer)
        let statistics = try await writer.finish(at: TestMedia.time(3))
        #expect(abs(statistics.duration.seconds - 2) < 0.01)
        #expect(statistics.pauses == [CMTimeRange(start: TestMedia.time(1), end: TestMedia.time(2))])
        #expect(abs(try await AVURLAsset(url: url).load(.duration).seconds - 2) < 0.03)
    }

    /// Paused before any sound came, nothing is cut out: the movie begins with the first sound after it.
    @Test func soundAlonePausedBeforeItsFirstSoundBeginsAfterThePause() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let audio = RecordingAudio(system: true, microphone: nil)
        let writer = try Self.soundWriter(url: url, audio: audio)
        await writer.pause(at: TestMedia.time(0))
        try await Self.appendSound(audio, from: 0, to: 1, to: writer)
        await writer.resume(at: TestMedia.time(1))
        try await Self.appendSound(audio, from: 1, to: 2, to: writer)
        let statistics = try await writer.finish(at: TestMedia.time(2))
        #expect(statistics.start == TestMedia.time(1))
        #expect(statistics.pauses.isEmpty)
        #expect(abs(statistics.duration.seconds - 1) < 0.01)
    }

    @Test func soundAloneWithNoSoundKeepsNothing() async throws {
        let url = TestMedia.temporaryMovie()
        let writer = try Self.soundWriter(url: url, audio: RecordingAudio(system: true, microphone: nil))
        await #expect(throws: RecordingWriter.WriterError.noFrames) {
            try await writer.finish(at: TestMedia.time(1))
        }
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    @Test func aWriterHasAPictureOrSound() {
        #expect(throws: RecordingWriter.WriterError.self) {
            try Self.soundWriter(url: TestMedia.temporaryMovie(), audio: .none)
        }
    }

    @Test func soundAloneIsKeptAsAnM4AWithOneTrack() async throws {
        let cases: [(RecordingAudio, UInt32)] = [
            (RecordingAudio(system: false, microphone: .systemDefault), 1),
            (RecordingAudio(system: true, microphone: nil), 2),
            (RecordingAudio(system: true, microphone: .systemDefault), 2),
        ]
        for (audio, channels) in cases {
            let source = try await Self.record(audio)
            let destination = source.deletingPathExtension().appendingPathExtension("m4a")
            defer { [source, destination].forEach { try? FileManager.default.removeItem(at: $0) } }
            let kept = try await RecordingFinisher.finishSound(source, to: destination)
            #expect(kept.url == destination)
            #expect(kept.hasAudio)
            #expect(kept.pixelWidth == 0 && kept.pixelHeight == 0)
            #expect(abs(kept.duration - 2) < 0.05)
            #expect(kept.byteCount > 0)
            let asset = AVURLAsset(url: destination)
            #expect(try await asset.loadTracks(withMediaType: .video).isEmpty)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            #expect(tracks.count == 1)
            let format = try #require(try await tracks.first?.load(.formatDescriptions).first)
            #expect(CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mChannelsPerFrame == channels)
            #expect(CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mFormatID == kAudioFormatMPEG4AAC)
            #expect(abs(try await asset.load(.duration).seconds - 2) < 0.05)
        }
    }

    @Test func aMovieWithoutSoundIsNoSound() async throws {
        let source = try await TestMedia.movie(of: TestMedia.frame(at: 0))
        let destination = source.deletingPathExtension().appendingPathExtension("m4a")
        defer { [source, destination].forEach { try? FileManager.default.removeItem(at: $0) } }
        await #expect(throws: RecordingFinisher.FinishError.noAudio) {
            try await RecordingFinisher.finishSound(source, to: destination)
        }
    }

    /// A draft of sound alone is readable by its sound, so recovery keeps it, and never prunes it as unreadable.
    @Test func aDraftOfSoundAloneIsReadableByItsSound() async throws {
        let url = try await Self.record(RecordingAudio(system: false, microphone: .systemDefault))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(await RecordingDrafts.hasReadableAudio(at: url))
        #expect(!(await RecordingDrafts.hasReadableVideo(at: url)))
    }

    @Test(arguments: [false, true]) func oldSoundDraftWithMissingOrDamagedRecordIsRecoverable(damaged: Bool) async throws {
        let drafts = RecordingDrafts(directory: FileManager.default.temporaryDirectory.appending(path: "SoundRecovery-\(UUID())"))
        defer { try? FileManager.default.removeItem(at: drafts.directory) }
        let old = Date.now.addingTimeInterval(-8 * 86_400)
        let draft = try drafts.create(.init(startedAt: old, appName: nil, output: .audio))
        let source = try await Self.record(RecordingAudio(system: true, microphone: nil))
        defer { try? FileManager.default.removeItem(at: source) }
        try FileManager.default.moveItem(at: source, to: draft.movieURL)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: draft.movieURL.path(percentEncoded: false))
        let record = draft.movieURL.deletingPathExtension().appendingPathExtension("json")
        if damaged { try Data("{".utf8).write(to: record) } else { try FileManager.default.removeItem(at: record) }

        let orphan = try #require(drafts.leftovers().first)
        #expect(orphan.info == nil)
        #expect(await orphan.resolvedOutput() == .audio)
        #expect(!(await drafts.pruneIfExpiredAndUnreadable(orphan)))
        let sound = try await RecordingFinisher.finishSound(orphan.movieURL, to: drafts.directory.appending(path: "recovered.m4a"))
        #expect(sound.hasAudio && sound.duration > 1.9)
    }

    @MainActor
    @Test func soundAloneAsksTheStreamForItsSoundAndTheSmallestPictures() {
        let both = ScreenRecorder.soundConfiguration(for: RecordingAudio(system: true, microphone: .device("mic-1")))
        #expect(both.capturesAudio)
        #expect(both.captureMicrophone)
        #expect(both.microphoneCaptureDeviceID == "mic-1")
        #expect(both.excludesCurrentProcessAudio)
        #expect(both.sampleRate == 48_000)
        #expect(both.width == 2 && both.height == 2)
        #expect(both.minimumFrameInterval == CMTime(value: 1, timescale: 1))
        #expect(!both.showsCursor)
        let microphone = ScreenRecorder.soundConfiguration(for: RecordingAudio(system: false, microphone: .systemDefault))
        #expect(!microphone.capturesAudio)
        #expect(microphone.captureMicrophone)
        #expect(microphone.microphoneCaptureDeviceID == nil)
        let system = ScreenRecorder.soundConfiguration(for: RecordingAudio(system: true, microphone: nil))
        #expect(system.capturesAudio)
        #expect(!system.captureMicrophone)
    }

    /// Recording sound alone, the stream's pictures never reach the movie.
    @MainActor
    @Test func soundAloneThrowsThePicturesAway() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let audio = RecordingAudio(system: true, microphone: nil)
        let recorder = try ScreenRecorder(soundOf: audio, filter: SCContentFilter(), movieURL: url)
        #expect(recorder.writer.format == nil)
        #expect(!(await recorder.writer.isReadyForFrame))
        await recorder.writer.appendFrame(TestMedia.frame(at: 0))
        try await Self.appendSound(audio, from: 0, to: 1, to: recorder.writer)
        let statistics = try await recorder.writer.finish(at: TestMedia.time(1))
        #expect(statistics.framesWritten == 0)
        #expect(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).isEmpty)
    }
}
