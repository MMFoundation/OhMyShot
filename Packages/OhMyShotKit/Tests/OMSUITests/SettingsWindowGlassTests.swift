import AppKit
import Foundation
import OMSCore
import Testing
@testable import OMSUI

/// Settings › General › Appearance › Liquid Glass background: when the Settings window is glass, and how it turns
/// glass and back while it is open. The window is made, never shown.
@MainActor
struct SettingsWindowGlassTests {
    /// Glass only when it is chosen, on a Mac that draws it, with neither Reduce Transparency nor Increase Contrast on.
    @Test(arguments: [
        (true, false, false, true, true),
        (false, false, false, true, false),
        (true, true, false, true, false),
        (true, false, true, true, false),
        (true, true, true, true, false),
        (true, false, false, false, false),
    ])
    func theWindowIsGlassOnlyWhenChosenAndAllowed(
        chosen: Bool, reduceTransparency: Bool, increaseContrast: Bool, isAvailable: Bool, isShown: Bool
    ) {
        #expect(SettingsWindowGlass.isShown(
            chosen: chosen, reduceTransparency: reduceTransparency, increaseContrast: increaseContrast, isAvailable: isAvailable
        ) == isShown)
    }

    /// A Mac without Liquid Glass draws no Appearance row, so a search doesn't find it; one with it does.
    @Test func aMacWithoutLiquidGlassHasNoAppearanceRow() throws {
        let suite = "OMSUITests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dependencies = Self.dependencies(SettingsStore(defaults: defaults), defaults: defaults)
        let withoutGlass = SettingsWindowController.hiddenRowTitles(for: dependencies, glassIsAvailable: false)
        #expect(withoutGlass.contains("Appearance"))
        #expect(SettingsTab.general.row(matching: "Liquid Glass", hiding: withoutGlass) == nil)
        #expect(SettingsTab.found("translucent", hiding: withoutGlass).isEmpty)
        let withGlass = SettingsWindowController.hiddenRowTitles(for: dependencies, glassIsAvailable: true)
        #expect(!withGlass.contains("Appearance"))
        #expect(SettingsTab.general.row(matching: "Liquid Glass", hiding: withGlass) == "Appearance")
    }

    /// Off by default the window keeps its opaque background. Chosen, the open window turns glass, its color washing
    /// over the glass from edge to edge, and Reset to Default Settings turns it back, without the window reopening.
    @available(macOS 26, *)
    @Test(.enabled(if: drawsGlass(), "Reduce Transparency and Increase Contrast keep the window opaque"))
    func theOpenWindowTurnsGlassAndBack() async throws {
        let suite = "OMSUITests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let controller = SettingsWindowController(dependencies: Self.dependencies(settings, defaults: defaults))
        let window = try #require(controller.window)
        defer { window.close() }
        let background = window.backgroundColor
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        #expect(window.isOpaque)
        #expect(Self.glass(in: window) == nil)

        settings.settingsWindowUsesGlass = true
        #expect(try await Self.eventually(window) { !window.isOpaque })
        #expect(window.backgroundColor == .clear)
        let glass = try #require(Self.glass(in: window))
        let content = try #require(window.contentView)
        glass.layoutSubtreeIfNeeded()
        #expect(glass.convert(glass.bounds, to: content) == content.bounds)
        let wash = try #require(glass.contentView)
        #expect(wash.frame == glass.bounds)
        wash.displayIfNeeded()
        let alpha = try #require(wash.layer?.backgroundColor?.alpha)
        #expect(abs(alpha - WindowGlassView.washOpacity) < 0.001)

        settings.resetToDefaults()
        #expect(try await Self.eventually(window) { window.isOpaque })
        #expect(window.backgroundColor == background)
        #expect(Self.glass(in: window) == nil)
    }

    /// Chosen before the window opens, the glass still lies under the title bar, so the window's buttons and title
    /// show and can be clicked: made see-through as it was being made, the window put its title bar under the content.
    @available(macOS 26, *)
    @Test(.enabled(if: drawsGlass(), "Reduce Transparency and Increase Contrast keep the window opaque"))
    func aWindowThatOpensAsGlassKeepsItsTitleBarOnTop() async throws {
        let suite = "OMSUITests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.settingsWindowUsesGlass = true
        let controller = SettingsWindowController(dependencies: Self.dependencies(settings, defaults: defaults))
        let window = try #require(controller.window)
        defer { window.close() }
        #expect(try await Self.eventually(window) { !window.isOpaque })
        let content = try #require(window.contentView)
        let frame = try #require(content.superview)
        let close = try #require(window.standardWindowButton(.closeButton))
        let titleBar = try #require(sequence(first: close as NSView, next: { $0.superview }).first { $0.superview === frame })
        let contentIndex = try #require(frame.subviews.firstIndex(of: content))
        let titleBarIndex = try #require(frame.subviews.firstIndex(of: titleBar))
        #expect(titleBarIndex > contentIndex)
    }

    private static func dependencies(_ settings: SettingsStore, defaults: UserDefaults) -> SettingsDependencies {
        SettingsDependencies(
            settings: settings,
            permissions: PermissionCenter(defaults: defaults),
            urlScheme: "ohmyshot-tests",
            relaunch: {},
            openHistory: {},
            retentionPreview: { _ in RetentionPreviewCounts(count: 0, favorites: 0) },
            destinations: UploadDestinationStore(defaults: defaults, secrets: InMemorySecretStore()),
            uploadRecords: UploadRecordStore(fileURL: nil)
        )
    }

    /// The window's glass, once SwiftUI has put it in.
    @available(macOS 26, *)
    private static func glass(in window: NSWindow) -> NSGlassEffectView? {
        func find(_ view: NSView) -> NSGlassEffectView? {
            if let glass = view as? WindowGlassView { return glass }
            return view.subviews.lazy.compactMap(find).first
        }
        return window.contentView.flatMap(find)
    }

    /// Lays the window out until `condition` holds, for up to two seconds: SwiftUI applies a change on a later pass,
    /// and the window is made see-through after that.
    private static func eventually(_ window: NSWindow, _ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<100 {
            window.layoutIfNeeded()
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

/// Whether the window's glass shows on this Mac: Reduce Transparency and Increase Contrast keep it opaque.
private nonisolated func drawsGlass() -> Bool {
    let workspace = NSWorkspace.shared
    return !workspace.accessibilityDisplayShouldReduceTransparency && !workspace.accessibilityDisplayShouldIncreaseContrast
}
