import CoreGraphics
import CoreText
import Foundation
import OMSAnnotate
import OMSCore
import OMSOCR
import PDFKit
@testable import OhMyShot

/// The app's reader must honor editable redactions even when Vision can still read the pixels.
@main @MainActor
enum PDFReadingChecks {
    static func main() async throws {
        let folder = URL.temporaryDirectory.appending(path: "PDFReading-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = HistoryStore(directory: folder.appending(path: "History"))
        let context = CGContext(
            data: nil, width: 1000, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1000, height: 480))
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 76, nil),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ]
        for (line, text) in ["Silver compass", "Hidden lantern"].enumerated() {
            context.textPosition = CGPoint(x: 80, y: 340 - line * 240)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), context)
        }
        let png = try ImageExporter.encoded(context.makeImage()!, as: .png, pixelsPerPoint: 2)
        let source = try history.add(data: png, name: "Source", fileExtension: "png", kind: .screenshot,
                                     pixelWidth: 1000, pixelHeight: 480, appName: nil, pixelsPerPoint: 2)
        let reader = CompositionRoot.pdfTextReader(history: history, pipeline: VisionPipeline(options: .init(timeout: .seconds(60))))
        let file = folder.appending(path: "Public.pdf")
        var output = ScreenshotOutput.standard
        output.retinaAtOneX = true
        func export(_ item: HistoryItem) async throws -> String {
            let batch = try HistoryImageBatch([item], store: history)
            try await PDFExport.write(batch: batch, outputs: [output], to: file, pageSize: .picture, textReader: reader)
            guard let text = PDFDocument(url: file)?.selectionForEntireDocument?.string else { throw CocoaError(.fileReadCorruptFile) }
            return text.lowercased()
        }

        let control = try await export(source)
        precondition(control.contains("compass") && control.contains("lantern"))
        // Use identical, legible pixels so dropping the stored mask would expose the second line.
        let mask = Redaction(rect: CGRect(x: 40, y: 260, width: 900, height: 200), method: .blur)
        let marks = AnnotationDocument(pixelSize: CGSize(width: 1000, height: 480), scale: 2, items: [
            Annotation(shape: .redaction(mask), style: Style(color: .black))
        ])
        let edited = try history.replaceImage(of: source, with: png, pixelWidth: 1000, pixelHeight: 480,
                                              annotations: JSONEncoder().encode(marks), pixelsPerPoint: 2)
        let sentinel = "cached-12345"
        guard let stamp = history.stamp(of: edited) else { throw CocoaError(.fileReadUnknown) }
        try history.setText(sentinel, of: edited, readFrom: stamp)
        precondition(history.text(of: edited) == sentinel)
        let text = try await export(edited)
        precondition(text.contains("compass") && !text.contains("lantern") && !text.contains(sentinel))

        let published = try Data(contentsOf: file)
        let sidecar = history.annotationsURL(for: edited)
        try Data("invalid".utf8).write(to: sidecar, options: .atomic)
        for missing in [false, true] {
            if missing { try FileManager.default.removeItem(at: sidecar) }
            do {
                _ = try await export(edited)
                preconditionFailure("Published searchable text without reliable redaction geometry")
            } catch PDFExport.ExportError.recognitionFailed(page: 1) {
                let retained = try Data(contentsOf: file)
                precondition(retained == published)
            }
        }
        print("Verified searchable PDF masks, history index isolation and preservation of the last good export.")
    }
}
