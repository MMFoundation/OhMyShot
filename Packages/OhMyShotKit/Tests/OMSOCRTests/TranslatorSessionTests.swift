import CoreGraphics
import Foundation
import Synchronization
import Testing
@preconcurrency import Translation
@testable import OMSOCR

/// How a translator reaches the system's models, taken as macOS 15 goes on any Mac: there the system hands a session
/// only to a SwiftUI view, so text in an installed language goes through the translator's host. It used to be called
/// a language that can't be translated at all, even right after the person downloaded it.
struct TranslatorSessionTests {
    private let english = Locale.Language(identifier: "en")
    private let hans = Locale.Language(identifier: "zh-Hans")

    /// A host that writes down what it is asked and answers each text as `answers` has it, else in brackets.
    private final class Host: Sendable {
        let asked = Mutex<[(ids: [String], source: Locale.Language, target: Locale.Language)]>([])
        let releases = Mutex(0)
        let answers: [String: String]

        init(answers: [String: String] = [:]) {
            self.answers = answers
        }

        var sessionHost: Translator.SessionHost {
            Translator.SessionHost(
                translate: { [self] texts, source, target in
                    asked.withLock { $0.append((texts.map(\.id), source, target)) }
                    return Dictionary(uniqueKeysWithValues: texts.map { ($0.id, answers[$0.text] ?? "〔\($0.text)〕") })
                },
                release: { [self] in releases.withLock { $0 += 1 } }
            )
        }
    }

    private func macOS15(_ host: Host?, status: LanguageAvailability.Status) -> Translator {
        Translator(host: host?.sessionHost, ownsSessions: false) { _, _ in status }
    }

    private let sentence = "Developer tools are installed with Xcode and kept up to date."

    @Test func anInstalledLanguageIsTranslatedThroughTheHost() async throws {
        let host = Host(answers: [sentence: "开发者工具随 Xcode 安装并保持最新。"])
        let units = [TranslationUnit(lines: [0], text: sentence, box: .zero)]
        let outcome = try await macOS15(host, status: .installed).translate(units, to: hans, preferred: [english, hans])
        #expect(outcome.translations == [0: "开发者工具随 Xcode 安装并保持最新。"])
        #expect(outcome.sources == [english])
        #expect(outcome.unsupported.isEmpty && outcome.needsDownload.isEmpty)
        let asked = host.asked.withLock { $0 }
        #expect(asked.count == 1)
        #expect(asked.first?.source == english && asked.first?.target == hans)
    }

    @Test func labelsGoThroughTheHostTogetherAndComeBackApart() async throws {
        let host = Host(answers: ["Open | Free | Settings": "打开 | 免费 | 设置"])
        let units = ["Open", "Free", "Settings"].enumerated().map { TranslationUnit(lines: [$0], text: $1, box: .zero) }
        let outcome = try await macOS15(host, status: .installed).translate(units, to: hans, preferred: [english, hans])
        #expect(outcome.translations == [0: "打开", 1: "免费", 2: "设置"])
        #expect(host.asked.withLock { $0.map(\.ids) } == [["b0"]])
    }

    @Test func aBatchThatComesBackMergedIsTranslatedOneByOne() async throws {
        let host = Host(answers: ["Open | Free": "打开免费", "Open": "打开", "Free": "免费"])
        let units = ["Open", "Free"].enumerated().map { TranslationUnit(lines: [$0], text: $1, box: .zero) }
        let outcome = try await macOS15(host, status: .installed).translate(units, to: hans, preferred: [english, hans])
        #expect(outcome.translations == [0: "打开", 1: "免费"])
        #expect(host.asked.withLock { $0.map(\.ids) } == [["b0"], ["0", "1"]])
    }

    @Test func aLanguageNotDownloadedYetAsksForTheDownload() async throws {
        let host = Host()
        let units = [TranslationUnit(lines: [0], text: sentence, box: .zero)]
        let outcome = try await macOS15(host, status: .supported).translate(units, to: hans, preferred: [english, hans])
        #expect(outcome.needsDownload == [english])
        #expect(outcome.translations.isEmpty && outcome.unsupported.isEmpty)
        #expect(host.asked.withLock { $0.isEmpty })
    }

    @Test func onlyAPairTheSystemDoesNotTranslateIsCalledUnsupported() async throws {
        let units = [TranslationUnit(lines: [0], text: sentence, box: .zero)]
        let outcome = try await macOS15(Host(), status: .unsupported).translate(units, to: hans, preferred: [english, hans])
        #expect(outcome.unsupported == [english])
        #expect(outcome.translations.isEmpty)
    }

    /// Without a host there is no session to translate with: the translation fails, and the window says so and offers
    /// Try Again, rather than calling a language it has installed one that can't be translated.
    @Test func withoutAHostAnInstalledLanguageFailsRatherThanSeemingUnsupported() async {
        let units = [TranslationUnit(lines: [0], text: sentence, box: .zero)]
        await #expect(throws: Translator.SessionUnavailable.self) {
            try await macOS15(nil, status: .installed).translate(units, to: hans, preferred: [english, hans])
        }
    }

    @Test func releasingTheSessionsReleasesTheHosts() async {
        let host = Host()
        let translator = macOS15(host, status: .installed)
        await translator.releaseSessions()
        #expect(host.releases.withLock { $0 } == 1)
    }
}
