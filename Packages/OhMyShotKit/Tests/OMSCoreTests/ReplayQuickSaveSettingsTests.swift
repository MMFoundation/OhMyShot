import Foundation
import Testing
@testable import OMSCore

@MainActor
struct ReplayQuickSaveSettingsTests {
    @Test func quickSaveRemembersItsLengthWithoutChangingOrArmingTheBuffer() throws {
        let suite = "ReplayQuickSave-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(300, forKey: "replayDuration")
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.replayDuration == .minutes5)
        #expect(settings.effectiveReplayQuickSaveDuration == .seconds30)
        settings.replayQuickSaveDuration = .minute1
        #expect(settings.replayDuration == .minutes5)
        settings.replayDuration = .seconds15
        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.effectiveReplayQuickSaveDuration == .seconds15)
        #expect(reloaded.replayQuickSaveDuration == .minute1)
        reloaded.replayDuration = .minutes5
        #expect(reloaded.effectiveReplayQuickSaveDuration == .minute1)
        #expect(!reloaded.replayEnabled)
        reloaded.resetToDefaults()
        #expect(reloaded.replayQuickSaveDuration == .seconds30)
        defaults.set(999, forKey: "replayQuickSaveDuration")
        #expect(SettingsStore(defaults: defaults).replayQuickSaveDuration == .seconds30)
    }
}
