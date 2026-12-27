import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import OMSCore
import Synchronization
import Testing
@testable import OMSRecording

@Suite(.serialized)
struct GIFExportRegressionTests {
    private func destination() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "\(UUID()).gif")
    }

    private func movie(changeAt: Double = 1) async throws -> URL {
        let url = TestMedia.temporaryMovie()
        let writer = try TestMedia.writer(url: url)
        try await TestMedia.append(TestMedia.frame(at: 0, gray: 40), to: writer)
        try await TestMedia.append(TestMedia.frame(at: changeAt, gray: 210), to: writer)
        try await writer.finish(at: TestMedia.time(2))
        return url
    }

    private func green(_ source: CGImageSource, frame: Int, x: Int, y: Int) throws -> Int {
        let picture = try #require(CGImageSourceCreateImageAtIndex(source, frame, nil))
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(picture, in: CGRect(x: -x, y: y + 1 - picture.height, width: picture.width, height: picture.height))
        return Int(try #require(context.data).assumingMemoryBound(to: UInt8.self)[1])
    }

    @Test func aFinalTwoCentisecondPictureIsIncluded() async throws {
        for (rate, length, expected) in [(10, 101, [101]), (10, 102, [100, 2]), (50, 100, [98, 2])] {
            let movie = try await movie(changeAt: rate == 50 ? 0.98 : 1), output = destination()
            defer { [movie, output].forEach { try? FileManager.default.removeItem(at: $0) } }
            let range = CMTimeRange(start: .zero, duration: CMTime(value: Int64(length), timescale: 100))
            let gif = try await GIFMaker.make(from: movie, to: output, options: .init(framesPerSecond: rate, timeRange: range))
            let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
            let delays = try (0..<gif.frameCount).map { index in
                let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])
                let frame = try #require(properties[kCGImagePropertyGIFDictionary] as? [CFString: Any])
                let delay = try #require(frame[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                return Int((delay * 100).rounded())
            }
            #expect(delays == expected)
            #expect(try green(source, frame: 0, x: 100, y: 100) < 60)
            if expected.count == 2 { #expect(try green(source, frame: 1, x: 100, y: 100) > 190) }
        }
        let second = Timeline(framesPerSecond: 50, length: 1)
        #expect(second.tickCount == 50)
        #expect(second.centiseconds(at: 49) == 98 && second.centiseconds(at: 50) == 100)
    }

    @Test func adjustedFramesUseOneSurfaceAndFailIfItCannotBeMade() async throws {
        let movie = try await movie(), output = destination()
        defer { [movie, output].forEach { try? FileManager.default.removeItem(at: $0) } }
        let options = GIFMaker.Options(framesPerSecond: 10, scale: 0.5, adjustments: .init(isColorEnabled: true, brightness: 90))
        await #expect(throws: GIFMaker.GIFError.encodingFailed) {
            try await GIFMaker.make(from: movie, to: output, options: options, buffers: .init(bgra: { _, _, _ in nil }))
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        let allocations = Mutex(0)
        let buffers = RecordingExportBuffers(bgra: { width, height, pool in
            allocations.withLock { $0 += 1 }
            return RecordingExportBuffers().bgra(width, height, pool)
        })
        _ = try await GIFMaker.make(from: movie, to: output, options: options, buffers: buffers)
        #expect(allocations.withLock { $0 } == 1)
        let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        #expect(try green(source, frame: 0, x: 80, y: 60) > 110)
        #expect(try green(source, frame: 1, x: 80, y: 60) > 220)
    }

    @Test func aWrongSizedSurfaceCannotSubstituteForAFailedAllocation() throws {
        let source = try #require(RecordingExportBuffers().bgra(64, 32, nil))
        let buffers = RecordingExportBuffers(bgra: { _, _, _ in nil })
        for (width, height) in [(64, 48), (32, 32)] {
            let old = try #require(RecordingExportBuffers().bgra(width, height, nil))
            #expect(buffers.render(source, adjustments: .init(filter: .mono), reusing: old) == nil)
        }
    }

    @Test func missingOrientationScratchCannotProduceASidewaysGIF() async throws {
        let output = destination()
        defer { try? FileManager.default.removeItem(at: output) }
        for transform in [
            CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 240, ty: 0),
            CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 320, ty: 0),
        ] {
            let movie = try await TestMedia.movie(
                of: TestMedia.frame(at: 0, gray: 40, squares: [(x: 0, y: 0, size: 40, gray: 235)]), shownThrough: transform
            )
            defer { try? FileManager.default.removeItem(at: movie) }
            let options = GIFMaker.Options(scale: 0.5)
            // The three half-size assembly buffers fit. A full-size turn or reflection does not.
            let buffers = RecordingExportBuffers(page: { $0 < 320 * 240 * 4 ? PageBuffer(byteCount: $0) : nil })
            await #expect(throws: GIFMaker.GIFError.encodingFailed) {
                try await GIFMaker.make(from: movie, to: output, options: options, buffers: buffers)
            }
            #expect(!FileManager.default.fileExists(atPath: output.path))
            let gif = try await GIFMaker.make(from: movie, to: output, options: options)
            let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
            #expect(try green(source, frame: 0, x: gif.pixelWidth - 10, y: 10) > 200)
            #expect(try green(source, frame: 0, x: 10, y: 10) < 60)
        }
    }

    @Test func failedInitialAssemblyAlsoRemovesThePartialFile() async throws {
        let movie = try await movie(), output = destination()
        defer { [movie, output].forEach { try? FileManager.default.removeItem(at: $0) } }
        await #expect(throws: GIFMaker.GIFError.encodingFailed) {
            try await GIFMaker.make(from: movie, to: output, options: .init(), buffers: .init(page: { _ in nil }))
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }
}
