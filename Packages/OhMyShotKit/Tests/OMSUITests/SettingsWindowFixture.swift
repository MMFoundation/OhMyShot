import AppKit
import OMSCore
@testable import OMSUI

@MainActor
func settingsDependencies(
    defaults: UserDefaults, settings: SettingsStore? = nil, urlScheme: String = "ohmyshot-tests"
) -> SettingsDependencies {
    SettingsDependencies(
        settings: settings ?? SettingsStore(defaults: defaults),
        customShortcuts: CustomCaptureShortcutStore(defaults: defaults),
        permissions: PermissionCenter(defaults: defaults),
        urlScheme: urlScheme,
        relaunch: {},
        openHistory: {},
        retentionPreview: { _ in RetentionPreviewCounts(count: 0, favorites: 0) },
        destinations: UploadDestinationStore(defaults: defaults, secrets: InMemorySecretStore()),
        uploadRecords: UploadRecordStore(fileURL: nil)
    )
}

/// Lays the window out until `condition` holds, for up to two seconds: SwiftUI puts a pane in, and lets go of a
/// closed window's views, on a later pass.
@MainActor
func waitForSettingsLayout(_ window: NSWindow?, _ condition: () -> Bool) async throws -> Bool {
    for _ in 0..<100 {
        window?.layoutIfNeeded()
        if condition() { return true }
        try await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}
