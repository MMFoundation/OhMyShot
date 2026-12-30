import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import OMSCore
import Testing
@testable import OMSRecording

@Suite(.serialized)
struct CaptionRenderingTests {
    @Test func aPreviewOnlyCaptionCannotBeWritten() async throws {
        var style = RecordingCaptionSettings()
        style.enabled = true
        let url = TestMedia.temporaryMP4()
        let source = try await TestMedia.recording(seconds: 1, audio: false)
        defer { for file in [source, url] { try? FileManager.default.removeItem(at: file) } }
        let cues = [RecordingCaption(start: 0, end: 1, text: "Private", box: style.placement)]
        await #expect(throws: (any Error).self) {
            _ = try await RecordingFinisher.caption(source, cues: cues, style: style, pixelsPerPoint: 1, to: url)
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func captionTimingPlacementAndOriginalAudioSurviveAStillRecording() async throws {
        let original = try await TestMedia.recording(seconds: 3, audio: true)
        let output = TestMedia.temporaryMP4()
        defer { for file in [original, output] { try? FileManager.default.removeItem(at: file) } }
        let before = try #require(RegularFileStamp(original))
        var style = RecordingCaptionSettings()
        style.enabled = true
        style.includesInVideo = true
        style.background = .light
        style.backgroundOpacity = 1
        style.fontSize = 18
        let cues = [
            RecordingCaption(start: 0.15, end: 0.42, text: "Hello!", box: CGRect(x: 0.1, y: 0.05, width: 0.8, height: 0.25)),
            RecordingCaption(start: 1.1, end: 1.9, text: "こんにちは", box: CGRect(x: 0.1, y: 0.7, width: 0.8, height: 0.25))
        ]
        let movie = try await RecordingFinisher.caption(original, cues: cues, style: style, pixelsPerPoint: 1, to: output)
        #expect(movie.hasAudio && movie.pixelWidth == 320 && movie.pixelHeight == 240)
        #expect(abs(movie.duration - 3) < 0.1)
        #expect(try await TestMedia.timing(of: output).audio.count == 1)
        #expect(RegularFileStamp(original) == before)
        func white(_ time: Double, y: Int) async throws -> Bool {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: output))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let image = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
            let crop = try #require(image.cropping(to: CGRect(x: 62, y: y, width: 4, height: 4)))
            let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return try #require(context.data).load(as: UInt8.self) > 225
        }
        // Between native video samples: captions must change even if the screen stands still.
        #expect(try await white(0.3, y: 200))
        #expect(try await !white(0.3, y: 40))
        #expect(try await !white(0.8, y: 200))
        #expect(try await white(1.4, y: 40))
        #expect(try await !white(1.4, y: 200))
        #expect(try await !white(2.3, y: 40))
    }
}
