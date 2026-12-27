import AppKit
import CoreGraphics
import Testing
@testable import OMSOCR

private func ocrBitmap(width: Int, height: Int, alpha: CGImageAlphaInfo) throws -> CGContext {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    return try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: alpha.rawValue
    ))
}

func whiteOCRContext(width: Int, height: Int) throws -> CGContext {
    let context = try ocrBitmap(width: width, height: height, alpha: .noneSkipLast)
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context
}

func ocrTextImage(size: CGSize, font: NSFont, draw: @escaping @Sendable ([NSAttributedString.Key: Any]) -> Void) throws -> CGImage {
    let picture = NSImage(size: size, flipped: true) { rect in
        NSColor.white.setFill()
        rect.fill()
        draw([.font: font, .foregroundColor: NSColor.black])
        return true
    }
    var rect = CGRect(origin: .zero, size: size)
    return try #require(picture.cgImage(forProposedRect: &rect, context: nil, hints: nil))
}

/// Inspect a test bitmap while its context owns the bytes.
private func withRGBAPixels<T>(_ size: CGSize, draw: (CGContext) -> Void, _ body: (Pixels) throws -> T) throws -> T {
    let context = try ocrBitmap(width: Int(size.width), height: Int(size.height), alpha: .premultipliedLast)
    draw(context)
    let data = try #require(context.data)
    return try withExtendedLifetime(context) {
        try body(Pixels(base: data.assumingMemoryBound(to: UInt8.self), width: context.width, height: context.height, bytesPerRow: context.bytesPerRow))
    }
}

func withPixels<T>(of image: CGImage, _ body: (Pixels) throws -> T) throws -> T {
    let size = CGSize(width: image.width, height: image.height)
    return try withRGBAPixels(size, draw: { $0.draw(image, in: CGRect(origin: .zero, size: size)) }, body)
}

/// A white bitmap with black marks given in top-left coordinates.
func withPixels<T>(_ size: CGSize, marks: [CGRect], _ body: (Pixels) throws -> T) throws -> T {
    try withRGBAPixels(size, draw: { context in
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        for mark in marks { context.fill(CGRect(x: mark.minX, y: size.height - mark.maxY, width: mark.width, height: mark.height)) }
    }, body)
}
