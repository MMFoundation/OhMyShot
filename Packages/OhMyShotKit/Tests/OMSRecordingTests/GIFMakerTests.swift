import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import Testing
@testable import OMSRecording

@Suite(.serialized)
struct GIFMakerTests {
    @Test(arguments: [65_535, 65_536, 120_000, 131_071])
    func longFrameDelaysAreSplitWithoutLosingTime(delay: Int) throws {
        let url = Self.temporaryGIF()
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try #require(CGContext(
            data: nil, width: 12, height: 12, bitsPerComponent: 8, bytesPerRow: 48,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 12, height: 12))
        let picture = try #require(context.makeImage())
        let frame = try #require(GIFFileWriter.encode(picture, x: 0, y: 0))
        let writer = try GIFFileWriter(url: url, width: 12, height: 12)
        try writer.write(frame, delay: delay)
        try writer.finish()
        let frames = try Self.frames(of: url)
        #expect(frames.map(\.delay).reduce(0, +) == delay)
        #expect(frames.allSatisfy { (2...65_535).contains($0.delay) })
        #expect(frames.count == writer.frameCount)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        for index in frames.indices {
            let decoded = try #require(CGImageSourceCreateImageAtIndex(source, index, nil))
            #expect(abs(try Self.gray(of: decoded, x: 6, y: 6) - 128) < 4)
        }
    }

    @Test func repeatingATransparentDeltaPreservesTheCanvas() throws {
        let url = Self.temporaryGIF()
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try #require(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 0.25, green: 0.25, blue: 0.25, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let backgroundImage = try #require(context.makeImage())
        let background = try #require(GIFFileWriter.encode(backgroundImage, x: 0, y: 0))
        context.clear(CGRect(x: 0, y: 0, width: 16, height: 16))
        context.setFillColor(CGColor(srgbRed: 0.9, green: 0.9, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 4, y: 4, width: 4, height: 4))
        let deltaImage = try #require(context.makeImage())
        let delta = try #require(GIFFileWriter.encode(deltaImage, x: 0, y: 0))
        #expect(delta.transparentIndex != nil)
        let writer = try GIFFileWriter(url: url, width: 16, height: 16)
        try writer.write(background, delay: 100)
        try writer.write(delta, delay: 120_000)
        try writer.finish()
        let frames = try Self.frames(of: url)
        #expect(frames.map(\.delay).reduce(0, +) == 120_100)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        try #require(frames.count >= 3)
        for index in 1..<frames.count {
            let picture = try #require(CGImageSourceCreateImageAtIndex(source, index, nil))
            #expect(abs(try Self.gray(of: picture, x: 1, y: 1) - 64) < 4)
            #expect(try Self.gray(of: picture, x: 5, y: 10) > 220)
        }
    }

    @Test func aTwentyMinuteStillMovieKeepsItsFullGIFDuration() async throws {
        let movie = try await Self.movie(seconds: 1_200, frames: [
            TestMedia.frame(at: 0, gray: 100), TestMedia.frame(at: 1_199, gray: 100),
        ])
        let url = Self.temporaryGIF()
        defer { [movie, url].forEach { try? FileManager.default.removeItem(at: $0) } }
        let gif = try await GIFMaker.make(from: movie, to: url, options: .init(framesPerSecond: 10))
        let frames = try Self.frames(of: url)
        #expect(abs(gif.duration - 1_200) < 0.01)
        #expect(frames.map(\.delay).reduce(0, +) == 120_000)
        #expect(gif.frameCount == frames.count && frames.count >= 2)
    }

    @Test func aStillStretchIsOneFrameShownForAsLong() async throws {
        let movie = try await Self.movie(seconds: 2, frames: [TestMedia.frame(at: 0, gray: 40), TestMedia.frame(at: 1, gray: 200)])
        let url = Self.temporaryGIF()
        defer { [movie, url].forEach { try? FileManager.default.removeItem(at: $0) } }

        let gif = try await GIFMaker.make(from: movie, to: url, options: .init(framesPerSecond: 10))
        let frames = try Self.frames(of: url)
        #expect(frames.count == 2, "\(frames)")
        #expect(frames.first?.delay == 100)
        #expect(frames.map(\.delay).reduce(0, +) == 200)
        #expect(gif.frameCount == frames.count)
        #expect(abs(gif.duration - 2) < 0.01)
        #expect((gif.pixelWidth, gif.pixelHeight) == (320, 240))
        // The second picture differs everywhere, so it is written whole and opaque.
        #expect(frames.last.map { ($0.width, $0.height, $0.transparent) } ?? (0, 0, true) == (320, 240, false))
        #expect(try Self.size(of: url) == gif.byteCount)
    }

    @Test func onlyWhatChangedIsWritten() async throws {
        let movie = try await Self.movie(seconds: 2, frames: [
            TestMedia.frame(at: 0, gray: 128),
            TestMedia.frame(at: 1, gray: 128, squares: [(x: 100, y: 80, size: 40, gray: 235)]),
        ])
        let url = Self.temporaryGIF()
        defer { [movie, url].forEach { try? FileManager.default.removeItem(at: $0) } }

        _ = try await GIFMaker.make(from: movie, to: url, options: .init(framesPerSecond: 10))
        let frames = try Self.frames(of: url)
        let square = try #require(frames.count == 2 ? frames[1] : nil, "\(frames)")
        // The square and a few pixels the codec smudged around it, nothing more.
        #expect(square.x >= 80 && square.y >= 60 && square.width <= 80 && square.height <= 80, "\(square)")
        #expect(square.x <= 100 && square.y <= 80 && square.x + square.width >= 140 && square.y + square.height >= 120, "\(square)")

        // Played back, the square is on the page and the page is as it was.
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let picture = try #require(CGImageSourceCreateImageAtIndex(source, 1, nil))
        #expect(try Self.gray(of: picture, x: 120, y: 100) > 220)
        let page = try Self.gray(of: picture, x: 20, y: 20)
        #expect(page > 110 && page < 150, "\(page)")
    }

    @Test func changesFarApartLeaveWhatIsBetweenThemTransparent() async throws {
        let movie = try await Self.movie(seconds: 2, frames: [
            TestMedia.frame(at: 0, gray: 128),
            TestMedia.frame(at: 1, gray: 128, squares: [(x: 8, y: 8, size: 16, gray: 235), (x: 296, y: 216, size: 16, gray: 30)]),
        ])
        let url = Self.temporaryGIF()
        defer { [movie, url].forEach { try? FileManager.default.removeItem(at: $0) } }

        _ = try await GIFMaker.make(from: movie, to: url, options: .init(framesPerSecond: 10))
        let frames = try Self.frames(of: url)
        let corners = try #require(frames.count == 2 ? frames[1] : nil, "\(frames)")
        // One frame from corner to corner, mostly transparent.
        #expect(corners.transparent)
        #expect(corners.width >= 280 && corners.height >= 200, "\(corners)")
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let picture = try #require(CGImageSourceCreateImageAtIndex(source, 1, nil))
        #expect(try Self.gray(of: picture, x: 16, y: 16) > 220)
        #expect(try Self.gray(of: picture, x: 304, y: 224) < 40)
        let middle = try Self.gray(of: picture, x: 160, y: 120)
        #expect(middle > 110 && middle < 150, "\(middle)")
    }

    @Test func aPartScaledDown() async throws {
        let movie = try await Self.movie(seconds: 2, frames: Self.ramp())
        let url = Self.temporaryGIF()
        defer { [movie, url].forEach { try? FileManager.default.removeItem(at: $0) } }

        let range = CMTimeRange(start: CMTime(seconds: 0.5, preferredTimescale: 600), end: CMTime(seconds: 1.5, preferredTimescale: 600))
        let gif = try await GIFMaker.make(from: movie, to: url, options: .init(framesPerSecond: 10, scale: 0.5, timeRange: range))
        #expect((gif.pixelWidth, gif.pixelHeight) == (160, 120))
        #expect(abs(gif.duration - 1) < 0.01)
        let frames = try Self.frames(of: url)
        #expect(frames.map(\.delay).reduce(0, +) == 100)
        #expect(frames.count == 10, "\(frames.map(\.delay))")
        // It begins with the frame shown half a second in.
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let first = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let expected = Self.fullRange(40 + 5 * 8)
        #expect(abs(try Self.gray(of: first, x: 80, y: 60) - expected) < 10)
    }

    @Test func cancellingRemovesTheFile() async throws {
        let movie = try await Self.movie(seconds: 2, frames: Self.ramp())
        let url = Self.temporaryGIF()
        defer { [movie, url].forEach { try? FileManager.default.removeItem(at: $0) } }

        let task = Task { try await GIFMaker.make(from: movie, to: url) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    @Test func cancellingOnceEveryFrameIsReadStillRemovesTheFile() async throws {
        let movie = try await Self.movie(seconds: 2, frames: Self.ramp())
        let url = Self.temporaryGIF()
        defer { [movie, url].forEach { try? FileManager.default.removeItem(at: $0) } }

        // Cancelled as the last frame read is told, whichever it is (the writer may end the movie with the last frame
        // again): every frame has been read, and the ticks after it are still to be written.
        let video = try await TestMedia.videoSamples(of: movie)
        try #require(video.count >= 20 && video.lastTime >= 1.9)
        let task = Task {
            try await GIFMaker.make(from: movie, to: url) { fraction in
                if fraction >= video.lastTime / 2 - 0.001, fraction < 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    // One at a time: each encodes a movie, and the recording tests beside them must keep up in real time.
    @Test(.serialized, arguments: [
        CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 240, ty: 0),
        CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 320, ty: 240),
        CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 320),
        CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 320, ty: 0),
        CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 240),
        CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0),
    ])
    func aTurnedOrMirroredMovieIsMadeAsItIsShown(transform: CGAffineTransform) async throws {
        // A light corner at the top left of the frame as it is encoded, and a dark one at the top right.
        let frame = TestMedia.frame(at: 0, gray: 128, squares: [(x: 0, y: 0, size: 40, gray: 235), (x: 280, y: 0, size: 40, gray: 20)])
        let movie = try await TestMedia.movie(of: frame, shownThrough: transform)
        let url = Self.temporaryGIF()
        defer { [movie, url].forEach { try? FileManager.default.removeItem(at: $0) } }

        let gif = try await GIFMaker.make(from: movie, to: url, options: .init(framesPerSecond: 10))
        let shown = CGRect(x: 0, y: 0, width: 320, height: 240).applying(transform)
        #expect((gif.pixelWidth, gif.pixelHeight) == (Int(shown.width), Int(shown.height)))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let picture = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        func gray(at point: CGPoint) throws -> Double {
            let place = point.applying(transform)
            return try Self.gray(of: picture, x: Int(place.x - shown.minX), y: Int(place.y - shown.minY))
        }
        #expect(try gray(at: CGPoint(x: 20, y: 20)) > 200)
        #expect(try gray(at: CGPoint(x: 300, y: 20)) < 60)
        #expect(abs(try gray(at: CGPoint(x: 160, y: 200)) - 130) < 12)
    }

    @Test func aRecordingIsReadAsItIsEncoded() {
        #expect(Orientation(.identity) == .upright)
        #expect(Orientation(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)) == Orientation(quarterTurns: 1, isMirrored: false))
        #expect(Orientation(CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)) == Orientation(quarterTurns: 3, isMirrored: true))
    }

    @Test func sizeFitsTheLongestSide() {
        #expect(GIFMaker.pixelSize(width: 2000, height: 1280, options: .init(scale: 0.5)) == (1000, 640))
        #expect(GIFMaker.pixelSize(width: 6880, height: 2880, options: .init(scale: 0.5)) == (1920, 804))
        #expect(GIFMaker.pixelSize(width: 640, height: 480, options: .init(scale: 2)) == (640, 480))
    }

    @Test func framesBeginOnTicksAndTheGIFLastsAsLongAsTheRecording() {
        let timeline = Timeline(framesPerSecond: 15, length: 10.06)
        #expect(timeline.tickCount == 151)
        #expect(timeline.centiseconds(at: 1) == 7)
        #expect(timeline.centiseconds(at: 2) == 13)
        #expect(timeline.centiseconds(at: timeline.tickCount) == 1006)
        // A last tick shorter than two hundredths of a second is left out.
        #expect(Timeline(framesPerSecond: 10, length: 1.01).tickCount == 10)
        #expect(Timeline(framesPerSecond: 120, length: 1).framesPerSecond == 50)
    }

    @Test func aMissingGraphicControlDoesNotInheritThePreviousFramesSettings() throws {
        let frames = try Self.frames(in: Self.twoImages)
        #expect(frames.map(\.delay) == [100, 0])
        #expect(frames.map(\.transparent) == [true, false])
    }

    @Test func incompleteBlocksAndUnknownTagsAreNotTrailers() {
        let data = Self.twoImages
        for end in data.indices {
            #expect(throws: GIFReadError.malformed) { try Self.frames(in: Array(data.prefix(end))) }
        }
        #expect(throws: GIFReadError.malformed) { try Self.frames(in: data.dropLast() + [0x7F, 0x3B]) }
    }

    // MARK: Helpers

    /// Two one-pixel images with local palettes. Only the first has a graphic control.
    private static var twoImages: [UInt8] {
        let header = Array("GIF89a".utf8) + [1, 0, 1, 0, 0, 0, 0]
        let control: [UInt8] = [0x21, 0xF9, 4, 5, 100, 0, 0, 0]
        let image: [UInt8] = [0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0x80, 0, 0, 0, 255, 255, 255, 2, 2, 0x44, 1, 0]
        return header + control + image + image + [0x3B]
    }

    private static func ramp() -> [CMSampleBuffer] {
        (0..<20).map { TestMedia.frame(at: Double($0) / 10, gray: UInt8(40 + $0 * 8)) }
    }

    private static func movie(seconds: Int, frames: sending [CMSampleBuffer]) async throws -> URL {
        let url = TestMedia.temporaryMovie()
        let writer = try TestMedia.writer(url: url)
        try await TestMedia.append(frames, to: writer)
        try await writer.finish(at: TestMedia.time(Double(seconds)))
        return url
    }

    private static func temporaryGIF() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "OMSRecordingTests-\(UUID().uuidString).gif")
    }

    private static func size(of url: URL) throws -> Int {
        try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    }

    private typealias Frame = (x: Int, y: Int, width: Int, height: Int, delay: Int, transparent: Bool)

    private enum GIFReadError: Error { case malformed }

    private static func frames(of url: URL) throws -> [Frame] {
        try frames(in: Array(Data(contentsOf: url)))
    }

    /// Read the GIF blocks independently of the writer. A graphic control applies to just the next image.
    private static func frames(in data: [UInt8]) throws -> [Frame] {
        var bytes = data[...]
        func byte() throws -> UInt8 {
            guard let value = bytes.popFirst() else { throw GIFReadError.malformed }
            return value
        }
        func word() throws -> Int {
            try Int(byte()) | Int(byte()) << 8
        }
        func skip(_ count: Int) throws {
            guard count <= bytes.count else { throw GIFReadError.malformed }
            bytes.removeFirst(count)
        }
        func skipPalette(_ flags: UInt8) throws {
            if flags & 0x80 != 0 { try skip(3 << (Int(flags & 7) + 1)) }
        }
        func skipBlocks() throws {
            while true {
                let count = try Int(byte())
                if count == 0 { return }
                try skip(count)
            }
        }

        guard bytes.starts(with: "GIF89a".utf8) || bytes.starts(with: "GIF87a".utf8) else { throw GIFReadError.malformed }
        try skip(10)
        let flags = try byte()
        try skip(2)
        try skipPalette(flags)
        var frames: [Frame] = []
        var delay = 0, transparent = false
        while true {
            switch try byte() {
            case 0x21:
                if try byte() == 0xF9 {
                    guard try byte() == 4 else { throw GIFReadError.malformed }
                    transparent = try byte() & 1 != 0
                    delay = try word()
                    try skip(1)
                    guard try byte() == 0 else { throw GIFReadError.malformed }
                } else {
                    try skipBlocks()
                }
            case 0x2C:
                let frame = try (word(), word(), word(), word(), delay, transparent)
                try skipPalette(byte())
                try skip(1) // LZW code size
                try skipBlocks()
                frames.append(frame)
                delay = 0
                transparent = false
            case 0x3B:
                guard bytes.isEmpty && !frames.isEmpty else { throw GIFReadError.malformed }
                return frames
            default:
                throw GIFReadError.malformed
            }
        }
    }

    /// The green value of one pixel, as the GIF shows it.
    private static func gray(of image: CGImage, x: Int, y: Int) throws -> Double {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        let pixel = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Double(pixel[1])
    }

    /// A video-range luma level as the full-range gray it decodes to.
    private static func fullRange(_ luma: Int) -> Double {
        Double(luma - 16) * 255 / 219
    }
}
