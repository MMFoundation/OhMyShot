import Foundation
import Testing
@testable import OMSCore

@MainActor
struct TextRecognitionWrappingSettingTests {
    @Test func recognizedTextWrapsByDefault() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "TextRecognitionWrappingSettingTests-")
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(SettingsStore(defaults: defaults).textRecognitionWrapsText)
    }

    @Test func wrappingPreferenceKeepsBothChoices() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "TextRecognitionWrappingSettingTests-")
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = SettingsStore(defaults: defaults)
        settings.textRecognitionWrapsText = false
        #expect(!SettingsStore(defaults: defaults).textRecognitionWrapsText)

        settings.textRecognitionWrapsText = true
        #expect(SettingsStore(defaults: defaults).textRecognitionWrapsText)
    }
}
