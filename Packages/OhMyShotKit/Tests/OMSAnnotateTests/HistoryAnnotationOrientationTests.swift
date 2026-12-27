import CoreGraphics
import Foundation
import ImageIO
import OMSCore
import Testing
import UniformTypeIdentifiers
@testable import OMSAnnotate

struct HistoryAnnotationOrientationTests {
    @Test(arguments: [3, 6], [false, true])
    func importedPhotosOpenUprightWithoutMovingExistingMarks(orientation: Int, legacy: Bool) async throws {
        let folder = URL.temporaryDirectory.appending(path: "HistoryOrientation-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HistoryStore(directory: folder.appending(path: "History"))
        let url = folder.appending(path: "Photo.jpg")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, makeBase(), [kCGImagePropertyOrientation: orientation] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let raw = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let upright = try #require(ImageLoader.orientedImage(from: source))
        let item = try await store.add(copyOf: url)
        let first = try #require(await AnnotationCaptureSource.load(item, from: store))
        #expect(first.image.width == item.pixelWidth && first.image.height == item.pixelHeight)
        #expect(first.image.width == (orientation == 6 ? 100 : 200))
        let corner = CGRect(x: 0, y: 0, width: 30, height: 30)
        #expect(Pixels(first.image).region(corner) == Pixels(upright).region(corner))
        let base = legacy ? raw : first.image
        let mark = Annotation(shape: .redaction(Redaction(rect: CGRect(x: 40, y: 40, width: 20, height: 20))), style: Style(color: .black))
        let document = AnnotationDocument(pixelSize: CGSize(width: base.width, height: base.height), scale: 1, items: [mark])
        let rendered = try #require(AnnotationRenderer.flatten(document, base: base))
        let preview = try ImageExporter.encoded(rendered, as: .png)
        let annotations = try JSONEncoder().encode(document)
        if legacy {
            // Before orientation was recorded, the document used unturned coordinates.
            try FileManager.default.copyItem(at: url, to: store.originalURL(for: item))
            try annotations.write(to: store.annotationsURL(for: item))
            try preview.write(to: store.fileURL(for: item))
        } else {
            try store.replaceImage(of: item, with: preview, pixelWidth: rendered.width, pixelHeight: rendered.height, annotations: annotations)
        }
        let favorite = try store.setFavorite(true, of: item)
        let reopened = try #require(await AnnotationCaptureSource.load(favorite, from: store))
        #expect(reopened.document == document && !reopened.requiresFlattenedCopy)
        #expect(Pixels(reopened.image).region(corner) == Pixels(base).region(corner))
        let restored = try store.restoreOriginal(of: favorite)
        let reverted = try #require(await AnnotationCaptureSource.load(restored, from: store))
        #expect(reverted.document == nil && reverted.image.width == upright.width && reverted.image.height == upright.height)
        #expect(Pixels(reverted.image).region(corner) == Pixels(upright).region(corner))
        #expect(try Data(contentsOf: store.fileURL(for: restored)) == Data(contentsOf: url))
    }
}
