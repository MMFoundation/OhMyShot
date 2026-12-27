import AppKit
import ImageIO
import UniformTypeIdentifiers

/// An image on a pasteboard: the clipboard, or something being dragged.
public enum PasteboardImage {
    public enum Content: Equatable, Sendable {
        case file(URL)
        case data(Data)
    }

    /// What a drop target registers for: image files and image data.
    public static let draggedTypes: [NSPasteboard.PasteboardType] = [.fileURL] + preferredDataTypes

    private static let preferredDataTypes: [NSPasteboard.PasteboardType] = [
        .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier), NSPasteboard.PasteboardType(UTType.heic.identifier),
    ]

    /// A file's icon, which Finder puts beside a file it copies (and TIFF made of it).
    private static let iconType = NSPasteboard.PasteboardType(UTType.icns.identifier)

    /// The folders in a `Library` that hold apps' containers.
    private static let containerFolders: Set<String> = ["Containers", "Group Containers"]

    /// Whether the pasteboard may hold an image, judged by its types alone: reading the types never asks
    /// for clipboard access, reading the contents may.
    public static func mayHoldImage(_ pasteboard: NSPasteboard) -> Bool {
        guard let types = pasteboard.types else { return false }
        return types.contains(.fileURL) || dataType(in: types) != nil
    }

    /// For drags only. Check file types, including ImageIO's header probe for extensionless files,
    /// without decoding pixels or asking the pasteboard to produce any promised image data.
    public static func holdsImage(_ pasteboard: NSPasteboard) -> Bool {
        let urls = fileURLs(on: pasteboard)
        let types = pasteboard.types ?? []
        if urls.isEmpty { return dataType(in: types) != nil }
        if urls.contains(where: isPicture) { return true }
        return !types.contains(iconType) && dataType(in: types) != nil && urls.contains(where: isUnidentified)
    }

    /// The image on the pasteboard: the first of `readAll`'s.
    public static func read(_ pasteboard: NSPasteboard) -> Content? {
        readAll(pasteboard).first
    }

    /// The images on the pasteboard, for taking in several at once. Picture files win over image data: Finder copies a
    /// file with its icon beside it, as ICNS and as TIFF, and the icon is not what the person meant, so data beside an
    /// icon is never taken (and a copied file that is no picture gives nothing, its icon least of all). Other image data
    /// wins over picture files that can't be read without asking (`canReadWithoutAsking`): WeChat copies a picture as a
    /// file in its own container, which macOS keeps from other apps, with the picture itself beside it as TIFF. A file
    /// without an extension is a picture when it holds one (`isPicture`); one that can't be looked at for that without
    /// asking is passed over for the data beside it in the same way. Picture files with nothing to fall back on are given
    /// all the same, so whatever then fails to read one can say which.
    public static func readAll(_ pasteboard: NSPasteboard) -> [Content] {
        let urls = fileURLs(on: pasteboard)
        let types = pasteboard.types ?? []
        guard !urls.isEmpty else {
            return dataType(in: types).flatMap(pasteboard.data(forType:)).map { [.data($0)] } ?? []
        }
        let pictures = urls.filter(isPicture)
        guard !pictures.isEmpty || urls.contains(where: isUnidentified), !types.contains(iconType), let type = dataType(in: types) else {
            return pictures.map(Content.file)
        }
        let readable = pictures.filter(canReadWithoutAsking)
        guard readable.isEmpty else { return readable.map(Content.file) }
        return pasteboard.data(forType: type).map { [.data($0)] } ?? pictures.map(Content.file)
    }

    /// The picture data beside the files on the pasteboard, for when the picture files `readAll` gave can't be taken
    /// after all (one gone since, say): nil when it is a copied file's icon.
    public static func dataBeside(_ pasteboard: NSPasteboard) -> Data? {
        let types = pasteboard.types ?? []
        guard !types.contains(iconType), let type = dataType(in: types) else { return nil }
        return pasteboard.data(forType: type)
    }

    /// Whether a file is a picture: by its extension, or, for a regular file without one that can be read without
    /// asking, by what it holds, as ImageIO tells from its first bytes. A folder is none.
    static func isPicture(_ url: URL) -> Bool {
        if ImageLoader.canLoad(url) { return true }
        guard url.isFileURL, url.pathExtension.isEmpty, canReadWithoutAsking(url),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) })
        else { return false }
        return type.conforms(to: .image)
    }

    private static func isUnidentified(_ url: URL) -> Bool {
        url.pathExtension.isEmpty && !canReadWithoutAsking(url)
    }

    /// Whether a picture file can be read without asking the person, judged by where it is and by its permissions, never
    /// by opening it, so it is quick and safe on the main actor. One in an app's container can't: macOS asks whether
    /// OhMyShot may have another app's data, again at every launch, holding up the thread that tried until the person
    /// answers, and refuses when told no. Elsewhere the file's permissions decide, as access(2) reads them: it doesn't
    /// consult macOS's privacy protections, so it never brings up their prompt either. A file in Desktop, Documents, or
    /// Downloads before OhMyShot may read there counts as readable, and reading it asks then, as it always has.
    public static func canReadWithoutAsking(_ url: URL) -> Bool {
        !isInAppContainer(url) && FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false))
    }

    /// Whether a file is in an app's container (`Library/Containers/<app>` or `Library/Group Containers/<group>`), told
    /// from its path alone: looking at the file there is what makes macOS ask.
    static func isInAppContainer(_ url: URL) -> Bool {
        let components = url.pathComponents
        return components.indices.dropLast(3).contains { index in
            components[index] == "Library" && containerFolders.contains(components[index + 1])
        }
    }

    private static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
        guard pasteboard.types?.contains(.fileURL) == true else { return [] }
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return (objects as? [URL]) ?? []
    }

    /// The best image type offered: lossless first, then any other image type except icons.
    private static func dataType(in types: [NSPasteboard.PasteboardType]) -> NSPasteboard.PasteboardType? {
        if let preferred = preferredDataTypes.first(where: types.contains) { return preferred }
        return types.first { type in
            guard let uti = UTType(type.rawValue) else { return false }
            return uti.conforms(to: .image) && !uti.conforms(to: .icns)
        }
    }
}
