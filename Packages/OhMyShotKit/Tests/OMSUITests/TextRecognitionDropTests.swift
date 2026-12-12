import AppKit
import Foundation
import ImageIO
import OMSCore
import OMSOCR
import Testing
import UniformTypeIdentifiers
@testable import OMSUI

/// What the Recognized Text window reads from a drop: the file, or the picture dropped beside it, chosen as the
/// clipboard's picture is (`PasteboardImage.readAll`).
@MainActor
struct TextRecognitionDropTests {
    private let folder = URL.temporaryDirectory.appending(path: "OMSUITests Drop \(UUID().uuidString)", directoryHint: .isDirectory)

    private func encoded(width: Int, height: Int, as type: UTType) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.3, green: 0.6, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// A 6 × 4 picture file at `path` in the test's folder, of the type its extension names.
    private func pictureFile(_ path: String) throws -> URL {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded(width: 6, height: 4, as: UTType(filenameExtension: url.pathExtension) ?? .png).write(to: url)
        return url
    }

    /// A picture dropped as TIFF, or one that doesn't come when `tiff` is nil; with Finder's, the icon it was made of.
    private func picture(tiff: Data?, icon: Data? = nil) -> NSItemProvider {
        let provider = NSItemProvider()
        if let icon {
            provider.registerDataRepresentation(forTypeIdentifier: UTType.icns.identifier, visibility: .all) { completion in
                completion(icon, nil)
                return nil
            }
        }
        provider.registerDataRepresentation(forTypeIdentifier: UTType.tiff.identifier, visibility: .all) { completion in
            completion(tiff, tiff == nil ? CocoaError(.fileReadNoPermission) : nil)
            return nil
        }
        return provider
    }

    /// The width of the picture the window reads when `file` is dropped with `picture`.
    private func widthRead(dropping file: URL, with picture: NSItemProvider) async throws -> Int {
        let suite = "TextRecognitionDropTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = TextRecognitionModel(settings: SettingsStore(defaults: defaults), translator: Translator())
        var widths: [Int] = []
        model.onOpenImage = { image, _, _ in widths.append(image.width) }
        await model.openDropped(file: NSItemProvider(item: file as NSURL, typeIdentifier: UTType.fileURL.identifier), picture: picture)
        let deadline = ContinuousClock.now + .seconds(10)
        while widths.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        return try #require(widths.first)
    }

    /// WeChat's case: the picture dropped beside a file in its container is read, without the file.
    @Test func thePictureBesideAFileInAnAppsContainerIsRead() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try pictureFile("Library/Containers/com.tencent.xinWeChat/Data/tmp/Chat Picture.jpg")
        #expect(try await widthRead(dropping: file, with: picture(tiff: encoded(width: 30, height: 20, as: .tiff))) == 30)
    }

    /// A file in an app's container is read all the same when the picture beside it doesn't come.
    @Test func aFileInAnAppsContainerIsReadWhenThePictureBesideItDoesntCome() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try pictureFile("Library/Containers/com.tencent.xinWeChat/Data/tmp/Chat Picture.jpg")
        #expect(try await widthRead(dropping: file, with: picture(tiff: nil)) == 6)
    }

    /// A file is read rather than the icon Finder puts beside it, wherever it is.
    @Test func aFileIsReadRatherThanItsIcon() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let icon = try encoded(width: 32, height: 32, as: .icns)
        let tiff = try encoded(width: 32, height: 32, as: .tiff)
        for path in ["Copied.png", "Library/Containers/com.example.app/Data/Contained.png"] {
            let file = try pictureFile(path)
            #expect(try await widthRead(dropping: file, with: picture(tiff: tiff, icon: icon)) == 6)
        }
    }
}
