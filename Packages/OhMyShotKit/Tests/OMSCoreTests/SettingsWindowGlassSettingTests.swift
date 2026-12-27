import Testing
@testable import OMSCore

/// Settings › General › Appearance › Liquid Glass background.
@MainActor
struct SettingsWindowGlassSettingTests {
    @Test func itIsOffUntilChosenAndThenKept() throws {
        try expectSettingPersists(\.settingsWindowUsesGlass, defaultValue: false)
    }

    @Test func resetTurnsItOffAgain() throws {
        try expectSettingResets(\.settingsWindowUsesGlass, defaultValue: false)
    }
}
