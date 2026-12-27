import Foundation
import Testing
@testable import OMSCore

@MainActor
struct PinsComeBackSettingTests {
    @Test func untilChosenItFollowsKeepCaptures() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        #expect(settings.pinsComeBack)
        settings.historyRetention = .never
        #expect(!settings.pinsComeBack)
        #expect(!SettingsStore(defaults: defaults).pinsComeBack)
        settings.historyRetention = .oneDay
        #expect(settings.pinsComeBack)
    }

    @Test func aChoiceStaysWhateverKeepCapturesSays() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        settings.historyRetention = .never
        settings.pinsComeBack = true
        #expect(settings.pinsComeBack)
        #expect(SettingsStore(defaults: defaults).pinsComeBack)
        settings.historyRetention = .oneMonth
        settings.pinsComeBack = false
        #expect(!SettingsStore(defaults: defaults).pinsComeBack)

        // Reset forgets the choice, so it follows Keep captures again.
        settings.resetToDefaults()
        #expect(settings.pinsComeBack)
        settings.historyRetention = .never
        #expect(!settings.pinsComeBack)
    }

    @Test func includingPinsInScreenshotsNeverOptsIntoSavingTheirGroups() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        settings.historyRetention = .never
        settings.pinsAppearInCaptures = true
        #expect(!SettingsStore(defaults: defaults).pinsComeBack)
        settings.pinsComeBack = false
        settings.historyRetention = .oneWeek
        settings.pinsAppearInCaptures = false
        settings.pinsAppearInCaptures = true
        let reopened = SettingsStore(defaults: defaults)
        #expect(reopened.pinsAppearInCaptures && !reopened.pinsComeBack)
    }
}
