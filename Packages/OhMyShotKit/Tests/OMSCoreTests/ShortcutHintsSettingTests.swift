import Foundation
import Testing
@testable import OMSCore

/// Settings › Capture › Shortcut Hints.
@MainActor
struct ShortcutHintsSettingTests {
    /// The overlay lists its keys from the moment it opens until Settings say otherwise, and what is chosen is kept.
    @Test func theKeysShowUntilSettingsSayOtherwise() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.shortcutHints == .always)
        for hints in [ShortcutHints.whenAsked, .off, .always] {
            settings.shortcutHints = hints
            #expect(SettingsStore(defaults: defaults).shortcutHints == hints)
        }
    }

    @Test func resetShowsThemAgain() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.shortcutHints = .off
        settings.resetToDefaults()
        #expect(settings.shortcutHints == .always)
        #expect(SettingsStore(defaults: defaults).shortcutHints == .always)
    }

    /// A value this version doesn't know, written by a later one, is the default.
    @Test func anUnknownValueIsTheDefault() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("sometimes", forKey: "shortcutHints")
        #expect(SettingsStore(defaults: defaults).shortcutHints == .always)
    }

    /// Each choice has its own name in the picker.
    @Test func eachChoiceIsNamed() {
        let titles = ShortcutHints.allCases.map(\.title)
        #expect(Set(titles).count == ShortcutHints.allCases.count)
        #expect(!titles.contains(""))
    }
}
