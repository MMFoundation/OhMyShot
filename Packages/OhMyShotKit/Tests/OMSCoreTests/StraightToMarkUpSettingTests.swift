import Foundation
import Testing
@testable import OMSCore

/// Settings › Capture › All-In-One › Go straight to Mark Up.
@MainActor
struct StraightToMarkUpSettingTests {
    @Test func whatIsChosenIsFramedUntilItIsTurnedOn() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(!settings.allInOneMarksUpChosenArea)
        settings.allInOneMarksUpChosenArea = true
        #expect(SettingsStore(defaults: defaults).allInOneMarksUpChosenArea)
        settings.allInOneMarksUpChosenArea = false
        #expect(!SettingsStore(defaults: defaults).allInOneMarksUpChosenArea)
    }

    @Test func resetTurnsItOffAgain() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.allInOneMarksUpChosenArea = true
        settings.resetToDefaults()
        #expect(!settings.allInOneMarksUpChosenArea)
        #expect(!SettingsStore(defaults: defaults).allInOneMarksUpChosenArea)
    }
}
