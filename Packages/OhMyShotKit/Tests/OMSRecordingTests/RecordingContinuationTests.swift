import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import OMSCore
import Testing
@testable import OMSRecording

@Suite(.serialized)
struct RecordingContinuationTests {
    @Test(arguments: [true, false])
    func moviesKeepTheirOrderAndSoundWithALetterboxedSecondTake(soundFirst: Bool) async throws {
        let silent = try await TestMedia.movie(
            of: TestMedia.frame(at: 0, gray: 209), shownThrough: CGAffineTransform(rotationAngle: .pi / 2)
        )
        defer { try? FileManager.default.removeItem(at: silent) }
        let sounding = try await TestMedia.recording(seconds: 1, audio: true)
        defer { try? FileManager.default.removeItem(at: sounding) }
        let result = TestMedia.temporaryMP4()
        defer { try? FileManager.default.removeItem(at: result) }
        let original = soundFirst ? sounding : silent
        let next = soundFirst ? silent : sounding
        let before = try #require(RegularFileStamp(original))
        let tail = try #require(RegularFileStamp(next))
        let (file, continuationStart) = try await RecordingFinisher.join(original, with: next, to: result)
        #expect(abs(continuationStart - 1) < 0.04)
        #expect(RegularFileStamp(original) == before && RegularFileStamp(next) == tail)
        #expect(file.url == result && file.byteCount > 0 && file.hasAudio)
        #expect(file.pixelWidth == (soundFirst ? 320 : 240))
        #expect(file.pixelHeight == (soundFirst ? 240 : 320))
        #expect(abs(file.duration - 2) < 0.1)
        let ranges = try await TestMedia.timing(of: result)
        #expect(ranges.audio.count == 1)
        #expect(abs(ranges.video.upperBound - 2) < 0.1)
        let first = try await lightness(result, at: 0.25)
        let second = try await lightness(result, at: 1.25)
        #expect((soundFirst ? first : second) < 80)
        #expect((soundFirst ? second : first) > 175)
        // The second take fits inside the first frame without cropping, regardless of its orientation.
        #expect(try await lightness(result, at: 1.25, corner: true) < 18)
        let tone = try await audioEnergy(result, at: soundFirst ? 0 : 1)
        let quiet = try await audioEnergy(result, at: soundFirst ? 1 : 0)
        #expect(tone > 0.001 && quiet < tone / 25)
    }

    @Test func aSinglePictureAtTheEndKeepsItsEntireDuration() async throws {
        let first = try await TestMedia.recording(seconds: 1, audio: false)
        defer { try? FileManager.default.removeItem(at: first) }
        let still = try await TestMedia.movie(of: TestMedia.frame(at: 0, gray: 190))
        let url = TestMedia.temporaryMP4()
        defer { for file in [still, url] { try? FileManager.default.removeItem(at: file) } }
        let movie = try await RecordingFinisher.join(first, with: still, to: url).movie
        #expect(!movie.hasAudio && abs(movie.duration - 2) < 0.1)
        #expect(try await lightness(url, at: 1.9) > 170)
    }

    @Test func matchingSilentClipsDoNotAcquireAnAudioTrack() async throws {
        let first = try await TestMedia.recording(seconds: 1, audio: false)
        defer { try? FileManager.default.removeItem(at: first) }
        let second = try await TestMedia.recording(seconds: 2, audio: false)
        let url = TestMedia.temporaryMP4()
        defer { for file in [second, url] { try? FileManager.default.removeItem(at: file) } }
        let (movie, continuationStart) = try await RecordingFinisher.join(first, with: second, to: url)
        #expect(abs(continuationStart - 1) < 0.04)
        #expect(!movie.hasAudio && abs(movie.duration - 3) < 0.1)
        #expect(try await TestMedia.timing(of: url).audio.isEmpty)
    }

    @Test func bothAudioTakesPlayAndCancellationDoesNotPublish() async throws {
        let first = try await TestMedia.recording(seconds: 1, audio: true)
        defer { try? FileManager.default.removeItem(at: first) }
        let second = try await TestMedia.recording(seconds: 1, audio: true)
        let url = TestMedia.temporaryMP4()
        defer { for file in [second, url] { try? FileManager.default.removeItem(at: file) } }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await RecordingFinisher.join(first, with: second, to: url)
        }
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let movie = try await RecordingFinisher.join(first, with: second, to: url).movie
        #expect(movie.hasAudio && abs(movie.duration - 2) < 0.1)
        #expect(try await TestMedia.timing(of: url).audio.count == 1)
        for second in [0.0, 1.0] {
            #expect(try await audioEnergy(url, at: second) > 0.001)
        }
    }

    @Test func invalidInputsAndOccupiedOutputsLeaveBothFilesAlone() async throws {
        let first = try await TestMedia.recording(seconds: 1, audio: false)
        let broken = TestMedia.temporaryMP4()
        let destination = TestMedia.temporaryMP4()
        defer { for file in [first, broken, destination] { try? FileManager.default.removeItem(at: file) } }
        try Data("not a video".utf8).write(to: broken)
        let stamp = try #require(RegularFileStamp(first))
        await #expect(throws: (any Error).self) { _ = try await RecordingFinisher.join(first, with: broken, to: destination) }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        await #expect(throws: (any Error).self) { _ = try await RecordingFinisher.join(first, with: first, to: first) }
        #expect(RegularFileStamp(first) == stamp)
        #expect(try Data(contentsOf: broken) == Data("not a video".utf8))
    }

    private func lightness(_ url: URL, at time: Double, corner: Bool = false) async throws -> UInt8 {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceAfter = .zero
        generator.requestedTimeToleranceBefore = .zero
        let image = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
        let x = corner ? 2 : image.width / 2, y = corner ? 2 : image.height / 2
        let point = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(point, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return try #require(context.data).load(as: UInt8.self)
    }

    private func audioEnergy(_ url: URL, at second: Double) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32
        ])
        var energy = 0.0, count = 0
        try TestMedia.readSamples(of: asset, from: output) { sample, block in
            let t = sample.presentationTimeStamp.seconds
            guard t >= second + 0.1, t < second + 0.9 else { return }
            let size = CMBlockBufferGetDataLength(block)
            var samples = [Float](repeating: 0, count: size / MemoryLayout<Float>.size)
            let status = samples.withUnsafeMutableBytes { buffer in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: buffer.baseAddress!)
            }
            try #require(status == noErr)
            for value in samples { energy += abs(Double(value)) }
            count += samples.count
        }
        return energy / Double(max(count, 1))
    }
}
