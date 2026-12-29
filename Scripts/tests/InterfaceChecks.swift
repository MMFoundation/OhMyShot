import AppKit
import Foundation
import OMSCapture
import OMSAnnotate
import OMSCore
import ScreenCaptureKit
import SwiftUI
@testable import OMSUI
@testable import OhMyShot

/// Scripts/test-capture-delivery.sh --interface. Uses only its own windows, behind the desktop.
/// The optional OMS_INTERFACE_SNAPSHOTS directory gets PNGs and accessibility reports for review.
@main @MainActor
enum InterfaceChecks {
    private static let language = Locale.preferredLanguages.first ?? "en"
    private static let dark = ProcessInfo.processInfo.environment["OMS_INTERFACE_APPEARANCE"] == "dark"
    private static var appearance: NSAppearance? { NSAppearance(named: dark ? .darkAqua : .aqua) }
    private static var directory: URL? {
        guard let path = ProcessInfo.processInfo.environment["OMS_INTERFACE_SNAPSHOTS"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func main() async throws {
        // Never initialize the application against the user's actual preferences or History.
        guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              Bundle.main.bundleIdentifier == nil, ProcessInfo.processInfo.processName.hasPrefix("OMSInterface-"),
              AppFolders.support.resolvingSymlinksInPath().path.hasPrefix(URL(fileURLWithPath: home).resolvingSymlinksInPath().path + "/")
        else { throw CocoaError(.fileWriteNoPermission) }
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        if let directory { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        // The launcher and Settings must see the same disposable preset store.
        let root = CompositionRoot()
        precondition(root.customShortcuts.shortcuts.isEmpty)
        // Do not start background services, register shortcuts or request permissions.
        let clipboard = NSPasteboard(name: .init("InterfaceChecks-" + UUID().uuidString))
        defer { clipboard.releaseGlobally() }
        root.files.pasteboard = clipboard
        let before = clipboard.changeCount
        root.settings.replayEnabled = false
        root.configureReplay()
        HotkeyCenter(profile: .release).installDefaultShortcutsIfNeeded()
        try await checkLauncher(root)
        try await checkSettings(root)
        try await checkCardButtons()
        try await checkPractice(root.permissions)
        try await checkReleaseNotes()
        try await checkQuietNotice(root)
        if language == "en" && !dark {
            try await checkProjectContext()
            await checkPendingDeliveries(root.captures)
            checkStopShortcuts(root)
            try await checkCustomScrollStop(root)
        }
        precondition(clipboard.changeCount == before, "A preview wrote to its pasteboard")
        print("Interface checks passed: \(language), \(dark ? "dark" : "light")")
    }

    /// Simulate a Mac where the release bindings are available. Omitting these entries
    /// means macOS still owns the defaults, which would hide the practice shortcut.
    private nonisolated static func availableScreenshotKeys() -> [String: Any]? {
        ["28": ["enabled": false], "30": ["enabled": false], "184": ["enabled": false]]
    }

    private static func checkLauncher(_ root: CompositionRoot) async throws {
        let controller = root.makeStatusItem()
        controller.onToggleStyle = {}
        controller.onCustomizeMenuBar = {}
        for style in [MenuBarStyle.cards, .compactList] {
            controller.menuBarStyle = { style }
            let window = controller.launcherWindowForDebugging(dark: dark, readHotKeys: availableScreenshotKeys)
            defer { controller.closeLauncherWindowForDebugging(window) }
            let name = style == .cards ? "launcher" : "compact"
            let report = try await inspect(window, name)
            let buttons = report.named.filter { $0.role == "AXButton" }
            let titles = buttons.compactMap(\.label)
            precondition(!titles.contains(String(localized: "Unsaved Screenshots…")))
            for expected in [String(localized: "Capture Area"), String(localized: "Capture History…"),
                             String(localized: "Translate Area"), String(localized: "Instant Replay…")] {
                precondition(titles.contains(expected), "\(name) missing \(expected)")
            }
            // A tooltip on the whole row would overwrite the separate editor's AXHelp.
            // Check both the assigned and unassigned cases in all languages and layouts.
            for title in [String(localized: "Annotate Area"), String(localized: "Record Audio")] {
                precondition(buttons.contains { $0.label == title && $0.help == title })
                precondition(buttons.contains {
                    $0.label != title && $0.label?.contains(title) == true && $0.help != title && $0.help?.contains(title) == true
                }, "\(name) missing shortcut editing help for \(title)")
            }
            if style == .cards {
                try inspectCardLayout(buttons, in: window)
            }
            precondition(!root.replay!.isArmed)
        }
    }

    private static func inspectCardLayout(_ buttons: [AccessibilityAudit.Control], in window: NSWindow) throws {
        func frame(_ title: String) throws -> CGRect {
            guard let f = buttons.first(where: { $0.label == title })?.frame, f.count == 4 else {
                throw CocoaError(.fileReadUnknown)
            }
            return CGRect(x: f[0], y: f[1], width: f[2], height: f[3])
        }
        let area = try frame(String(localized: "Capture Area"))
        let pin = try frame(String(localized: "Capture Area and Pin"))
        let history = try frame(String(localized: "Capture History…"))
        let translation = try frame(String(localized: "Translate Area"))
        precondition(area.minX < pin.minX && area.maxY < pin.minY && pin.maxY < translation.minY)
        precondition(translation.width > area.width && translation.maxX < history.minX)
        // Render the two sections directly for the READMEs. Exclude the app
        // name and build-only footer, and use the isolated release bindings.
        guard let directory, language == "en", let view = window.contentView else { return }
        let last = try frame("Restore Recently Closed")
        let top = area.minY - 6, bottom = last.maxY + 6
        guard top >= 0, bottom <= view.bounds.height else { return }
        let rect = CGRect(x: 0, y: view.isFlipped ? top : view.bounds.height - bottom,
                          width: view.bounds.width, height: bottom - top)
        let file = directory.appendingPathComponent("capture-launcher-\(dark ? "dark" : "light").png")
        try export(view, in: window, rect: rect, to: file)
    }

    private static func checkSettings(_ root: CompositionRoot) async throws {
        let settings = root.settings
        let dependencies = SettingsDependencies(
            settings: settings, customShortcuts: root.customShortcuts, permissions: root.permissions,
            urlScheme: "ohmyshot-test", relaunch: {}, openHistory: {},
            retentionPreview: { _ in RetentionPreviewCounts(count: 0, favorites: 0) },
            destinations: UploadDestinationStore(defaults: .standard, secrets: InMemorySecretStore()),
            uploadRecords: UploadRecordStore(fileURL: nil)
        )
        settings.fileNamePattern = "{app} {date} {counter}"
        let controller = SettingsWindowController(dependencies: dependencies)
        guard let window = controller.window else { throw CocoaError(.fileReadUnknown) }
        defer { controller.close() }
        window.setFrameAutosaveName("")
        window.appearance = appearance
        let width: CGFloat = language.hasPrefix("es") ? 815 : language.hasPrefix("fr") ? 795 : 735
        for tab in [SettingsTab.screenshots, .permissions, .recording, .shortcuts, .text] {
            window.setContentSize(NSSize(width: width, height: 420))
            controller.showBehindWallpaper(tab)
            if tab == .screenshots, let view = window.contentView {
                try await settle(window)
                showFilenameActions(in: view)
            }
            let report = try await inspect(window, "settings-\(tab.rawValue)")
            if tab == .shortcuts {
                precondition(dependencies.customShortcuts === root.customShortcuts && dependencies.customShortcuts.shortcuts.isEmpty)
                precondition(!report.named.contains { $0.label == "Scroll fixture" || $0.label == "Local scroll" })
            }
            if tab == .screenshots {
                let controls = report.named.filter { $0.role == "AXButton" && $0.frame[0] >= 215 }
                precondition(controls.count >= 3, "Missing filename controls")
                for control in controls {
                    precondition(control.frame[0] + control.frame[2] <= Int(window.frame.width) + 1,
                                 "Clipped button in \(language): \(control.label ?? "?"), \(control.frame)")
                }
            }
        }
    }

    private static func checkCardButtons() async throws {
        let settings = SettingsStore()
        defer { settings.quickAccessSpots = nil }
        for size in [CardSpots.ButtonSize.medium, .extraLarge] {
            var layout = CardSpots.standard(for: ItemLayout())
            layout.buttonSize = size
            if size == .extraLarge {
                layout.hasLightButtons = true
                layout.hasSolidButtons = true
                layout.assign(.recognizeText, to: .middle3)
                layout.picture = .annotate
            }
            settings.quickAccessSpots = layout
            let host = NSHostingView(rootView: QuickAccessButtonsSheet(settings: settings))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            window.contentView = host
            window.setContentSize(host.fittingSize)
            window.center()
            window.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.orderFrontRegardless()
            defer { window.close() }
            let report = try await inspect(window, "card-buttons-\(size.rawValue)")
            // Each icon and its title must form a single reachable menu, even for a large capsule.
            let menus = report.named.filter { $0.role == "AXMenuButton" }.compactMap(\.label)
            precondition(menus.count >= CardSpots.Spot.allCases.count && Set(menus).count == menus.count)
        }
    }

    private static func showFilenameActions(in view: NSView) {
        if let scroll = view as? NSScrollView, scroll.frame.width > 360, let doc = scroll.documentView,
           doc.bounds.height > scroll.contentView.bounds.height {
            let y = doc.isFlipped ? doc.bounds.maxY - scroll.contentView.bounds.height : doc.bounds.minY
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        for child in view.subviews { showFilenameActions(in: child) }
    }

    private static func checkPractice(_ permissions: PermissionCenter) async throws {
        let controller = OnboardingWindowController(
            permissions: permissions, startingAt: .capture, mode: .tour, readHotKeys: availableScreenshotKeys,
            bindings: { SystemScreenshotKeys.defaultBindings(for: .release) },
            access: .init(isGranted: { true }, hasAsked: { true }, refresh: {}, request: {}, openSettings: {}),
            relaunch: {}
        )
        guard let window = controller.window else { throw CocoaError(.fileReadUnknown) }
        precondition(!controller.acceptsPracticeShortcut)
        window.appearance = appearance
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.orderFrontRegardless()
        try await inspect(window, "practice")
        precondition(controller.acceptsPracticeShortcut)
        controller.closeForCapture()
        precondition(!controller.acceptsPracticeShortcut)
    }

    private static func checkReleaseNotes() async throws {
        let markdown = "### Capture and share\n\n- Open Capture History from the menu bar.\n\n### Recording\n\nReview a recording before sharing."
        let controller = ReleaseNotesWindowController(version: "1.0", markdown: markdown)
        guard let window = controller.window else { throw CocoaError(.fileReadUnknown) }
        defer { controller.close() }
        window.appearance = appearance
        controller.showBehindWallpaper()
        try await checkReleaseLayout(window, "notes")
        window.setFrame(NSRect(origin: window.frame.origin, size: window.minSize), display: true)
        try await checkReleaseLayout(window, "notes-small")
    }

    private static func checkReleaseLayout(_ window: NSWindow, _ name: String) async throws {
        let report = try await inspect(window, name)
        guard let viewport = report.tree.first(where: { $0.role == "AXScrollArea" })?.frame,
              let detail = report.tree.first(where: { $0.role == "AXStaticText" && $0.path.contains("AXScrollArea") })?.frame,
              let action = report.named.first(where: { $0.role == "AXButton" && $0.actions.contains("AXPress") })
        else { throw CocoaError(.fileReadUnknown) }
        precondition(detail[1] >= viewport[1] && detail[1] + detail[3] <= viewport[1] + viewport[3])
        precondition(!action.path.contains("AXScrollArea") && viewport[1] + viewport[3] <= action.frame[1])
    }

    private static func checkProjectContext() async throws {
        guard let image = DebugPanelDemo.image() else { throw CocoaError(.fileReadUnknown) }
        let editor = AnnotationEditorWindowController(
            image: image, scale: 2, document: nil, title: "Sample", fileURL: nil,
            actions: .init(keep: { _, _, _ in nil }, save: { _ in nil })
        )
        defer { editor.close() }
        precondition(!AppDelegate.editingProject(in: editor.window))
        editor.confirmsSaveOnClose = true
        precondition(AppDelegate.editingProject(in: editor.window))
        precondition(!AppDelegate.editingProject(in: nil))
    }

    private static func checkQuietNotice(_ root: CompositionRoot) async throws {
        let files = root.files
        let recovery = files.recovery
        recovery.renderBehindDesktopForChecks()
        guard let image = DebugPanelDemo.image() else { throw CocoaError(.fileReadUnknown) }
        let key = NSApp.keyWindow
        await recovery.offer(image: image, png: nil, scale: 2, profile: files.defaultProfile, problem: .clipboardChanged)
        guard let window = recovery.previewWindow else { throw CocoaError(.fileReadUnknown) }
        window.appearance = appearance
        let notice = try await inspect(window, "copy-recovery")
        precondition(NSApp.keyWindow === key && !window.isKeyWindow)
        precondition(notice.named.contains { $0.label == String(localized: "Copy Again") })
        precondition(notice.named.contains { $0.label == String(localized: "Save As…") })
        // The keyboard route back to a quiet notice precedes Capture.
        let controller = root.makeStatusItem()
        controller.onToggleStyle = {}
        controller.onCustomizeMenuBar = {}
        controller.menuBarStyle = { .cards }
        let launcher = controller.launcherWindowForDebugging(dark: dark, readHotKeys: availableScreenshotKeys)
        defer { controller.closeLauncherWindowForDebugging(launcher) }
        let menu = try await inspect(launcher, "launcher-unsaved")
        let recoveryRows = menu.named.filter { $0.label == String(localized: "Unsaved Screenshots…") }
        let firstCapture = menu.named.first { $0.label == String(localized: "Capture Area") }
        precondition(recoveryRows.count == 1 && recoveryRows[0].actions.contains("AXPress"))
        precondition(recoveryRows[0].frame[1] < (firstCapture?.frame[1] ?? 0))
        window.cancelOperation(nil)
        let confirmation = try await inspect(window, "copy-discard")
        precondition(confirmation.named.contains { $0.label == String(localized: "Keep Open") })
        window.cancelOperation(nil)
        precondition(recovery.count == 1)
        window.orderOut(nil)
    }

    private static func checkPendingDeliveries(_ captures: CaptureCoordinator) async {
        let first = captures.beginManualDelivery(), second = captures.beginManualDelivery()
        var complete = false
        let task = Task {
            await captures.waitForManualDeliveries()
            complete = true
        }
        await Task.yield()
        first()
        first()
        await Task.yield()
        precondition(!complete && captures.hasPendingManualWork)
        second()
        await task.value
        precondition(complete && !captures.hasPendingManualWork)
    }

    private static func checkStopShortcuts(_ root: CompositionRoot) {
        // Stop must bypass the permission and picker routes for a new capture.
        guard let display = root.displays.layout.primary else { preconditionFailure("Missing display geometry") }
        let plan = RecordingCoordinator.Plan(
            target: .display, display: display, choices: RecordingChoices(output: .video), appName: nil, showsCursor: false
        )
        for trigger in [CaptureShortcut.recordScreen, .recordAudio] {
            root.recordings.phase = .starting(plan, stops: false)
            root.handle(trigger, from: .hotkey)
            guard case .starting(_, stops: true) = root.recordings.phase else {
                preconditionFailure("Recording shortcut did not stop startup")
            }
            root.recordings.phase = .countingDown(plan, id: UUID())
            root.handle(trigger, from: .menu)
            guard case .idle = root.recordings.phase else { preconditionFailure("Countdown did not stop") }
        }
        root.recordings.phase = .countingDown(plan, id: UUID())
        var completed = 0
        root.perform(.recordScreen(.init(display: Int.max)), done: { _ in completed += 1 })
        guard case .idle = root.recordings.phase, completed == 1 else {
            preconditionFailure("Approved Stop should not need the original display or a fresh permission")
        }
    }

    /// The saved preset requires a destination, but its Done shortcut must still finish the
    /// original run if that destination disappears. The synthetic source never opens a stream.
    private static func checkCustomScrollStop(_ root: CompositionRoot) async throws {
        guard let display = root.displays.layout.primary, let image = DebugPanelDemo.image(scale: 1, blank: true)
        else { throw CocoaError(.fileReadUnknown) }
        root.settings.playSounds = false
        root.settings.showQuickAccess = false
        root.settings.saveAfterCapture = false
        root.settings.uploadAfterCapture = false
        var preset = CustomCaptureShortcut(name: "Scroll fixture", mode: .scrolling)
        preset.afterCapture.upload = true
        var local = CustomCaptureShortcut(name: "Local scroll", mode: .scrolling)
        let submenu = root.customShortcutsEntry()
        guard root.customShortcuts.save(preset) != nil, root.customShortcuts.save(local) != nil,
              let idle = submenu.children?(), idle.count == 2
        else { throw CocoaError(.fileReadUnknown) }
        precondition(!root.uploads.canUpload && idle[0].isEnabled?() == false)
        precondition(idle[1].isEnabled?() == true && idle[1].title == local.displayTitle)
        let source = ScrollingCapture.Source(
            filter: SCContentFilter(), sourceRect: nil, pixelWidth: image.width, pixelHeight: image.height,
            pixelsPerPoint: 1, frame: CGRect(origin: .zero, size: DebugPanelDemo.size), displayID: display.id
        )
        var completed = 0
        var previousStop: StatusItemController.Entry?
        root.captures.uploadKept = { _, _ in preconditionFailure("The original scroll did not request upload") }
        for index in 0..<2 {
            let original = CaptureFollowUp(done: { item in
                precondition(item?.pixelWidth == image.width)
                completed += 1
            })
            root.scrolling.debugPrepareScroll(source, on: display, picture: image, followUp: original)
            guard let active = submenu.children?(), active.count == 2 else { throw CocoaError(.fileReadUnknown) }
            precondition(active[0].title == root.scrolling.menuTitle && active[0].currentDetail?() == preset.displayTitle)
            precondition(active[0].isEnabled?() == true && idle[1].isEnabled?() == false)
            // Neither an earlier Start nor the preceding run's Finish owns this capture.
            idle[1].perform()
            if let previousStop {
                precondition(previousStop.isEnabled?() == false)
                previousStop.perform()
            }
            precondition(root.scrolling.isCapturing)
            if index == 0 { root.handleCustomShortcut(id: preset.id, from: .hotkey) }
            else { active[0].perform() }
            precondition(!root.scrolling.isCapturing && active[1].isEnabled?() == false)
            previousStop = active[1]
            await root.captures.waitForManualDeliveries()
            precondition(completed == index + 1)
        }
        local.name = "Renamed"
        precondition(root.customShortcuts.save(local) != nil)
        precondition(idle[1].isEnabled?() == false && submenu.children?().last?.title == local.displayTitle)
    }

    private static func settle(_ window: NSWindow) async throws {
        for _ in 0..<6 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(35))
        }
    }

    @discardableResult
    private static func inspect(_ window: NSWindow, _ name: String) async throws -> AccessibilityAudit.WindowReport {
        try await settle(window)
        let frame = window.frame
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let reference = AccessibilityAudit.Window(
            name: name,
            frame: CGRect(x: frame.minX, y: screenHeight - frame.maxY, width: frame.width, height: frame.height)
        )
        let audit = AccessibilityAudit.run(pid: getpid(), windows: [reference], labelsFor: name, treeFor: name)
        guard let report = audit.windows.first(where: { $0.name == name }), audit.error == nil, report.controls > 0 else {
            print("Accessibility inspection failed for \(name): \(audit.error ?? "No matching window").")
            throw CocoaError(.fileReadUnknown)
        }
        print("\(name) \(Int(frame.width))×\(Int(frame.height)) pt, \(report.controls) controls, \(report.unnamed.count) unnamed")
        if let directory {
            let file = directory.appendingPathComponent("\(name)-\(language)-\(dark ? "dark" : "light")")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: file.appendingPathExtension("json"))
            guard let view = window.contentView else { throw CocoaError(.fileReadUnknown) }
            try export(view, in: window, rect: view.bounds, to: file.appendingPathExtension("png"))
        }
        precondition(report.unnamed.isEmpty, "\(name) has unnamed controls or images")
        return report
    }

    private static func export(_ view: NSView, in window: NSWindow, rect: CGRect, to file: URL) throws {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { throw CocoaError(.fileReadUnknown) }
        view.cacheDisplay(in: rect, to: rep)
        // The material is transparent in an offscreen view. Composite against the window color.
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh).fill(using: .destinationOver)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: file)
    }
}
