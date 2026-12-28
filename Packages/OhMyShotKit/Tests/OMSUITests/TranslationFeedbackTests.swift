import AppKit
import Foundation
import OMSCore
import Testing
@testable import OMSOCR
@testable import OMSUI

@MainActor
struct TranslationFeedbackTests {
    private final class Clipboard: OCRPasteboard {
        var accepts = false
        var text: String?

        func writeOCRItem(_ item: NSPasteboardItem) -> Bool {
            guard accepts, let value = item.string(forType: .string) else { return false }
            text = value
            return true
        }

        func writeOCRImage(_ image: CGImage, png: Data) -> Bool { false }
    }

    @Test func textCopyReportsARejectedWrite() {
        let clipboard = Clipboard()
        let rejected = TextCopier.publish("First", to: clipboard)
        #expect(rejected == .writeFailed)
        #expect(rejected.message == String(localized: "Couldn’t copy", bundle: .module))
        #expect(clipboard.text == nil)
        clipboard.accepts = true
        #expect(TextCopier.publish("Second", to: clipboard) == .copied(characters: 6))
        #expect(clipboard.text == "Second")
    }

    @Test func overlayFailureKeepsCompletedTranslationCopyableWithoutResending() throws {
        let model = TranslationCardModel()
        let clipboard = Clipboard()
        clipboard.accepts = true
        let target = Locale.Language(identifier: "ja")
        var outcome = Translator.Outcome(target: target)
        outcome.translations = [0: "完了"]
        var result = TranslationCard.Result(outcome: outcome, text: "完了")
        result.overlayUnavailable = true
        model.fill("Done", target: "ja", languages: [target], completed: result) { _, _, _ in
            Issue.record("Rendering failure must not submit another request")
            throw CancellationError()
        }
        defer { model.stop() }
        #expect(model.phase == .translated(result))
        #expect(!model.isTranslating && model.translation == nil)
        model.copy(to: clipboard)
        #expect(clipboard.text == "完了")
        let issues: [TranslationProblem] = [.capture, .recognition, .empty, .skipped, .translation, .rendering]
        #expect(Set(issues.map(\.message)).count == issues.count)
        for issue in issues {
            #expect(LiveTranslationToolbar.Status.failure(issue).title == issue.message)
        }
    }

    @Test func copyFeedbackBelongsOnlyToTheVisibleTranslation() async throws {
        let model = TranslationCardModel(typingPause: .zero)
        let clipboard = Clipboard()
        func fill(_ text: String) {
            model.fill(text, target: "en", languages: []) { source, _, target in
                var outcome = Translator.Outcome(target: target ?? Locale.Language(identifier: "en"))
                outcome.translations = [0: source]
                return TranslationCard.Result(outcome: outcome, text: source)
            }
        }
        fill("First")
        await model.translation?.value
        clipboard.accepts = true
        model.copy(to: clipboard)
        let oldReset = try #require(model.copiedReset)
        #expect(model.copyFeedback == .copied)
        model.chooseTarget("ja")
        #expect(oldReset.isCancelled)
        // The old translation is still visible and copyable while a replacement is in flight.
        model.copy(to: clipboard)
        let pendingReset = try #require(model.copiedReset)
        await model.translation?.value
        #expect(pendingReset.isCancelled)
        #expect(model.copyFeedback == .idle)
        model.copy(to: clipboard)
        fill("Second")
        await model.translation?.value
        #expect(model.copyFeedback == .idle)
        #expect(clipboard.text == "First")
        model.copy(to: clipboard)
        await oldReset.value
        await pendingReset.value
        #expect(model.copyFeedback == .copied)
        #expect(clipboard.text == "Second")
        clipboard.accepts = false
        model.copy(to: clipboard)
        #expect(model.copyFeedback == .failed)
        let failureReset = try #require(model.copiedReset)
        model.stop()
        #expect(failureReset.isCancelled)
        #expect(model.copyFeedback == .idle && model.copiedReset == nil)
    }

    @Test func lensChoiceTracksTheDisplayedRequestAndPendingSwitch() {
        var lens = LensTargetSelection(displayed: Locale.Language(identifier: "en"))
        let switches = ["en", "ja", "ja", "fr", "en"].map { lens.choose($0) }
        #expect(switches == [false, true, false, true, true])
        lens.pending = nil
        let afterCancellation = ["en", ""].map { lens.choose($0) }
        #expect(afterCancellation == [false, true])
        var automatic = LensTargetSelection(displayed: nil)
        let explicitThenAutomatic = ["", "en", ""].map { automatic.choose($0) }
        #expect(explicitThenAutomatic == [false, true, true])
    }

    @Test func originalMenuSelectionOutlastsModifierChanges() {
        var display = LensOriginalDisplay()
        display.update(.option)
        #expect(display.showsOriginal && !display.menuSelection)
        display.update([])
        #expect(!display.showsOriginal)
        display.menuSelection.toggle()
        for flags: NSEvent.ModifierFlags in [.shift, .command, [], .option, []] {
            display.update(flags)
            #expect(display.showsOriginal && display.menuSelection)
        }
        display.menuSelection.toggle()
        #expect(!display.showsOriginal)
    }

    @Test func preparingStatusUsesOnlyTheAvailableShortcut() {
        #expect(TextSelectionHighlight.preparingStatus(takesEscape: false) == String(localized: "Preparing text recognition…", bundle: .module))
        #expect(TextSelectionHighlight.preparingStatus(takesEscape: true) == String(localized: "Preparing text recognition… · Esc", bundle: .module))
    }

    @Test func resultNotesWrapAfterDetailsWithoutEmptyChipRows() throws {
        let card = TextResultCard()
        let note = "Extra detail to wrap onto the second line of the narrow card."
        func show(_ state: TextResultHUD.State, note: String?) -> CGFloat {
            card.show(state, note: note, canOpenInPanel: false)
            card.frame.size = card.fittingSize(width: 210)
            card.layout()
            return card.frame.height
        }
        let detailOnly = show(.empty, note: nil)
        let both = show(.empty, note: note)
        let fields = card.subviews.compactMap { $0 as? NSTextField }
        let prompt = String(localized: "Try a larger area, or text with more contrast.", bundle: .module)
        let detail = try #require(fields.first { $0.stringValue == prompt })
        let extra = try #require(fields.first { $0.stringValue == note })
        #expect(extra.frame.minY == detail.frame.maxY + 4)
        #expect(both > detailOnly)
        let copied = TextResultHUD.State.copied(text: "word", joined: false, canJoin: false)
        let noteOnly = show(copied, note: note)
        #expect(detail.isHidden && !extra.isHidden)
        #expect(card.joinButton.isHidden && card.openInPanelButton.isHidden)
        let neither = show(copied, note: nil)
        #expect(extra.isHidden)
        #expect(noteOnly - neither == both - detailOnly)
    }

    @Test func liveTranslateChipsExposeTheirCurrentValuesWithoutAWindow() throws {
        let view = ToolbarContentView(actions: .init(
            onChangePlacement: { _ in }, onSelectScope: { _ in }, onChangeTargetLanguage: { _ in },
            onToggleAppearsInRecordings: {}, onTogglePause: {}, onRefreshNow: {}, onClose: {}
        ))
        func controls(in view: NSView) -> [NSControl] {
            if let control = view as? NSControl { return [control] }
            return view.subviews.flatMap { controls(in: $0) }
        }
        view.apply(.init())
        let buttons = controls(in: view)
        func chip(_ role: NSAccessibility.Role, _ label: String) throws -> NSControl {
            try #require(buttons.first { $0.accessibilityRole() == role && $0.accessibilityLabel() == label })
        }
        let scope = try chip(.popUpButton, String(localized: "Choose what Live Translate watches", bundle: .module))
        let language = try chip(.popUpButton, String(localized: "Target translation language", bundle: .module))
        let replace = try chip(.radioButton, String(localized: "Replace", bundle: .module))
        let beside = try chip(.radioButton, String(localized: "Beside", bundle: .module))
        #expect(scope.accessibilityValue() as? String == String(localized: "Screen", bundle: .module))
        #expect(language.accessibilityValue() as? String == String(localized: "Auto", bundle: .module))
        #expect((replace.accessibilityValue() as? NSNumber)?.boolValue == true)
        #expect((beside.accessibilityValue() as? NSNumber)?.boolValue == false)
        let title = "中文（繁體，香港特別行政區）"
        view.apply(.init(placement: .beside, scope: .area, targetLanguageID: "zh-Hant", targetLanguageTitle: title))
        #expect(scope.accessibilityValue() as? String == String(localized: "Area", bundle: .module))
        #expect(language.accessibilityValue() as? String == title)
        #expect((replace.accessibilityValue() as? NSNumber)?.boolValue == false)
        #expect((beside.accessibilityValue() as? NSNumber)?.boolValue == true)
        let wide = language.intrinsicContentSize.width
        view.apply(.init(scope: .window))
        #expect(scope.accessibilityValue() as? String == String(localized: "Window", bundle: .module))
        #expect(language.intrinsicContentSize.width < wide)
    }
}
