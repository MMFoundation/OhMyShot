import CoreGraphics
import Foundation
import Testing
@preconcurrency import Translation
@testable import OMSOCR
@testable import OMSUI

/// Translating through a hidden view's session, as macOS 15 does, with the system's own models: it needs English and
/// Chinese, Simplified installed (System Settings › General › Language & Region › Translation Languages), so it runs only
/// with OMS_SYSTEM_TRANSLATION=1.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["OMS_SYSTEM_TRANSLATION"] == "1"))
struct SystemTranslationHostTests {
    private let english = Locale.Language(identifier: "en")
    private let hans = Locale.Language(identifier: "zh-Hans")

    @Test func aHiddenViewsSessionTranslatesUntilReleased() async throws {
        let host = SystemTranslationHost()
        let translator = Translator(host: host.sessionHost, ownsSessions: false) { source, target in
            await LanguageAvailability().status(from: source, to: target)
        }
        let units = [
            TranslationUnit(lines: [0], text: "Developer tools are installed with Xcode and kept up to date.", box: .zero),
            TranslationUnit(lines: [1], text: "Open", box: .zero),
            TranslationUnit(lines: [2], text: "Free", box: .zero),
        ]
        let outcome = try await translator.translate(units, to: hans, preferred: [english, hans])
        #expect(outcome.unsupported.isEmpty && outcome.needsDownload.isEmpty)
        for index in units.indices {
            let translation = try #require(outcome.translations[index])
            #expect(translation.contains(where: Script.isCJK))
        }
        #expect(host.isHolding)
        // The session stays good while its view does: a second translation goes through the same one.
        let again = try await translator.translate([units[0]], to: hans, preferred: [english, hans])
        #expect(again.translations[0] != nil)
        await translator.releaseSessions()
        #expect(!host.isHolding)
    }
}
