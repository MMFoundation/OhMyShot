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
        let outcome = try await Translator().translate(units, to: hans, preferred: preferred) { texts, target in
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

    @Test func theAutomaticTargetIsChosenAsOnThisMac() async throws {
        let units = [TranslationUnit(lines: [0], text: "Quick Access keeps every capture one click away.", box: .zero)]
        let asked = Asked()
        let outcome = try await Translator().translate(units, to: nil, preferred: preferred) { texts, target in
            asked.ask(texts, target)
            return [0: "快速访问让每张截图都近在咫尺。"]
        }
        #expect(asked.target == "zh-Hans")
        #expect(outcome.target == hans)
        #expect(outcome.translations.count == 1)
    }

    @Test func aFormulaTheModelChangedIsPutBackAndChineseIsTidied() async throws {
        let units = [TranslationUnit(lines: [0], text: #"The loss $L(\theta)$ falls as the model learns."#, box: .zero, hasMath: true)]
        let outcome = try await Translator().translate(units, to: hans, preferred: preferred) { _, _ in
            [0: #"随着模型学习， 损失 $L(\theta )$ 下降。"#]
        }
        #expect(outcome.translations[0] == #"随着模型学习，损失 $L(\theta)$ 下降。"#)
    }

    @Test func theModelsErrorIsThrownAndNothingIsAskedWithNothingToTranslate() async throws {
        struct Refused: Error {}
        let units = [TranslationUnit(lines: [0], text: "Open the settings to change how it looks.", box: .zero)]
        await #expect(throws: Refused.self) {
            try await Translator().translate(units, to: hans, preferred: preferred) { _, _ in throw Refused() }
        }
        let chinese = [TranslationUnit(lines: [0], text: "截图完成后，卡片会出现在屏幕左下角。", box: .zero)]
        let asked = Asked()
        let outcome = try await Translator().translate(chinese, to: hans, preferred: preferred) { texts, target in
            asked.ask(texts, target)
            return [:]
        }
        #expect(asked.target == nil)
        #expect(outcome.inTarget == [0])
        #expect(outcome.translations.isEmpty)
    }
}
