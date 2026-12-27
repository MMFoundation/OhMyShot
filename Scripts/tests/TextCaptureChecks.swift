import CoreGraphics
import Foundation
import OMSCore
import OMSOCR
import OMSUI
@testable import OhMyShot

/// Scripts/test-capture-delivery.sh --text. Uses synthetic readings and an in-memory writer.
@main @MainActor
enum TextCaptureChecks {
    typealias Reading = TextCaptureCoordinator.ReadingResult
    typealias Refresh = LiveTranslationCoordinator.Refresh

    static func main() async throws {
        checkDelivery()
        checkFormulaPack()
        try await checkLiveSettings()
        print("Text delivery, formula availability and live translation settings checks passed.")
    }

    static func checkDelivery() {
        func reading(_ lines: [String], joined: Bool) -> Reading {
            let lines = lines.enumerated().map { index, text in
                OCRLine(text: text, box: CGRect(x: 0, y: index * 28, width: text.count * 10, height: 20),
                        confidence: 1, wrapsToNextLine: index == 0)
            }
            let result = TextCaptureCoordinator.Recognition(
                lines: lines, selection: .zero, joined: joined, copiesToClipboard: true, note: "Fixture"
            )
            return Reading(text: result.text, selection: result.selection, note: result.note, recognition: result)
        }
        let prose = ["This paragraph", "continues here."]
        let kept = reading(prose, joined: false), joined = reading(prose, joined: true)
        let single = reading(["Alone"], joined: false)
        let code = reading(["func run() {", "return nil", "}"], joined: true)
        precondition(kept.copiedCard == .copied(text: prose.joined(separator: "\n"), joined: false, canJoin: true))
        precondition(joined.copiedCard == .copied(text: prose.joined(separator: " "), joined: true, canJoin: true))
        precondition(single.copiedCard == .copied(text: "Alone", joined: false, canJoin: false))
        precondition(code.copiedCard == .copied(text: code.text, joined: true, canJoin: false))

        let cloud = Reading(text: "Cloud result", selection: .zero, note: "Reader")
        let barcode = Reading(text: "123456", selection: .zero, note: "Barcode")
        let latex = FormulaDelimiter.inlineDollar.wrap("x^2")
        let formula = Reading(text: latex, selection: .zero, note: nil, formula: true)
        precondition(formula.copiedCard == .copiedFormula(latex: "$x^2$"))
        var state = TextCaptureCoordinator.ReadingState()
        var writes = [String]()
        func reject(_ text: String) -> Bool { writes.append(text); return false }
        func accept(_ text: String) -> Bool { writes.append(text); return true }
        for result in [kept, joined, cloud, barcode, formula] {
            writes.removeAll()
            precondition(state.publish(result, copiesToClipboard: false, clipboardChanged: false, write: reject))
            precondition(writes.isEmpty && state.uncopied == nil)
            precondition(!state.publish(result, copiesToClipboard: true, clipboardChanged: true, write: accept))
            precondition(writes.isEmpty && state.uncopied?.text == result.text)
            for _ in 0..<2 {
                let pending = state.uncopied!
                precondition(!state.publish(pending, copiesToClipboard: true, clipboardChanged: false, write: reject))
                precondition(state.last == nil && state.uncopied?.copiedCard == result.copiedCard)
                precondition(state.uncopied?.note == result.note)
            }
            let pending = state.uncopied!
            precondition(state.publish(pending, copiesToClipboard: true, clipboardChanged: false, write: accept))
            precondition(state.uncopied == nil && state.last?.joined == result.recognition?.joined)
            precondition(writes == [result.text, result.text, result.text])
        }
    }

    static func checkFormulaPack() {
        let disabled = FormulaPackIssue.unavailable(enabled: false, needsRepair: false)
        let repair = FormulaPackIssue.unavailable(enabled: true, needsRepair: true)
        let missing = FormulaPackIssue.unavailable(enabled: true, needsRepair: false)
        precondition(disabled == .disabled && repair == .repair && missing == .missing)
        for issue in [disabled, repair, missing] {
            precondition(ShortcutFailure.needsFormulaPack(issue).localizedStringResource.key == issue.message.key)
        }
        precondition(Set([disabled.message.key, repair.message.key, missing.message.key]).count == 3)
    }

    static func checkLiveSettings() async throws {
        let suite = "TextCaptureChecks-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.translationTarget = "en"
        settings.liveTranslationPlacement = .replace
        settings.liveTranslationAppearsInRecordings = true
        var watching = true
        var events = [(Refresh, Bool)]()
        let observer = LiveTranslationCoordinator.observeSettings(settings, watching: { watching }) { refresh, visibility in
            events.append((refresh, visibility))
        }
        defer { observer.cancel() }
        func expect(_ refresh: Refresh, visibility: Bool = false, after change: () -> Void) async throws {
            change()
            let deadline = ContinuousClock.now + .seconds(2)
            while events.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
            precondition(events.count == 1 && events[0] == (refresh, visibility))
            events.removeAll()
        }
        // A settings change can happen before the observer's first turn.
        try await expect(.read) { settings.translationTarget = "ja" }
        try await expect(.render) { settings.liveTranslationPlacement = .beside }
        try await expect(.toolbar, visibility: true) { settings.liveTranslationAppearsInRecordings = false }
        try await expect(.toolbar, visibility: true) { settings.liveTranslationAppearsInRecordings = true }
        try await expect(.read) {
            settings.translationTarget = "en"
            settings.liveTranslationPlacement = .replace
        }
        watching = false
        try await expect(.toolbar) { settings.translationTarget = "de" }
        try await expect(.toolbar) { settings.liveTranslationPlacement = .beside }
        try await expect(.toolbar, visibility: true) { settings.liveTranslationAppearsInRecordings = false }
        observer.cancel()
        await observer.value
        precondition(events.isEmpty)
    }
}
