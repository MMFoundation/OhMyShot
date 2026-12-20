import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// Several pictures as one PDF, a page each: History's Export as PDF. The pictures are written as every copy that
/// leaves the app is (`PictureExport.prepare`: 1×, sRGB, the border, the watermark Settings add), so a PDF is no way
/// around them.
public enum PDFExport {
    /// How large each page is.
    public enum PageSize: String, CaseIterable, Sendable, Identifiable {
        /// Each page the size of its picture, in points.
        case picture
        /// A4 paper, turned to suit each picture, the picture fitted inside a margin.
        case a4
        /// US Letter paper, the same way.
        case letter

        public var id: String { rawValue }

        /// The paper, upright, in points; nil for pages the size of their pictures.
        public var paper: CGSize? {
            switch self {
            case .picture: nil
            case .a4: CGSize(width: 595.28, height: 841.89)
            case .letter: CGSize(width: 612, height: 792)
            }
        }
    }

    /// The margin round a picture on paper, in points: half an inch.
    public static let margin: CGFloat = 36

    /// Coordinates in the final, upright picture's pixels, measured down from its top left.
    public struct TextLine: Sendable {
        let text: String
        let bounds: CGRect
        let topLeft: CGPoint
        let topRight: CGPoint
        let bottomLeft: CGPoint

        public init(
            _ text: String, bounds: CGRect,
            topLeft: CGPoint? = nil, topRight: CGPoint? = nil, bottomLeft: CGPoint? = nil
        ) {
            self.text = text
            self.bounds = bounds
            self.topLeft = topLeft ?? CGPoint(x: bounds.minX, y: bounds.minY)
            self.topRight = topRight ?? CGPoint(x: bounds.maxX, y: bounds.minY)
            self.bottomLeft = bottomLeft ?? CGPoint(x: bounds.minX, y: bounds.maxY)
        }

        /// Only verified, visible text may enter the PDF content stream. A line crossing even one
        /// redaction is omitted in full, including when the pixels were blurred or pixelated.
        fileprivate func draw(in context: CGContext, picture: CGRect, pixels: CGSize, font: CTFont, excluding masks: [CGRect]) {
            guard !bounds.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let visible = CGRect(origin: .zero, size: pixels)
            var coverage = bounds
            let bottomRight = CGPoint(x: bottomLeft.x + topRight.x - topLeft.x, y: bottomLeft.y + topRight.y - topLeft.y)
            for point in [topLeft, topRight, bottomLeft, bottomRight] {
                guard point.x.isFinite, point.y.isFinite else { return }
                coverage = coverage.union(CGRect(origin: point, size: .zero))
            }
            guard visible.insetBy(dx: -0.5, dy: -0.5).contains(coverage),
                  !masks.contains(where: { coverage.intersects($0) }) else { return }

            // Core Text supplies fallback glyphs for mixed scripts and preserves Unicode text in the
            // PDF font map. A separate transform per line supports slanted and rotated text.
            let attributes: [NSAttributedString.Key: Any] = [
                .init(kCTFontAttributeName as String): font,
                .init(kCTLigatureAttributeName as String): 0
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
            let height = ascent + descent
            guard width > 0, height > 0 else { return }
            let sx = picture.width / pixels.width, sy = picture.height / pixels.height
            let transform = CGAffineTransform(
                a: (topRight.x - topLeft.x) * sx / width, b: (topLeft.y - topRight.y) * sy / width,
                c: (topLeft.x - bottomLeft.x) * sx / height, d: (bottomLeft.y - topLeft.y) * sy / height,
                tx: picture.minX + bottomLeft.x * sx, ty: picture.maxY - bottomLeft.y * sy
            )
            guard transform.a * transform.d > transform.b * transform.c else { return }
            context.saveGState()
            context.concatenate(transform)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: 0, y: descent)
            context.setTextDrawingMode(.invisible)
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }

    public struct SearchableText: Sendable {
        let lines: [TextLine]
        let masks: [CGRect]

        public init(lines: [TextLine], excluding masks: [CGRect] = []) {
            self.lines = lines
            self.masks = masks
        }
    }

    public struct Page: @unchecked Sendable {
        public var image: CGImage
        /// Its pixels per point; nil when unknown, which is taken as one.
        public var pixelsPerPoint: Double?

        public var searchableText: SearchableText?

        public init(image: CGImage, pixelsPerPoint: Double?, searchableText: SearchableText? = nil) {
            self.image = image
            self.pixelsPerPoint = pixelsPerPoint
            self.searchableText = searchableText
        }

        /// The picture's size in points.
        public var size: CGSize {
            let scale = max(pixelsPerPoint ?? 1, 0.01)
            return CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        }
    }

    public enum ExportError: Error {
        case nothingToWrite
        case cannotRead(URL)
        case cannotWrite
        case recognitionFailed(page: Int)
    }

    /// A page for a picture of `size` points, and where the picture is drawn on it (y up, as PDF has it). On paper the
    /// page is turned to the picture's shape and the picture fitted inside the margin, never enlarged, and centered.
    public static func layout(pictureSize size: CGSize, pageSize: PageSize) -> (page: CGRect, picture: CGRect) {
        guard var paper = pageSize.paper else {
            let page = CGRect(origin: .zero, size: CGSize(width: max(size.width, 1), height: max(size.height, 1)))
            return (page, page)
        }
        if size.width > size.height { paper = CGSize(width: paper.height, height: paper.width) }
        let room = CGSize(width: paper.width - margin * 2, height: paper.height - margin * 2)
        let scale = size.width > 0 && size.height > 0 ? min(1, room.width / size.width, room.height / size.height) : 1
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        let picture = CGRect(x: (paper.width - drawn.width) / 2, y: (paper.height - drawn.height) / 2, width: drawn.width, height: drawn.height)
        return (CGRect(origin: .zero, size: paper), picture)
    }

    /// The PDF of `pages`, one picture a page, as they are given.
    public static func data(_ pages: [Page], pageSize: PageSize, title: String? = nil) throws -> Data {
        guard !pages.isEmpty else { throw ExportError.nothingToWrite }
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { throw ExportError.cannotWrite }
        try render(to: consumer, count: pages.count, pageSize: pageSize, title: title) { pages[$0] }
        return data as Data
    }

    private static func makeContext(consumer: CGDataConsumer, title: String?) throws -> CGContext {
        var info: [CFString: Any] = [kCGPDFContextCreator: "OhMyShot"]
        if let title { info[kCGPDFContextTitle] = title }
        guard let context = CGContext(consumer: consumer, mediaBox: nil, info as CFDictionary) else { throw ExportError.cannotWrite }
        return context
    }

    private static func draw(_ page: Page, pageSize: PageSize, in context: CGContext) throws {
        let (box, picture) = layout(pictureSize: page.size, pageSize: pageSize)
        var mediaBox = box
        let boxData = Data(bytes: &mediaBox, count: MemoryLayout<CGRect>.size) as CFData
        context.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
        defer { context.endPDFPage() }
        context.interpolationQuality = .high
        context.draw(page.image, in: picture)
        if let text = page.searchableText, !text.lines.isEmpty {
            let pixels = CGSize(width: page.image.width, height: page.image.height)
            let font = CTFontCreateWithName("Helvetica" as CFString, 32, nil)
            for line in text.lines {
                try Task.checkCancellation()
                line.draw(in: context, picture: picture, pixels: pixels, font: font, excluding: text.masks)
            }
        }
    }

    static func render(to consumer: CGDataConsumer, count: Int, pageSize: PageSize, title: String?, pageAt: (Int) throws -> Page) throws {
        let context = try makeContext(consumer: consumer, title: title)
        defer { context.closePDF() }
        for index in 0..<count {
            try Task.checkCancellation()
            try autoreleasepool { try draw(pageAt(index), pageSize: pageSize, in: context) }
        }
    }

    /// Reads each file, writes it as `output` has every copy written, and makes the PDF of them, off the main actor.
    /// `files` are the pictures in the order they are to appear, each with its pixels per point (nil to read it from
    /// the file).
    @concurrent
    public static func data(
        ofFiles files: [(url: URL, pixelsPerPoint: Double?)], output: ScreenshotOutput, pageSize: PageSize, title: String? = nil
    ) async throws -> Data {
        let file = FileManager.default.temporaryDirectory.appending(path: "OhMyShot-PDF-\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        try await write(ofFiles: files, to: file, output: output, pageSize: pageSize, title: title)
        return try Data(contentsOf: file, options: .mappedIfSafe)
    }

    @concurrent
    public static func write(
        ofFiles files: [(url: URL, pixelsPerPoint: Double?)], to destination: URL, output: ScreenshotOutput, pageSize: PageSize, title: String? = nil
    ) async throws {
        try await write(
            ofFiles: files.map { (url: $0.url, pixelsPerPoint: $0.pixelsPerPoint, output: output) },
            to: destination, pageSize: pageSize, title: title
        )
    }

    private static func prepare(_ url: URL, scale: Double?, output: ScreenshotOutput) throws -> Page {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = ImageLoader.orientedImage(from: source) else { throw ExportError.cannotRead(url) }
        let prepared = PictureExport.prepare(image, pixelsPerPoint: scale ?? ImageLoader.pixelsPerPoint(of: source), output: output)
        guard prepared.isComplete else { throw ExportError.cannotWrite }
        return Page(image: prepared.image, pixelsPerPoint: prepared.pixelsPerPoint)
    }

    @concurrent
    public static func write(
        ofFiles files: [(url: URL, pixelsPerPoint: Double?, output: ScreenshotOutput)], to destination: URL, pageSize: PageSize, title: String? = nil
    ) async throws {
        guard !files.isEmpty else { throw ExportError.nothingToWrite }
        try AtomicFileCopy.stage(at: destination, checkCancellation: Task.checkCancellation) { stage in
            guard let consumer = CGDataConsumer(url: stage as CFURL) else { throw ExportError.cannotWrite }
            try render(to: consumer, count: files.count, pageSize: pageSize, title: title) { index in
                let file = files[index]
                return try prepare(file.url, scale: file.pixelsPerPoint, output: file.output)
            }
            guard CGPDFDocument(stage as CFURL)?.numberOfPages == files.count else { throw ExportError.cannotWrite }
        }
    }

    /// The app supplies recognition. This target only handles final image pixels and their line geometry.
    public typealias TextReader = @Sendable (HistoryItem, CGImage) async throws -> SearchableText

    /// Keeps only the current page decoded. Recheck the selected revision around both the file read
    /// and asynchronous recognition, then verify the whole selection just before the atomic rename.
    @concurrent
    public static func write(
        batch: HistoryImageBatch, outputs: [ScreenshotOutput], to destination: URL, pageSize: PageSize,
        textReader: TextReader? = nil, verifyEdits: @Sendable () async throws -> Void = {},
        progress: @Sendable (Int) async -> Void = { _ in }
    ) async throws {
        guard outputs.count == batch.items.count else { throw HistoryImageBatch.Failure.invalidSelection }
        try await AtomicFileCopy.stageAsync(at: destination, validate: { try batch.validate() }) { stage in
            guard let consumer = CGDataConsumer(url: stage as CFURL) else { throw ExportError.cannotWrite }
            let title = destination.deletingPathExtension().lastPathComponent
            do {
                let context = try makeContext(consumer: consumer, title: title)
                defer { context.closePDF() }
                for index in batch.items.indices {
                    try Task.checkCancellation()
                    let item = batch.items[index]
                    let file = try batch.file(at: index)
                    try AtomicFileCopy.refuseSaving(over: file, at: destination)
                    var page = try autoreleasepool { try prepare(file, scale: item.pixelsPerPoint, output: outputs[index]) }
                    if let textReader {
                        _ = try batch.file(at: index)
                        do {
                            page.searchableText = try await textReader(item, page.image)
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            _ = try batch.file(at: index)
                            throw ExportError.recognitionFailed(page: index + 1)
                        }
                    }
                    _ = try batch.file(at: index)
                    try autoreleasepool { try draw(page, pageSize: pageSize, in: context) }
                    await progress(index + 1)
                }
            }
            guard CGPDFDocument(stage as CFURL)?.numberOfPages == batch.items.count else { throw ExportError.cannotWrite }
            try Task.checkCancellation()
            try await verifyEdits()
        }
    }
}
