import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import OMSRecording

struct GIFPixelSizeRegressionTests {
    @Test func sizesMatchOddRetinaAndTinyPreviews() {
        #expect(GIFMaker.pixelSize(width: 2880, height: 1800, options: .init(scale: 0.375)) == (1080, 675))
        #expect(GIFMaker.pixelSize(width: 2880, height: 1800, options: .init(scale: 0.125)) == (360, 225))
        #expect(GIFMaker.pixelSize(width: 2880, height: 6880, options: .init(scale: 0.5)) == (804, 1920))
        #expect(GIFMaker.pixelSize(width: 2, height: 4, options: .init(scale: 0.25)) == (1, 1))
    }

    @Test func rotatedGIFKeepsAnOddSideThroughEncoding() async throws {
        let rotation = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 240, ty: 0)
        let movie = try await TestMedia.movie(of: TestMedia.frame(at: 0), shownThrough: rotation)
        let url = movie.deletingPathExtension().appendingPathExtension("gif")
        defer { [movie, url].forEach { try? FileManager.default.removeItem(at: $0) } }
        let gif = try await GIFMaker.make(from: movie, to: url, options: .init(scale: 0.3125))
        #expect((gif.pixelWidth, gif.pixelHeight) == (75, 100))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let picture = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect((picture.width, picture.height) == (75, 100))
    }
}
