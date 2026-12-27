import Foundation
import Testing
@testable import OMSCore

@MainActor
struct RecordingHighlightSettingTests {
    @Test func anAreaIsOutlinedUnlessChosenOtherwise() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        #expect(settings.recordingHighlight == .outline)
        for highlight in RecordingHighlight.allCases {
            settings.recordingHighlight = highlight
            #expect(SettingsStore(defaults: defaults).recordingHighlight == highlight)
        }
    }

    @Test func aChoiceNoLongerKnownFallsBackToTheOutline() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("flash", forKey: "recordingHighlight")
        #expect(SettingsStore(defaults: defaults).recordingHighlight == .outline)
    }
}
