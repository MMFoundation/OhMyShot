import CoreGraphics
import Foundation
import Testing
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

        func translate(_ text: String, from source: Locale.Language?, to target: Locale.Language?) async throws -> TranslationCard.Result {
            asked.append((text, source, target))
            if fails { throw Translator.SessionUnavailable() }
            var outcome = Translator.Outcome(target: target ?? Locale.Language(identifier: "zh-Hans"))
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
        #expect(phase { $0.needsDownload = [english] } == .nothing(.needsDownload(into: hans)))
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
}
