import AppKit
import Foundation
import OMSCore
import Testing
@testable import OMSUI

/// The Settings window's title is the name of the pane it shows. The window is made, never shown.
@MainActor
struct SettingsWindowTitleTests {
    /// SwiftUI hands the window the pane's name only when it changes, so the pane the window opens on, General,
    /// once left it "Untitled".
    @Test func theWindowOpensTitledAfterItsFirstPane() async throws {
        let suite = "OMSUITests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = SettingsWindowController(dependencies: settingsDependencies(defaults: defaults))
        let window = try #require(controller.window)
        #expect(window.title == SettingsTab.general.title)
        // SwiftUI's first pass over the window leaves it so.
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        #expect(window.title == SettingsTab.general.title)
        window.close()
    }

    @Test func standardWindowsTrackCommandTabActivation() {
        let titled = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        titled.isReleasedWhenClosed = false
        #expect(AppActivation.isStandardWindow(titled))
        let floating = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        floating.isReleasedWhenClosed = false
        #expect(!AppActivation.isStandardWindow(floating))
        titled.close()
        floating.close()
    }

    @Test func languageChoicesMatchTheBundleWithEnglishFirst() {
        let translations = Bundle.main.localizations.filter { $0 != "Base" }
        let languages = AppLanguage.available
        #expect(languages.sorted() == translations.sorted())
        if translations.contains("en") { #expect(languages.first == "en") }
        for code in languages {
            #expect(!AppLanguage.displayName(code).isEmpty)
        }
    }
}
