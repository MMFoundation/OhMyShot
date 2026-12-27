import AppKit
import Foundation
import OMSCore
@testable import OMSOCR
@testable import OMSUI
import Testing
import Translation
import UniformTypeIdentifiers

/// Exercises the panel's controls with generated images, simulated providers and an in-memory copy destination.
@MainActor
struct OCRPanelPresentationTests {
    private final class Board: OCRPasteboard {
        var writes: [String] = []
        func writeOCRItem(_ item: NSPasteboardItem) -> Bool {
            guard let value = item.string(forType: .string) else { return false }
            writes.append(value)
            return true
        }

        func writeOCRImage(_ image: CGImage, png: Data) -> Bool { false }
    }

    private final class Fixture {
        let suite = "OCRPanelPresentationTests-\(UUID())"
        let defaults: UserDefaults
        let store: CloudModelStore
        let board = Board()
        var reads = 0
        var answer: String?

        init() throws {
            defaults = try #require(UserDefaults(suiteName: suite))
            store = CloudModelStore(defaults: defaults, secrets: InMemorySecretStore())
        }

        isolated deinit { defaults.removePersistentDomain(forName: suite) }

        func model() -> TextRecognitionModel {
            let cloud = TextRecognitionWindowController.Cloud(store: store) { [self] _, _, _ in
                try await read()
            }
            return TextRecognitionModel(
                settings: SettingsStore(defaults: defaults),
                translator: Translator(host: nil, ownsSessions: false) { _, _ in .unsupported },
                cloud: cloud, pasteboard: board
            )
        }

        func read() throws -> CloudReading {
            reads += 1
            guard let answer else { throw CloudReadingError.overloaded(nil) }
            return CloudReading(text: answer, model: "fixture", isComplete: true)
        }
    }

    private static func image(width: Int = 48) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try #require(context.makeImage())
    }

    private static let empty: @Sendable (CGImage) async throws -> TextAnalysis = { _ in
        TextAnalysis(result: OCRResult(lines: [], text: "", duration: .zero), tables: [], codes: [])
    }

    private final class DelayedProvider {
        var reply: (@Sendable (Data?, (any Error)?) -> Void)?

        func item(_ type: UTType) -> NSItemProvider {
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
                Task { @MainActor in self.reply = completion }
                return nil
            }
            return provider
        }

        func finish(_ data: Data?) {
            reply?(data, data == nil ? CocoaError(.fileReadUnknown) : nil)
            reply = nil
        }
    }

    @Test(arguments: [false, true])
    func latePictureCannotReplaceANewerPasteOrReportAnError(fails: Bool) async throws {
        let fixture = try Fixture()
        let model = fixture.model()
        defer { model.unload() }
        let delayed = DelayedProvider()
        defer { delayed.finish(nil) }
        let earlier = try ImageExporter.encoded(Self.image(width: 72), as: .png)
        let latest = try ImageExporter.encoded(Self.image(width: 96), as: .png)
        var opened: [Int] = []
        model.onOpenImage = { image, _, _ in opened.append(image.width) }
        let drop = model.openDropped(file: nil, picture: delayed.item(.png))
        try await requireEventually { delayed.reply != nil }
        #expect(model.pasteImage(.data(latest)))
        try await requireEventually { !opened.isEmpty }
        delayed.finish(fails ? nil : earlier)
        await drop.value
        #expect(drop.isCancelled && opened == [96] && model.notice == nil)
        #expect(model.phase == .loading)
    }

    @Test(arguments: [false, true])
    func lateFileProviderCannotAffectAReplacedOrClosedPanel(close: Bool) async throws {
        let fixture = try Fixture()
        let model = fixture.model()
        defer { model.unload() }
        let delayed = DelayedProvider()
        defer { delayed.finish(nil) }
        model.load(image: try Self.image(), scale: 1, analyze: Self.empty)
        try await requireEventually { model.phase == .empty }
        let drop = model.openDropped(file: delayed.item(.fileURL), picture: nil)
        try await requireEventually { delayed.reply != nil }
        let other = try Self.image(width: 96)
        if close {
            model.unload()
        } else {
            model.load(image: other, scale: 1, analyze: Self.empty)
            try await requireEventually { model.phase == .empty }
        }
        delayed.finish(nil)
        await drop.value
        #expect(drop.isCancelled && model.notice == nil && model.phase == .empty)
        #expect(close ? model.image == nil : model.image === other)
    }

    @Test func aReplacementPromptCannotOverrideANewerPaste() async throws {
        let fixture = try Fixture()
        let model = fixture.model()
        defer { model.unload() }
        let first = try Self.image()
        model.load(image: first, scale: 1, analyze: Self.empty)
        try await requireEventually { model.phase == .empty }
        model.textEdited("Draft")
        let newest = try ImageExporter.encoded(Self.image(width: 96), as: .png)
        var opened: [Int] = []
        model.onOpenImage = { image, _, _ in opened.append(image.width) }
        model.confirmDiscardEdits = { [weak model] in
            model?.pasteImage(.data(newest))
            return true
        }
        let replacement = try Self.image(width: 72)
        #expect(!model.load(image: replacement, scale: 1, analyze: Self.empty))
        try await requireEventually { !opened.isEmpty }
        #expect(opened == [96] && model.image === first && model.text == "Draft")
    }

    @Test(arguments: ["", "Read previously"])
    func onlyANewRequestNamesTheUploadHost(answer: String) async throws {
        let fixture = try Fixture()
        fixture.store.choose(.anthropic)
        try fixture.store.setKey("test")
        let model = fixture.model()
        defer { model.unload() }
        let service = try #require(model.cloudModel)
        let host = try #require(service.host)
        #expect(!CloudToggle.help(for: model, with: service).contains(host))
        model.load(image: try Self.image(), scale: 1, analyze: Self.empty)
        let sends = CloudToggle.help(for: model, with: service)
        #expect(sends.contains(host))

        // Failure has no reusable result. Turning off the toggle should still describe the upload.
        model.readsInCloud = true
        try await requireEventually { !model.isReadingInCloud }
        guard case .failed = model.cloud else { Issue.record("Expected a simulated failure"); return }
        model.readsInCloud = false
        #expect(CloudToggle.help(for: model, with: service) == sends)
        fixture.answer = answer
        model.readsInCloud = true
        try await requireEventually { !model.isReadingInCloud }
        let local = CloudToggle.help(for: model, with: service)
        model.readsInCloud = false
        let cached = CloudToggle.help(for: model, with: service)
        #expect(cached == String(localized: "Show the previous result from \(service.displayName) (⇧⌘R)", bundle: .module))
        #expect(cached != local)
        #expect(!cached.contains(host) && !cached.contains("\n"))
        model.readsInCloud = true
        #expect(fixture.reads == 2 && !model.isReadingInCloud)
        model.retryCloudReading()
        try await requireEventually { !model.isReadingInCloud }
        #expect(fixture.reads == 3)
        model.readsInCloud = false
        #expect(CloudToggle.help(for: model, with: service) == cached)
        fixture.store.choose(.openAI)
        var configuration = try #require(fixture.store.model)
        configuration.model = "other-model"
        fixture.store.update(configuration)
        try fixture.store.setKey("other")
        let other = try #require(model.cloudModel)
        let otherHost = try #require(other.host)
        #expect(CloudToggle.help(for: model, with: other).contains(otherHost))
    }

    @Test func uploadDetailsArePreEncodingEstimates() throws {
        func estimate(_ width: Int, _ height: Int) -> String? {
            CloudToggle.estimate(CloudPicture.plan(width: width, height: height, limits: .openAICompatible))
        }
        #expect(estimate(300, 200) == nil)
        let tall = try #require(estimate(1800, 10600))
        let wide = try #require(estimate(4096, 200))
        let both = try #require(estimate(4096, 6000))
        #expect(tall == String(localized: "Estimated upload of \(10) pieces.", bundle: .module))
        #expect(wide == String(localized: "Estimated upload at \(50)% of the original size.", bundle: .module))
        #expect(both == String(localized: "Estimated upload of \(4) pieces at \(50)% of the original size.", bundle: .module))
    }

    @Test func uprightMathKeepsScriptsAndLiteralTextKeepsItsPunctuation() throws {
        let fixture = try Fixture()
        let model = fixture.model()
        defer { model.unload() }
        #expect(model.copyFormulaAsMathML(#"\mathrm{H_2O} + x + \text{a_b & c^2}"#))
        let result = try #require(fixture.board.writes.first)
        #expect(result.contains(#"<msub><mi mathvariant="normal">H</mi><mn>2</mn></msub>"#))
        #expect(result.contains(#"<mi mathvariant="normal">O</mi>"#))
        #expect(result.contains("<mi>x</mi>") && result.contains("<mtext>a_b &amp; c^2</mtext>"))
        let nested = try #require(FormulaMathML.convert(#"\operatorname{x_i^2}+\mathrm{\frac{a}{\alpha}}+\operatorname{rank}"#))
        #expect(nested.contains(#"<msubsup><mi mathvariant="normal">x</mi><mi mathvariant="normal">i</mi><mn>2</mn></msubsup>"#))
        #expect(nested.contains(#"<mfrac><mi mathvariant="normal">a</mi><mi mathvariant="normal">α</mi></mfrac>"#))
        #expect(nested.contains(#"<mi mathvariant="normal">rank</mi>"#))
        for invalid in [#"\mathrm{X_}"#, #"\operatorname{a^\unknown}"#, #"\mathrm{x_1_2}"#] {
            #expect(!model.copyFormulaAsMathML(invalid))
        }
        #expect(fixture.board.writes == [result] && model.notice != nil)
    }

    @Test func blankLeadingCellsShareTheSameRightStopWhileCodeKeepsItsIndentation() throws {
        let font = NSFont.systemFont(ofSize: 13)
        let rows = "Region\tQ1\nNorth \t12\n\t34\n  \t1,234\nWest\t56\n"
        let text = "州\n" + rows + "\tlet x = 1\n\t\treturn x"
        let blocks = TableTabStops.blocks(in: text, font: font)
        let block = try #require(blocks.first)
        #expect(blocks.count == 1 && block.range == (text as NSString).range(of: rows))
        #expect(block.stops.map(\.alignment) == [.right])
        let storage = NSTextStorage(string: text)
        TableTabStops.apply(blocks, base: .default, to: storage)
        for value in ["North", "34", "1,234", "West"] {
            let index = (text as NSString).range(of: value).location
            let style = try #require(storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle)
            #expect(style.tabStops == block.stops)
        }
        #expect(storage.string == text)
        #expect(TableTabStops.blocks(in: "\tlet x = 1\n\t\treturn x", font: font).isEmpty)
        #expect(TableTabStops.blocks(in: "a\t1\n\t\t2\nb\t3", font: font).count == 2)

        let edge = "\tQ1\nNorth\t12\n\t34"
        let last = (edge as NSString).range(of: "\t34").location
        let known = TableTabStops.blocks(in: edge, font: font, tableRowStarts: [0, last])
        #expect(known.first?.range == NSRange(location: 0, length: (edge as NSString).length))
        #expect(known.first?.stops.map(\.alignment) == [.right])
    }
}
