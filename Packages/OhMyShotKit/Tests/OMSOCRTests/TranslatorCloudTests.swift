import CoreGraphics
import Foundation
import Testing
@testable import OMSOCR

/// Translating with a cloud model in place of the system's (Settings › Text › Cloud translation): which units go to it,
/// and how its answer comes back to the units by index.
struct TranslatorCloudTests {
    private let hans = Locale.Language(identifier: "zh-Hans")
    private let preferred = [Locale.Language(identifier: "en"), Locale.Language(identifier: "zh-Hans")]

    /// What the model was asked.
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var _texts: [Int: String] = [:]
        private var _target: String?

        var texts: [Int: String] { lock.withLock { _texts } }
        var target: String? { lock.withLock { _target } }

        func ask(_ texts: [Int: String], _ target: String) {
            lock.withLock {
                _texts = texts
                _target = target
            }
        }
    }

    @Test func unitsToTranslateGoByIndexAndTheirTranslationsComeBackThere() async throws {
        let units = [
            TranslationUnit(lines: [0], text: "Quick Access keeps every capture one click away.", box: .zero),
            TranslationUnit(lines: [1], text: "截图完成后，卡片会出现在屏幕左下角。", box: .zero),
            TranslationUnit(lines: [2], text: "12:30", box: .zero, skip: .figures),
            TranslationUnit(lines: [3], text: "Les captures restent sur ce Mac jusqu’à ce que vous les supprimiez.", box: .zero),
            TranslationUnit(lines: [4], text: "Open the settings to change how it looks.", box: .zero),
        ]
        let asked = Asked()
        let outcome = try await Translator().translate(units, to: hans, preferred: preferred) { texts, _, target in
            asked.ask(texts, target)
            // One left out, and one never asked for.
            return [0: "快速访问让每张截图都近在咫尺。", 3: "截图会一直留在这台 Mac 上。", 9: "别的"]
        }
        #expect(asked.target == "zh-Hans")
        // Neither the skipped unit nor the one already in the target goes.
        #expect(asked.texts == [0: units[0].text, 3: units[3].text, 4: units[4].text])
        #expect(outcome.target == hans)
        #expect(outcome.translations == [0: "快速访问让每张截图都近在咫尺。", 3: "截图会一直留在这台 Mac 上。"])
        #expect(outcome.inTarget == [1])
        #expect(outcome.sources.map(\.languageCode) == [.english, .french])
        #expect(outcome.needsDownload.isEmpty && outcome.unsupported.isEmpty)
        // The one left out stays as read.
        #expect(Translator.text(of: units, outcome).text.hasSuffix("\nOpen the settings to change how it looks."))
    }

    /// "Bonjour" is too short to be read with confidence, and takes the page's English: the model tells it apart, and
    /// gives back a word already in English as it was. A short Chinese label is told by its characters, and stays.
    @Test func aWordOrTwoReadAsTheTargetOnlyByAGuessGoesForTheModelToTell() async throws {
        let english = Locale.Language(identifier: "en")
        let units = [
            TranslationUnit(lines: [0], text: "Bonjour", box: .zero),
            TranslationUnit(lines: [1], text: "Plan", box: .zero),
            TranslationUnit(lines: [2], text: "Open the settings to change how it looks.", box: .zero),
        ]
        let asked = Asked()
        let outcome = try await Translator().translate(units, to: english, preferred: preferred) { texts, _, target in
            asked.ask(texts, target)
            return [0: "Hello", 1: "Plan"]
        }
        #expect(asked.target == "en")
        #expect(asked.texts == [0: "Bonjour", 1: "Plan"])
        #expect(outcome.translations == [0: "Hello"])
        #expect(outcome.inTarget == [1, 2])
        #expect(outcome.sources.map(\.languageCode) == [.french])

        let label = [TranslationUnit(lines: [0], text: "设置", box: .zero)]
        let none = Asked()
        let chinese = try await Translator().translate(label, to: hans, preferred: preferred) { texts, _, target in
            none.ask(texts, target)
            return [:]
        }
        #expect(none.target == nil)
        #expect(chinese.inTarget == [0])
    }

    @Test func theCloudModelCanIdentifyScriptsOutsideTheLocalLanguageList() async throws {
        let text = "שלום עולם\n12:30\nΚαλημέρα κόσμε"
        let units = TranslationUnits.lines(of: text)
        let english = Locale.Language(identifier: "en")
        let outcome = try await Translator().translate(units, to: english, preferred: preferred) { texts, source, _ in
            #expect(source == nil)
            #expect(texts == [0: "שלום עולם", 2: "Καλημέρα κόσμε"])
            return [0: "Hello world", 2: "Good morning world"]
        }
        #expect(Translator.text(of: text, lines: units, outcome) == "Hello world\n12:30\nGood morning world")

        let explicit = try await Translator().translate(units, to: english, from: english, preferred: preferred) { _, _, _ in
            Issue.record("An explicit source equal to the target should skip translation")
            return [:]
        }
        #expect(explicit.inTarget == [0, 2])
    }

    @Test func aParagraphOfNumbersWithoutALanguageStaysLocal() async throws {
        // Edited text in the OCR panel comes as paragraphs without the line reader's skip reasons.
        let units = [TranslationUnit(lines: [0], text: "1234 5678 9012", box: .zero)]
        let outcome = try await Translator().translate(units, to: hans, preferred: preferred) { _, _, _ in
            Issue.record("No text to translate")
            return [:]
        }
        #expect(outcome.translations.isEmpty)
    }

    @Test func theAutomaticTargetIsChosenAsOnThisMac() async throws {
        let units = [TranslationUnit(lines: [0], text: "Quick Access keeps every capture one click away.", box: .zero)]
        let asked = Asked()
        let outcome = try await Translator().translate(units, to: nil, preferred: preferred) { texts, _, target in
            asked.ask(texts, target)
            return [0: "快速访问让每张截图都近在咫尺。"]
        }
        #expect(asked.target == "zh-Hans")
        #expect(outcome.target == hans)
        #expect(outcome.translations.count == 1)
    }

    @Test func aFormulaTheModelChangedIsPutBackAndChineseIsTidied() async throws {
        let units = [TranslationUnit(lines: [0], text: #"The loss $L(\theta)$ falls as the model learns."#, box: .zero, hasMath: true)]
        let outcome = try await Translator().translate(units, to: hans, preferred: preferred) { _, _, _ in
            [0: #"随着模型学习， 损失 $L(\theta )$ 下降。"#]
        }
        #expect(outcome.translations[0] == #"随着模型学习，损失 $L(\theta)$ 下降。"#)
    }

    @Test func theModelsErrorIsThrownAndNothingIsAskedWithNothingToTranslate() async throws {
        struct Refused: Error {}
        let units = [TranslationUnit(lines: [0], text: "Open the settings to change how it looks.", box: .zero)]
        await #expect(throws: Refused.self) {
            try await Translator().translate(units, to: hans, preferred: preferred) { _, _, _ in throw Refused() }
        }
        let chinese = [TranslationUnit(lines: [0], text: "截图完成后，卡片会出现在屏幕左下角。", box: .zero)]
        let asked = Asked()
        let outcome = try await Translator().translate(chinese, to: hans, preferred: preferred) { texts, _, target in
            asked.ask(texts, target)
            return [:]
        }
        #expect(asked.target == nil)
        #expect(outcome.inTarget == [0])
        #expect(outcome.translations.isEmpty)
    }
}
