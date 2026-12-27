import AppKit
import CoreText
import OMSCore
import OMSOCR
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import OMSUI

/// What the Save panel offers a screenshot to be called.
struct SavePanelTests {
    @Test @MainActor func searchablePDFIsOptInForEachSaveAndKeepsTheChosenPageSize() throws {
        _ = NSApplication.shared
        let first = PDFPageSizeView(pageSize: .letter)
        #expect(!first.searchable && first.pageSize == .letter)
        let grid = try #require(first.subviews.compactMap { $0 as? NSGridView }.first)
        let toggle = try #require(grid.cell(atColumnIndex: 1, rowIndex: 1).contentView as? NSButton)
        #expect(toggle.accessibilityIdentifier() == "pdf.searchableText")
        toggle.performClick(nil)
        #expect(first.searchable)
        let second = PDFPageSizeView(pageSize: .a4)
        #expect(!second.searchable && second.pageSize == .a4)
    }

    /// The real on-device engine and PDFKit together. The third line is deliberately readable by
    /// Vision so that the privacy assertion exercises the exclusion, even for a weak blur.
    @Test func onDeviceVisionSearchablePDFMapsPreparedPixelsWithoutUsingTheHistoryIndex() async throws {
        let folder = URL.temporaryDirectory.appending(path: "SearchablePDF-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = HistoryStore(directory: folder.appending(path: "History"))
        let context = try #require(CGContext(
            data: nil, width: 1200, height: 760, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1200, height: 760))
        for (index, text) in ["Silver compass", "文字识别测试", "Hidden lantern"].enumerated() {
            let attributes: [NSAttributedString.Key: Any] = [
                .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 78, nil),
                .init(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
            ]
            context.textPosition = CGPoint(x: 100, y: 590 - index * 240)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), context)
        }
        let image = try #require(context.makeImage())
        let png = try ImageExporter.encoded(image, as: .png, pixelsPerPoint: 2)
        let entry = try history.add(data: png, name: "Source name", fileExtension: "png", kind: .screenshot,
                                    pixelWidth: 1200, pixelHeight: 760, appName: nil, pixelsPerPoint: 2)
        let sentinel = "CACHED-12345"
        let stamp = try #require(history.stamp(of: entry))
        try history.setText(sentinel, of: entry, readFrom: stamp)
        try #require(history.text(of: entry) == sentinel)
        let batch = try HistoryImageBatch([entry], store: history)
        let file = folder.appending(path: "Public.pdf")
        var output = ScreenshotOutput.standard
        output.retinaAtOneX = true
        output.addsBorder = true
        try await PDFExport.write(batch: batch, outputs: [output], to: file, pageSize: .picture, textReader: { _, prepared in
            #expect(prepared.width == 600 && prepared.height == 380)
            let lines = try await VisionPipeline(options: .init(timeout: .seconds(60))).recognize(prepared).lines
            #expect(lines.contains { $0.text.localizedCaseInsensitiveContains("lantern") })
            return .init(lines: lines.map {
                PDFExport.TextLine($0.text, bounds: $0.box, topLeft: $0.corners?.topLeft,
                                   topRight: $0.corners?.topRight, bottomLeft: $0.corners?.bottomLeft)
            }, excluding: [CGRect(x: 40, y: 250, width: 480, height: 108)])
        })
        let pdf = try #require(PDFDocument(url: file))
        let page = try #require(pdf.page(at: 0))
        let english = try #require(pdf.findString("compass", withOptions: .caseInsensitive).first)
        let chinese = try #require(pdf.findString("文字", withOptions: []).first)
        #expect((280...345).contains(english.bounds(for: page).midY))
        #expect((160...218).contains(chinese.bounds(for: page).midY))
        #expect(pdf.findString("lantern", withOptions: .caseInsensitive).isEmpty)
        let selected = try #require(pdf.selectionForEntireDocument?.string)
        #expect(!selected.contains(sentinel))
    }

    @Test func aScreenshotKeepsTheExtensionEveryOtherWayOfSavingItUses() {
        // The system prefers "jpeg" for JPEG; saving, dragging out, and uploading all say "jpg".
        #expect(SavePanel.defaultFileName(name: "Shot", type: .png) == "Shot.png")
        #expect(SavePanel.defaultFileName(name: "Shot", type: .jpeg) == "Shot.jpg")
        #expect(SavePanel.defaultFileName(name: "Shot", type: .heic) == "Shot.heic")
    }

    @Test func anotherKindOfFileTakesTheSystemsExtension() {
        #expect(SavePanel.defaultFileName(name: "Screen Recording", type: .mpeg4Movie) == "Screen Recording.mp4")
        #expect(SavePanel.defaultFileName(name: "Loop", type: .gif) == "Loop.gif")
        #expect(SavePanel.defaultFileName(name: "Untyped", type: nil) == "Untyped")
    }

    @Test func theChosenFormatComesFirstInThePanelsTypes() {
        #expect(SavePanel.pictureTypes(preferring: .heic) == [.heic, .png, .jpeg])
        #expect(SavePanel.pictureTypes(preferring: .jpeg) == [.jpeg, .png, .heic])
    }

    @Test func pickingAFormatRenamesTheFileToMatch() {
        #expect(SavePanel.renamed("Shot.png", to: .jpeg) == "Shot.jpg")
        #expect(SavePanel.renamed("Shot.JPEG", to: .heic) == "Shot.heic")
        // A name with no picture extension (hidden, or a dot of the person's own) gains one rather than losing its end.
        #expect(SavePanel.renamed("Shot", to: .png) == "Shot.png")
        #expect(SavePanel.renamed("v1.2 notes", to: .png) == "v1.2 notes.png")
    }

    @Test func thePanelsOptionsAreKeptAndTheTypedExtensionPicksTheFormat() {
        let options = ScreenshotOutput(format: .png, quality: 0.6, retinaAtOneX: true, convertsToSRGB: true, addsBorder: true)
        let typedJPEG = SavePanel.chosenOutput(for: URL(filePath: "/tmp/Shot.jpg"), options: options)
        #expect(typedJPEG == ScreenshotOutput(format: .jpeg, quality: 0.6, retinaAtOneX: true, convertsToSRGB: true, addsBorder: true))
        // An extension that is no picture format leaves the one picked.
        #expect(SavePanel.chosenOutput(for: URL(filePath: "/tmp/Shot.txt"), options: options) == options)
    }

    @MainActor @Test func changingTheFormatTellsThePanel() {
        let options = PictureSaveOptions(output: .standard)
        var told: [ImageExporter.Format] = []
        options.formatChanged = { told.append($0) }
        options.output.quality = 0.7
        options.output.format = .heic
        options.output.addsBorder = true
        #expect(told == [.heic])
    }

    @MainActor @Test func watermarkCheckboxAppearsOnlyWhenWatermarkIsConfiguredAndTogglesOutput() {
        let without = PictureSaveOptions(output: .standard)
        let viewWithout = PictureSaveOptionsView(options: without)
        #expect(viewWithout.watermark.isHidden)

        let blank = PictureSaveOptions(output: .standard, availableWatermark: Watermark(text: "   "))
        let viewBlank = PictureSaveOptionsView(options: blank)
        #expect(viewBlank.watermark.isHidden)

        let wm = Watermark(text: "Confidential", tone: .light, opacity: 0.25, size: 0.05)
        let enabled = PictureSaveOptions(output: ScreenshotOutput(watermark: wm))
        let viewEnabled = PictureSaveOptionsView(options: enabled)
        #expect(!viewEnabled.watermark.isHidden)
        #expect(viewEnabled.watermark.state == .on)
        viewEnabled.watermark.state = .off
        viewEnabled.watermark.sendAction(viewEnabled.watermark.action, to: viewEnabled.watermark.target)
        #expect(enabled.output.watermark == nil)
        viewEnabled.watermark.state = .on
        viewEnabled.watermark.sendAction(viewEnabled.watermark.action, to: viewEnabled.watermark.target)
        #expect(enabled.output.watermark == wm)

        let optIn = PictureSaveOptions(output: .standard, availableWatermark: wm)
        let viewOptIn = PictureSaveOptionsView(options: optIn)
        #expect(!viewOptIn.watermark.isHidden)
        #expect(viewOptIn.watermark.state == .off)
        viewOptIn.watermark.state = .on
        viewOptIn.watermark.sendAction(viewOptIn.watermark.action, to: viewOptIn.watermark.target)
        #expect(optIn.output.watermark == wm)
    }
}
