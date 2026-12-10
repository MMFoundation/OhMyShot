import AVFoundation
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import Testing
@testable import OMSRecording

@Suite(.serialized)
struct ReplayBufferBenchmarks {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_REPLAY_BENCHMARK"] == "1"))
    func stillDisplayWithContinuousAudio() async throws {
        let format = RecordingFormat.choose(width: 320, height: 180, framesPerSecond: 60)
        let ring = try ReplayRingBuffer(format: format, maxDuration: 300)
        defer { ring.close() }
        let pixelBuffer = try #require(TestMedia.frame(at: 0, width: format.width, height: format.height, gray: 128).imageBuffer)
        for index in 0..<120 {
            ring.appendVideoFrame(pixelBuffer, presentationTime: CMTime(value: Int64(index), timescale: 60))
        }
        ring.flushPendingFrames()
        let retainedFrames = ring.stats().videoSampleCount
        #expect(retainedFrames > 0)

        let clock = ContinuousClock()
        let duration = CMTime(value: 480, timescale: 48_000)
        let ingestion = clock.measure {
            for index in 0..<45_000 {
                let pts = CMTime(value: Int64(index) * 480, timescale: 48_000)
                let value = UInt8(truncatingIfNeeded: index)
                for (track, channels) in [(RecordingWriter.Track.systemAudio, 2), (.microphone, 1)] {
                    ring.appendAudioChunk(.init(
                        pts: pts, duration: duration, frameCount: 480, sampleRate: 48_000, channels: channels,
                        data: Data(repeating: value, count: 480 * channels * 2)
                    ), to: track)
                }
            }
        }
        print("REPLAY_BENCH frames=\(retainedFrames) ingest=\(ingestion) peak_MiB=\(peakMiB)")

        let file = FileManager.default.temporaryDirectory.appending(path: "replay-benchmark-\(UUID()).mov")
        defer { try? FileManager.default.removeItem(at: file) }
        let now = CMTime(value: 450, timescale: 1)
        for seconds in [5, 300] {
            let start = clock.now
            let outcome = try await ring.export(to: file, duration: Double(seconds), now: now)
            print("REPLAY_BENCH slice_s=\(seconds) export=\(start.duration(to: clock.now)) peak_MiB=\(peakMiB)")
            #expect(outcome.duration == Double(seconds))
            #expect(outcome.audioTracks == [.systemAudio, .microphone])
            let asset = AVURLAsset(url: file)
            #expect(try await asset.loadTracks(withMediaType: .audio).count == 2)
            #expect(try await asset.load(.duration).seconds == Double(seconds))
        }
    }

    private var peakMiB: Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Int(usage.ru_maxrss) / 1_048_576
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_REPLAY_BENCHMARK"] == "1"))
    func livePCMIngestion() throws {
        let inputs = (0..<3000).map { index in
            let seconds = Double(index) / 100
            return (TestMedia.audio(at: seconds, frames: 480), TestMedia.audio(at: seconds, frames: 480, channels: 1))
        }
        let format = RecordingFormat.choose(width: 320, height: 180, framesPerSecond: 60)
        var runs: [Duration] = []
        for _ in 0..<5 {
            let ring = try ReplayRingBuffer(format: format, maxDuration: 30)
            defer { ring.close() }
            runs.append(ContinuousClock().measure {
                for (system, mic) in inputs {
                    ring.appendAudio(system, to: .systemAudio)
                    ring.appendAudio(mic, to: .microphone)
                }
            })
            #expect(ring.stats().estimatedBytes == inputs.count * 480 * 3 * 2)
            #expect(ring.takeMicrophoneLevel() > 0)
        }
        print("REPLAY_BENCH callbacks=6000 live_pcm_median=\(runs.sorted()[2])")
    }
}
