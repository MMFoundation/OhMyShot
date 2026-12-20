import AVFoundation
import CoreMedia
import Foundation
import Testing
import VideoToolbox
@testable import OMSRecording

@Suite(.serialized)
struct ScreenVideoEncoderTests {
    @Test func onlyHighRateBiPlanarScreensUseDirectEncoding() {
        let fullHD = RecordingFormat.choose(width: 1920, height: 1080, framesPerSecond: 60)
        let tall = RecordingFormat.choose(width: 1080, height: 1920, framesPerSecond: 60)
        let retina = RecordingFormat.choose(width: 3840, height: 2160, framesPerSecond: 60)
        let slower = RecordingFormat.choose(width: 1920, height: 1080, framesPerSecond: 30)
        #expect(ScreenVideoEncoder.supports(fullHD, showsClicks: false))
        #expect(ScreenVideoEncoder.supports(tall, showsClicks: false))
        #expect(!ScreenVideoEncoder.supports(fullHD, showsClicks: true))
        #expect(!ScreenVideoEncoder.supports(retina, showsClicks: false))
        #expect(!ScreenVideoEncoder.supports(slower, showsClicks: false))
    }

    @Test func theGeneralWriterKeepsTheCameraAndImportedMediaPath() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url, framesPerSecond: 60)
        #expect(await !writer.usesDirectEncoder)
        await writer.cancel()
    }

    @Test func failedOrDroppedPacketsCannotBeReportedAsDrained() throws {
        let failures: [(OSStatus, VTEncodeInfoFlags)] = [(-1, []), (noErr, .frameDropped), (noErr, [])]
        for (code, flags) in failures {
            let output = EncodedVideoOutput(input: AVAssetWriterInput(mediaType: .video, outputSettings: nil))
            output.willEncode()
            output.receive(code, flags, nil)
            let reason = try #require(output.error)
            #expect(!output.ready)
            #expect(throws: RecordingWriter.WriterError.writerFailed(reason)) { try output.drained() }
            output.close()
            output.receive(noErr, [], nil)
            #expect(output.error == reason)
        }
    }

    @Test func callbacksAfterCancellationCannotReopenTheOutput() throws {
        let output = EncodedVideoOutput(input: AVAssetWriterInput(mediaType: .video, outputSettings: nil))
        output.willEncode()
        output.close()
        output.receive(-1, [], nil)
        #expect(output.error == nil)
        #expect(!output.ready)
    }

    @Test func directEncodingKeepsTimingAcrossAPauseAndTheLastStillFrame() async throws {
        for codec in [RecordingFormat.Codec.h264, .hevc] {
            let url = TestMedia.temporaryMovie()
            defer { try? FileManager.default.removeItem(at: url) }
            let format = RecordingFormat(codec: codec, width: 1920, height: 1080, framesPerSecond: 60)
            let writer = try RecordingWriter(
                url: url, format: format, audio: .init(system: true, microphone: nil),
                queue: DispatchSerialQueue(label: "test.recording.screen"), encodeScreenDirectly: true
            )
            #expect(await writer.usesDirectEncoder)
            for i in 0..<12 {
                let time = Double(i) / 60
                try await TestMedia.append(TestMedia.frame(at: time, width: 1920, height: 1080), to: writer)
                try await TestMedia.append(TestMedia.audio(at: time, frames: 800), to: .systemAudio, of: writer)
            }
            await writer.pause(at: TestMedia.time(0.2))
            try await TestMedia.append(TestMedia.frame(at: 0.3, width: 1920, height: 1080, gray: 90), to: writer)
            await writer.resume(at: TestMedia.time(1.2))
            try await TestMedia.append(TestMedia.frame(at: 1.3, width: 1920, height: 1080, gray: 220), to: writer)
            let stats = try await writer.finish(at: TestMedia.time(3))
            #expect(stats.framesWritten == 14)
            #expect(stats.framesRepeated == 1)
            #expect(stats.framesDropped == 0)
            #expect(stats.audioBuffersWritten == 12)
            #expect(stats.framesWhilePaused == 1)
            #expect(try await TestMedia.frameCount(of: url) == stats.framesWritten + stats.framesRepeated)
            let timing = try await TestMedia.timing(of: url)
            #expect(abs(timing.duration - 2) < 0.01)
            #expect(abs(timing.video.upperBound - 2) < 0.02)
            let asset = AVURLAsset(url: url)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let size = try await track.load(.naturalSize)
            #expect(size == CGSize(width: 1920, height: 1080))
            let description = try #require(try await track.load(.formatDescriptions).first)
            let expected = codec == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC
            #expect(CMFormatDescriptionGetMediaSubType(description) == expected)
        }
    }

    @Test func cancelDiscardsPendingCallbacksAndRemovesTheFile() async throws {
        for count in [0, 1, 5] {
            let url = TestMedia.temporaryMovie()
            defer { try? FileManager.default.removeItem(at: url) }
            let format = RecordingFormat.choose(width: 320, height: 240, framesPerSecond: 60)
            let writer = try RecordingWriter(
                url: url, format: format, audio: .none,
                queue: DispatchSerialQueue(label: "test.recording.cancel"), encodeScreenDirectly: true
            )
            for i in 0..<count {
                await writer.appendFrame(TestMedia.frame(at: Double(i) / 60))
            }
            await writer.cancel()
            await writer.cancel()
            await writer.appendFrame(TestMedia.frame(at: 1))
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }
}
