import AVFoundation
import CoreMedia
import Foundation
import OMSCore
import Synchronization
import Testing
@testable import OMSRecording

@Suite(.serialized)
struct RecordingExportFailureTests {
    private func movie(audio: Bool) async throws -> URL {
        let raw = TestMedia.temporaryMovie()
        let writer = try TestMedia.writer(url: raw, audio: audio ? RecordingAudio(system: true, microphone: nil) : .none)
        for step in 0..<15 {
            let time = Double(step) / 5
            try await TestMedia.append(TestMedia.frame(at: time, gray: UInt8(40 + 10 * step)), to: writer)
            if audio {
                for tick in 0..<10 {
                    try await TestMedia.append(TestMedia.audio(at: time + Double(tick) / 50), to: .systemAudio, of: writer)
                }
            }
        }
        try await writer.finish(at: TestMedia.time(3))
        return raw
    }

    @Test(.serialized, arguments: [false, true])
    func failingToRenderALaterFrameStopsAllTracksAndPreservesHistory(audio: Bool) async throws {
        let store = HistoryStore(directory: FileManager.default.temporaryDirectory.appending(path: "\(UUID())"))
        let raw = try await movie(audio: audio), destination = TestMedia.temporaryMovie()
        defer { [raw, destination, store.directory].forEach { try? FileManager.default.removeItem(at: $0) } }
        let entry = try store.add(
            movingFileAt: raw, name: "Synthetic", kind: .recording, pixelWidth: 320, pixelHeight: 240, appName: nil, duration: 3
        )
        let source = store.fileURL(for: entry)
        let original = try Data(contentsOf: source)
        let attempts = Mutex(0), progress = Mutex<[Double]>([])
        let buffers = RecordingExportBuffers(bgra: { width, height, pool in
            let number = attempts.withLock { count in count += 1; return count }
            return number == 4 ? nil : RecordingExportBuffers().bgra(width, height, pool)
        })
        let task = Task {
            try await RecordingFinisher.export(
                source, to: destination, edits: .init(adjustments: .init(filter: .mono)),
                progress: { value in progress.withLock { $0.append(value) } }, buffers: buffers
            )
        }
        // A stalled audio input must not hold the failed video export open.
        let watchdog = Task {
            try await Task.sleep(for: .seconds(10))
            task.cancel()
        }
        defer { watchdog.cancel() }
        do {
            _ = try await task.value
            Issue.record("A movie was returned after the fourth frame failed")
        } catch RecordingFinisher.FinishError.writingFailed {
            #expect(attempts.withLock { $0 } == 4)
            #expect(progress.withLock { !$0.isEmpty && !$0.contains(1) })
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(try Data(contentsOf: source) == original)
        #expect(!store.hasOriginal(entry))
    }

    @Test func cancellingBeforeRegistrationCannotFeedTheWriter() async throws {
        let raw = try await movie(audio: false), destination = TestMedia.temporaryMovie()
        defer { [raw, destination].forEach { try? FileManager.default.removeItem(at: $0) } }
        let asset = AVURLAsset(url: raw)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil)
        writer.add(input)
        try #require(reader.startReading() && writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        defer { reader.cancelReading(); writer.cancelWriting() }
        let appended = Mutex(false)
        let pump = Pump(output: output, input: input, label: "test", onSample: { _ in appended.withLock { $0 = true } })
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await Pump.run([pump])
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!appended.withLock { $0 })
    }

    @Test func replayAndAudioOnlyExportsKeepTheirOwnSessionStarts() async throws {
        let raw = try await movie(audio: true), clip = TestMedia.temporaryMovie()
        let sound = clip.deletingPathExtension().appendingPathExtension("m4a")
        defer { [raw, clip, sound].forEach { try? FileManager.default.removeItem(at: $0) } }
        let replay = try await RecordingFinisher.finish(raw, to: clip, audio: .only([0]), volume: 0.5, keepingLast: 1.25)
        #expect(replay.hasAudio && abs(replay.duration - 1.25) < 0.01)
        #expect(abs(try await AVURLAsset(url: clip).load(.duration).seconds - 1.25) < 0.03)
        let audio = try await RecordingFinisher.finishSound(raw, to: sound)
        #expect(audio.hasAudio && abs(audio.duration - 3) < 0.03)
        let asset = AVURLAsset(url: sound)
        #expect(try await asset.loadTracks(withMediaType: .video).isEmpty)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
        #expect(abs(try await asset.load(.duration).seconds - 3) < 0.03)
    }
}
