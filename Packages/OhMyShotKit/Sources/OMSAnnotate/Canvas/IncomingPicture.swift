import AppKit
import ImageIO
import OMSCore
import UniformTypeIdentifiers

/// A drag source that hands on a whole capture as it is, as the editor's drag-out handle does: never a picture to
/// combine into a capture, in its own editor's canvas or any other.
protocol CaptureDragSource: AnyObject {}

/// A picture coming in to be combined: its name in the picture store, its size in pixels, and its
/// pixels per point.
struct IncomingPicture {
    let name: String
    let pixelSize: CGSize
    let scale: CGFloat

    /// Whether a pasteboard offers pictures, without reading them.
    static func isOffered(by pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: imageFileOptions)
            || pasteboard.availableType(from: [.png, .tiff]) != nil
    }

    private static let imageFileOptions: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true,
        .urlReadingContentsConformToTypes: [UTType.image.identifier],
    ]

    /// The pictures a pasteboard offers, kept in the picture store: image files, or else image data, chosen as the
    /// clipboard's picture is everywhere (`PasteboardImage.readAll`), so the picture WeChat copies beside a file in its
    /// container comes in without the file being touched. When none of the files chosen can be kept after all (one an
    /// app took away again since), the picture beside them comes in instead, unless it is a copied file's icon.
    static func keep(from pasteboard: NSPasteboard, in store: PictureStore = .shared) -> [IncomingPicture] {
        let contents = PasteboardImage.readAll(pasteboard)
        let pictures = describe(contents.compactMap { keep($0, in: store) }, in: store)
        // A readable file can still have no usable image. Only fall back when every file failed.
        guard pictures.isEmpty, case .file? = contents.first, let data = PasteboardImage.dataBeside(pasteboard),
              let name = keep(data, in: store) else { return pictures }
        return describe([name], in: store)
    }

    /// A picture file kept as it is, but for one without an extension, kept as the picture it holds is; or image data.
    private static func keep(_ content: PasteboardImage.Content, in store: PictureStore) -> String? {
        switch content {
        case .file(let url) where url.pathExtension.isEmpty: (try? Data(contentsOf: url)).flatMap { keep($0, in: store) }
        case .file(let url): try? store.add(url, prefix: PictureStore.importedPrefix)
        case .data(let data): keep(data, in: store)
        }
    }

    /// Image data kept as it came, but for TIFF, which pasteboards hold uncompressed: kept as PNG.
    private static func keep(_ data: Data, in store: PictureStore) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) })
        else { return nil }
        guard type.conforms(to: .tiff) else {
            return try? store.add(data, fileExtension: type.preferredFilenameExtension ?? "png", prefix: PictureStore.importedPrefix)
        }
        guard let image = ImageLoader.orientedImage(from: source),
              let png = try? ImageExporter.encoded(image, as: .png, pixelsPerPoint: ImageLoader.pixelsPerPoint(of: source))
        else { return nil }
        return try? store.add(png, fileExtension: "png", prefix: PictureStore.importedPrefix)
    }

    /// Picture files, kept in the picture store.
    static func keep(_ urls: [URL], in store: PictureStore = .shared) -> [IncomingPicture] {
        describe(urls.compactMap { try? store.add($0, prefix: PictureStore.importedPrefix) }, in: store)
    }

    private static func describe(_ names: [String], in store: PictureStore) -> [IncomingPicture] {
        names.compactMap { name in
            guard let metadata = store.metadata(named: name) else { return nil }
            return IncomingPicture(name: name, pixelSize: metadata.pixelSize, scale: metadata.scale ?? 0)
        }
    }
}
