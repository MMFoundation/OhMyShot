import Foundation
import Testing
@testable import OMSCore

/// Settings › Text › Capture Text › Animate the selection.
@MainActor
struct TextSelectionAnimationSettingTests {
    /// The selection breathes and fades as it always has until Settings keep it still, and what is chosen is kept.
    @Test func itMovesUntilKeptStillAndThenStaysStill() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.animatesTextSelection)
        settings.animatesTextSelection = false
        #expect(!SettingsStore(defaults: defaults).animatesTextSelection)
        settings.animatesTextSelection = true
        #expect(SettingsStore(defaults: defaults).animatesTextSelection)
    }

    @Test func resetMovesItAgain() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.animatesTextSelection = false
        settings.resetToDefaults()
        #expect(settings.animatesTextSelection)
        #expect(SettingsStore(defaults: defaults).animatesTextSelection)
    }
}
