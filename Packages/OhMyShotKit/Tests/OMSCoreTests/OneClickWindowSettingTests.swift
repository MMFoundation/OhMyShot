import Foundation
import Testing
@testable import OMSCore

/// Settings › Capture › Windows › All-In-One captures a window in one click.
@MainActor
struct OneClickWindowSettingTests {
    @Test func aClickFramesTheWindowUntilOneClickIsTurnedOn() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(!settings.allInOneCapturesClickedWindow)
        settings.allInOneCapturesClickedWindow = true
        #expect(SettingsStore(defaults: defaults).allInOneCapturesClickedWindow)
        settings.allInOneCapturesClickedWindow = false
        #expect(!SettingsStore(defaults: defaults).allInOneCapturesClickedWindow)
    }

    @Test func resetTurnsItOffAgain() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.allInOneCapturesClickedWindow = true
        settings.resetToDefaults()
        #expect(!settings.allInOneCapturesClickedWindow)
        #expect(!SettingsStore(defaults: defaults).allInOneCapturesClickedWindow)
    }
}
