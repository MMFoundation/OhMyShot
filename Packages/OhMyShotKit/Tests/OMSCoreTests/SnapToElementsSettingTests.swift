import Foundation
import Testing
@testable import OMSCore

/// Settings › Capture › Selecting › Snap to windows and panels.
@MainActor
struct SnapToElementsSettingTests {
    @Test func areasSnapOnceItIsTurnedOnAndResetTurnsItOffAgain() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(!settings.snapSelectionToElements)
        settings.snapSelectionToElements = true
        #expect(SettingsStore(defaults: defaults).snapSelectionToElements)
        settings.resetToDefaults()
        #expect(!settings.snapSelectionToElements)
    }
}
