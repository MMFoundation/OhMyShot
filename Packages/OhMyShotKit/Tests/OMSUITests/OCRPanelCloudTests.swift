import CoreGraphics
import Foundation
@testable import OMSCore
@testable import OMSOCR
import Synchronization
import Testing
@testable import OMSUI

/// Reading with the cloud model in the OCR panel: the toolbar's Read with, or every picture while Settings says so;
/// kept apart from this Mac's reading, and stopped by a new picture or by turning it off.
struct OCRPanelCloudTests {
    private let preferences = UITestPreferences()

    /// Answers each reading when the test says so.
    private nonisolated final class Service: Sendable {
        private typealias Reply = CheckedContinuation<CloudReading, any Error>
        private struct State {
            var reads = 0
            var waiting: (id: UUID, reply: Reply)?
        }
        private let state = Mutex(State())

        var reads: Int { state.withLock { $0.reads } }
        var isWaiting: Bool { state.withLock { $0.waiting != nil } }

        @MainActor func cloud(_ store: CloudModelStore) -> TextRecognitionWindowController.Cloud {
            .init(store: store) { [self] _, _, progress in
                let id = UUID()
                progress(12)
                return try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        let registered = state.withLock { state in
                            state.reads += 1
                            guard state.waiting == nil else { return false }
                            state.waiting = (id, continuation)
                            return true
                        }
                        if !registered {
                            Issue.record("A new cloud read started before the previous read finished")
                            continuation.resume(throwing: CancellationError())
                        } else if Task.isCancelled {
                            // Cancellation can precede registration of the continuation.
                            take(id)?.resume(throwing: CancellationError())
                        }
                    }
                } onCancel: {
                    self.take(id)?.resume(throwing: CancellationError())
                }
            }
        }

        func answer(_ text: String, complete: Bool = true) {
            take()?.resume(returning: CloudReading(text: text, model: "served-model", isComplete: complete, inputTokens: 100, outputTokens: 20))
        }

        func fail(_ error: any Error) {
            take()?.resume(throwing: error)
        }

        private func take(_ id: UUID? = nil) -> Reply? {
            state.withLock { state in
                guard let waiting = state.waiting, id == nil || waiting.id == id else { return nil }
                state.waiting = nil
                return waiting.reply
            }
        }

        @MainActor func unload(_ model: TextRecognitionModel) {
            model.unload()
            #expect(!isWaiting)
            fail(CancellationError())
        }
    }

    private func store(everyPicture: Bool = false, key: Bool = true) throws -> CloudModelStore {
        let store = CloudModelStore(defaults: try preferences.make(), secrets: InMemorySecretStore())
        store.choose(.anthropic)
        if key { try store.setKey("k") }
        store.readsInPanel = everyPicture
        return store
    }

    private func model(_ cloud: TextRecognitionWindowController.Cloud?) throws -> TextRecognitionModel {
        ocrPanelModel(settings: SettingsStore(defaults: try preferences.make()), cloud: cloud)
    }

    private func beginManualRead() async throws -> (Service, TextRecognitionModel) {
        let service = Service()
        let model = try model(service.cloud(store()))
        do {
            model.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis())
            try await requireEventually { model.phase == .ready }
            model.readsInCloud = true
            try await requireEventually { service.isWaiting }
            return (service, model)
        } catch {
            service.unload(model)
            throw error
        }
    }

    private static func analysis(_ lines: [OCRLine] = [line]) -> @Sendable (CGImage) async throws -> TextAnalysis {
        { _ in
            TextAnalysis(result: OCRResult(lines: lines, text: lines.map(\.text).joined(separator: "\n"), duration: .zero), tables: [], codes: [])
        }
    }

    private static let line = OCRLine(text: "Plan Storage", box: CGRect(x: 10, y: 10, width: 120, height: 20), confidence: 1)

    @Test func withoutAUsableModelThereIsNoReadWith() async throws {
        let none = try model(nil)
        defer { none.unload() }
        none.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis())
        #expect(none.cloudModel == nil)
        // Set up but without its key: it can't read, so it isn't offered.
        let service = Service()
        let keyless = try model(service.cloud(store(key: false)))
        defer { service.unload(keyless) }
        keyless.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis())
        #expect(keyless.cloudModel == nil)
        keyless.readsInCloud = true
        #expect(!keyless.readsInCloud)
    }

    @Test func readWithShowsTheModelsTextAndOffShowsThisMacsAgain() async throws {
        let service = Service()
        let model = try model(service.cloud(store()))
        defer { service.unload(model) }
        model.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis())
        try await requireEventually { model.phase == .ready }
        #expect(model.cloudModel?.name == "Claude")
        #expect(service.reads == 0)

        model.readsInCloud = true
        try await requireEventually { service.isWaiting }
        #expect(service.reads == 1)
        try await requireEventually { model.cloud == .reading(characters: 12) }
        #expect(model.isReadingInCloud)
        // This Mac's text stays until the model's comes.
        #expect(model.text == "Plan Storage")

        service.answer("| Plan | Storage |\n|---|---|\n| Pro | 1 TB |")
        try await requireEventually { model.source == .cloud }
        #expect(model.text == "| Plan | Storage |\n|---|---|\n| Pro | 1 TB |")
        #expect(model.lineRanges.isEmpty)
        #expect(model.tables == [OCRTable(rows: [["Plan", "Storage"], ["Pro", "1 TB"]])])
        #expect(model.panes == [.text, .table])

        model.readsInCloud = false
        #expect(model.text == "Plan Storage")
        #expect(model.tables.isEmpty)
        model.readsInCloud = true
        #expect(model.text.hasPrefix("| Plan"))
        // Turned on again, nothing is sent again.
        #expect(service.reads == 1)
    }

    @Test func everyPictureIsReadWhenSettingsSaysSo() async throws {
        let service = Service()
        let model = try model(service.cloud(store(everyPicture: true)))
        defer { service.unload(model) }
        model.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis())
        #expect(model.readsInCloud)
        try await requireEventually { service.isWaiting && model.phase == .ready }
        #expect(model.text == "Plan Storage")
        service.answer("Plan Storage, read in the cloud")
        try await requireEventually { model.source == .cloud }
        #expect(model.text == "Plan Storage, read in the cloud")

        // The next picture is read too, and the last one's reading is gone.
        model.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis())
        try await requireEventually { service.isWaiting && model.phase == .ready }
        #expect(service.reads == 2)
        #expect(model.source == .device)
        #expect(model.text == "Plan Storage")
        service.answer("Second picture")
        try await requireEventually { model.source == .cloud }
        #expect(model.text == "Second picture")
    }

    @Test func aNewPictureStopsTheReadingAndIsntSentByItself() async throws {
        let (service, model) = try await beginManualRead()
        defer { service.unload(model) }

        let replacement = OCRLine(text: "New picture", box: Self.line.box, confidence: 1)
        model.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis([replacement]))
        // The request was cancelled: the service saw it go.
        try await requireEventually { !service.isWaiting }
        #expect(!service.isWaiting)
        #expect(model.cloud == .idle)
        #expect(!model.readsInCloud)
        try await requireEventually { model.phase == .ready }
        #expect(model.text == "New picture")
        #expect(!model.isReadingInCloud && service.reads == 1)
    }

    @Test func turningItOffStopsTheReading() async throws {
        let (service, model) = try await beginManualRead()
        defer { service.unload(model) }
        model.readsInCloud = false
        try await requireEventually { !service.isWaiting }
        #expect(model.cloud == .idle)
        #expect(!model.isReadingInCloud)
        #expect(model.text == "Plan Storage")
        // On again, it reads again.
        model.readsInCloud = true
        try await requireEventually { service.isWaiting }
        #expect(service.reads == 2)
        service.answer("Re-enabled")
        try await requireEventually { model.source == .cloud }
        #expect(model.text == "Re-enabled")
    }

    @Test func retryCancelsOnlyThePendingReadAndPublishesItsReplacement() async throws {
        let (service, model) = try await beginManualRead()
        defer { service.unload(model) }
        model.retryCloudReading()
        try await requireEventually { service.reads == 2 && service.isWaiting }
        #expect(model.text == "Plan Storage")
        service.answer("Replacement")
        try await requireEventually { model.source == .cloud }
        #expect(model.text == "Replacement" && !model.isReadingInCloud)
    }

    @Test func aFailureSaysWhyAndKeepsThisMacsText() async throws {
        let (service, model) = try await beginManualRead()
        defer { service.unload(model) }
        service.fail(CloudReadingError.overloaded(nil))
        try await requireEventually { if case .failed = model.cloud { true } else { false } }
        #expect(model.cloud == .failed(message: CloudReadingError.overloaded(nil).localizedDescription, canRetry: true))
        #expect(model.source == .device)
        #expect(model.text == "Plan Storage")
        model.retryCloudReading()
        try await requireEventually { service.isWaiting }
        #expect(service.reads == 2)
        service.answer("Retried")
        try await requireEventually { model.source == .cloud }
        #expect(model.text == "Retried")
    }

    @Test func handwritingVisionMissedComesFromTheCloud() async throws {
        let service = Service()
        let model = try model(service.cloud(store()))
        defer { service.unload(model) }
        model.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis([]))
        try await requireEventually { model.phase == .empty }
        model.readsInCloud = true
        try await requireEventually { service.isWaiting }
        service.answer("Dear Ann,\nsee you Tuesday.")
        try await requireEventually { model.phase == .ready }
        #expect(model.source == .cloud)
        #expect(model.text == "Dear Ann,\nsee you Tuesday.")
    }

    @Test func anEmptyAnswerLeavesThisMacsTextShown() async throws {
        let (service, model) = try await beginManualRead()
        defer { service.unload(model) }
        service.answer("")
        try await requireEventually { if case .read = model.cloud { true } else { false } }
        guard case .read(let result) = model.cloud else { Issue.record("Expected a completed empty read"); return }
        #expect(result.reading.isComplete && result.reading.text.isEmpty)
        #expect(!model.isReadingInCloud)
        #expect(model.readsInCloud)
        #expect(model.source == .device)
        #expect(model.text == "Plan Storage")
    }

    @Test func cloudReadingAndEditedTextSupportTextOnlyTranslation() async throws {
        let service = Service()
        let defaults = try preferences.make()
        let settings = SettingsStore(defaults: defaults)
        settings.translationTarget = "zh-Hant"
        let model = try ocrPanelModel(settings: settings, cloud: service.cloud(store()))
        defer { service.unload(model) }
        model.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis())
        try await requireEventually { model.phase == .ready }

        model.readsInCloud = true
        try await requireEventually { service.isWaiting }
        service.answer("简体中文第一段\n\n简体中文第二段")
        try await requireEventually { model.source == .cloud }
        // Changing the line breaks doesn't touch the cloud's text.
        model.joinLines = true
        #expect(model.text == "简体中文第一段\n\n简体中文第二段")

        // Translating Cloud OCR keeps Cloud mode active and produces a text-only paragraph translation.
        model.translates = true
        try await requireEventually { model.translation != nil && !model.isTranslating }
        #expect(model.readsInCloud)
        #expect(model.source == .cloud)
        #expect(model.translation?.isTextOnly == true)
        #expect(model.translation?.image == nil)
        #expect(model.translation?.text == "簡體中文第一段\n簡體中文第二段")

        // Turning off Cloud switches to edited/device text cleanly.
        model.translates = false
        model.readsInCloud = false
        model.textEdited("简体中文修改")
        model.translates = true
        try await requireEventually { model.translation != nil && !model.isTranslating }
        #expect(model.translation?.isTextOnly == true)
        #expect(model.translation?.image == nil)
        #expect(model.translation?.text == "簡體中文修改")
        model.translates = false
    }

    @Test func cloudModelRefreshesDynamicallyAndSupportsRereadAfterCompletion() async throws {
        let service = Service()
        let store = try store(key: false)
        let model = try model(service.cloud(store))
        defer { service.unload(model) }
        model.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis())
        try await requireEventually { model.phase == .ready }
        #expect(model.cloudModel == nil)

        // Setting a key in Settings makes cloudModel available immediately without reloading the image.
        try store.setKey("k")
        #expect(model.cloudModel != nil)

        model.readsInCloud = true
        try await requireEventually { service.isWaiting }
        service.answer("First truncated read", complete: false)
        try await requireEventually { model.source == .cloud }
        #expect(model.text == "First truncated read")

        // Re-read works even after a completed or truncated reading.
        model.retryCloudReading()
        try await requireEventually { service.isWaiting }
        #expect(service.reads == 2)
        service.answer("Second complete read", complete: true)
        try await requireEventually { model.text == "Second complete read" }
        #expect(model.text == "Second complete read")

        store.clearKey()
        #expect(model.cloudModel == nil)
    }

    @Test func pureQRCodeImageCannotCopyEmptyText() async throws {
        let model = try model(nil)
        defer { model.unload() }
        let qr = OCRCode(payload: "https://example.com", kind: .qr, box: CGRect(x: 10, y: 10, width: 80, height: 80))
        model.load(image: ocrPanelImage(), scale: 2, analyze: { _ in
            TextAnalysis(result: OCRResult(lines: [], text: "", duration: .zero), tables: [], codes: [qr])
        })
        try await requireEventually { model.phase == .ready }
        #expect(model.codes == [qr])
        #expect(model.text.isEmpty)
        #expect(!model.canCopy)
        model.copyText()
        #expect(!model.copied)
    }

    @Test func confirmDiscardEditsGuardsReplacingEditedText() async throws {
        let model = try model(nil)
        defer { model.unload() }
        model.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis())
        try await requireEventually { model.phase == .ready }
        model.textEdited("My edited notes")
        #expect(model.edited)

        var prompts = 0
        model.confirmDiscardEdits = {
            prompts += 1
            return false
        }
        model.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis([OCRLine(text: "Replacement", box: CGRect(x: 0, y: 0, width: 50, height: 20), confidence: 1)]))
        #expect(prompts == 1)
        #expect(model.text == "My edited notes")
        #expect(model.edited)

        model.confirmDiscardEdits = {
            prompts += 1
            return true
        }
        model.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis([OCRLine(text: "Replacement", box: CGRect(x: 0, y: 0, width: 50, height: 20), confidence: 1)]))
        try await requireEventually { model.text == "Replacement" }
        #expect(prompts == 2)
        #expect(model.text == "Replacement")
        #expect(!model.edited)
    }

    @Test func asyncSecondReadingRefinerUpdatesLinesAfterVisionShowsImmediately() async throws {
        let model = try model(nil)
        defer { model.unload() }
        let release = OCRPanelGate()
        defer { release.open() }
        let refinedLine = OCRLine(text: "Refined by L2", box: Self.line.box, confidence: 1)
        model.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis(), secondReadingRefiner: { _, _ in
            await release.wait()
            return [refinedLine]
        })
        try await requireEventually { model.phase == .ready }
        // Vision's text is visible immediately before L2 finishes.
        #expect(model.text == "Plan Storage")

        release.open()
        try await requireEventually { model.text == "Refined by L2" }
        #expect(model.text == "Refined by L2")
    }

    @Test func seededCloudReadingAvoidsDuplicateRequest() async throws {
        let service = Service()
        let model = try model(service.cloud(store(everyPicture: true)))
        defer { service.unload(model) }
        let seeded = CloudReading(text: "Seeded from Capture Text", model: "claude", isComplete: true)
        let provider = try #require(model.cloudModel)
        model.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis(), seededCloudReading: seeded, seededCloudModel: provider)
        try await requireEventually { model.phase == .ready && model.source == .cloud && model.lines == [Self.line] }
        #expect(!model.isReadingInCloud)
        #expect(model.text == "Seeded from Capture Text")
        #expect(service.reads == 0)
    }

    @Test func slowSelectionHighlightShowsPreparingStatusAfterDelay() async throws {
        let original = TextSelectionHighlight.slowNoticeDelay
        TextSelectionHighlight.slowNoticeDelay = .milliseconds(25)
        defer { TextSelectionHighlight.slowNoticeDelay = original }

        let highlight = TextSelectionHighlight()
        defer { highlight.cancel() }
        highlight.show(CGRect(x: 100, y: 100, width: 160, height: 40))
        #expect(highlight.currentStatus == nil)
        try await requireEventually { highlight.currentStatus != nil }
        #expect(!highlight.takesEscape)
        #expect(highlight.currentStatus == TextSelectionHighlight.preparingStatus(takesEscape: false))
        highlight.hide()
        #expect(highlight.currentStatus == nil)
    }

    @Test func formulasReadLaterGoIntoThisMacsTextOnly() async throws {
        let service = Service()
        let model = try model(service.cloud(store()))
        defer { service.unload(model) }
        let formula = FormulaMerge.Formula(kind: .display, box: CGRect(x: 10, y: 60, width: 200, height: 40), latex: "x^2")
        let release = OCRPanelGate()
        defer { release.open() }
        let formulas = TextRecognitionWindowController.Elements(
            read: { _, found in
                found(.init(formulas: 1, tables: 0))
                await release.wait()
                return .init(formulas: [formula])
            },
            merge: { lines, formulas, _ in lines + formulas.map { OCRLine(text: "$\($0.latex)$", box: $0.box, confidence: 1, math: .display) } }
        )
        model.load(image: ocrPanelImage(), scale: 2, analyze: Self.analysis(), elements: formulas)
        try await requireEventually { model.phase == .ready }
        model.readsInCloud = true
        try await requireEventually { service.isWaiting }
        service.answer("Plan Storage\n$$x^2$$")
        try await requireEventually { model.source == .cloud && model.beingRead != nil }
        #expect(model.lines == [Self.line])
        release.open()
        try await requireEventually { model.beingRead == nil && model.lines.count == 2 }
        #expect(model.text == "Plan Storage\n$$x^2$$")
        model.readsInCloud = false
        #expect(model.text == "Plan Storage\n$x^2$")
    }

    @Test func cloudReadingRecoversWhenVisionFailsFirst() async throws {
        let service = Service()
        let model = try model(service.cloud(store()))
        defer { service.unload(model) }
        model.load(image: ocrPanelImage(), scale: 2, analyze: { _ in throw OCRError.timedOut })
        try await requireEventually { if case .failed = model.phase { true } else { false } }
        guard case .failed = model.phase else { Issue.record("Expected failed phase"); return }

        model.readsInCloud = true
        try await requireEventually { service.isWaiting }
        service.answer("Recovered from cloud")
        try await requireEventually { model.phase == .ready }
        #expect(model.source == .cloud)
        #expect(model.text == "Recovered from cloud")

        // Turning Cloud off returns to the failed local state; turning it back on restores the cached cloud text.
        model.readsInCloud = false
        guard case .failed = model.phase else { Issue.record("Expected failed phase after toggling off cloud"); return }
        model.readsInCloud = true
        #expect(model.phase == .ready)
        #expect(model.source == .cloud)
        #expect(model.text == "Recovered from cloud")
        #expect(service.reads == 1)
    }

    @Test func visionFailureWhileCloudIsReadingDoesNotHideCloudResult() async throws {
        let service = Service()
        let model = try model(service.cloud(store(everyPicture: true)))
        defer { service.unload(model) }
        model.load(image: ocrPanelImage(), scale: 2, analyze: { _ in throw OCRError.timedOut })
        try await requireEventually { service.isWaiting }
        try? await Task.sleep(for: .milliseconds(30))
        // Local Vision failure must not overwrite loading with .failed while Cloud is actively reading.
        #expect(model.phase == .loading)

        service.answer("Read by cloud despite Vision failure")
        try await requireEventually { model.phase == .ready }
        #expect(model.source == .cloud)
        #expect(model.text == "Read by cloud despite Vision failure")
    }

    @Test func visionFailureAfterCloudSucceededDoesNotOverwriteCloudResult() async throws {
        let service = Service()
        let model = try model(service.cloud(store(everyPicture: true)))
        defer { service.unload(model) }
        let releaseVision = OCRPanelGate()
        defer { releaseVision.open() }
        model.load(image: ocrPanelImage(), scale: 2, analyze: { _ in
            await releaseVision.wait()
            throw OCRError.timedOut
        })
        try await requireEventually { service.isWaiting }
        service.answer("Fast cloud reading")
        try await requireEventually { model.phase == .ready && model.source == .cloud }
        #expect(model.text == "Fast cloud reading")

        // Now let local Vision fail after Cloud already succeeded.
        releaseVision.open()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.phase == .ready)
        #expect(model.source == .cloud)
        #expect(model.text == "Fast cloud reading")
    }

    @Test func cloudFailureAfterVisionFailureSurfacesFailureInsteadOfStickingOnLoading() async throws {
        let service = Service()
        let model = try model(service.cloud(store(everyPicture: true)))
        defer { service.unload(model) }
        model.load(image: ocrPanelImage(), scale: 2, analyze: { _ in throw OCRError.timedOut })
        try await requireEventually { service.isWaiting }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(model.phase == .loading)

        service.fail(CloudReadingError.overloaded(nil))
        try await requireEventually { if case .failed = model.phase { true } else { false } }
        guard case .failed = model.phase else { Issue.record("Expected failed phase when both Vision and Cloud fail"); return }
    }

    @Test func localAndRemoteModelsUseDistinctSymbols() {
        let localAddresses = [
            "http://localhost:11434/v1",
            "http://127.0.0.1:11434/v1",
            "http://[::1]:11434/v1",
            "http://studio.local:11434/v1",
        ]
        for address in localAddresses {
            let local = CloudModel(kind: .openAICompatible, name: "Ollama", address: address, model: "qwen2.5vl")
            #expect(CloudToggle.symbol(for: local) == "desktopcomputer", "\(address)")
        }
        let remoteAnthropic = CloudModel.Preset.anthropic.makeModel()
        let remoteOpenAI = CloudModel.Preset.openAI.makeModel()
        #expect(CloudToggle.symbol(for: remoteAnthropic) == "cloud")
        #expect(CloudToggle.symbol(for: remoteOpenAI) == "cloud")
    }

    @Test func selectionHighlightStatusCapsulePositionsInsideDisplay() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let capsule = CGSize(width: 220, height: 24)
        // Normal case: centered 10 pt below the selection.
        let middle = CGRect(x: 500, y: 400, width: 200, height: 100)
        let below = TextSelectionHighlight.statusOrigin(capsuleSize: capsule, selection: middle, visibleFrame: visible)
        #expect(below == CGPoint(x: 490, y: 366))

        // Near bottom edge: flips 10 pt above the selection.
        let nearBottom = CGRect(x: 500, y: 10, width: 200, height: 100)
        let above = TextSelectionHighlight.statusOrigin(capsuleSize: capsule, selection: nearBottom, visibleFrame: visible)
        #expect(above == CGPoint(x: 490, y: 120))

        // Near left edge: clamps 6 pt inside the display.
        let nearLeft = CGRect(x: 0, y: 400, width: 60, height: 100)
        let clamped = TextSelectionHighlight.statusOrigin(capsuleSize: capsule, selection: nearLeft, visibleFrame: visible)
        #expect(clamped == CGPoint(x: 6, y: 366))

        // Full-height selection: tucks 10 pt inside the bottom of the selection.
        let fullHeight = CGRect(x: 500, y: 0, width: 200, height: 900)
        let tucked = TextSelectionHighlight.statusOrigin(capsuleSize: capsule, selection: fullHeight, visibleFrame: visible)
        #expect(tucked == CGPoint(x: 490, y: 10))
    }
}
