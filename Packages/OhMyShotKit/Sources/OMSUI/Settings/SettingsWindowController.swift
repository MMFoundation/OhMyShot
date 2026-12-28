import AppKit
import Foundation
import KeyboardShortcuts
import OMSCore
import SwiftUI

/// Organize by task without changing the identifiers used in preferences URLs.
enum SettingsCategory: CaseIterable {
    case app, capture, tools, system

    var title: String {
        switch self {
        case .app: String(localized: "Application", bundle: .module)
        case .capture: String(localized: "Capture & Recording", bundle: .module)
        case .tools: String(localized: "Tools & Sharing", bundle: .module)
        case .system: String(localized: "System", bundle: .module)
        }
    }

    var tabs: [SettingsTab] {
        switch self {
        case .app: [.general, .shortcuts]
        case .capture: [.capture, .screenshots, .recording, .quickAccess]
        case .tools: [.text, .tools, .sharing]
        case .system: [.automation, .permissions, .about]
        }
    }
}

extension SettingsTab {
    /// Keep the short names as search aliases for existing guides and older versions.
    var paneTitle: String {
        switch self {
        case .capture: String(localized: "Capture Setup", bundle: .module)
        case .screenshots: String(localized: "Screenshot Output", bundle: .module)
        case .recording: String(localized: "Recording & Replay", bundle: .module)
        case .text: String(localized: "Text & Translation", bundle: .module)
        case .tools: String(localized: "Color, Measure & Pins", bundle: .module)
        case .sharing: String(localized: "Uploads & Sharing", bundle: .module)
        default: title
        }
    }

    var title: String {
        switch self {
        case .general: String(localized: "General", bundle: .module)
        case .capture: String(localized: "Capture", bundle: .module)
        case .screenshots: String(localized: "Screenshots", bundle: .module)
        case .quickAccess: String(localized: "Quick Access", bundle: .module)
        case .recording: String(localized: "Recording", bundle: .module)
        case .text: String(localized: "Text", bundle: .module)
        case .tools: String(localized: "Tools", bundle: .module)
        case .sharing: String(localized: "Sharing", bundle: .module)
        case .shortcuts: String(localized: "Shortcuts", bundle: .module)
        case .permissions: String(localized: "Permissions", bundle: .module)
        case .automation: String(localized: "Automation", bundle: .module)
        case .about: String(localized: "About", bundle: .module)
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape.fill"
        case .capture: "viewfinder"
        case .screenshots: "photo.fill.on.rectangle.fill"
        case .quickAccess: "rectangle.stack.fill"
        case .recording: "record.circle.fill"
        case .text: "text.viewfinder"
        case .tools: "wrench.and.screwdriver.fill"
        case .sharing: "icloud.and.arrow.up.fill"
        case .shortcuts: "command"
        case .permissions: "hand.raised.fill"
        case .automation: "point.3.connected.trianglepath.dotted"
        case .about: "info"
        }
    }
}

/// What the settings screens read and change.
public struct SettingsDependencies {
    public let settings: SettingsStore
    public let customShortcuts: CustomCaptureShortcutStore
    public let permissions: PermissionCenter
    public let urlScheme: String
    public let relaunch: () -> Void
    public let openHistory: () -> Void
    public let showOnboarding: () -> Void
    /// How many captures a retention would delete now, including how many favorites.
    public let retentionPreview: RetentionPreview
    public let backgrounds: Backgrounds
    /// The places captures can be uploaded to, which only the Sharing tab shows.
    public let destinations: UploadDestinationStore
    /// The uploads that finished, which only the Sharing tab lists, and what it can do with each.
    public let uploadRecords: UploadRecordStore
    public let recordActions: UploadRecordActions
    /// The model packs, which only the Text tab shows, and only when the build offers one.
    public let modelPacks: ModelPackCenter?
    /// The cloud models the OCR panel reads with, which only the Text tab shows.
    public let cloudModels: CloudModelStore?
    /// The updater, which only the General tab shows, and only in builds that look for updates.
    public let updates: UpdateStatus?
    /// The notices of OhMyShot and of the software it is built with (App/Acknowledgments.md), which About shows.
    public let acknowledgments: URL?
    /// The menu bar launcher's tiles, for Settings › General › Menu bar › Customize Tiles…; nil leaves the button out.
    public let launcherTiles: (() -> LauncherTileChoices)?
    /// All-In-One's modes and the buttons under its area, each in their own order, for Settings › Capture › All-In-One ›
    /// Customize Toolbar…; nil leaves the row out.
    public let allInOneToolbar: (() -> AllInOneToolbarChoices)?
    /// A deferred confirmation returns false and applies the approved edit after revalidating its source.
    public let approveReplayChange: @MainActor (ReplaySettingsChange) -> Bool

    /// Read on demand so a pack installed or disabled while Settings stays open applies to both search and the pane.
    var hasFormulaPack: Bool {
        modelPacks?.installedFolder(of: ModelPackCatalog.ppFormulaNetPlusL) != nil
            && settings.isModelPackEnabled(ModelPackCatalog.ppFormulaNetPlusL.id)
    }

    /// What Settings › Sharing does with a finished upload.
    public struct UploadRecordActions {
        public var copyLink: (UploadRecord) -> Void
        public var open: (UploadRecord) -> Void
        public var forget: (UploadRecord) -> Void
        public var forgetAll: () -> Void
        /// Whether the file can be removed from its storage from here.
        public var canDelete: (UploadRecord) -> Bool
        /// Asks, then removes the file from its storage.
        public var delete: (UploadRecord) -> Void

        public init(
            copyLink: @escaping (UploadRecord) -> Void,
            open: @escaping (UploadRecord) -> Void,
            forget: @escaping (UploadRecord) -> Void,
            forgetAll: @escaping () -> Void,
            canDelete: @escaping (UploadRecord) -> Bool,
            delete: @escaping (UploadRecord) -> Void
        ) {
            self.copyLink = copyLink
            self.open = open
            self.forget = forget
            self.forgetAll = forgetAll
            self.canDelete = canDelete
            self.delete = delete
        }

        public static let none = UploadRecordActions(
            copyLink: { _ in }, open: { _ in }, forget: { _ in }, forgetAll: {}, canDelete: { _ in false }, delete: { _ in }
        )
    }

    /// The backgrounds saved in the editor, and the one set on every new screenshot.
    public struct Backgrounds {
        public struct Choice: Identifiable, Hashable {
            public let id: UUID
            public let name: String

            public init(id: UUID, name: String) {
                self.id = id
                self.name = name
            }
        }

        public let presets: () -> [Choice]
        public let automatic: () -> UUID?
        public let setAutomatic: (UUID?) -> Void

        public init(presets: @escaping () -> [Choice], automatic: @escaping () -> UUID?, setAutomatic: @escaping (UUID?) -> Void) {
            self.presets = presets
            self.automatic = automatic
            self.setAutomatic = { id in
                // An open picker can still send an item the editor has just removed.
                if let id, !presets().contains(where: { $0.id == id }) { return }
                setAutomatic(id)
            }
        }

        /// Read during rendering so changes to the editor's observable presets update every open pane and sheet.
        var snapshot: Snapshot {
            let choices = presets()
            let names = Dictionary(choices.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let selected = automatic().flatMap { names[$0] == nil ? nil : $0 }
            return Snapshot(choices: choices, names: names, automatic: selected)
        }

        struct Snapshot {
            let choices: [Choice]
            let names: [UUID: String]
            let automatic: UUID?

            /// A deleted override renders with no backdrop. Inheriting the automatic preset would change the capture.
            func resolved(_ override: CustomCaptureShortcut.BackgroundOverride?) -> CustomCaptureShortcut.BackgroundOverride? {
                if case .preset(let id) = override, names[id] == nil { return .some(.none) }
                return override
            }

            func summary(for shortcut: CustomCaptureShortcut) -> String {
                var shown = shortcut
                shown.output.background = resolved(shortcut.output.background)
                return shown.summaryItems(backgroundName: { names[$0] }).joined(separator: " · ")
            }
        }

        public static let none = Backgrounds(presets: { [] }, automatic: { nil }, setAutomatic: { _ in })
    }

    public init(
        settings: SettingsStore,
        customShortcuts: CustomCaptureShortcutStore? = nil,
        permissions: PermissionCenter,
        urlScheme: String,
        relaunch: @escaping () -> Void,
        openHistory: @escaping () -> Void,
        showOnboarding: @escaping () -> Void = {},
        retentionPreview: @escaping RetentionPreview,
        destinations: UploadDestinationStore,
        uploadRecords: UploadRecordStore,
        recordActions: UploadRecordActions = .none,
        backgrounds: Backgrounds = .none,
        modelPacks: ModelPackCenter? = nil,
        cloudModels: CloudModelStore? = nil,
        updates: UpdateStatus? = nil,
        acknowledgments: URL? = nil,
        launcherTiles: (() -> LauncherTileChoices)? = nil,
        allInOneToolbar: (() -> AllInOneToolbarChoices)? = nil,
        approveReplayChange: @escaping @MainActor (ReplaySettingsChange) -> Bool = { _ in true }
    ) {
        self.settings = settings
        self.customShortcuts = customShortcuts ?? CustomCaptureShortcutStore()
        self.permissions = permissions
        self.urlScheme = urlScheme
        self.relaunch = relaunch
        self.openHistory = openHistory
        self.showOnboarding = showOnboarding
        self.retentionPreview = retentionPreview
        self.backgrounds = backgrounds
        self.destinations = destinations
        self.uploadRecords = uploadRecords
        self.recordActions = recordActions
        self.modelPacks = modelPacks
        self.cloudModels = cloudModels
        self.updates = updates
        self.acknowledgments = acknowledgments
        self.launcherTiles = launcherTiles
        self.allInOneToolbar = allInOneToolbar
        self.approveReplayChange = approveReplayChange
    }
}

/// The settings window: a sidebar of the panes, with a search field, beside the chosen one, each a SwiftUI pane, and
/// Back and Forward in the toolbar, as in System Settings. A pane is made the first time it is chosen; the window is
/// created when opened and released when closed, so it costs no memory while hidden.
public final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    public var onClose: (() -> Void)?

    private let navigator: SettingsNavigator
    private let retention: RetentionSelection
    private let panes: SettingsPanes
    private var windowLease: ActiveResources.Lease?

    public init(dependencies: SettingsDependencies) {
        let navigator = SettingsNavigator()
        let retention = RetentionSelection(settings: dependencies.settings, preview: dependencies.retentionPreview)
        self.retention = retention
        // Omit conditional rows that the current build or state does not render.
        navigator.hiddenRows = {
            Self.hiddenRowTitles(for: dependencies)
        }
        let panes = SettingsPanes { tab in
            Self.makeContent(for: tab, dependencies: dependencies, retention: retention, target: navigator.target)
        }
        self.panes = panes
        let root = SettingsRootView(navigator: navigator, settings: dependencies.settings) { [weak panes] tab in
            panes?.pane(for: tab) ?? NSHostingController(rootView: EmptyView())
        }
        let content = NSHostingController(rootView: root)
        // The window keeps its size whichever pane is chosen; a pane taller than it scrolls. Its smallest and largest
        // sizes come from the root view's frame: without these options the hosting controller clears any the window
        // is given.
        content.sizingOptions = [.minSize, .maxSize]
        // The toolbar's Back and Forward and the pane's title come from SwiftUI.
        content.sceneBridgingOptions = [.toolbars, .title]

        let window = SettingsWindow(contentViewController: content)
        // SwiftUI hands the window a title only when it changes, so the pane the window opens on would leave it
        // "Untitled".
        window.title = navigator.tab.paneTitle
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        let minimum = settingsMinSize
        let maximum = settingsMaxSize
        window.setContentSize(NSSize(width: minimum.width, height: 640))
        self.navigator = navigator
        super.init(window: window)
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("Settings")
        // A size saved before the sidebar was as wide as it is now would cut its edge off: the content keeps its
        // width and hangs out of the window on both sides. One saved before the maximum would stay larger than it.
        let restored = window.contentRect(forFrameRect: window.frame).size
        let clamped = NSSize(
            width: min(max(restored.width, minimum.width), maximum.width),
            height: min(max(restored.height, minimum.height), maximum.height)
        )
        if clamped != restored {
            window.setContentSize(clamped)
        }

        navigator.onChange = { [weak window] tab in
            if tab != .general { retention.cancel() }
            Self.leaveNothingFocused(in: window)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The title of Settings › Text's Model packs row, to land on.
    public static var modelPacksRow: String { String(localized: "Model packs", bundle: .module) }

    /// The title of Settings › Recording's Instant Replay row, to land on.
    public static var instantReplayRow: String { String(localized: "Instant Replay", bundle: .module) }

    /// Shows `tab`, scrolled to the row titled `row` and lighting it up for a moment, as a search does.
    public func show(_ tab: SettingsTab, landingOn row: String? = nil) {
        // Opened afresh, the window starts at the pane asked for with nothing to go back to.
        navigator.query = ""
        if window?.isVisible == true { navigator.go(to: tab) } else { navigator.start(at: tab) }
        navigator.target.land(on: row, in: tab)
        if windowLease == nil {
            windowLease = ActiveResources.shared.acquire(.window)
        }
        window?.layoutIfNeeded()
        showWindow(nil)
        AppActivation.bringForward(window)
        Self.leaveNothingFocused(in: window)
    }

    /// Opens Settings › General and immediately presents the Customize Menu Bar sheet.
    public func showMenuBarCustomization() {
        show(.general, landingOn: String(localized: "Menu bar", bundle: .module))
        navigator.target.menuBarCustomizeRequest += 1
    }

    /// Searches the panes, as typing into the sidebar's search field does.
    public func search(_ query: String) {
        navigator.query = query
    }

    #if DEBUG
    /// Every pane is given this window's navigation target, even when two windows share their stores.
    public func debugOpenSheet(_ name: Notification.Name, id: String? = nil) {
        NotificationCenter.default.post(name: name, object: navigator.target, userInfo: id.map { ["id": $0] })
    }

    /// Opens the first pane the search found, as Return in the search field does, for scripted checks.
    public func debugOpenFirstResult() {
        navigator.openFirstResult()
    }

    /// For scripted screenshots that show nothing: the window behind the wallpaper in the middle of the main
    /// display, on `tab`, ordered in without making the app active.
    public func showBehindWallpaper(_ tab: SettingsTab) {
        guard let window else { return }
        navigator.start(at: tab)
        if windowLease == nil {
            windowLease = ActiveResources.shared.acquire(.window)
        }
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        if let screen = NSScreen.screens.first {
            window.setFrameOrigin(CGPoint(x: screen.frame.midX - window.frame.width / 2, y: screen.frame.midY - window.frame.height / 2))
        }
        window.orderFront(nil)
    }
    #endif

    public func windowWillClose(_ notification: Notification) {
        navigator.target.clear()
        retention.cancel()
        AppActivation.windowWillClose(window)
        windowLease?.end()
        windowLease = nil
        onClose?()
    }

    /// A pane leaves no control holding the keyboard when it is chosen: AppKit gives it to the first text field
    /// (the file name pattern in Screenshots), all of it selected, where a stray key would replace it. After AppKit
    /// has given the keyboard out, the window takes it back. The sidebar's search field keeps it.
    private static func leaveNothingFocused(in window: NSWindow?) {
        DispatchQueue.main.async { [weak window] in
            guard let window, let editor = window.firstResponder as? NSText,
                  !(editor.delegate is NSSearchField) else { return }
            window.makeFirstResponder(nil)
        }
    }

    /// The titles of rows and optional controls the panes don't draw now, which a search doesn't find.
    /// - Parameter glassIsAvailable: Whether this Mac draws Liquid Glass, without which General has no Appearance row.
    static func hiddenRowTitles(
        for dependencies: SettingsDependencies, glassIsAvailable: Bool = SettingsWindowGlass.isAvailable
    ) -> Set<String> {
        var hidden = Set<String>()
        if dependencies.updates == nil {
            hidden.insert(String(localized: "Updates", bundle: .module))
        }
        if dependencies.allInOneToolbar == nil {
            hidden.insert(String(localized: "Customize Toolbar…", bundle: .module))
        }
        if dependencies.launcherTiles == nil {
            hidden.insert(String(localized: "Customize Menu Bar", bundle: .module))
        }
        if !glassIsAvailable {
            hidden.insert(String(localized: "Appearance", bundle: .module))
        }
        if dependencies.uploadRecords.records.isEmpty {
            hidden.insert(String(localized: "Recent uploads", bundle: .module))
        }
        let hasModelPacks = dependencies.modelPacks.map { !$0.isEmpty } ?? false
        if !hasModelPacks {
            hidden.insert(String(localized: "Model packs", bundle: .module))
            hidden.insert(String(localized: "Download mirror", bundle: .module))
            hidden.insert(String(localized: "Formula format", bundle: .module))
        }
        if dependencies.cloudModels == nil {
            hidden.insert(String(localized: "Cloud reading", bundle: .module))
            hidden.insert(String(localized: "Cloud translation", bundle: .module))
        }
        if dependencies.acknowledgments == nil {
            hidden.insert(String(localized: "Acknowledgments", bundle: .module))
        }
        let hasDestination = dependencies.destinations.defaultDestination != nil
        if !hasDestination { hidden.insert(String(localized: "Upload", bundle: .module)) }
        hidden.formUnion(hiddenShortcutTitles(for: dependencies, hasDestination: hasDestination))
        return hidden
    }

    private static func hiddenShortcutTitles(for dependencies: SettingsDependencies, hasDestination: Bool) -> Set<String> {
        let listed = Set(ShortcutsSettingsView.listed(hasDestination: hasDestination, hasFormulaPack: dependencies.hasFormulaPack) {
            HotkeyCenter.hasShortcut(for: $0.name)
        })
        return Set(CaptureShortcut.allCases.filter { $0.isAvailable && !listed.contains($0) }.map(\.title))
    }

    private static func makeContent(
        for tab: SettingsTab, dependencies: SettingsDependencies, retention: RetentionSelection, target: SettingsSearchTarget
    ) -> NSViewController {
        // Where the sidebar's search sends the pane.
        func host(_ view: some View) -> NSViewController {
            Self.host(view.environment(target).environment(\.settingsTab, tab))
        }
        return switch tab {
        case .general:
            host(GeneralSettingsView(
                settings: dependencies.settings,
                openHistory: dependencies.openHistory,
                showOnboarding: dependencies.showOnboarding,
                retention: retention,
                updates: dependencies.updates,
                onReset: {
                    dependencies.backgrounds.setAutomatic(nil)
                    EditorToolPreferences.shared.restoreDefaults()
                },
                launcherTiles: dependencies.launcherTiles
            ))
        case .capture:
            host(CaptureSettingsView(settings: dependencies.settings, permissions: dependencies.permissions, allInOneToolbar: dependencies.allInOneToolbar))
        case .screenshots:
            host(ScreenshotsSettingsView(
                settings: dependencies.settings,
                destinations: dependencies.destinations,
                backgrounds: dependencies.backgrounds
            ))
        case .quickAccess:
            host(QuickAccessSettingsView(settings: dependencies.settings))
        case .recording:
            host(RecordingSettingsView(
                settings: dependencies.settings, destinations: dependencies.destinations,
                permissions: dependencies.permissions, approveReplayChange: dependencies.approveReplayChange
            ))
        case .text:
            host(TextSettingsView(settings: dependencies.settings, permissions: dependencies.permissions, modelPacks: dependencies.modelPacks, cloudModels: dependencies.cloudModels))
        case .tools:
            host(ToolsSettingsView(settings: dependencies.settings))
        case .sharing:
            host(SharingSettingsView(
                settings: dependencies.settings, destinations: dependencies.destinations,
                records: dependencies.uploadRecords, actions: dependencies.recordActions
            ))
        case .shortcuts:
            host(ShortcutsSettingsView(
                settings: dependencies.settings,
                customShortcuts: dependencies.customShortcuts,
                destinations: dependencies.destinations,
                backgrounds: dependencies.backgrounds
            ) { dependencies.hasFormulaPack })
        case .permissions:
            host(PermissionsSettingsView(permissions: dependencies.permissions, relaunch: dependencies.relaunch))
        case .automation:
            host(AutomationSettingsView(settings: dependencies.settings, urlScheme: dependencies.urlScheme))
        case .about:
            host(AboutSettingsView(acknowledgments: dependencies.acknowledgments))
        }
    }

    private static func host(_ view: some View) -> NSViewController {
        let controller = NSHostingController(rootView: view)
        // The window keeps its size whichever pane is chosen; a pane taller than it scrolls.
        controller.sizingOptions = []
        return controller
    }
}

/// The settings window's panes, each made the first time it is chosen and the same one after, kept by the window
/// controller. The window's content reaches them weakly: a pane takes in the content's environment, whose closures
/// hold the content, so panes the content held were never let go, and every Settings window closed left its panes
/// behind, the Shortcuts pane's recorders with them. Asked for a pane once the controller has gone, the content gets an
/// empty one.
private final class SettingsPanes {
    private let make: (SettingsTab) -> NSViewController
    private var made: [SettingsTab: NSViewController] = [:]

    init(make: @escaping (SettingsTab) -> NSViewController) {
        self.make = make
    }

    func pane(for tab: SettingsTab) -> NSViewController {
        if let pane = made[tab] { return pane }
        let pane = make(tab)
        made[tab] = pane
        return pane
    }
}

/// The settings window. A click anywhere but in a text field leaves no field holding the keyboard: SwiftUI hands it to
/// the pane's first text field, all of it selected, on a click in the pane's empty space, and a click beside a field
/// being typed in would not end the typing.
private final class SettingsWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        guard event.type == .leftMouseDown else {
            super.sendEvent(event)
            return
        }
        let onText = Self.isText(contentView?.superview?.hitTest(event.locationInWindow))
        super.sendEvent(event)
        if !onText, firstResponder is NSText {
            makeFirstResponder(nil)
        }
    }

    /// Whether the view is, or is inside, a text field or a text view.
    private static func isText(_ view: NSView?) -> Bool {
        var view = view
        while let current = view {
            if current is NSTextField || current is NSTextView { return true }
            view = current.superview
        }
        return false
    }
}
