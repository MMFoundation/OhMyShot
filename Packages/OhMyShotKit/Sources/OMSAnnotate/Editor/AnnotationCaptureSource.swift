import CoreGraphics
import Foundation
import ImageIO
import OMSCore

nonisolated public struct AnnotationCaptureSource: Sendable {
    public let image: CGImage
    public let document: AnnotationDocument?
    public let requiresFlattenedCopy: Bool
    /// Read from the picture the document edits, independent of the display it is opened on.
    public let sourcePixelsPerPoint: Double?

    private static func image(at url: URL, upright: Bool) -> (image: CGImage, scale: Double?)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let decoded = upright ? ImageLoader.orientedImage(from: source)
            : CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        guard let decoded else { return nil }
        return (decoded, ImageLoader.pixelsPerPoint(of: source))
    }

    @concurrent public static func load(_ item: HistoryItem, from history: HistoryStore) async -> Self? {
        guard let current = history.item(forFileAt: history.fileURL(for: item)), current.id == item.id else { return nil }
        let annotations = history.annotationsURL(for: item)
        let hasOriginal = history.hasOriginal(item)
        let marked = hasOriginal || FileManager.default.fileExists(atPath: annotations.path(percentEncoded: false))
        if hasOriginal, let data = try? Data(contentsOf: annotations),
           let document = try? JSONDecoder().decode(AnnotationDocument.self, from: data),
           Self.canOpen(document),
           let original = image(at: history.originalURL(for: item), upright: current.usesOrientedOriginal == true),
           document.pixelSize == CGSize(width: original.image.width, height: original.image.height) {
            return Self(image: original.image, document: document, requiresFlattenedCopy: false, sourcePixelsPerPoint: original.scale)
        }
        guard let flattened = image(at: history.fileURL(for: item), upright: true) else { return nil }
        let scale = await history.canUseRenditionDPI(for: current) ? flattened.scale : nil
        return Self(image: flattened.image, document: nil, requiresFlattenedCopy: marked, sourcePixelsPerPoint: scale)
    }

    private static func canOpen(_ document: AnnotationDocument) -> Bool {
        func valid(_ rect: CGRect) -> Bool {
            rect.size.width > 0 && rect.size.height > 0 && rect.maxX.isFinite && rect.maxY.isFinite
        }
        guard !document.isEmpty, document.scale.isFinite, document.scale > 0, valid(document.canvas), valid(document.imageBounds),
              AnnotationRenderer.bitmapDimensions(for: document.canvas.integral.size) != nil,
              Set(document.items.map(\.id)).count == document.items.count else { return false }
        if let size = document.transform?.size, !AnnotationDocument.fitsPixelBudget(size) { return false }
        return document.items.allSatisfy {
            if case .redaction(let redaction) = $0.shape { return valid(redaction.rect.standardized) }
            return true
        }
    }

    /// Keep the same file identity through a slow read or a confirmation sheet. A flattened
    /// recovery has its own file, bound before the result returns to the editor.
    @concurrent public func fileForEditing(
        _ item: HistoryItem, in history: HistoryStore, original: HistoryImageBatch
    ) async throws -> (HistoryItem, HistoryImageBatch) {
        guard original.items.first?.id == item.id, try original.file(at: 0) == history.fileURL(for: item) else {
            throw HistoryImageBatch.Failure.changed
        }
        guard requiresFlattenedCopy else { return (item, original) }
        let copy = try await itemForEditing(item, in: history)
        return (copy, try HistoryImageBatch([copy], store: history))
    }

    @concurrent public func itemForEditing(_ item: HistoryItem, in history: HistoryStore) async throws -> HistoryItem {
        guard requiresFlattenedCopy else { return item }
        // The new PNG and its History record must agree even before the editor renders again.
        let scale = item.pixelsPerPoint ?? sourcePixelsPerPoint
        let png = try await ImageExporter.encode(image, as: .png, pixelsPerPoint: scale)
        return try history.add(
            data: png, name: (item.fileName as NSString).deletingPathExtension, fileExtension: "png", kind: .screenshot,
            pixelWidth: image.width, pixelHeight: image.height, appName: item.appName, pixelsPerPoint: scale,
            windowTitle: item.windowTitle
        )
    }
}
