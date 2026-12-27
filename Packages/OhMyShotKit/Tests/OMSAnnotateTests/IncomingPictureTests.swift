import AppKit
import Foundation
import ImageIO
import OMSCore
import Testing
import UniformTypeIdentifiers
@testable import OMSAnnotate

/// Pictures pasted or dropped into the editor are chosen as the clipboard's picture is everywhere: a copied file before
/// the icon Finder puts beside it, and the picture WeChat copies beside a file in its container, without the file.
struct IncomingPictureTests {
    private let folder = URL.temporaryDirectory.appending(path: "OhMyShotKit Incoming \(UUID().uuidString)", directoryHint: .isDirectory)

    private var store: PictureStore {
        PictureStore(directory: folder.appending(path: "Store", directoryHint: .isDirectory))
    }

    private func encoded(width: Int, height: Int, as type: UTType) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.9, green: 0.3, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// A 6 × 4 picture file at `path` in the test's folder.
    private func pictureFile(_ path: String) throws -> URL {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded(width: 6, height: 4, as: UTType(filenameExtension: url.pathExtension) ?? .png).write(to: url)
        return url
    }

    /// `files` with TIFF beside them, as Finder and WeChat copy, on a pasteboard of the test's own; with Finder's, the
    /// icon the TIFF was made of.
    private func withCopied(_ files: [URL], tiff: Data, icon: Data? = nil, _ body: (NSPasteboard) throws -> Void) rethrows {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects(files.map { $0 as NSURL })
        if let icon {
            let type = NSPasteboard.PasteboardType(UTType.icns.identifier)
            pasteboard.addTypes([type], owner: nil)
            pasteboard.setData(icon, forType: type)
        }
        pasteboard.addTypes([.tiff], owner: nil)
        pasteboard.setData(tiff, forType: .tiff)
        try body(pasteboard)
    }

    /// The editor takes the picture beside a file in an app's container, though the file could be read here.
    @Test func thePictureBesideAFileInAnAppsContainerComesIn() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try pictureFile("Library/Containers/com.tencent.xinWeChat/Data/tmp/Chat Picture.jpg")
        try withCopied([file], tiff: encoded(width: 30, height: 20, as: .tiff)) { pasteboard in
            #expect(IncomingPicture.isOffered(by: pasteboard))
            #expect(IncomingPicture.keep(from: pasteboard, in: store).map(\.pixelSize) == [CGSize(width: 30, height: 20)])
        }
    }

    @Test func aCopiedFileComesInRatherThanItsIcon() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try pictureFile("Copied.png")
        try withCopied([file], tiff: encoded(width: 32, height: 32, as: .tiff)) { pasteboard in
            #expect(IncomingPicture.keep(from: pasteboard, in: store).map(\.pixelSize) == [CGSize(width: 6, height: 4)])
        }
    }

    /// A copied file that is no picture brings nothing in: its icon is not what was meant.
    @Test func aCopiedFileThatIsNoPictureBringsNothingIn() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let notes = folder.appending(path: "Notes.pdf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("%PDF-1.4".utf8).write(to: notes)
        try withCopied([notes], tiff: encoded(width: 32, height: 32, as: .tiff)) { pasteboard in
            #expect(IncomingPicture.keep(from: pasteboard, in: store).isEmpty)
        }
    }

    /// A copied picture that can't be read brings nothing in, rather than the icon Finder puts beside it.
    @Test func aCopiedFileThatCantBeReadBringsNothingIn() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try pictureFile("Locked.png")
        let path = file.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }
        let icon = try encoded(width: 32, height: 32, as: .icns)
        try withCopied([file], tiff: encoded(width: 32, height: 32, as: .tiff), icon: icon) { pasteboard in
            #expect(IncomingPicture.keep(from: pasteboard, in: store).isEmpty)
        }
    }

    /// A file without an extension that holds a picture comes in, kept as the picture it holds.
    @Test func aFileWithoutAnExtensionThatHoldsAPictureComesIn() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try pictureFile("Picture")
        try withCopied([file], tiff: encoded(width: 32, height: 32, as: .tiff)) { pasteboard in
            let pictures = IncomingPicture.keep(from: pasteboard, in: store)
            #expect(pictures.map(\.pixelSize) == [CGSize(width: 6, height: 4)])
            #expect(pictures.first?.name.hasSuffix(".png") == true)
        }
    }

    /// A picture file that can't be kept after all, as one an app took away again since it was chosen, gives way to the
    /// picture beside it.
    @Test func thePictureBesideAFileThatCantBeKeptComesIn() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Gone.png", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        try withCopied([file], tiff: encoded(width: 30, height: 20, as: .tiff)) { pasteboard in
            #expect(IncomingPicture.keep(from: pasteboard, in: store).map(\.pixelSize) == [CGSize(width: 30, height: 20)])
        }
    }

    @Test func unreadableImageMetadataFallsBackOnlyWhenEveryFileFailedAndThereIsNoFinderIcon() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let valid = try pictureFile("Valid.png")
        let empty = folder.appending(path: "Empty.png")
        try Data().write(to: empty)
        let beside = try encoded(width: 30, height: 20, as: .tiff)
        withCopied([empty], tiff: beside) { board in
            #expect(IncomingPicture.keep(from: board, in: store).map(\.pixelSize) == [CGSize(width: 30, height: 20)])
        }
        withCopied([empty, valid], tiff: beside) { board in
            #expect(IncomingPicture.keep(from: board, in: store).map(\.pixelSize) == [CGSize(width: 6, height: 4)])
        }
        withCopied([empty], tiff: beside, icon: try encoded(width: 32, height: 32, as: .icns)) { board in
            #expect(IncomingPicture.keep(from: board, in: store).isEmpty)
        }
    }

    @Test func aRetinaTIFFPastesUprightAtTheSameSizeFromAFileAndFromData() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try #require(CGContext(
            data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 40, y: 0, width: 40, height: 40))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), [
            kCGImagePropertyOrientation: 6, kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144
        ] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "Retina.tiff")
        try (data as Data).write(to: file)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(board.setData(data as Data, forType: .tiff))
        let pasted = try #require(IncomingPicture.keep(from: board, in: store).first)
        let imported = try #require(IncomingPicture.keep([file], in: store).first)
        #expect(pasted.name.hasSuffix(".png") && imported.name.hasSuffix(".tiff"))
        let scratch = ScratchDefaults()
        let defaults = scratch.make()
        let session = AnnotationSession(
            image: try whiteCapture(), scale: 1, tool: .select, defaults: defaults, toolPreferences: EditorToolPreferences(defaults: defaults)
        )
        let canvas = AnnotationCanvasView(session: session)
        for picture in [pasted, imported] {
            #expect(picture.scale == 2 && picture.pixelSize == CGSize(width: 40, height: 80))
            #expect(store.pixelSize(named: picture.name) == picture.pixelSize)
            let upright = try #require(store.image(named: picture.name, fitting: 80, limit: 80))
            try #require(upright.width == 40 && upright.height == 80)
            let pixels = Pixels(upright)
            #expect(pixels[20, 10].r > 240 && pixels[20, 70].b > 240)
            canvas.place([picture], at: CGPoint(x: 100, y: 100))
            #expect(session.selectedItems.first?.bounds(scale: 1) == CGRect(x: 90, y: 80, width: 20, height: 40))
        }
    }

    /// Picture data alone comes in, whatever its kind. TIFF, which pasteboards hold uncompressed (and make of any other
    /// picture data they are given), is never kept as TIFF.
    @Test func pictureDataAloneComesIn() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for type in [UTType.png, .jpeg, .heic, .tiff] {
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            pasteboard.clearContents()
            pasteboard.setData(try encoded(width: 12, height: 8, as: type), forType: NSPasteboard.PasteboardType(type.identifier))
            #expect(IncomingPicture.isOffered(by: pasteboard))
            let picture = try #require(IncomingPicture.keep(from: pasteboard, in: store).first)
            #expect(picture.pixelSize == CGSize(width: 12, height: 8))
            #expect(!picture.name.hasSuffix(".tiff"))
        }
    }
}
