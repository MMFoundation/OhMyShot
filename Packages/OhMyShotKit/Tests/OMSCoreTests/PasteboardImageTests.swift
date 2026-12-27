import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import OMSCore

/// The clipboard's picture, read from pasteboards of the tests' own: a copied picture file before the icon Finder puts
/// beside it, and the picture beside a file that can't be read, as WeChat copies one out of its container.
@MainActor
struct PasteboardImageTests {
    private let folder = URL.temporaryDirectory.appending(path: "OMSCoreTests PasteboardImage \(UUID().uuidString)", directoryHint: .isDirectory)

    /// A pasteboard of the test's own, never the clipboard, released once `body` is done with it.
    private func withPasteboard(_ body: (NSPasteboard) throws -> Void) throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("OMSCoreTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try body(pasteboard)
    }

    private func encoded(width: Int, height: Int, as type: UTType) throws -> Data {
        let color = CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        return try encodedTestImage(width: width, height: height, color: color, type: type.identifier).data
    }

    /// A picture file at `path` in the test's folder, of the type its extension names.
    private func pictureFile(_ path: String) throws -> URL {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded(width: 6, height: 4, as: UTType(filenameExtension: url.pathExtension) ?? .png).write(to: url)
        return url
    }

    /// Makes a file unreadable, as chmod 000 does, until the returned closure gives its permissions back.
    private func lock(_ url: URL) throws -> () -> Void {
        let path = url.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        return { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }
    }

    /// Files and picture data as Finder and WeChat put them on the clipboard: the URLs, TIFF beside them, and for Finder
    /// the icon the TIFF was made of.
    private func put(_ files: [URL], tiff: Data? = nil, icon: Data? = nil, on pasteboard: NSPasteboard) {
        if !files.isEmpty { pasteboard.writeObjects(files.map { $0 as NSURL }) }
        if let icon {
            let type = NSPasteboard.PasteboardType(UTType.icns.identifier)
            pasteboard.addTypes([type], owner: nil)
            pasteboard.setData(icon, forType: type)
        }
        guard let tiff else { return }
        pasteboard.addTypes([.tiff], owner: nil)
        pasteboard.setData(tiff, forType: .tiff)
    }

    /// The name of the file read; nil for data, or for nothing.
    private func fileName(_ content: PasteboardImage.Content?) -> String? {
        guard case .file(let url) = content else { return nil }
        return url.lastPathComponent
    }

    /// WeChat's case with the file made unreadable here: the picture beside it opens, with nothing said.
    @Test func aFileThatCantBeReadGivesThePictureBesideIt() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try pictureFile("Chat Picture.jpg")
        let unlock = try lock(file)
        defer { unlock() }
        let tiff = try encoded(width: 30, height: 20, as: .tiff)
        try withPasteboard { pasteboard in
            put([file], tiff: tiff, on: pasteboard)
            #expect(PasteboardImage.holdsImage(pasteboard))
            #expect(PasteboardImage.read(pasteboard) == .data(tiff))
            #expect(PasteboardImage.readAll(pasteboard) == [.data(tiff)])
        }
    }

    /// Finder puts a copied file's icon beside it: the file it can read is what was meant.
    @Test func aCopiedFileWinsOverItsIcon() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try pictureFile("Copied.png")
        let icon = try encoded(width: 32, height: 32, as: .tiff)
        try withPasteboard { pasteboard in
            put([file], tiff: icon, on: pasteboard)
            #expect(fileName(PasteboardImage.read(pasteboard)) == "Copied.png")
        }
    }

    /// Finder's copy of a picture that can't be read is the file still, never the icon beside it as ICNS and TIFF:
    /// opening it asks, or fails, as it always has.
    @Test func aCopiedFileThatCantBeReadIsNeverItsIcon() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let locked = try pictureFile("Locked.png")
        let unlock = try lock(locked)
        defer { unlock() }
        let contained = try pictureFile("Library/Containers/com.example.app/Data/Contained.png")
        let icon = try encoded(width: 32, height: 32, as: .icns)
        let tiff = try encoded(width: 32, height: 32, as: .tiff)
        for file in [locked, contained] {
            try withPasteboard { pasteboard in
                put([file], tiff: tiff, icon: icon, on: pasteboard)
                #expect(PasteboardImage.readAll(pasteboard).map(fileName) == [file.lastPathComponent])
            }
        }
    }

    @Test func pictureDataAloneIsTheData() throws {
        let png = try encoded(width: 6, height: 4, as: .png)
        try withPasteboard { pasteboard in
            pasteboard.setData(png, forType: .png)
            #expect(PasteboardImage.read(pasteboard) == .data(png))
        }
        let tiff = try encoded(width: 6, height: 4, as: .tiff)
        try withPasteboard { pasteboard in
            put([], tiff: tiff, on: pasteboard)
            #expect(PasteboardImage.read(pasteboard) == .data(tiff))
        }
        try withPasteboard { pasteboard in
            #expect(PasteboardImage.read(pasteboard) == nil)
        }
    }

    /// With nothing beside it, a file that can't be read is still the picture, so what fails to open it names it
    /// ("OhMyShot can't open …") rather than saying the clipboard holds no picture, or that the file is none.
    @Test func aFileThatCantBeReadWithNothingBesideItIsStillTheFile() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try pictureFile("Chat Picture.jpg")
        let unlock = try lock(file)
        defer { unlock() }
        try withPasteboard { pasteboard in
            put([file], on: pasteboard)
            #expect(fileName(PasteboardImage.read(pasteboard)) == "Chat Picture.jpg")
        }
        let missing = folder.appending(path: "Gone.png")
        try withPasteboard { pasteboard in
            put([missing], on: pasteboard)
            #expect(fileName(PasteboardImage.read(pasteboard)) == "Gone.png")
        }
    }

    /// A file in an app's container is passed over for the picture beside it without being looked at, even where it
    /// could be read: macOS asks before letting OhMyShot into another app's data, at every launch. With nothing beside
    /// it, it is the picture still.
    @Test func aFileInAnAppsContainerGivesThePictureBesideIt() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let tiff = try encoded(width: 30, height: 20, as: .tiff)
        for path in [
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/temp/RWTemp/Chat Picture.jpg",
            "Library/Group Containers/5A4RE8SF68.com.tencent.xinWeChat/Chat Picture.jpg",
        ] {
            let file = try pictureFile(path)
            #expect(FileManager.default.isReadableFile(atPath: file.path(percentEncoded: false)))
            try withPasteboard { pasteboard in
                put([file], tiff: tiff, on: pasteboard)
                #expect(PasteboardImage.read(pasteboard) == .data(tiff))
            }
            try withPasteboard { pasteboard in
                put([file], on: pasteboard)
                #expect(fileName(PasteboardImage.read(pasteboard)) == "Chat Picture.jpg")
            }
        }
    }

    /// Of several copied files, those that can be read come in, in order, and their icon stays out.
    @Test func theFilesThatCanBeReadWin() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let locked = try pictureFile("Locked.png")
        let unlock = try lock(locked)
        defer { unlock() }
        let first = try pictureFile("First.png")
        let second = try pictureFile("Second.heic")
        let icon = try encoded(width: 32, height: 32, as: .tiff)
        try withPasteboard { pasteboard in
            put([locked, first, second], tiff: icon, on: pasteboard)
            #expect(fileName(PasteboardImage.read(pasteboard)) == "First.png")
            #expect(PasteboardImage.readAll(pasteboard).map(fileName) == ["First.png", "Second.heic"])
        }
    }

    /// A copied file that is no picture gives nothing, its icon least of all.
    @Test func aCopiedFileThatIsNoPictureGivesNothing() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let notes = folder.appending(path: "Notes.pdf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("%PDF-1.4".utf8).write(to: notes)
        let icon = try encoded(width: 32, height: 32, as: .tiff)
        try withPasteboard { pasteboard in
            put([notes], tiff: icon, on: pasteboard)
            #expect(!PasteboardImage.holdsImage(pasteboard))
            #expect(PasteboardImage.read(pasteboard) == nil)
            #expect(PasteboardImage.readAll(pasteboard).isEmpty)
        }
    }

    /// A file without an extension is a picture when it holds one, told from its first bytes; one that holds none, or a
    /// folder, gives nothing, and with Finder's icon beside it no icon either.
    @Test func aFileWithoutAnExtensionIsAPictureWhenItHoldsOne() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = try pictureFile("Picture")
        let notes = folder.appending(path: "Notes")
        try Data("Not a picture".utf8).write(to: notes)
        let album = folder.appending(path: "Album", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        let tiff = try encoded(width: 30, height: 20, as: .tiff)
        let icon = try encoded(width: 32, height: 32, as: .icns)
        try withPasteboard { pasteboard in
            put([picture], on: pasteboard)
            #expect(PasteboardImage.holdsImage(pasteboard))
            #expect(PasteboardImage.readAll(pasteboard).map(fileName) == ["Picture"])
        }
        for finderIcon in [nil, icon] {
            try withPasteboard { pasteboard in
                put([picture], tiff: tiff, icon: finderIcon, on: pasteboard)
                #expect(PasteboardImage.holdsImage(pasteboard))
                #expect(PasteboardImage.readAll(pasteboard).map(fileName) == ["Picture"])
            }
            for other in [notes, album] {
                try withPasteboard { pasteboard in
                    put([other], tiff: tiff, icon: finderIcon, on: pasteboard)
                    #expect(!PasteboardImage.holdsImage(pasteboard))
                    #expect(PasteboardImage.readAll(pasteboard).isEmpty)
                }
            }
        }
    }

    /// A file without an extension that can't be looked at without asking, in an app's container or locked, is passed
    /// over for the picture beside it, as a picture file is, though never for Finder's icon.
    @Test func aFileWithoutAnExtensionThatCantBeLookedAtGivesThePictureBesideIt() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let contained = try pictureFile("Library/Containers/com.example.chat/Data/tmp/Picture")
        let locked = try pictureFile("Locked")
        let unlock = try lock(locked)
        defer { unlock() }
        let tiff = try encoded(width: 30, height: 20, as: .tiff)
        let icon = try encoded(width: 32, height: 32, as: .icns)
        for file in [contained, locked] {
            try withPasteboard { pasteboard in
                put([file], on: pasteboard)
                #expect(!PasteboardImage.holdsImage(pasteboard))
                #expect(PasteboardImage.readAll(pasteboard).isEmpty)
            }
            try withPasteboard { pasteboard in
                put([file], tiff: tiff, on: pasteboard)
                #expect(PasteboardImage.holdsImage(pasteboard))
                #expect(PasteboardImage.readAll(pasteboard) == [.data(tiff)])
            }
            try withPasteboard { pasteboard in
                put([file], tiff: tiff, icon: icon, on: pasteboard)
                #expect(!PasteboardImage.holdsImage(pasteboard))
                #expect(PasteboardImage.readAll(pasteboard).isEmpty)
            }
        }
    }

    /// An app's container is told from the path alone, wherever the Library holding it is.
    @Test func containersAreToldByTheirPath() {
        let library = URL.libraryDirectory
        #expect(PasteboardImage.isInAppContainer(library.appending(path: "Containers/com.tencent.xinWeChat/Data/tmp/a.jpg")))
        #expect(PasteboardImage.isInAppContainer(library.appending(path: "Group Containers/group.com.example/a.png")))
        #expect(PasteboardImage.isInAppContainer(URL(filePath: "/System/Volumes/Data/Users/someone/Library/Containers/com.example/Data/a.png")))
        #expect(!PasteboardImage.isInAppContainer(library.appending(path: "Containers/a.png")))
        #expect(!PasteboardImage.isInAppContainer(library.appending(path: "Caches/com.example/a.png")))
        #expect(!PasteboardImage.isInAppContainer(URL.picturesDirectory.appending(path: "Containers/com.example/a.png")))
    }
}
