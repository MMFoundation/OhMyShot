import AppKit
import Foundation
import OMSCore
import SwiftUI
import Testing
@testable import OMSUI

/// The Settings window lets go of the panes it showed once it closes. The window is made and laid out, never shown.
@MainActor
struct SettingsWindowReleaseTests {
    /// A window opened on General, moved to Shortcuts, and closed leaves nothing of its panes: a pane took in the
    /// window's environment, whose closures held the content that held the panes, so every window once left its
    /// navigator, both panes and the Shortcuts pane's recorders behind.
    @Test func closingTheWindowLetsGoOfItsPanes() async throws {
        let suite = "OMSUITests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        weak var controller: SettingsWindowController?
        weak var navigator: SettingsNavigator?
        weak var searchTarget: SettingsSearchTarget?
        weak var general: NSViewController?
        weak var shortcuts: NSViewController?
        let recorders = NSHashTable<ShortcutRecorderField>.weakObjects()
        do {
            let opened = SettingsWindowController(dependencies: Self.dependencies(defaults: defaults))
            controller = opened
            let window = try #require(opened.window)
            let root = try #require((window.contentViewController as? NSHostingController<SettingsRootView>)?.rootView)
            navigator = root.navigator
            searchTarget = root.navigator.target
            root.navigator.start(at: .general)
            let first = root.pane(.general)
            general = first
            #expect(try await Self.eventually(window) { first.view.window === window })
            root.navigator.go(to: .shortcuts)
            let second = root.pane(.shortcuts)
            shortcuts = second
            #expect(try await Self.eventually(window) {
                second.view.window === window && !Self.recorders(in: second.view).isEmpty
            })
            Self.recorders(in: second.view).forEach(recorders.add)
            window.close()
        }
        // SwiftUI can release the panes' environment one pass after their view
        // controllers. Wait for every weak reference asserted below.
        _ = try await Self.eventually(nil) {
            controller == nil && navigator == nil && searchTarget == nil
                && general == nil && shortcuts == nil && recorders.allObjects.isEmpty
        }
        #expect(controller == nil)
        #expect(navigator == nil)
        #expect(searchTarget == nil)
        #expect(general == nil)
        #expect(shortcuts == nil)
        #expect(recorders.allObjects.isEmpty)
    }

    /// Lays the window out until `condition` holds, for up to two seconds: SwiftUI puts a pane in, and lets go of a
    /// closed window's views, on a later pass.
    private static func eventually(_ window: NSWindow?, _ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<100 {
            window?.layoutIfNeeded()
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private static func recorders(in view: NSView) -> [ShortcutRecorderField] {
        if let field = view as? ShortcutRecorderField { return [field] }
        return view.subviews.flatMap(recorders(in:))
    }

    private static func dependencies(defaults: UserDefaults) -> SettingsDependencies {
        SettingsDependencies(
            settings: SettingsStore(defaults: defaults),
            permissions: PermissionCenter(defaults: defaults),
            urlScheme: "ohmyshot-tests",
            relaunch: {},
            openHistory: {},
            retentionPreview: { _ in RetentionPreviewCounts(count: 0, favorites: 0) },
            destinations: UploadDestinationStore(defaults: defaults, secrets: InMemorySecretStore()),
            uploadRecords: UploadRecordStore(fileURL: nil)
        )
    }
}
