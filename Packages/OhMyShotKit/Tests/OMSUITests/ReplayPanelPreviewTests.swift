import AppKit
import KeyboardShortcuts
import OMSCore
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import Testing
@testable import OMSUI

@MainActor
struct ReplayPanelPreviewTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_REPLAY_PREVIEW_DIR"] != nil))
    func renderReplayPanelStates() async throws {
        _ = NSApplication.shared
        let env = ProcessInfo.processInfo.environment
        let directory = URL(fileURLWithPath: try #require(env["OMS_REPLAY_PREVIEW_DIR"]), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let locale = Locale(identifier: env["OMS_REPLAY_PREVIEW_LOCALE"] ?? "en")
        let app = env["OMS_REPLAY_PREVIEW_APP"].flatMap { Bundle(url: URL(filePath: $0)) } ?? .main
        let strings = app.url(forResource: locale.identifier, withExtension: "lproj").flatMap(Bundle.init(url:)) ?? app
        var states: [(String, ColorScheme)] = [("off", .light), ("available", .light), ("available-dark", .dark), ("saved", .light)]
        if env["OMS_REPLAY_PREVIEW_EXTENDED"] == "1" {
            states += [("starting", .light), ("waiting", .light), ("paused", .dark), ("unavailable", .light), ("saving", .light),
                       ("editing-shortcut", .light), ("multi-contrast", .dark), ("screen-permission", .light),
                       ("microphone-permission", .dark), ("microphone-request", .light), ("microphone-wait", .light)]
        }
        for (name, scheme) in states {
            let shortcutName = KeyboardShortcuts.Name("ReplayPreview-\(UUID())")
            if name != "off" {
                KeyboardShortcuts.setShortcut(.init(.r, modifiers: [.control, .option]), for: shortcutName)
            }
            defer { KeyboardShortcuts.setShortcut(nil, for: shortcutName) }
            let model = ReplayOverlayModel()
            model.duration = .minutes5
            model.isEnabled = name != "off"
            model.isStarting = name == "starting"
            model.isPausedLowPower = name == "paused"
            model.isRunning = model.isEnabled && !model.isStarting && !model.isPausedLowPower && name != "unavailable"
            model.hasVideo = model.isRunning && name != "waiting"
            model.bufferedSeconds = model.hasVideo ? 83 : 0
            model.isSaving = name == "saving"
            if name == "screen-permission" || name.hasPrefix("microphone-") {
                model.isRunning = false
                model.hasVideo = false
                model.bufferedSeconds = 0
                model.permissionAction = switch name {
                case "screen-permission": .screenSettings
                case "microphone-request": .requestMicrophone
                case "microphone-wait": .requestingMicrophone
                default: .microphoneSettings
                }
                let warning = name == "screen-permission"
                    ? "Replay isn’t buffering. Allow Screen Recording in System Settings."
                    : "Replay isn’t buffering. Microphone access is required for the selected audio."
                model.accessWarning = strings.localizedString(forKey: warning, value: nil, table: nil)
                #expect(model.phase == .unavailable)
            }
            if name == "multi-contrast" { model.captureDisplayCount = 2; model.targetMode = .selectedDisplays }
            if name == "available-dark" || name == "saved" { model.clipLength = .seconds30 }
            if name == "saved" {
                let url = directory.appending(path: "Demo.mov")
                model.recentClips = [.init(id: UUID(), title: "Demo", durationText: "0:30", resolutionText: "1080p", createdAt: .now, fileURL: url)]
                model.feedback = .success(String(format: strings.localizedString(forKey: "Replay saved (%@).", value: nil, table: nil), locale: locale, "0:30"))
            }
            let view = ReplayOverlayContainer(model: model, shortcutName: shortcutName) { _ in }
                .environment(\.locale, locale)
                .environment(\.colorScheme, scheme)
                .environment(\.appearsActive, true)
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: name == "multi-contrast" ? .accessibilityHighContrastDarkAqua : scheme == .dark ? .darkAqua : .aqua)
            host.wantsLayer = true
            host.layoutSubtreeIfNeeded()
            host.frame.size = host.fittingSize
            try #require(host.bounds.width >= ReplayOverlayPanel.panelWidth && host.bounds.height > 0)
            let window = NSPanel(contentRect: host.bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.animationBehavior = .none
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.contentView = host
            // The runner can be inactive after a Quick Look fixture. Keep the
            // panel behind the desktop, but make its backing surface available.
            window.orderFrontRegardless()
            defer { window.close() }
            window.layoutIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
            if name == "editing-shortcut" {
                let recorder = try #require(replayShortcutField(in: host))
                #expect(window.makeFirstResponder(recorder))
                try await Task.sleep(for: .milliseconds(100))
            }
            let surface = try await visibleWindow(window)
            let ownWindow = try #require(surface, "No WindowServer surface for Replay state \(name)")
            let filter = SCContentFilter(desktopIndependentWindow: ownWindow)
            let config = SCStreamConfiguration()
            config.ignoreShadowsSingleWindow = true
            config.showsCursor = false
            config.width = Int(host.bounds.width.rounded(.up)) * 2
            config.height = Int(host.bounds.height.rounded(.up)) * 2
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: directory.appending(path: "\(name).png"))
        }
    }

    /// AppKit's frame can be valid before the WindowServer surface has
    /// appeared in ScreenCaptureKit, especially after a native preview closes.
    private func visibleWindow(_ panel: NSWindow) async throws -> SCWindow? {
        let deadline = ContinuousClock.now + .seconds(3)
        let id = CGWindowID(panel.windowNumber)
        repeat {
            panel.displayIfNeeded()
            CATransaction.flush()
            let content = try await SCShareableContent.currentProcess
            if let own = content.windows.first(where: { $0.windowID == id }),
               own.isOnScreen, own.frame.width > 0, own.frame.height > 0 { return own }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        return nil
    }
}
