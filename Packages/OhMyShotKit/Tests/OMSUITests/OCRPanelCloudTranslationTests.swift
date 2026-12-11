import CoreGraphics
import Foundation
@testable import OMSCore
@testable import OMSOCR
import Testing
@testable import OMSUI

/// Translating in the OCR panel with the cloud model Settings › Text › Cloud translation chose: the model's translation
/// in place of this Mac's, and this Mac's with why when the model can't translate.
struct OCRPanelCloudTranslationTests {
    /// Translates each text as told: "雲：" before it, or an error.
    private nonisolated final class Service: @unchecked Sendable {
        private let lock = NSLock()
        private var _asked: [(texts: [Int: String], target: String, model: String)] = []
        private var _failure: (any Error)?

        var asked: [(texts: [Int: String], target: String, model: String)] { lock.withLock { _asked } }
        var failure: (any Error)? {
            get { lock.withLock { _failure } }
            set { lock.withLock { _failure = newValue } }
        }

        func translate(_ texts: [Int: String], _ target: String, _ model: CloudModel) throws -> [Int: String] {
            let failure = lock.withLock {
                _asked.append((texts, target, model.model))
                return _failure
            }
            if let failure { throw failure }
            return texts.mapValues { "雲：\($0)" }
        }
    }

    private static func image() -> CGImage {
        let context = CGContext(
            data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        return context.makeImage()!
    }

    /// Simplified Chinese, which this Mac makes Traditional character by character, without the Translation
    /// framework's models.
    private static let line = OCRLine(text: "简体中文第一段", box: CGRect(x: 10, y: 10, width: 160, height: 20), confidence: 1)

    private static func analysis(_ line: OCRLine = line) -> @Sendable (CGImage) async throws -> TextAnalysis {
        { _ in TextAnalysis(result: OCRResult(lines: [line], text: line.text, duration: .zero), tables: [], codes: []) }
    }

    private static func settle(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// A panel translating into Traditional Chinese, with Claude set up and, when `chosen`, chosen to translate.
    private static func panel(chosen: Bool = true) throws -> (TextRecognitionModel, SettingsStore, CloudModel, Service) {
        let defaults = UserDefaults(suiteName: "OCRPanelCloudTranslationTests-\(UUID().uuidString)")!
        let store = CloudModelStore(defaults: defaults, secrets: InMemorySecretStore())
        store.choose(.anthropic)
        try store.setKey("k")
        let claude = try #require(store.model)
        let settings = SettingsStore(defaults: defaults)
        settings.translationTarget = "zh-Hant"
        if chosen { settings.translationModel = CloudModel.Choice(claude) }
        let service = Service()
        let cloud = TextRecognitionWindowController.Cloud(
            store: store,
            read: { _, _, _ in throw CancellationError() },
            translate: { texts, _, target, model in try service.translate(texts, target, model) }
        )
        return (TextRecognitionModel(settings: settings, translator: Translator(), cloud: cloud), settings, claude, service)
    }

    @Test func theChosenModelTranslatesWhatWasRead() async throws {
        let (model, _, claude, service) = try Self.panel()
        model.load(image: Self.image(), scale: 2, analyze: Self.analysis())
        await Self.settle { model.phase == .ready }
        #expect(model.translationCloudModel == claude)

        model.translates = true
        await Self.settle { model.translation != nil && !model.isTranslating }
        #expect(service.asked.count == 1)
        #expect(service.asked.first?.texts == [0: "简体中文第一段"])
        #expect(service.asked.first?.target == "zh-Hant")
        #expect(service.asked.first?.model == "claude-opus-5-5")
        #expect(model.translation?.text == "雲：简体中文第一段")
        #expect(model.translation?.image != nil)
        #expect(model.cloudTranslation == .translated(claude))
        #expect(model.translationSummary?.hasSuffix(" · Claude") == true)
    }

    @Test func whenTheModelCantThisMacTranslatesAndTheWindowSaysWhy() async throws {
        let (model, _, claude, service) = try Self.panel()
        service.failure = CloudReadingError.keyRejected("invalid x-api-key")
        model.load(image: Self.image(), scale: 2, analyze: Self.analysis())
        await Self.settle { model.phase == .ready }

        model.translates = true
        await Self.settle { model.translation != nil && !model.isTranslating }
        #expect(model.translation?.text == "簡體中文第一段")
        #expect(model.cloudTranslation == .failed(claude, message: CloudReadingError.keyRejected("invalid x-api-key").localizedDescription, canRetry: false))
        #expect(model.translationSummary?.contains("Claude") == false)

        // A refused key offers no Try Again; once it is put right, turning Translate off and on asks the model again.
        service.failure = CloudReadingError.overloaded(nil)
        model.translates = false
        model.translates = true
        await Self.settle { model.translation != nil && !model.isTranslating }
        #expect(service.asked.count == 2)
        // Busy, it may answer next time: Try Again asks it again, and its translation takes this Mac's place.
        #expect(model.cloudTranslation == .failed(claude, message: CloudReadingError.overloaded(nil).localizedDescription, canRetry: true))
        service.failure = nil
        model.translate()
        await Self.settle { model.translation != nil && !model.isTranslating }
        #expect(service.asked.count == 3)
        #expect(model.translation?.text == "雲：简体中文第一段")
        #expect(model.cloudTranslation == .translated(claude))

        // Its translation is kept: turned off and on again, the model isn't asked again.
        model.translates = false
        model.translates = true
        #expect(model.translation?.text == "雲：简体中文第一段")
        #expect(service.asked.count == 3)
    }

    @Test func nothingGoesToTheCloudUnlessChosenAndAllowed() async throws {
        let (model, settings, claude, service) = try Self.panel(chosen: false)
        model.load(image: Self.image(), scale: 2, analyze: Self.analysis())
        await Self.settle { model.phase == .ready }
        model.translates = true
        await Self.settle { model.translation != nil && !model.isTranslating }
        #expect(model.translation?.text == "簡體中文第一段")
        #expect(model.cloudTranslation == nil)
        #expect(service.asked.isEmpty)

        // Chosen in Settings while the window is open: translating again asks it.
        settings.translationModel = CloudModel.Choice(claude)
        model.translates = false
        model.translates = true
        await Self.settle { model.translation != nil && !model.isTranslating }
        #expect(model.translation?.text == "雲：简体中文第一段")
        #expect(service.asked.count == 1)

        // A window automation opened sends nothing.
        model.translates = false
        model.load(image: Self.image(), scale: 2, analyze: Self.analysis(), allowsCloud: false)
        await Self.settle { model.phase == .ready }
        #expect(model.translationCloudModel == nil)
        model.translates = true
        await Self.settle { model.translation != nil && !model.isTranslating }
        #expect(model.translation?.text == "簡體中文第一段")
        #expect(service.asked.count == 1)
    }
}
