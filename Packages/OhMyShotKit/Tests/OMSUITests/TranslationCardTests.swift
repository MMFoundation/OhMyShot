import CoreGraphics
import Foundation
import OMSCore
import Testing
@preconcurrency import Translation
@testable import OMSOCR
@testable import OMSUI

/// Where the Translation Card opens, and where it stays while Keep Open holds it.
struct TranslationCardPlacementTests {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
    private let size = CGSize(width: 360, height: 220)
    private var inside: CGRect { screen.insetBy(dx: TranslationCard.edge, dy: TranslationCard.edge) }

    @Test func itOpensBesideThePointerClearOfTheTextDraggedOver() {
        let selection = CGRect(x: 600, y: 400, width: 240, height: 90)
        // Dragged down and to the right, a drag ends at the bottom right corner (AppKit's y grows upward).
        let pointer = CGPoint(x: selection.maxX, y: selection.minY)
        let card = TranslationCard.frame(size: size, open: nil, pointer: pointer, selection: selection, visibleFrame: screen)
        #expect(card.minX == pointer.x + TranslationCard.gap)
        #expect(card.maxY == pointer.y - TranslationCard.gap)
        #expect(!card.intersects(selection))
        // Dragged up and to the left, it ends at the top left corner, and the card stands above it, to the left.
        let up = CGPoint(x: selection.minX, y: selection.maxY)
        let above = TranslationCard.frame(size: size, open: nil, pointer: up, selection: selection, visibleFrame: screen)
        #expect(above.maxX == up.x - TranslationCard.gap)
        #expect(above.minY == up.y + TranslationCard.gap)
        #expect(!above.intersects(selection))
    }

    @Test func whereTheScreenEndsItTurnsToTheOtherSide() {
        let selection = CGRect(x: 1180, y: 30, width: 220, height: 60)
        let pointer = CGPoint(x: selection.maxX, y: selection.minY)
        let card = TranslationCard.frame(size: size, open: nil, pointer: pointer, selection: selection, visibleFrame: screen)
        #expect(card.maxX == pointer.x - TranslationCard.gap)
        #expect(card.minY == pointer.y + TranslationCard.gap)
        #expect(inside.contains(card))
    }

    @Test func itStaysOnTheScreenWhereNeitherSideHasRoom() {
        let tall = CGSize(width: 360, height: 640)
        let selection = CGRect(x: 600, y: 380, width: 120, height: 40)
        for pointer in [CGPoint(x: selection.maxX, y: selection.minY), CGPoint(x: selection.minX, y: selection.maxY)] {
            let card = TranslationCard.frame(size: tall, open: nil, pointer: pointer, selection: selection, visibleFrame: screen)
            #expect(inside.contains(card))
        }
    }

    @Test func keptOpenItStaysWhereItIsAndGrowsDownward() {
        let open = CGRect(x: 100, y: 480, width: 360, height: 200)
        let elsewhere = CGRect(x: 1100, y: 100, width: 100, height: 40)
        let card = TranslationCard.frame(
            size: CGSize(width: 360, height: 280), open: open, pointer: CGPoint(x: elsewhere.maxX, y: elsewhere.minY),
            selection: elsewhere, visibleFrame: screen
        )
        #expect(card.minX == open.minX && card.maxY == open.maxY && card.height == 280)
        // Grown past the bottom of the screen, it rises only as far as it has to.
        let low = CGRect(x: 100, y: 40, width: 360, height: 200)
        let risen = TranslationCard.frame(keeping: low, height: 280, visibleFrame: screen)
        #expect(risen.minY == TranslationCard.edge && risen.height == 280 && risen.minX == low.minX)
    }

    @Test func onlyKeepOpenHoldsItWhenAnotherWindowTakesTheKeys() {
        #expect(TranslationCard.closesOnResignKey(pinned: false))
        #expect(!TranslationCard.closesOnResignKey(pinned: true))
    }
}

/// What the Translation Card translates, and when.
struct TranslationCardModelTests {
    private let english = Locale.Language(identifier: "en")
    private let hans = Locale.Language(identifier: "zh-Hans")

    /// Translates into brackets, and writes down what it was asked.
    private final class Translations {
        var asked: [(text: String, source: Locale.Language?, target: Locale.Language?)] = []
        var fails = false
        /// A language whose translation needs a download, so nothing is translated.
        var needs: Locale.Language?

        func translate(_ text: String, from source: Locale.Language?, to target: Locale.Language?) async throws -> TranslationCard.Result {
            asked.append((text, source, target))
            if fails { throw Translator.SessionUnavailable() }
            var outcome = Translator.Outcome(target: target ?? Locale.Language(identifier: "zh-Hans"))
            if let needs {
                outcome.needsDownload = [needs]
                return TranslationCard.Result(outcome: outcome, text: text)
            }
            outcome.translations = [0: "〔\(text)〕"]
            outcome.sources = [source ?? Locale.Language(identifier: "en")]
            return TranslationCard.Result(outcome: outcome, text: "〔\(text)〕")
        }
    }

    private func fill(_ model: TranslationCardModel, with text: String, target: String = "", _ translations: Translations) {
        model.fill(text, target: target, languages: [english, hans], translate: { try await translations.translate($0, from: $1, to: $2) })
    }

    @Test func itTranslatesWhatItIsFilledWithItsLanguageDetected() async throws {
        let translations = Translations()
        let model = TranslationCardModel(typingPause: .zero)
        fill(model, with: "Developer", translations)
        await model.translation?.value
        let asked = try #require(translations.asked.first)
        #expect(translations.asked.count == 1)
        #expect(asked.text == "Developer" && asked.source == nil && asked.target == nil)
        guard case .translated(let result) = model.phase else {
            Issue.record("Not translated: \(model.phase)")
            return
        }
        #expect(result.text == "〔Developer〕")
        #expect(model.detected == [english])
        #expect(model.chosenTarget == hans)
        #expect(model.summary == "\(Translator.name(of: english)) → \(Translator.name(of: hans))")
    }

    @Test func aChangeToTheTextTakesThePlaceOfTheTranslationUnderWay() async {
        let translations = Translations()
        let model = TranslationCardModel(typingPause: .zero)
        fill(model, with: "Develop", translations)
        model.edit("Developer")
        model.edit("Developer tools")
        await model.translation?.value
        #expect(translations.asked.map(\.text) == ["Developer tools"])
        #expect(model.phase == .translated(TranslationCard.Result(outcome: {
            var outcome = Translator.Outcome(target: hans)
            outcome.translations = [0: "〔Developer tools〕"]
            outcome.sources = [english]
            return outcome
        }(), text: "〔Developer tools〕")))
    }

    @Test func choosingALanguageTranslatesAgainAndATargetIsKept() async {
        let translations = Translations()
        var kept: [String] = []
        let model = TranslationCardModel(typingPause: .zero)
        model.onChangeTarget = { kept.append($0) }
        fill(model, with: "Developer", translations)
        await model.translation?.value
        model.chooseTarget("ja")
        await model.translation?.value
        model.chooseSource("en")
        await model.translation?.value
        #expect(kept == ["ja"])
        #expect(translations.asked.map(\.target) == [nil, Locale.Language(identifier: "ja"), Locale.Language(identifier: "ja")])
        #expect(translations.asked.map(\.source) == [nil, nil, english])
        #expect(model.detected.isEmpty)
        #expect(model.chosenTarget == nil)
    }

    @Test func newTextIsDetectedAgainAndKeepOpenStays() async {
        let translations = Translations()
        let model = TranslationCardModel(typingPause: .zero)
        fill(model, with: "Developer", target: "ja", translations)
        model.chooseSource("en")
        model.isPinned = true
        fill(model, with: "Entwickler", target: "ja", translations)
        await model.translation?.value
        #expect(model.sourceLanguage.isEmpty)
        #expect(model.isPinned)
        #expect(translations.asked.map(\.text) == ["Entwickler"])
        #expect(translations.asked.last?.source == nil)
    }

    @Test func aTranslationThatFailedIsTriedAgain() async {
        let translations = Translations()
        translations.fails = true
        let model = TranslationCardModel(typingPause: .zero)
        fill(model, with: "Developer", translations)
        await model.translation?.value
        #expect(model.phase == .failed)
        translations.fails = false
        model.retry()
        await model.translation?.value
        guard case .translated = model.phase else {
            Issue.record("Not translated after trying again: \(model.phase)")
            return
        }
    }

    @Test func withNoTextNothingIsAsked() {
        let translations = Translations()
        let model = TranslationCardModel(typingPause: .zero)
        fill(model, with: "  \n ", translations)
        #expect(model.phase == .nothing(.noText))
        #expect(model.translation == nil)
        #expect(translations.asked.isEmpty)
    }

    @Test func whyNothingWasTranslatedIsSaid() {
        func phase(_ change: (inout Translator.Outcome) -> Void) -> TranslationCardModel.Phase {
            var outcome = Translator.Outcome(target: hans)
            change(&outcome)
            return TranslationCardModel.phase(for: TranslationCard.Result(outcome: outcome, text: ""))
        }
        #expect(phase { $0.needsDownload = [english] } == .nothing(.needsDownload(english, into: hans)))
        #expect(phase { $0.unsupported = [english] } == .nothing(.unsupported(english, into: hans)))
        #expect(phase { $0.inTarget = [0] } == .nothing(.inTarget(hans)))
        #expect(phase { _ in } == .nothing(.other))
        // Anything translated is shown, whatever else is missing.
        let some = phase {
            $0.translations = [0: "开发者"]
            $0.needsDownload = [Locale.Language(identifier: "fr")]
        }
        guard case .translated = some else {
            Issue.record("A partial translation isn't shown: \(some)")
            return
        }
    }

    @Test func openingInAWindowClosesTheCardUnlessKeepOpenHoldsIt() {
        var closed = 0
        var opened = 0
        let model = TranslationCardModel()
        #expect(!model.canOpenInWindow)
        model.onClose = { closed += 1 }
        model.onOpenInWindow = { opened += 1 }
        #expect(model.canOpenInWindow)
        model.openInWindow()
        #expect(closed == 1 && opened == 1)
        model.isPinned = true
        model.openInWindow()
        #expect(closed == 1 && opened == 2)
    }

    @Test func theLanguagesItsOwnTextNeedsAreAskedForAndKeepOpenHoldsIt() async {
        let french = Locale.Language(identifier: "fr")
        let translations = Translations()
        translations.needs = french
        var asked: [[Locale.Language]] = []
        var closed = 0
        let model = TranslationCardModel(typingPause: .zero)
        #expect(!model.canDownload)
        model.onClose = { closed += 1 }
        model.onDownload = { source, target, _ in asked.append([source, target]) }
        #expect(model.canDownload)
        fill(model, with: "Bonjour", translations)
        await model.translation?.value
        #expect(model.phase == .nothing(.needsDownload(french, into: hans)))
        #expect(model.chosenTarget == hans)
        model.download()
        #expect(asked == [[french, hans]])
        #expect(model.isPinned)
        #expect(closed == 0)
    }

    @Test func withNothingToDownloadNothingIsAskedFor() async {
        let translations = Translations()
        var asked = 0
        let model = TranslationCardModel(typingPause: .zero)
        model.onDownload = { _, _, _ in asked += 1 }
        fill(model, with: "Developer", translations)
        await model.translation?.value
        model.download()
        #expect(asked == 0)
        #expect(!model.isPinned)
    }

    enum ChangeDuringDownload: CaseIterable { case edit, source, target, refill, close, reopen }

    @Test(arguments: ChangeDuringDownload.allCases)
    func aDownloadCannotRestartAnotherTranslation(_ change: ChangeDuringDownload) async throws {
        let translations = Translations()
        translations.needs = english
        let model = TranslationCardModel(typingPause: .zero)
        var completion: ((Bool) -> Void)?
        model.onDownload = { _, _, finished in completion = finished }
        fill(model, with: "First", translations)
        await model.translation?.value
        model.download()
        let finished = try #require(completion)
        switch change {
        case .edit: model.edit("Edited")
        case .source: model.chooseSource("en")
        case .target: model.chooseTarget("ja")
        case .refill: fill(model, with: "Second", translations)
        case .close: model.stop()
        case .reopen:
            model.stop()
            fill(model, with: "First", translations)
        }
        let replacement = model.translation
        finished(true)
        #expect(model.translation == replacement)
        await model.translation?.value
        // Even a replacement with the same text and pair cannot be retried by the old download.
        finished(true)
        await model.translation?.value
        #expect(translations.asked.count == (change == .close ? 1 : 2))
    }

    @Test func partialTranslationSurvivesRefusalAndAStaleCompletion() async throws {
        let model = TranslationCardModel(typingPause: .zero)
        let translations = Translations()
        let french = Locale.Language(identifier: "fr")
        var outcome = Translator.Outcome(target: hans)
        outcome.translations = [0: "开发者"]
        outcome.needsDownload = [french]
        let result = TranslationCard.Result(outcome: outcome, text: "开发者\nBonjour")
        var finish: ((Bool) -> Void)?
        model.onDownload = { source, target, finished in
            #expect(source == french && target == self.hans)
            finish = finished
        }
        model.fill("Developer\nBonjour", target: "zh-Hans", languages: [hans, french], completed: result) {
            try await translations.translate($0, from: $1, to: $2)
        }
        model.download()
        let refusal = try #require(finish)
        refusal(false)
        #expect(model.phase == .translated(result) && translations.asked.isEmpty)
        model.download()
        let late = try #require(finish)
        model.edit("Replacement")
        #expect(model.downloadPair == nil)
        late(true)
        await model.translation?.value
        #expect(translations.asked.map(\.text) == ["Replacement"])
    }

    @Test func aDownloadRetriesOnlyItsOwnUnchangedTranslationOnce() async throws {
        let translations = Translations()
        translations.needs = english
        let model = TranslationCardModel(typingPause: .zero)
        var completions: [(Bool) -> Void] = []
        model.onDownload = { _, _, finished in completions.append(finished) }
        fill(model, with: "First", translations)
        await model.translation?.value
        model.download()
        model.download()
        try #require(completions.count == 2)
        completions[0](true)
        await model.translation?.value
        #expect(translations.asked.count == 1)
        translations.needs = nil
        completions[1](true)
        await model.translation?.value
        completions[1](true)
        await model.translation?.value
        #expect(translations.asked.map(\.text) == ["First", "First"])
        #expect(model.summary != nil)
    }

    @Test func languageDownloadContinuesLocallyAndAnExplicitEditUsesTheSelectedProvider() async throws {
        let provider = Translations(), local = Translations()
        let model = TranslationCardModel(typingPause: .zero)
        var pending = Translator.Outcome(target: hans)
        pending.needsDownload = [english]
        let completed = TranslationCard.Result(outcome: pending, text: "First")
        model.fill("First", target: "zh-Hans", languages: [hans, english], completed: completed, translateAfterDownload: {
            try await local.translate($0, from: $1, to: $2)
        }, translate: { try await provider.translate($0, from: $1, to: $2) })
        model.onDownload = { _, _, finished in finished(true) }
        model.download()
        await model.translation?.value
        #expect(local.asked.map(\.text) == ["First"] && provider.asked.isEmpty)
        #expect(local.asked.first?.target == hans)
        model.edit("Edited")
        await model.translation?.value
        #expect(provider.asked.map(\.text) == ["Edited"] && local.asked.count == 1)
    }
}

/// The Recognized Text window's download, as the Translation Card asks for it.
@MainActor
struct TranslationDownloadRequestTests {
    private func withDownload(_ exercise: (TextRecognitionModel, Locale.Language, Locale.Language) -> Void) throws {
        let suite = "TranslationDownloadRequestTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ocrPanelModel(settings: SettingsStore(defaults: defaults))
        defer { model.unload() }
        exercise(model, Locale.Language(identifier: "fr"), Locale.Language(identifier: "zh-Hans"))
    }

    @Test func whoeverAskedIsToldOnceWhenTheDownloadIsDropped() throws {
        try withDownload { model, french, hans in
            var told: [Bool] = []
            model.requestDownload(french, into: hans) { told.append($0) }
            #expect(model.download?.source == french && model.download?.target == hans)
            // Another download asked for over it: this one didn't come in.
            model.requestDownload(Locale.Language(identifier: "de"), into: hans)
            #expect(told == [false])
            // Turning the translation off drops the download, and says so once.
            model.requestDownload(french, into: hans) { told.append($0) }
            model.translates = true
            model.translates = false
            #expect(model.download == nil)
            #expect(told == [false, false])
            model.translates = true
            model.translates = false
            #expect(told == [false, false])
        }
    }

    @Test func aTargetChangeRetiresThePendingDownloadBeforeALateCompletion() throws {
        try withDownload { model, french, hans in
            var completions: [Bool] = []
            model.translates = true
            model.requestDownload(french, into: hans) { completions.append($0) }
            let stale = model.downloadRequestID
            model.translationChoice = "it"
            #expect(model.download == nil && model.downloadRequestID == nil)
            model.prepared(stale, succeeded: true)
            #expect(completions == [false])
        }
    }

    @Test func aDownloadAskedForOverAnotherIsLeftToItsOwnSession() throws {
        try withDownload { model, french, hans in
            let german = Locale.Language(identifier: "de")
            var told: [String] = []
            model.requestDownload(french, into: hans) { told.append("fr \($0)") }
            let first = model.downloadRequestID
            model.requestDownload(german, into: hans) { told.append("de \($0)") }
            #expect(told == ["fr false"])
            // The first download's session comes back after the second was asked for, done or cancelled: the second stands.
            model.prepared(first, succeeded: true)
            model.prepared(first, succeeded: false)
            #expect(model.download?.source == german)
            #expect(told == ["fr false"])
            model.prepared(model.downloadRequestID, succeeded: true)
            #expect(told == ["fr false", "de true"])
            #expect(model.download == nil)
        }
    }

    @Test func theSameLanguagesAskedForAgainAreToldByTheSessionAlreadyPreparingThem() throws {
        try withDownload { model, french, hans in
            var told: [String] = []
            model.requestDownload(french, into: hans) { told.append("card \($0)") }
            let preparing = model.downloadRequestID
            let configuration = model.download
            // Asked again, from the card and from the window's own button, before the first is in.
            model.requestDownload(french, into: hans) { told.append("card again \($0)") }
            model.requestDownload(french, into: hans)
            #expect(model.downloadRequestID == preparing)
            #expect(model.download == configuration)
            #expect(told.isEmpty)
            model.prepared(preparing, succeeded: true)
            #expect(told == ["card true", "card again true"])
            #expect(model.download == nil)
        }
    }
}
