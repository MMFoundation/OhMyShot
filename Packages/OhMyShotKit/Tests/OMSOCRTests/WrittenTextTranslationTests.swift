import CoreGraphics
import Foundation
import Synchronization
import Testing
@preconcurrency import Translation
@testable import OMSOCR

/// Text written out rather than read from a picture, as the Translation Card holds it: translated line by line, in the
/// language the person said it is in when they did.
struct WrittenTextTranslationTests {
    private let english = Locale.Language(identifier: "en")
    private let hans = Locale.Language(identifier: "zh-Hans")

    @Test func eachLineWithAnythingOnItIsAUnitAndComesBackInItsPlace() {
        let text = "Open\n\n\(Bullets.drawnMark)Free\n  Settings  "
        let units = TranslationUnits.lines(of: text)
        #expect(units.map(\.text) == ["Open", "Free", "Settings"])
        #expect(units.map(\.lines) == [[0], [2], [3]])
        #expect(units.map(\.bulleted) == [false, true, false])
        var outcome = Translator.Outcome(target: hans)
        outcome.translations = [0: "打开", 1: "免费"]
        #expect(Translator.text(of: text, lines: units, outcome) == "打开\n\n\(Bullets.drawnMark)免费\n  Settings  ")
    }

    @Test func readTextIsWrittenOutAUnitToALine() {
        let units = [
            TranslationUnit(lines: [0], text: "Release Notes", box: .zero),
            TranslationUnit(lines: [1, 2], text: "Fixes a crash when the window closes.", box: .zero),
            TranslationUnit(lines: [3], text: "Faster export", box: .zero, bulleted: true),
        ]
        let text = TranslationUnits.text(of: units)
        #expect(text == "Release Notes\nFixes a crash when the window closes.\n\(Bullets.drawnMark)Faster export")
        #expect(TranslationUnits.lines(of: text).map(\.text) == units.map(\.text))
        #expect(TranslationUnits.lines(of: text).map(\.bulleted) == [false, false, true])
    }

    @Test func codeFiguresLinksAndFormulasWrittenOutStayAsTheyAre() {
        let text = "let x = 1\n5 GB\n\nhttps://example.com\n$$x^2 + y^2 = z^2$$\nThe area is $\\pi r^2$ here"
        let units = TranslationUnits.lines(of: text)
        #expect(units.map(\.skip) == [.code, .figures, .link, .formula, nil])
        #expect(units.map(\.hasMath) == [false, false, false, true, true])
        #expect(units.map(\.lines) == [[0], [1], [3], [4], [5]])
    }

    @Test func pricesAreNoFormulas() {
        let units = TranslationUnits.lines(of: "$5 per month or $50\n$5-$10 a month")
        #expect(units.map(\.skip) == [nil, nil])
        #expect(units.map(\.hasMath) == [false, false])
        #expect(TranslationUnits.writtenMath(in: "The loss $L(\\theta)$ falls") == .inline)
        #expect(TranslationUnits.writtenMath(in: "$$E = mc^2$$") == .display)
    }

    @Test func aLineStillAsItWasReadIsToldAsItWasRead() {
        let read = [
            TranslationUnit(lines: [0], text: "SELECT name FROM users", box: .zero, skip: .code),
            TranslationUnit(lines: [1], text: "Plan\tPrice", box: .zero, skip: .table),
            TranslationUnit(lines: [2], text: "縦書きの見出し", box: .zero, skip: .vertical),
            TranslationUnit(lines: [3], text: "The loss $L(\\theta)$ falls", box: .zero, hasMath: true),
        ]
        let text = TranslationUnits.text(of: read) + "\nSELECT name FROM users WHERE id = 1"
        let units = TranslationUnits.lines(of: text, read: read)
        // Code stays as read; a table's row and vertical text, kept only off the picture, are translated; a changed line is told anew.
        #expect(units.map(\.skip) == [.code, nil, nil, nil, nil])
        #expect(units.map(\.hasMath) == [false, false, false, true, false])
        #expect(units.map(\.lines) == [[0], [1], [2], [3], [4]])
    }

    @Test func aListingWrittenOutStaysAsItIsButForItsSentences() {
        let text = "Clear the cache before you quit.\nlet cache = Cache()\ncache.clear()\nreturn cache"
        #expect(TranslationUnits.lines(of: text).map(\.skip) == [nil, .code, .code, .code])
    }

    @Test func codeWrittenOutAsksForNoDownloadEvenFromALanguageThePersonChose() async throws {
        let translator = Translator(host: nil, ownsSessions: false) { _, _ in .supported }
        let units = TranslationUnits.lines(of: "let x = 1")
        let outcome = try await translator.translate(units, to: hans, from: english, preferred: [english, hans])
        #expect(outcome.needsDownload.isEmpty)
        #expect(outcome.translations.isEmpty)
    }

    /// Records what the host is asked to translate from.
    private final class Host: Sendable {
        let sources = Mutex<[Locale.Language]>([])

        var sessionHost: Translator.SessionHost {
            Translator.SessionHost(
                translate: { [self] texts, source, _ in
                    sources.withLock { $0.append(source) }
                    return Dictionary(uniqueKeysWithValues: texts.map { ($0.id, "〔\($0.text)〕") })
                },
                release: {}
            )
        }
    }

    @Test func aLanguageThePersonChoseIsTranslatedFromAsItIs() async throws {
        let host = Host()
        let translator = Translator(host: host.sessionHost, ownsSessions: false) { _, _ in .installed }
        // "Pain" reads as French on its own; the person said it is English.
        let units = TranslationUnits.lines(of: "Pain")
        let outcome = try await translator.translate(units, to: hans, from: english, preferred: [english, hans])
        #expect(outcome.sources == [english])
        #expect(outcome.translations == [0: "〔Pain〕"])
        #expect(host.sources.withLock { $0 } == [english])
    }

    @Test func textSaidToBeInTheTargetIsLeftAsItIs() async throws {
        let host = Host()
        let translator = Translator(host: host.sessionHost, ownsSessions: false) { _, _ in .installed }
        let units = TranslationUnits.lines(of: "Developer tools")
        let outcome = try await translator.translate(units, to: hans, from: hans, preferred: [english, hans])
        #expect(outcome.inTarget == [0])
        #expect(outcome.translations.isEmpty)
        #expect(host.sources.withLock { $0.isEmpty })
    }

    @Test func withACloudModelTheLanguageThePersonChoseCountsToo() async throws {
        let translator = Translator(host: nil, ownsSessions: false) { _, _ in .installed }
        let sent = Mutex<[[Int: String]]>([])
        let sources = Mutex<[String?]>([])
        let cloud: Translator.Cloud = { texts, source, _ in
            sent.withLock { $0.append(texts) }
            sources.withLock { $0.append(source) }
            return texts.mapValues { "〔\($0)〕" }
        }
        let pain = try await translator.translate(TranslationUnits.lines(of: "Pain"), to: hans, from: english, preferred: [english, hans], with: cloud)
        #expect(pain.sources == [english])
        #expect(pain.translations == [0: "〔Pain〕"])
        // Said to be in the target already, nothing goes.
        let same = try await translator.translate(
            TranslationUnits.lines(of: "Developer tools"), to: hans, from: hans, preferred: [english, hans], with: cloud
        )
        #expect(same.inTarget == [0])
        #expect(sent.withLock { $0 } == [[0: "Pain"]])
        // The model is told the language the person chose, and otherwise tells it itself.
        _ = try await translator.translate(TranslationUnits.lines(of: "Pain"), to: hans, preferred: [english, hans], with: cloud)
        #expect(sources.withLock { $0 } == ["en", nil])
    }
}
