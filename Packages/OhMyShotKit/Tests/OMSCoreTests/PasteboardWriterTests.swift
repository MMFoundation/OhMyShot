import AppKit
import Foundation
import Testing
@testable import OMSCore

/// What a screenshot puts on the clipboard, on a pasteboard of the test's own.
@MainActor
struct PasteboardWriterTests {
    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("OMSCoreTests-\(UUID().uuidString)"))
    }

    private func picture() throws -> (image: CGImage, png: Data) {
        let context = try #require(CGContext(
            data: nil, width: 6, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 6, height: 4))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return (image, data as Data)
    }

    @Test func thePictureAloneIsThePictureAndNothingElse() throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let (image, png) = try picture()
        PasteboardWriter.write(png: png, image: image, to: pasteboard)
        let types = try #require(pasteboard.types)
        #expect(types.contains(.png) && !types.contains(.fileURL))
        #expect(pasteboard.data(forType: .png) == png)
    }

    @Test func theFileIsOfferedBesideThePicture() throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let (image, png) = try picture()
        let file = URL(filePath: "/tmp/OhMyShot Test.jpg")
        PasteboardWriter.write(png: png, image: image, fileURL: file, to: pasteboard)
        let types = try #require(pasteboard.types)
        #expect(types.contains(.png) && types.contains(.fileURL))
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(urls?.first?.lastPathComponent == "OhMyShot Test.jpg")
    }

    @Test func lateSingleOrMultiFileCopyDoesNotOverwriteANewerClipboardValue() throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let (image, png) = try picture()
        let file = URL(filePath: "/tmp/OhMyShot-\(UUID().uuidString).png")
        let previous = pasteboard.changeCount
        pasteboard.clearContents()
        #expect(pasteboard.setString("newer", forType: .string))
        let current = pasteboard.changeCount
        #expect(!PasteboardWriter.write(png: png, image: image, fileURL: file, to: pasteboard, ifUnchangedSince: previous))
        #expect(!PasteboardWriter.write(fileURLs: [file, file], to: pasteboard, ifUnchangedSince: previous))
        #expect(pasteboard.changeCount == current && pasteboard.string(forType: .string) == "newer")
        #expect(PasteboardWriter.write(png: png, image: image, fileURL: file, to: pasteboard, ifUnchangedSince: current))
        #expect(pasteboard.data(forType: .png) == png)
    }

    @Test func clipboardFileAndPictureKeepTheirPixelsAfterRevertDeletionAndNameReuse() throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(directory: root.appending(path: "History"))
        let (image, png) = try picture()
        let source = try #require(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        source.setFillColor(CGColor(gray: 0, alpha: 1))
        source.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let original = try ImageExporter.encoded(#require(source.makeImage()), as: .png)
        func addOriginal() throws -> HistoryItem {
            try store.add(data: original, name: "Sample", fileExtension: "png", kind: .screenshot,
                          pixelWidth: image.width, pixelHeight: image.height, appName: nil)
        }
        let entry = try addOriginal()
        let marked = try store.replaceImage(of: entry, with: png, pixelWidth: image.width, pixelHeight: image.height, annotations: Data())
        let file = try ExportedFiles.file(forClipboard: image, named: "Sample", pixelsPerPoint: 1, output: .standard, png: png, in: root)
        #expect(PasteboardWriter.write(png: png, image: image, fileURL: file, to: pasteboard))
        func check() throws {
            let snapshot = try #require(pasteboard.string(forType: .fileURL).flatMap(URL.init(string:)))
            let data = try #require(pasteboard.data(forType: .png))
            #expect(data == png)
            let decoded = try #require(ImageLoader.load(contentsOf: snapshot))
            #expect(try color(of: decoded.image) == color(of: image))
            #expect(try Data(contentsOf: snapshot) == data)
        }
        try store.restoreOriginal(of: marked)
        try check()
        store.delete(entry)
        try check()
        let replacement = try addOriginal()
        #expect(replacement.fileName == entry.fileName && replacement.id != entry.id)
        try check()
    }

    @Test func theTIFFAskedForIsCompressedAndThePicture() throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let (image, png) = try picture()
        PasteboardWriter.write(png: png, image: image, to: pasteboard)
        let tiff = try #require(pasteboard.data(forType: .tiff))
        let source = try #require(CGImageSourceCreateWithData(tiff as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let fields = try #require(properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        #expect(fields[kCGImagePropertyTIFFCompression] as? Int == 5)
        let read = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(read.width == image.width && read.height == image.height)
        // The same color as the picture's, drawn the same way.
        #expect(try color(of: read) == color(of: image))
    }

    private func color(of image: CGImage) throws -> [UInt8] {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: 4))
    }

    @Test func aFileAloneGoesOnAsFinderCopiesIt() throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        PasteboardWriter.write(fileURL: URL(filePath: "/tmp/Clip.mp4"), to: pasteboard)
        #expect(pasteboard.types?.contains(.fileURL) == true)
        #expect(pasteboard.types?.contains(.png) != true)
    }

    @Test func lazyTIFFPreservesRetinaDPIMetadata() throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let (image, _) = try picture()
        let retinaPNG = try ImageExporter.encoded(image, as: .png, pixelsPerPoint: 2)
        PasteboardWriter.write(png: retinaPNG, image: image, to: pasteboard)
        let tiff = try #require(pasteboard.data(forType: .tiff))
        let source = try #require(CGImageSourceCreateWithData(tiff as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let dpiWidth = try #require((props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue)
        let dpiHeight = try #require((props[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue)
        #expect(abs(dpiWidth - 144) < 1 && abs(dpiHeight - 144) < 1)
    }
}
