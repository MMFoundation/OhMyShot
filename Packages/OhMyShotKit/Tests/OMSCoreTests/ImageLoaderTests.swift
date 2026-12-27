import CoreGraphics
import Foundation
import ImageIO
@testable import OMSCore
import Testing
import UniformTypeIdentifiers

/// Encode the fixture with ImageIO independently of the app's exporters.
nonisolated func encodedTestImage(
    width: Int, height: Int, color: CGColor, type: String, properties: [CFString: Any]? = nil
) throws -> (image: CGImage, data: Data) {
    let context = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(color)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, properties as CFDictionary?)
    try #require(CGImageDestinationFinalize(destination))
    return (image, data as Data)
}

struct ImageLoaderTests {
    private func encoded(width: Int, height: Int, type: UTType, properties: [CFString: Any]) throws -> Data {
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        return try encodedTestImage(width: width, height: height, color: white, type: type.identifier, properties: properties).data
    }

    @Test func retinaScreenshotKeepsItsScale() throws {
        let data = try encoded(width: 300, height: 200, type: .png, properties: [
            kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144,
        ])
        let loaded = try #require(ImageLoader.load(data: data))
        #expect(loaded.image.width == 300 && loaded.image.height == 200)
        #expect(loaded.scale == 2)
        #expect(!loaded.usesFallbackScale)
        let withFallback = try #require(ImageLoader.load(data: data, fallbackScale: 3))
        #expect(!withFallback.usesFallbackScale && withFallback.scale == 2)
    }

    /// A caller's guess must not be recorded as the picture's own scale.
    @Test func unknownResolutionUsesTheFallback() throws {
        let data = try encoded(width: 300, height: 200, type: .png, properties: [:])
        let standard = try #require(ImageLoader.load(data: data))
        #expect(standard.scale == 1 && standard.usesFallbackScale)
        let custom = try #require(ImageLoader.load(data: data, fallbackScale: 2))
        #expect(custom.scale == 2 && custom.usesFallbackScale)
        // A photo's 72 dpi is no statement of size either.
        let photo = try encoded(width: 300, height: 200, type: .jpeg, properties: [kCGImagePropertyDPIWidth: 72, kCGImagePropertyDPIHeight: 72])
        let loaded = try #require(ImageLoader.load(data: photo, fallbackScale: 2))
        #expect(loaded.usesFallbackScale && loaded.scale == 2)
    }

    @Test func photoIsTurnedUpright() throws {
        // Orientation 6: the camera was turned; the stored pixels are landscape, the photo is portrait.
        let data = try encoded(width: 400, height: 300, type: .jpeg, properties: [kCGImagePropertyOrientation: 6])
        let loaded = try #require(ImageLoader.load(data: data))
        #expect(loaded.image.width == 300 && loaded.image.height == 400)
    }

    @Test func recognizesImageFilesByType() {
        #expect(ImageLoader.canLoad(URL(filePath: "/tmp/a.png")))
        #expect(ImageLoader.canLoad(URL(filePath: "/tmp/b.HEIC")))
        #expect(!ImageLoader.canLoad(URL(filePath: "/tmp/c.pdf")))
        #expect(!ImageLoader.canLoad(URL(string: "https://example.com/d.png")!))
    }

    /// One rule for the scale a resolution states, wherever a picture is read: quarter steps, and 72 dpi states none.
    @Test func aResolutionStatesPixelsPerPointInQuarterSteps() {
        #expect(ImageLoader.pixelsPerPoint(in: [kCGImagePropertyDPIWidth: 143.99]) == 2)
        #expect(ImageLoader.pixelsPerPoint(in: [kCGImagePropertyDPIWidth: 108]) == 1.5)
        #expect(ImageLoader.pixelsPerPoint(in: [kCGImagePropertyDPIWidth: 72]) == nil)
        #expect(ImageLoader.pixelsPerPoint(in: [:]) == nil)
    }

    @Test func orientedImageAndOrientedPixelSizeRespectEXIFOrientation() throws {
        let data = try encoded(width: 400, height: 240, type: .jpeg, properties: [kCGImagePropertyOrientation: 6])
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let size = try #require(ImageLoader.orientedPixelSize(in: props))
        #expect(size.width == 240 && size.height == 400)
        let upright = try #require(ImageLoader.orientedImage(from: source))
        #expect(upright.width == 240 && upright.height == 400)
    }

    @Test func pixelSizeFallsBackToTIFFOrientationOnlyWhenNeeded() throws {
        var properties: [CFString: Any] = [
            kCGImagePropertyPixelWidth: 400, kCGImagePropertyPixelHeight: 240,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFOrientation: 8],
        ]
        let tiff = try #require(ImageLoader.orientedPixelSize(in: properties))
        #expect(tiff.width == 240 && tiff.height == 400)
        properties[kCGImagePropertyOrientation] = 1
        let upright = try #require(ImageLoader.orientedPixelSize(in: properties))
        #expect(upright.width == 400 && upright.height == 240)
        properties[kCGImagePropertyPixelWidth] = 0
        #expect(ImageLoader.orientedPixelSize(in: properties) == nil)
        #expect(ImageLoader.orientedPixelSize(in: [:]) == nil)
    }
}
