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
