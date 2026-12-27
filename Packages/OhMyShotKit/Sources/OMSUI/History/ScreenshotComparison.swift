import CoreGraphics
import Foundation
import ImageIO
import OMSCore
import OMSPixels

/// A single transform from source pixels (origin at the top left) to view points. Only the union of
/// the two pictures determines the origin and fit scale, so switching pictures never moves a pixel.
struct ComparisonViewport {
    private(set) var extent: CGSize = .zero
    private(set) var size: CGSize = .zero
    private(set) var backing: CGFloat = 1
    private(set) var offset: CGPoint = .zero
    private var explicitZoom: CGFloat?

    var isFitted: Bool { explicitZoom == nil }
    var zoom: CGFloat { explicitZoom ?? fitZoom }
    var factor: CGFloat { zoom / backing }
    private var fitZoom: CGFloat {
        guard extent.width > 0, extent.height > 0, size.width > 0, size.height > 0 else { return 1 }
        return min(1, size.width * backing / extent.width, size.height * backing / extent.height)
    }

    mutating func setPictures(_ first: CGSize, _ second: CGSize) {
        extent = CGSize(width: max(first.width, second.width), height: max(first.height, second.height))
        fit()
    }

    mutating func resize(to size: CGSize, backing: CGFloat) {
        let oldCenter = sourcePoint(at: CGPoint(x: self.size.width / 2, y: self.size.height / 2))
        self.size = size
        self.backing = max(1, backing)
        place(oldCenter, at: CGPoint(x: size.width / 2, y: size.height / 2))
    }

    func frame(for pixels: CGSize) -> CGRect {
        func aligned(_ point: CGFloat) -> CGFloat { (point * backing).rounded() / backing }
        let x = max(0, (size.width - extent.width * factor) / 2) - offset.x
        let y = max(0, (size.height - extent.height * factor) / 2) - offset.y
        return CGRect(x: aligned(x), y: aligned(y), width: pixels.width * factor, height: pixels.height * factor)
    }

    func sourcePoint(at point: CGPoint) -> CGPoint {
        let origin = frame(for: extent).origin
        return CGPoint(x: (point.x - origin.x) / factor, y: (point.y - origin.y) / factor)
    }

    mutating func fit() {
        explicitZoom = nil
        offset = .zero
    }

    mutating func setZoom(_ zoom: CGFloat, at anchor: CGPoint) {
        guard zoom.isFinite else { return }
        let old = sourcePoint(at: anchor)
        explicitZoom = min(32, max(min(fitZoom, 0.125), zoom))
        place(old, at: anchor)
    }

    private mutating func place(_ source: CGPoint, at point: CGPoint) {
        offset = CGPoint(x: source.x * factor - point.x, y: source.y * factor - point.y)
        pan(dx: 0, dy: 0)
    }

    mutating func pan(dx: CGFloat, dy: CGFloat) {
        offset.x = min(max(0, offset.x + dx), max(0, extent.width * factor - size.width))
        offset.y = min(max(0, offset.y + dy), max(0, extent.height * factor - size.height))
    }

    /// Read the viewport and a little beyond it, for the next small pan. Never size a bitmap to the
    /// union of the sources: one can be a 50,000 px tall page and the other a 50,000 px wide row.
    func detail(for picture: ComparisonPicture) -> ComparisonDetailRequest? {
        guard size.width > 0, size.height > 0, picture.previewScale < min(1, zoom) else { return nil }
        let visible = CGRect(origin: .zero, size: size).insetBy(dx: -48, dy: -48)
        let rect = CGRect(origin: sourcePoint(at: visible.origin),
                          size: CGSize(width: visible.width / factor, height: visible.height / factor))
            .integral.intersection(CGRect(origin: .zero, size: picture.size))
        guard !rect.isEmpty else { return nil }
        let budget = (ComparisonPicture.maximumPixels / (rect.width * rect.height)).squareRoot()
        let scale = min(1, zoom, budget)
        guard scale > picture.previewScale else { return nil }
        return ComparisonDetailRequest(rect: rect, longest: max(1, Int(ceil(max(rect.width, rect.height) * scale))))
    }
}

nonisolated struct ComparisonDetailRequest: Equatable, Sendable {
    let rect: CGRect
    let longest: Int
}

nonisolated struct ComparisonPicture: Sendable {
    enum DetailError: Error { case exceedsDecodeLimit }

    static let maximumPixels: CGFloat = 20_000_000
    let image: CGImage
    let size: CGSize
    let sourceScale: Double?
    var previewScale: CGFloat { min(CGFloat(image.width) / size.width, CGFloat(image.height) / size.height) }

    func dimensions(side: String) -> String {
        let scale = sourceScale.flatMap { $0.isFinite && $0 > 0 ? $0.formatted(.number.precision(.fractionLength(0...2))) : nil }
        return "\(side)   \(Int(size.width)) × \(Int(size.height)) px" + (scale.map { "  ·  \($0)×" } ?? "")
    }

    /// Decode one image at a time, keeping only the current history file. A small preview always
    /// retains the original pixel extent and density for layout and the dimension labels.
    @concurrent static func load(_ batch: HistoryImageBatch) async throws -> [Self] {
        guard batch.items.count == 2 else { throw HistoryImageBatch.Failure.invalidSelection }
        let pictures = try batch.items.indices.map { index in
            try autoreleasepool {
                let url = try batch.file(at: index)
                guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let pixels = ImageLoader.orientedPixelSize(in: properties) else { throw ImageExporter.ExportError.cannotRead }
                let size = CGSize(width: pixels.width, height: pixels.height)
                let longest = max(pixels.width, pixels.height)
                let scale = min(1, (maximumPixels / (size.width * size.height)).squareRoot(), 8192 / CGFloat(longest))
                let image: CGImage?
                if scale == 1 {
                    image = ImageLoader.orientedImage(from: source)
                } else {
                    let limit = max(1, Int(CGFloat(longest) * scale))
                    image = try cropPNG(url, rect: CGRect(origin: .zero, size: size), longest: limit, properties: properties)
                        ?? CGImageSourceCreateThumbnailAtIndex(source, 0, [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceThumbnailMaxPixelSize: limit,
                            kCGImageSourceShouldCacheImmediately: true,
                        ] as CFDictionary)
                }
                try Task.checkCancellation()
                guard let image else { throw ImageExporter.ExportError.cannotRead }
                return ComparisonPicture(image: image, size: size,
                                         sourceScale: batch.items[index].pixelsPerPoint ?? ImageLoader.pixelsPerPoint(in: properties))
            }
        }
        try batch.validate()
        return pictures
    }

    private static func cropPNG(_ url: URL, rect: CGRect, longest: Int, properties: [CFString: Any]) throws -> CGImage? {
        guard url.pathExtension.lowercased() == "png",
              (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width <= 65_536, height <= 65_536 else { return nil }
        let data = try Data(contentsOf: url, options: .uncached)
        let result = PNGThumbnail.make(from: data, maxPixels: longest) { _, _ in rect }
        try Task.checkCancellation()
        return result
    }

    /// Most long captures are the app's PNGs. Read their rows only up to the crop, with no full
    /// image allocation. Imported pictures can require an ImageIO orientation transform.
    @concurrent static func detail(_ request: ComparisonDetailRequest, index: Int, batch: HistoryImageBatch) async throws -> CGImage {
        let url = try batch.file(at: index)
        let image: CGImage = try autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let pixels = ImageLoader.orientedPixelSize(in: properties) else { throw ImageExporter.ExportError.cannotRead }
            if let png = try cropPNG(url, rect: request.rect, longest: request.longest, properties: properties) { return png }
            // Do not retain a full-size image through CGImage.cropping, which shares the original bytes.
            guard Double(pixels.width) * Double(pixels.height) <= 64_000_000 else {
                try batch.validate()
                throw DetailError.exceedsDecodeLimit
            }
            guard let decoded = ImageLoader.orientedImage(from: source),
                  let crop = decoded.cropping(to: request.rect) else { throw ImageExporter.ExportError.cannotRead }
            let ratio = min(1, CGFloat(request.longest) / max(request.rect.width, request.rect.height))
            let width = max(1, Int((request.rect.width * ratio).rounded()))
            let height = max(1, Int((request.rect.height * ratio).rounded()))
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: crop.colorSpace?.supportsOutput == true && crop.colorSpace?.model == .rgb ? crop.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { throw ImageExporter.ExportError.cannotRead }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let image = context.makeImage() else { throw ImageExporter.ExportError.cannotRead }
            return image
        }
        try batch.validate()
        return image
    }
}
