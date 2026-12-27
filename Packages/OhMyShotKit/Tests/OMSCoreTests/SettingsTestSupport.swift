import Foundation
import OMSCore
import Testing

@MainActor
func makeIsolatedDefaults(prefix: String = "OMSCoreTests-") throws -> (defaults: UserDefaults, suite: String) {
    let suite = prefix + UUID().uuidString
    return (try #require(UserDefaults(suiteName: suite)), suite)
}

@MainActor
func makeSettings(prefix: String = "OMSCoreTests-") throws -> (SettingsStore, UserDefaults, () -> Void) {
    let (defaults, suite) = try makeIsolatedDefaults(prefix: prefix)
    return (SettingsStore(defaults: defaults), defaults, { defaults.removePersistentDomain(forName: suite) })
}

@MainActor
func expectSettingPersists(
    _ key: ReferenceWritableKeyPath<SettingsStore, Bool>, defaultValue: Bool, sourceLocation: SourceLocation = #_sourceLocation
) throws {
    let (settings, defaults, cleanUp) = try makeSettings()
    defer { cleanUp() }
    #expect(settings[keyPath: key] == defaultValue, sourceLocation: sourceLocation)
    settings[keyPath: key] = !defaultValue
    #expect(SettingsStore(defaults: defaults)[keyPath: key] == !defaultValue, sourceLocation: sourceLocation)
    settings[keyPath: key] = defaultValue
    #expect(SettingsStore(defaults: defaults)[keyPath: key] == defaultValue, sourceLocation: sourceLocation)
}

@MainActor
func expectSettingResets(
    _ key: ReferenceWritableKeyPath<SettingsStore, Bool>, defaultValue: Bool, sourceLocation: SourceLocation = #_sourceLocation
) throws {
    let (settings, defaults, cleanUp) = try makeSettings()
    defer { cleanUp() }
    settings[keyPath: key] = !defaultValue
    #expect(SettingsStore(defaults: defaults)[keyPath: key] == !defaultValue, sourceLocation: sourceLocation)
    settings.resetToDefaults()
    #expect(settings[keyPath: key] == defaultValue, sourceLocation: sourceLocation)
    #expect(SettingsStore(defaults: defaults)[keyPath: key] == defaultValue, sourceLocation: sourceLocation)
}
