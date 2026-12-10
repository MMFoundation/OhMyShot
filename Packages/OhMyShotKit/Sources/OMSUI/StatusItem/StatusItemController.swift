import AppKit
import CoreGraphics
import Foundation
import KeyboardShortcuts
import OMSCore
import SwiftUI

/// The menu bar icon and its capture launcher. The launcher is built only when opened.
public final class StatusItemController {
    /// A menu entry with its own action.
    public struct Entry {
        public enum Kind: Sendable {
            case item
            /// A line between groups, in a submenu.
            case separator
            /// A group's title, in a submenu.
            case header
        }

        public let kind: Kind
        /// Stable identifier persisted in `ItemLayout` for hiding and reordering non-shortcut entries.
        public let id: String?
        public let title: String
        /// The SF Symbol the capture launcher shows beside the title.
        public let systemImage: String?
        /// Asked each time the launcher opens, for an entry whose icon reflects live state (such as Hide/Show toggles).
        public let currentSystemImage: (() -> String)?
        public let keyEquivalent: String
        /// A global built-in shortcut to show beside the title.
        public let shortcut: CaptureShortcut?
        /// Any global shortcut name (built-in or custom) whose key equivalent is shown in menus.
        public let shortcutName: KeyboardShortcuts.Name?
        /// Checked each time the menu opens; the entry is dimmed when it returns false.
        public let isEnabled: (() -> Bool)?
        /// Asked each time the menu opens, for an entry whose title follows what is going on.
        public let currentTitle: (() -> String)?
        /// Asked each time the menu opens, for an entry shown only while it applies.
        public let isHidden: (() -> Bool)?
        /// Asked each time the menu opens, for an entry with a checkmark while it is on.
        public let isChecked: (() -> Bool)?
        /// Asked each time the launcher opens; when true, this entry surfaces in the top active-status
        /// section even if it also carries a global shortcut (e.g. Cancel Self-Timer, Stop Drawing on Screen).
        public let isActiveStatus: (() -> Bool)?
        /// The entries of a submenu, asked for each time it opens, for a list that changes (the displays).
        public let children: (() -> [Entry])?
        public let perform: () -> Void

        public init(
            id: String? = nil,
            title: String,
            systemImage: String? = nil,
            currentSystemImage: (() -> String)? = nil,
            keyEquivalent: String = "",
            shortcut: CaptureShortcut? = nil,
            shortcutName: KeyboardShortcuts.Name? = nil,
            isEnabled: (() -> Bool)? = nil,
            currentTitle: (() -> String)? = nil,
            isHidden: (() -> Bool)? = nil,
            isChecked: (() -> Bool)? = nil,
            isActiveStatus: (() -> Bool)? = nil,
            perform: @escaping () -> Void
        ) {
            kind = .item
            self.id = id ?? shortcut?.rawValue
            self.title = title
            self.systemImage = systemImage
            self.currentSystemImage = currentSystemImage
            self.keyEquivalent = keyEquivalent
            self.shortcut = shortcut
            self.shortcutName = shortcutName ?? shortcut?.name
            self.isEnabled = isEnabled
            self.currentTitle = currentTitle
            self.isHidden = isHidden
            self.isChecked = isChecked
            self.isActiveStatus = isActiveStatus
            children = nil
            self.perform = perform
        }

        /// An entry that opens a submenu of `children`, made each time it opens.
        public init(id: String? = nil, title: String, systemImage: String? = nil, isHidden: (() -> Bool)? = nil, children: @escaping () -> [Entry]) {
            kind = .item
            self.id = id
            self.title = title
            self.systemImage = systemImage
            currentSystemImage = nil
            keyEquivalent = ""
            shortcut = nil
            shortcutName = nil
            isEnabled = nil
            currentTitle = nil
            self.isHidden = isHidden
            isChecked = nil
            isActiveStatus = nil
            self.children = children
            perform = {}
        }

        private init(kind: Kind, title: String) {
            self.kind = kind
            id = nil
            self.title = title
            systemImage = nil
            currentSystemImage = nil
            keyEquivalent = ""
            shortcut = nil
            shortcutName = nil
            isEnabled = nil
            currentTitle = nil
            isHidden = nil
            isChecked = nil
            isActiveStatus = nil
            children = nil
            perform = {}
        }

        /// Stable identifier used for layout ordering and hiding in Customize Menu Bar….
        var customizationID: String {
            id ?? shortcut?.rawValue ?? title
        }

        /// Whether this entry can be hidden/reordered in Customize Menu Bar… (excludes Debug, Quit, and active status items).
        var isCustomizableInMenuBar: Bool {
            id != nil || shortcut != nil
        }

        public static var separator: Entry {
            Entry(kind: .separator, title: "")
        }

        public static func header(_ title: String) -> Entry {
            Entry(kind: .header, title: title)
        }
    }

    /// Actions shown in the recording control menu when right-clicking the status item while recording
    /// or clicking it while paused.
    public struct RecordingActions {
        public var togglePause: (() -> Void)?
        public var toggleMicrophone: (() -> Void)?
        public var microphoneMuted: Bool
        public var drawOnScreen: (() -> Void)?
        public var isDrawing: Bool
        /// Fills what is recorded with the camera, or brings its bubble back; nil while no camera shows.
        public var toggleCameraFill: (() -> Void)?
        public var cameraFills: Bool
        public var stop: () -> Void
        public var delete: (() -> Void)?

        public init(
            togglePause: (() -> Void)? = nil,
            toggleMicrophone: (() -> Void)? = nil,
            microphoneMuted: Bool = false,
            drawOnScreen: (() -> Void)? = nil,
            isDrawing: Bool = false,
            toggleCameraFill: (() -> Void)? = nil,
            cameraFills: Bool = false,
            stop: @escaping () -> Void,
            delete: (() -> Void)? = nil
        ) {
            self.togglePause = togglePause
            self.toggleMicrophone = toggleMicrophone
            self.microphoneMuted = microphoneMuted
            self.drawOnScreen = drawOnScreen
            self.isDrawing = isDrawing
            self.toggleCameraFill = toggleCameraFill
            self.cameraFills = cameraFills
            self.stop = stop
            self.delete = delete
        }
    }

    /// An image dropped on the icon: return whether it was taken. Set before the icon is shown.
    public var onDrop: ((NSPasteboard) -> Bool)?

    private var statusItem: NSStatusItem?
    /// Exposed for unit tests inspecting the status bar button's appearance and accessibility state.
    var statusBarButton: NSStatusBarButton? { statusItem?.button }
    private let launcher = NSPopover()
    private let launcherDelegate = LauncherDelegate()
    private let menuTarget = StatusItemMenuTarget()
    /// Runs the menus the launcher's rows open, closing the launcher before the command.
    private let launcherMenuTarget = StatusItemMenuTarget()
    /// The launcher's lit command, moved by the pointer and by the arrow keys while it is open.
    let launcherHighlight = LauncherHighlight()
    /// Inline shortcut recorder active while the popover is open.
    let launcherShortcutSession = LauncherShortcutSession()
    /// The open launcher's commands, for the arrow keys; nil while it is closed.
    var launcherModel: CaptureLauncherModel?
    private var launcherKeyMonitor: Any?
    /// Closes the open launcher on a click in another app.
    var launcherClicks = OutsideClickWatch()
    /// Whether Settings wants the icon; a recording shows it regardless while it runs.
    private var wantsVisible = false
    /// Actions while recording; nil when idle.
    private var recordingActions: RecordingActions?
    private var recordingPaused = false
    /// Whether Instant Replay is actively buffering at least one display.
    private var replayActive = false
    /// Compact duration label shown in VoiceOver accessibility descriptions while Instant Replay is active (e.g. "30s", "2m").
    private var replayDurationLabel: String?
    /// While recording or making a GIF, the item shows that in place of the icon and its menu.
    private var showsActivity = false
    /// The symbol a progress shows, so a change of what is being made changes it.
    private var shownSymbol: String?
    private let captureEntries: [Entry]
    /// The status menu's Tools submenu; the launcher lists them.
    private let toolEntries: [Entry]
    /// Pictures already on disk or on the clipboard, and the pins.
    private let imageEntries: [Entry]
    /// The pin commands that take a shortcut, tiles in the launcher; the status menu has them in `imageEntries`' menus.
    private let pinEntries: [Entry]
    private let historyEntries: [Entry]
    /// The app's own entries above Settings…, such as Check for Updates….
    private let priorityEntries: [Entry]
    private var updateVersion: String?
    private let appEntries: [Entry]
    private let openSettings: () -> Void
    /// Opens Settings › Shortcuts on a shortcut's row, or on the pane for none.
    private let editShortcut: (CaptureShortcut?) -> Void
    private let quit: () -> Void
    private let debugEntries: [Entry]

    /// Which items the menu bar shows, and in what order: Settings › General › Menu bar › Customize…, read each time
    /// it opens.
    public var tileLayout: () -> LauncherTileLayout = { LauncherTileLayout() }
    /// Which sections the menu bar shows, and in what order.
    public var sectionLayout: () -> ItemLayout = { ItemLayout() }
    /// Visual presentation of the menu bar icon on left click (Cards, Compact List, or Native Menu).
    public var menuBarStyle: () -> MenuBarStyle = { .cards }
    /// Toggles between Cards and Compact List directly from the launcher header.
    public var onToggleStyle: (() -> Void)?
    /// Opens Settings › General › Customize Menu Bar….
    public var onCustomizeMenuBar: (() -> Void)?
    /// Hides a single customizable item directly from the launcher's context menu.
    public var onHideItem: ((String) -> Void)?
    /// Supplies user-defined custom shortcuts so inline shortcut recording clears conflicts across them too.
    public var customShortcuts: () -> [CustomCaptureShortcut] = { [] }

    /// Every customizable item in the menu bar in its default order, grouped by category, for Customize Menu Bar….
    public func launcherTileChoices() -> LauncherTileChoices {
        let model = makeLauncherModel()
        func choices(_ entries: [Entry]) -> [LauncherTileChoice] {
            entries.map { entry in
                LauncherTileChoice(id: entry.customizationID, title: entry.title, systemImage: entry.systemImage)
            }
        }
        return LauncherTileChoices(
            capture: choices(model.allCaptureTiles),
            tools: choices(model.allToolTiles),
            more: choices(model.allMoreRows),
            images: choices(model.allImageRows),
            app: choices(model.allCustomizableAppRows)
        )
    }

    /// The window ID is useful only while the popover is open; callers may use this exact ID for a scoped capture.
    public var launcherWindowID: CGWindowID? {
        guard launcher.isShown, let number = launcher.contentViewController?.view.window?.windowNumber, number > 0 else { return nil }
        return CGWindowID(number)
    }

    /// Whether a shortcut starts an area capture that can preserve an already-open launcher.
    public static func shouldKeepLauncherOpen(for shortcut: CaptureShortcut) -> Bool {
        switch shortcut {
        case .captureArea, .captureAreaAndCopy, .captureAreaAndSave, .captureAreaAndAnnotate, .captureAreaAndUpload, .pinArea:
            true
        default:
            false
        }
    }

    public init(
        captureEntries: [Entry],
        toolEntries: [Entry] = [],
        imageEntries: [Entry] = [],
        pinEntries: [Entry] = [],
        historyEntries: [Entry] = [],
        priorityEntries: [Entry] = [],
        appEntries: [Entry] = [],
        openSettings: @escaping () -> Void,
        editShortcut: @escaping (CaptureShortcut?) -> Void,
        quit: @escaping () -> Void,
        debugEntries: [Entry] = []
    ) {
        self.captureEntries = captureEntries
        self.toolEntries = toolEntries
        self.imageEntries = imageEntries
        self.pinEntries = pinEntries
        self.historyEntries = historyEntries
        self.priorityEntries = priorityEntries
        self.appEntries = appEntries
        self.openSettings = openSettings
        self.editShortcut = editShortcut
        self.quit = quit
        self.debugEntries = debugEntries
    }

    public func setVisible(_ visible: Bool) {
        wantsVisible = visible
        // While recording the item stays: it is how the recording is stopped. Settings applies afterwards.
        guard !showsActivity else { return }
        if visible, statusItem == nil {
            statusItem = makeItem()
        } else if !visible, let item = statusItem {
            dismissLauncher()
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    #if DEBUG
    public func showMenuForDebugging(capture: ((NSWindow) async -> Void)? = nil) {
        if statusItem == nil { statusItem = makeItem() }
        showLauncher()
        if let capture, let window = launcher.contentViewController?.view.window {
            Task { await capture(window) }
        }
    }

    private var debugLauncherWindow: NSWindow?

    /// For scripted captures: the launcher's own view in a plain window behind the desktop picture, never in front of
    /// anyone. The popover's material is the system's and is not drawn here; its layout and states are. `keys` are
    /// key codes pressed first, as the open launcher takes them (125 is Down, 124 Right), to show where they lead.
    public func launcherWindowForDebugging(dark: Bool, keys: [UInt16] = []) -> NSWindow {
        debugLauncherWindow?.close()
        let model = makeLauncherModel()
        launcherHighlight.cell = nil
        launcherHighlight.fromKeys = false
        launcherModel = model
        for key in keys { _ = handleLauncherKey(code: key, modifiers: []) }
        launcherModel = nil
        let view = CaptureLauncherView(model: model, highlight: launcherHighlight, perform: { _ in }, showMenu: { _, _ in })
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.center()
        window.orderFront(nil)
        debugLauncherWindow = window
        return window
    }

    public func closeLauncherWindowForDebugging() {
        debugLauncherWindow?.close()
        debugLauncherWindow = nil
    }
    #endif

    public func setUpdateVersion(_ version: String?) {
        updateVersion = version
        if let item = statusItem, !showsActivity { applyIdleAppearance(to: item) }
    }

    /// Shows or clears a subtle dot indicator on the menu bar icon while Instant Replay is buffering,
    /// without interfering with active recording or export status.
    public func setReplayActive(_ active: Bool, durationLabel: String? = nil) {
        guard replayActive != active || replayDurationLabel != durationLabel else { return }
        replayActive = active
        replayDurationLabel = active ? durationLabel : nil
        if let item = statusItem, !showsActivity { applyIdleAppearance(to: item) }
    }

    private func applyIdleAppearance(to item: NSStatusItem) {
        let description: String = if replayActive {
            if let durationLabel = replayDurationLabel {
                String(localized: "\(appName), Instant Replay on (\(durationLabel))", bundle: .module)
            } else {
                String(localized: "\(appName), keeping last 15 seconds", bundle: .module)
            }
        } else {
            appName
        }
        item.length = updateVersion == nil ? NSStatusItem.squareLength : NSStatusItem.variableLength
        guard let button = item.button else { return }
        button.image = Self.statusIcon(replayActive: replayActive, accessibilityDescription: description)
        button.title = updateVersion == nil ? "" : " ↑"
        button.imagePosition = updateVersion == nil ? .imageOnly : .imageLeading
        // Never set `toolTip` on the menu bar button: OhMyShot is an accessory app that is usually inactive,
        // so AppKit's NSToolTipManager frequently misses mouseExited on NSStatusBarWindow when the pointer
        // leaves quickly or opens the launcher/menu, leaving a native tooltip stuck on screen.
        button.toolTip = nil
        button.setAccessibilityLabel(description)
        button.setAccessibilityHelp(updateVersion.map {
            String(localized: "Update to Version \($0)…", bundle: .module)
        })
    }

    private static func statusIcon(replayActive: Bool, accessibilityDescription: String) -> NSImage? {
        guard let base = NSImage.statusItemIcon(accessibilityDescription: accessibilityDescription) else { return nil }
        guard replayActive else { return base }
        let size = base.size.width > 0 && base.size.height > 0 ? base.size : NSSize(width: 18, height: 18)
        let badged = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect)
            let dotDiameter: CGFloat = 5
            let dotRect = CGRect(x: rect.maxX - dotDiameter, y: rect.minY, width: dotDiameter, height: dotDiameter)
            if let context = NSGraphicsContext.current?.cgContext {
                context.saveGState()
                context.setBlendMode(.clear)
                NSBezierPath(ovalIn: dotRect.insetBy(dx: -1.25, dy: -1.25)).fill()
                context.restoreGState()
            }
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        badged.isTemplate = true
        badged.accessibilityDescription = accessibilityDescription
        return badged
    }

    private func makeItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "OhMyShotStatusItem"
        if let button = item.button {
            button.image = NSImage.statusItemIcon(accessibilityDescription: appName)
            if let onDrop {
                let dropView = StatusItemDropView(frame: button.bounds, button: button, onDrop: onDrop)
                dropView.autoresizingMask = [.width, .height]
                button.addSubview(dropView)
            }
        }
        configureLauncherButton(item)
        applyIdleAppearance(to: item)
        return item
    }

    /// While recording: the icon gives way to a stop (or pause) symbol and the time. Left-click stops while
    /// recording; right-click (or any click while paused) opens a compact recording control menu.
    /// Shown even when Settings hides the icon, since it is one of the ways to stop. Call again each second.
    public func showRecording(elapsed: String, paused: Bool, stop: @escaping () -> Void) {
        showRecording(elapsed: elapsed, paused: paused, actions: RecordingActions(stop: stop))
    }

    /// While recording: shows elapsed time and paused state, with a compact control menu on right-click or
    /// when clicked while paused.
    public func showRecording(elapsed: String, paused: Bool, actions: RecordingActions) {
        dismissLauncher()
        recordingActions = actions
        recordingPaused = paused
        showsActivity = true
        let item = statusItem ?? makeItem()
        statusItem = item
        item.menu = nil
        item.length = NSStatusItem.variableLength
        guard let button = item.button else { return }
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        let symbol = paused ? "pause.circle" : "stop.circle"
        if button.action != #selector(StatusItemMenuTarget.stopClicked(_:)) || shownSymbol != symbol {
            shownSymbol = symbol
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.image?.isTemplate = true
            button.imagePosition = .imageLeading
            button.target = menuTarget
            button.action = #selector(StatusItemMenuTarget.stopClicked(_:))
            menuTarget.stop = { [weak self] in self?.handleRecordingClick() }
        }
        let title = paused ? String(localized: "Paused \(elapsed)", bundle: .module) : elapsed
        if button.title != title {
            button.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
            ])
        }
        if button.toolTip != nil { button.toolTip = nil }
        button.setAccessibilityHelp(paused
            ? String(localized: "Recording paused — click for options", bundle: .module)
            : String(localized: "Click to stop recording, or right-click for options", bundle: .module))
        button.setAccessibilityLabel(paused
            ? String(localized: "Recording controls, paused at \(elapsed)", bundle: .module)
            : String(localized: "Stop Recording, \(elapsed)", bundle: .module))
    }

    private func handleRecordingClick() {
        guard let actions = recordingActions else { return }
        let isRightClick = NSApp.currentEvent?.type == .rightMouseUp
        if (isRightClick || recordingPaused), let button = statusItem?.button {
            let menu = makeRecordingMenu(actions: actions, paused: recordingPaused)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
        } else {
            actions.stop()
        }
    }

    func makeRecordingMenu(actions: RecordingActions, paused: Bool) -> NSMenu {
        let menu = NSMenu()
        var hasTopItems = false
        if let togglePause = actions.togglePause {
            let item = menuTarget.item(for: Entry(
                title: paused ? String(localized: "Resume", bundle: .module) : String(localized: "Pause", bundle: .module),
                perform: togglePause
            ))
            item.image = NSImage(systemSymbolName: paused ? "play.fill" : "pause.fill", accessibilityDescription: nil)
            menu.addItem(item)
            hasTopItems = true
        }
        if let toggleMicrophone = actions.toggleMicrophone {
            let item = menuTarget.item(for: Entry(
                title: actions.microphoneMuted
                    ? String(localized: "Unmute Microphone", bundle: .module)
                    : String(localized: "Mute Microphone", bundle: .module),
                perform: toggleMicrophone
            ))
            item.image = NSImage(
                systemSymbolName: actions.microphoneMuted ? "mic.fill" : "mic.slash.fill",
                accessibilityDescription: nil
            )
            menu.addItem(item)
            hasTopItems = true
        }
        if let drawOnScreen = actions.drawOnScreen {
            let item = menuTarget.item(for: Entry(
                title: actions.isDrawing
                    ? String(localized: "Stop Drawing on Screen", bundle: .module)
                    : String(localized: "Draw on Screen", bundle: .module),
                perform: drawOnScreen
            ))
            item.image = NSImage(systemSymbolName: "hand.draw", accessibilityDescription: nil)
            menu.addItem(item)
            hasTopItems = true
        }
        // The camera filling what is recorded covers the apps under it: its way back is here as well as a double-click.
        if let toggleCameraFill = actions.toggleCameraFill {
            let item = menuTarget.item(for: Entry(
                title: actions.cameraFills
                    ? String(localized: "Show Camera in a Bubble", bundle: .module)
                    : String(localized: "Fill the Recording with the Camera", bundle: .module),
                perform: toggleCameraFill
            ))
            item.image = NSImage(systemSymbolName: "web.camera", accessibilityDescription: nil)
            menu.addItem(item)
            hasTopItems = true
        }
        if hasTopItems { menu.addItem(.separator()) }
        let stopItem = menuTarget.item(for: Entry(
            title: String(localized: "Stop Recording", bundle: .module),
            perform: actions.stop
        ))
        stopItem.image = NSImage(systemSymbolName: "stop.circle", accessibilityDescription: nil)
        menu.addItem(stopItem)
        if let delete = actions.delete {
            menu.addItem(.separator())
            let deleteItem = menuTarget.item(for: Entry(
                title: String(localized: "Delete Recording", bundle: .module),
                perform: delete
            ))
            deleteItem.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
            menu.addItem(deleteItem)
        }
        return menu
    }

    /// What the menu bar shows the progress of after a recording, each with how far along it is, from 0 to 1.
    public enum Progress: Equatable, Sendable {
        /// The recording is being made into a GIF.
        case makingGIF(Double)
        /// A Studio movie is being exported after its window closed.
        case exportingStudio(Double)

        var fraction: Double {
            switch self {
            case .makingGIF(let fraction), .exportingStudio(let fraction): fraction
            }
        }

        /// Its mark beside the percentage, the one the recording bar's chip for it has.
        var symbolName: String {
            switch self {
            case .makingGIF: "photo.stack"
            case .exportingStudio: "wand.and.sparkles"
            }
        }

        func accessibilityLabel(percent: Int) -> String {
            switch self {
            case .makingGIF: String(localized: "Making the GIF, \(percent) percent", bundle: .module)
            case .exportingStudio: String(localized: "Exporting the Studio movie, \(percent) percent", bundle: .module)
            }
        }
    }

    /// While a recording is made into a GIF, or a Studio movie exported: its mark and how far along it is, with
    /// the menu still there; the card comes when it is done. Shown even when Settings hides the icon, as while
    /// recording, since it says the recording isn't kept yet.
    public func showProgress(_ progress: Progress) {
        recordingActions = nil
        recordingPaused = false
        menuTarget.stop = nil
        showsActivity = true
        let item = statusItem ?? makeItem()
        statusItem = item
        configureLauncherButton(item)
        item.length = NSStatusItem.variableLength
        guard let button = item.button else { return }
        if button.title.isEmpty || shownSymbol != progress.symbolName {
            shownSymbol = progress.symbolName
            button.image = NSImage(systemSymbolName: progress.symbolName, accessibilityDescription: nil)
            button.image?.isTemplate = true
            button.imagePosition = .imageLeading
        }
        let percent = Int((min(max(progress.fraction, 0), 1) * 100).rounded(.down))
        let title = "\(percent)%"
        if button.title != title {
            button.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
            ])
        }
        let label = progress.accessibilityLabel(percent: percent)
        if button.toolTip != nil { button.toolTip = nil }
        button.setAccessibilityHelp(nil)
        button.setAccessibilityLabel(label)
    }

    /// The recording ended, or its GIF is made: the icon and its menu come back, or the item goes if
    /// Settings hides it.
    public func endRecording() {
        guard showsActivity else { return }
        showsActivity = false
        shownSymbol = nil
        recordingActions = nil
        recordingPaused = false
        menuTarget.stop = nil
        guard let item = statusItem else { return }
        guard wantsVisible else {
            dismissLauncher()
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            return
        }
        item.length = NSStatusItem.squareLength
        if let button = item.button {
            button.target = nil
            button.action = nil
            button.title = ""
            button.toolTip = nil
            button.setAccessibilityLabel(nil)
            button.setAccessibilityHelp(nil)
            button.image = NSImage.statusItemIcon(accessibilityDescription: appName)
            button.imagePosition = .imageOnly
        }
        configureLauncherButton(item)
        applyIdleAppearance(to: item)
    }

    /// Close synchronously before a capture freezes the screen, including captures started by a hotkey.
    public func dismissLauncher() {
        launcher.close()
        launcherClicks.stop()
    }

    private func configureLauncherButton(_ item: NSStatusItem) {
        item.menu = nil
        item.button?.target = menuTarget
        item.button?.action = #selector(StatusItemMenuTarget.launcherClicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        menuTarget.launcher = { [weak self] in
            guard let self else { return }
            let isRightClick = NSApp.currentEvent?.type == .rightMouseUp
            if (isRightClick || menuBarStyle() == .nativeMenu), let button = statusItem?.button {
                dismissLauncher()
                let menu = makeMenu()
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
            } else if launcher.isShown {
                dismissLauncher()
            } else {
                showLauncher()
            }
        }
    }

    private func makeLauncherModel() -> CaptureLauncherModel {
        CaptureLauncherModel(
            captureEntries: captureEntries,
            toolEntries: toolEntries,
            imageEntries: imageEntries,
            historyEntries: historyEntries,
            pinEntries: pinEntries,
            priorityEntries: priorityEntries,
            appEntries: appEntries,
            debugEntries: debugEntries,
            openSettings: openSettings,
            editShortcut: editShortcut,
            quit: quit,
            tileLayout: tileLayout(),
            sectionLayout: sectionLayout(),
            style: menuBarStyle(),
            toggleStyle: onToggleStyle.map { toggle in
                { [weak self] in
                    toggle()
                    self?.refreshOpenLauncher()
                }
            },
            openCustomize: onCustomizeMenuBar,
            hideItem: onHideItem.map { hide in
                { [weak self] id in
                    hide(id)
                    self?.refreshOpenLauncher()
                }
            }
        )
    }

    /// Rebuilds the visible launcher popover in place when the user switches style or hides an item.
    public func refreshOpenLauncher() {
        guard launcher.isShown else { return }
        if menuBarStyle() == .nativeMenu {
            dismissLauncher()
            return
        }
        let model = makeLauncherModel()
        launcherModel = model
        launcherHighlight.cell = nil
        launcherHighlight.fromKeys = false
        guard let host = launcher.contentViewController as? NSHostingController<CaptureLauncherView> else { return }
        let maxHeight = host.rootView.maxHeight
        host.rootView = makeLauncherView(for: model, maxHeight: maxHeight)
    }

    private func makeLauncherView(for model: CaptureLauncherModel, maxHeight: CGFloat) -> CaptureLauncherView {
        CaptureLauncherView(
            model: model,
            highlight: launcherHighlight,
            shortcutSession: launcherShortcutSession,
            perform: { [weak self] entry in
                self?.dismissLauncher()
                Task { @MainActor in entry.perform() }
            },
            showMenu: { [weak self] entry, anchor in
                self?.showLauncherMenu(entry, below: anchor)
            },
            maxHeight: maxHeight
        )
    }

    private func showLauncher() {
        guard let button = statusItem?.button else { return }
        launcherShortcutSession.customShortcuts = customShortcuts
        let model = makeLauncherModel()
        launcher.behavior = .transient
        // No closing animation: the next frame may already be the screenshot being captured.
        launcher.animates = false
        launcher.delegate = launcherDelegate
        launcherDelegate.didClose = { [weak self, weak button] in
            button?.highlight(false)
            self?.launcherClosed()
        }
        launcherHighlight.cell = nil
        launcherHighlight.fromKeys = false
        var maxHeight: CGFloat = .infinity
        if let window = button.window, let screen = window.screen {
            maxHeight = window.frame.minY - screen.visibleFrame.minY - 24
        }
        let host = NSHostingController(rootView: makeLauncherView(for: model, maxHeight: maxHeight))
        // The popover takes the launcher's own height, so nothing in it scrolls, unless the display is too short to hold
        // it under the menu bar and above the Dock, with room for the popover's arrow: then it stops there and scrolls.
        host.sizingOptions = [.preferredContentSize]
        launcher.contentViewController = host
        launcher.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        button.highlight(true)
        launcher.contentViewController?.view.window?.makeKey()
        startLauncherKeys(for: model)
        launcherOpened()
    }

    /// The launcher is open: a click in another app closes it, as one in this app does. A row's menu leaves it open,
    /// and the click that closes the menu closes only the menu, as anywhere in macOS.
    func launcherOpened() {
        launcherClicks.start { [weak self] in self?.dismissLauncher() }
    }

    /// The launcher closed, however it was closed.
    func launcherClosed() {
        launcherShortcutSession.stop()
        launcher.contentViewController = nil
        stopLauncherKeys()
        launcherClicks.stop()
    }

    /// While the launcher is open its window's keys pass here first: the arrow keys move the highlight as they move
    /// a menu's, whatever in the launcher has the keyboard focus.
    private func startLauncherKeys(for model: CaptureLauncherModel) {
        stopLauncherKeys()
        launcherModel = model
        launcherKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = launcher.contentViewController?.view.window, event.window === window else { return event }
            return handleLauncherKey(code: event.keyCode, modifiers: event.modifierFlags) ? nil : event
        }
    }

    private func stopLauncherKeys() {
        if let launcherKeyMonitor { NSEvent.removeMonitor(launcherKeyMonitor) }
        launcherKeyMonitor = nil
        launcherModel = nil
    }

    /// An arrow key moves the launcher's highlight, passing over dimmed commands; Return or Space presses the
    /// command the arrow keys reached, which opens its menu when it has one. Tab / Shift-Tab hands focus back
    /// to AppKit's key-view loop and clears the arrow-key highlight so two items are never highlighted at once.
    /// Returns whether the key was taken: with a modifier, or Return and Space before any arrow key, it is the
    /// focused control's as before.
    func handleLauncherKey(code: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard !launcherShortcutSession.isRecording else { return false }
        guard let model = launcherModel else { return false }
        if code == 48, modifiers.intersection([.command, .control, .option]).isEmpty {
            launcherHighlight.cell = nil
            launcherHighlight.fromKeys = false
            return false
        }
        guard modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        let direction: CaptureLauncherModel.Direction
        switch code {
        case 126: direction = .up
        case 125: direction = .down
        case 123: direction = .left
        case 124: direction = .right
        case 36, 76, 49:
            guard launcherHighlight.fromKeys, launcherHighlight.cell != nil else { return false }
            launcherHighlight.presses += 1
            return true
        default:
            return false
        }
        let rows = model.rows
        launcherHighlight.cell = CaptureLauncherModel.move(from: launcherHighlight.cell, direction,
                                                           rows: rows.map { ($0.entries.count, $0.columns) }) { cell in
            rows[cell.row].entries[cell.column].isEnabled?() != false
        }
        launcherHighlight.fromKeys = launcherHighlight.cell != nil
        launcherHighlight.keysPointer = NSEvent.mouseLocation
        return true
    }

    /// A row's commands in a native menu under it: nested menus, checkmarks, and validation as in the status menu.
    /// `anchor` is the row's frame in the launcher's coordinate space, origin at the top left.
    private func showLauncherMenu(_ entry: Entry, below anchor: CGRect) {
        guard let view = launcher.contentViewController?.view, let menu = launcherMenu(for: entry) else { return }
        let y = view.isFlipped ? anchor.maxY + 2 : view.bounds.height - anchor.maxY - 2
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.minX, y: y), in: view)
    }

    func launcherMenu(for entry: Entry) -> NSMenu? {
        guard let children = entry.children else { return nil }
        launcherMenuTarget.willPerform = { [weak self] in self?.dismissLauncher() }
        let menu = NSMenu()
        for child in children() {
            menu.addItem(launcherMenuTarget.item(for: child))
        }
        return menu
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let model = makeLauncherModel()
        addActiveEntries(model.activeEntries, to: menu)
        addCustomizedSections(from: model, to: menu)
        if let onCustomizeMenuBar {
            menu.addItem(menuTarget.item(for: Entry(
                title: String(localized: "Customize Menu Bar…", bundle: .module),
                perform: onCustomizeMenuBar
            )))
        }
        menu.addItem(menuTarget.item(for: Entry(
            title: String(localized: "Settings…", bundle: .module),
            keyEquivalent: ",",
            perform: openSettings
        )))
        addDebugEntries(to: menu)
        menu.addItem(.separator())
        menu.addItem(menuTarget.item(for: Entry(
            title: String(localized: "Quit \(appName)", bundle: .module),
            keyEquivalent: "q",
            perform: quit
        )))
        return menu
    }

    private func addActiveEntries(_ entries: [Entry], to menu: NSMenu) {
        guard !entries.isEmpty else { return }
        for entry in entries {
            let item = menuTarget.item(for: entry)
            if let symbol = entry.currentSystemImage?() ?? entry.systemImage {
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            }
            menu.addItem(item)
        }
        menu.addItem(.separator())
    }

    private func addCustomizedSections(from model: CaptureLauncherModel, to menu: NSMenu) {
        for section in model.orderedSections {
            let items: [Entry] = switch section {
            case .capture: model.captureTiles
            case .tools: model.toolTiles
            case .more: model.moreRows
            case .imagesAndPins: model.imageRows
            case .app: model.customizableAppRows
            }
            guard !items.isEmpty else { continue }
            for entry in items {
                menu.addItem(menuTarget.item(for: entry))
            }
            menu.addItem(.separator())
        }
    }

    private func addDebugEntries(to menu: NSMenu) {
        guard !debugEntries.isEmpty else { return }
        let submenu = NSMenu()
        debugEntries.forEach { submenu.addItem(menuTarget.item(for: $0)) }
        let debugItem = NSMenuItem(title: String(localized: "Debug", bundle: .module), action: nil, keyEquivalent: "")
        debugItem.submenu = submenu
        menu.addItem(.separator())
        menu.addItem(debugItem)
    }

    private var appName: String {
        AppIdentity.displayName
    }
}

/// Takes images dropped on the menu bar icon. Invisible to clicks and to VoiceOver: the hit test skips it,
/// so the icon's button gets every click as before; dragging finds views by their registered types.
private final class StatusItemDropView: NSView {
    private weak var button: NSStatusBarButton?
    private let onDrop: (NSPasteboard) -> Bool

    init(frame: CGRect, button: NSStatusBarButton, onDrop: @escaping (NSPasteboard) -> Bool) {
        self.button = button
        self.onDrop = onDrop
        super.init(frame: frame)
        registerForDraggedTypes(PasteboardImage.draggedTypes)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard PasteboardImage.holdsImage(sender.draggingPasteboard) else { return [] }
        button?.highlight(true)
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        button?.highlight(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        button?.highlight(false)
        return onDrop(sender.draggingPasteboard)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        button?.highlight(false)
    }
}

/// Releases the hosting tree on dismissal, so the closed launcher has no timer or retained UI work.
private final class LauncherDelegate: NSObject, NSPopoverDelegate {
    var didClose: (() -> Void)?
    func popoverDidClose(_ notification: Notification) { didClose?() }
}
