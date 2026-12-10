import AppKit
import KeyboardShortcuts
import OMSCore
import ScreenCaptureKit
import SwiftUI
import Testing
@testable import OMSUI

@MainActor
struct ReplayPanelPreviewTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_REPLAY_PREVIEW_DIR"] != nil))
    func renderReplayPanelStates() async throws {
        let env = ProcessInfo.processInfo.environment
        let directory = URL(fileURLWithPath: try #require(env["OMS_REPLAY_PREVIEW_DIR"]), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let locale = Locale(identifier: env["OMS_REPLAY_PREVIEW_LOCALE"] ?? "en")
        let app = env["OMS_REPLAY_PREVIEW_APP"].flatMap { Bundle(url: URL(filePath: $0)) } ?? .main
        let strings = app.url(forResource: locale.identifier, withExtension: "lproj").flatMap(Bundle.init(url:)) ?? app
        var states: [(String, ColorScheme)] = [("off", .light), ("available", .light), ("available-dark", .dark), ("saved", .light)]
        if env["OMS_REPLAY_PREVIEW_EXTENDED"] == "1" {
            states += [("starting", .light), ("waiting", .light), ("paused", .dark), ("unavailable", .light), ("saving", .light),
                       ("editing-shortcut", .light), ("multi-contrast", .dark)]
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
            host.frame.size = host.fittingSize
            let window = NSPanel(contentRect: host.bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.contentView = host
            window.orderFront(nil)
            defer { window.close() }
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
            if name == "editing-shortcut" {
                func field(in view: NSView) -> ShortcutRecorderField? {
                    if let field = view as? ShortcutRecorderField { return field }
                    return view.subviews.lazy.compactMap { field(in: $0) }.first
                }
                let recorder = try #require(field(in: host))
                #expect(window.makeFirstResponder(recorder))
                try await Task.sleep(for: .milliseconds(100))
            }
            let content = try await SCShareableContent.currentProcess
            let ownWindow = try #require(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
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
}
