import Foundation
import Testing
@testable import OMSCore

/// Settings › General › Appearance › Liquid Glass background.
@MainActor
struct SettingsWindowGlassSettingTests {
    @Test func itIsOffUntilChosenAndThenKept() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(!settings.settingsWindowUsesGlass)
        settings.settingsWindowUsesGlass = true
        #expect(SettingsStore(defaults: defaults).settingsWindowUsesGlass)
        settings.settingsWindowUsesGlass = false
        #expect(!SettingsStore(defaults: defaults).settingsWindowUsesGlass)
    }

    @Test func resetTurnsItOffAgain() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.settingsWindowUsesGlass = true
        settings.resetToDefaults()
        #expect(!settings.settingsWindowUsesGlass)
        #expect(!SettingsStore(defaults: defaults).settingsWindowUsesGlass)
    }
}
