import AppKit
import Foundation
import KeyboardShortcuts
import OMSCore
import SwiftUI

struct ShortcutsSettingsView: View {
    let settings: SettingsStore
    let customShortcuts: CustomCaptureShortcutStore
    let destinations: UploadDestinationStore
    let backgrounds: SettingsDependencies.Backgrounds
    let editorShortcuts: EditorShortcuts
    /// Whether the formula pack is installed, read as the pane opens.
    let hasFormulaPack: () -> Bool
    private let resetShortcuts: () -> Void

    @State private var clashesByShortcut: [CaptureShortcut: SystemScreenshotKeys.Clash] = [:]
    @State private var customClashesByID: [UUID: String] = [:]
    @State private var assignmentRevision = 0
    @State private var clearedNotice: ShortcutNotice<KeyboardShortcuts.Name>?
    @State private var confirmsReset = false
    @State private var editing: EditorSession?
    @State private var removing: CustomCaptureShortcut?

    private struct EditorSession: Identifiable {
        let id = UUID()
        let shortcut: CustomCaptureShortcut
        let isNew: Bool
    }

    #if DEBUG
    private static var defaultProfile: HotkeyCenter.Profile { .development }
    #else
    private static var defaultProfile: HotkeyCenter.Profile { .release }
    #endif

    /// Docs/keyboard.md: the keys of every surface, the capture overlay's by purpose to the editor's and History's.
    static let keyboardReference = URL(string: "https://github.com/MMFoundation/ohmyshot/blob/main/Docs/keyboard.md")!

    private static var customShortcutsTitle: String {
        String(localized: "Custom shortcuts", bundle: .module)
    }

    init(
        settings: SettingsStore = SettingsStore(),
        customShortcuts: CustomCaptureShortcutStore = CustomCaptureShortcutStore(),
        destinations: UploadDestinationStore,
        backgrounds: SettingsDependencies.Backgrounds = .none,
        editorShortcuts: EditorShortcuts = .shared,
        resetShortcuts: (() -> Void)? = nil,
        hasFormulaPack: @escaping () -> Bool
    ) {
        self.settings = settings
        self.customShortcuts = customShortcuts
        self.destinations = destinations
        self.backgrounds = backgrounds
        self.editorShortcuts = editorShortcuts
        self.resetShortcuts = resetShortcuts ?? {
            HotkeyCenter(profile: Self.defaultProfile).resetToDefaults(clearingConflictsOn: customShortcuts.shortcuts)
        }
        self.hasFormulaPack = hasFormulaPack
    }

    /// The shortcuts in the order of `CaptureShortcut`, split into the pane's groups. Those that upload are left
    /// out until a destination is set up, as every upload entry is left out of the capture interface, and Capture
    /// Formula until the formula pack is installed, unless a key was chosen for one: it stays listed to be changed or
    /// cleared.
    static func groups(hasDestination: Bool, hasFormulaPack: Bool = false, hasKey: (CaptureShortcut) -> Bool) -> [[CaptureShortcut]] {
        let listed = Self.listed(hasDestination: hasDestination, hasFormulaPack: hasFormulaPack, hasKey: hasKey)
        return CaptureShortcut.settingsGroups(listed)
    }

    static func listed(hasDestination: Bool, hasFormulaPack: Bool, hasKey: (CaptureShortcut) -> Bool) -> [CaptureShortcut] {
        CaptureShortcut.allCases.filter { shortcut in
            shortcut.isAvailable && (hasDestination || !shortcut.needsUploadDestination || hasKey(shortcut))
                && (hasFormulaPack || !shortcut.needsFormulaPack || hasKey(shortcut))
        }
    }

    /// Resolves human-readable titles for both built-in and custom shortcut names.
    static func shortcutTitles(
        for names: [KeyboardShortcuts.Name],
        customShortcuts: [CustomCaptureShortcut] = []
    ) -> [String] {
        names.compactMap { name in
            if let builtIn = CaptureShortcut(rawValue: name.rawValue) {
                return builtIn.title
            }
            if let customID = CustomCaptureShortcut.customID(fromShortcutName: name.rawValue) {
                return customShortcuts.first { $0.id == customID }?.displayTitle
            }
            return nil
        }
    }

    /// Formats the inline notice shown when assigning keys clears them from other actions.
    static func clearedNoticeText(
        for cleared: [KeyboardShortcuts.Name],
        customShortcuts: [CustomCaptureShortcut] = []
    ) -> String? {
        let titles = shortcutTitles(for: cleared, customShortcuts: customShortcuts)
        guard !titles.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: titles)
        return String(localized: "Cleared shortcut from \(list).", bundle: .module)
    }

    var body: some View {
        let hasDestination = destinations.defaultDestination != nil
        let groups = Self.groups(hasDestination: hasDestination, hasFormulaPack: hasFormulaPack()) {
            HotkeyCenter.hasShortcut(for: $0.name)
        }
        SettingsPane(alignment: .leading, spacing: 8) {
            customShortcutsSection
            SettingsDivider()
            builtInGroups(groups)
            SettingsDivider()
            EditorShortcutsGroup(shortcuts: editorShortcuts, hasInPlaceBackground: hasInPlaceBackground)
            SettingsDivider()
            footerSection
        }
        // The launcher or Replay can take an assignment while Settings stays open.
        // Coalesce a reassignment's owner and target updates into one refresh.
        .onReceive(NotificationCenter.default.publisher(for: ShortcutRecorderField.keyboardShortcutsDidChangeNotification)) { _ in
            assignmentRevision &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .modifierDoubleTapShortcutsDidChange)) { _ in
            assignmentRevision &+= 1
        }
        .task(id: assignmentRevision) { refreshClashes() }
        .shortcutNotice($clearedNotice)
        .task {
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                refreshClashes()
            }
        }
        .sheet(item: $editing) { session in
            CustomCaptureShortcutEditor(
                initial: session.shortcut,
                isNew: session.isNew,
                settings: settings,
                store: customShortcuts,
                hasDestination: destinations.defaultDestination != nil,
                backgrounds: backgrounds,
                onSaved: { saved, cleared in
                    showClearedNotice(for: cleared, assignedTo: saved.keyboardShortcutName)
                },
                close: { editing = nil }
            )
            .id(session.id)
        }
        .confirmationDialog(
            removing.map { Text("Remove “\($0.displayTitle)”?", bundle: .module) } ?? Text(verbatim: ""),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible,
            presenting: removing
        ) { shortcut in
            Button(role: .destructive) {
                removeShortcut(shortcut)
            } label: {
                Text("Remove", bundle: .module)
            }
        } message: { _ in
            Text("Its shortcut keys and per-shortcut capture settings will be removed.", bundle: .module)
        }
        .confirmationDialog(
            Text("Reset all shortcuts to their defaults?", bundle: .module),
            isPresented: $confirmsReset,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                performReset()
            } label: {
                Text("Reset", bundle: .module)
            }
        } message: {
            if customShortcuts.shortcuts.isEmpty {
                Text("Custom shortcuts will be cleared and default shortcuts will be restored.", bundle: .module)
            } else {
                Text("Built-in shortcuts will be restored to their defaults. Your custom capture shortcuts will be kept, with any conflicting keys cleared.", bundle: .module)
            }
        }
    }

    // MARK: - Custom Capture Shortcuts

    @ViewBuilder
    private var customShortcutsSection: some View {
        let title = Self.customShortcutsTitle
        ShortcutGroupHeading(title: title, topics: [
            HelpTopic(
                title,
                Text("Create as many capture shortcuts as you want with their own capture mode, pointer visibility, freeze, selection shape or fixed size, magnifier, format, and after-capture actions. Anything left on Default inherits your global settings.", bundle: .module)
            ),
        ])

        GridRow {
            VStack(alignment: .leading, spacing: 10) {
                if customShortcuts.shortcuts.isEmpty {
                    Text("Create capture shortcuts with per-shortcut overrides for pointer, selection, format, and after-capture actions.", bundle: .module)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    customShortcutList
                }
                Button {
                    editing = EditorSession(shortcut: CustomCaptureShortcut(), isNew: true)
                } label: {
                    Label {
                        Text("New Capture Shortcut…", bundle: .module)
                    } icon: {
                        Image(systemName: "plus")
                    }
                }
            }
            .gridCellColumns(2)
            .gridColumnAlignment(.leading)
        }
    }

    private var customShortcutList: some View {
        let items = customShortcuts.shortcuts
        let presets = backgrounds.snapshot
        return VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, shortcut in
                if index > 0 { Divider() }
                CustomShortcutRow(
                    shortcut: shortcut,
                    summary: presets.summary(for: shortcut),
                    clashKeys: customClashesByID[shortcut.id],
                    clearedNotice: clearedNotice?.target == shortcut.keyboardShortcutName ? clearedNotice?.message : nil,
                    canMoveUp: index > 0,
                    canMoveDown: index + 1 < items.count,
                    customShortcuts: { customShortcuts.shortcuts },
                    onRecord: { cleared in
                        showClearedNotice(for: cleared, assignedTo: shortcut.keyboardShortcutName)
                    },
                    edit: { editing = EditorSession(shortcut: shortcut, isNew: false) },
                    duplicate: {
                        customShortcuts.duplicate(id: shortcut.id)
                        refreshClashes()
                    },
                    moveUp: { customShortcuts.move(id: shortcut.id, direction: .up) },
                    moveDown: { customShortcuts.move(id: shortcut.id, direction: .down) },
                    remove: { removing = shortcut }
                )
            }
        }
        .frame(maxWidth: .infinity)
        .settingsWell()
    }

    // MARK: - Built-in Shortcuts

    @ViewBuilder
    private func builtInGroups(_ groups: [[CaptureShortcut]]) -> some View {
        ForEach(groups.indices, id: \.self) { index in
            if index > 0 {
                SettingsDivider()
            }
            if let groupTitle = groups[index].first?.groupTitle {
                GridRow {
                    SettingsSectionLabel(title: groupTitle)
                        .gridCellColumns(2)
                        .gridColumnAlignment(.leading)
                        .padding(.top, index == 0 ? 0 : 2)
                        .padding(.bottom, 2)
                        .settingsSection(groupTitle)
                }
            }
            ForEach(groups[index], id: \.self) { shortcut in
                SettingsRow(shortcut.title) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            ShortcutRecorder(for: shortcut.name) { _ in
                                clearedNotice = nil
                            }
                            .resolvingConflicts(customShortcuts: { customShortcuts.shortcuts }) {
                                showClearedNotice(for: $0, assignedTo: shortcut.name)
                            }
                            // The label beside it isn't tied to it, so VoiceOver would hear only "Record Shortcut".
                            .accessibilityLabel(Text(shortcut.title))

                            if let clash = clashesByShortcut[shortcut] {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                    .help(String(localized: "\(clash.keys) is currently assigned to macOS Screenshots in System Settings.", bundle: .module))
                                    .accessibilityLabel(Text("Conflicts with macOS Screenshots (\(clash.keys))", bundle: .module))
                            }
                        }
                        if let notice = clearedNotice, notice.target == shortcut.name {
                            Text(notice.message)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("If another action uses the shortcut, you can reassign it or keep the current binding.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Double-tap ⌘, ⌥, ⌃, or ⇧ while recording to use a modifier key on its own.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("macOS keeps ⇧⌘3, ⇧⌘4, and ⇧⌘5 until you turn them off in Keyboard Settings.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Button(action: SystemScreenshotKeys.openKeyboardSettings) {
                        Text("Open Keyboard Settings", bundle: .module)
                    }
                    .buttonStyle(.link)
                    // Every key OhMyShot answers once something of it is open, which this pane's shortcuts open.
                    Link(destination: Self.keyboardReference) {
                        Text("Keyboard Reference", bundle: .module)
                    }
                }
                .font(.callout)
                Spacer()
                Button {
                    confirmsReset = true
                } label: {
                    Text("Reset Shortcuts…", bundle: .module)
                }
            }
            .padding(.top, 2)
        }
        .gridCellUnsizedAxes(.horizontal)
    }

    private var hasInPlaceBackground: Bool {
        let snapshot = backgrounds.snapshot
        if snapshot.automatic != nil { return true }
        return customShortcuts.shortcuts.contains { shortcut in
            guard shortcut.mode == .allInOne || shortcut.afterCapture.annotate == .inPlace,
                  case .preset(let id) = shortcut.output.background else { return false }
            return snapshot.names[id] != nil
        }
    }

    // MARK: - Helpers

    private func removeShortcut(_ shortcut: CustomCaptureShortcut) {
        HotkeyCenter.removeCustomShortcutKeys(for: shortcut.id)
        customShortcuts.remove(id: shortcut.id)
        refreshClashes()
    }

    private func performReset() {
        resetShortcuts()
        editorShortcuts.restoreDefaults()
        clearedNotice = nil
        refreshClashes()
    }

    private func refreshClashes() {
        let hotKeys = SystemScreenshotKeys.readHotKeys()
        let clashes = SystemScreenshotKeys.clashes(
            hotKeys: hotKeys,
            bindings: SystemScreenshotKeys.currentBindings()
        )
        clashesByShortcut = Dictionary(
            clashes.filter(\.takenByMacOS).map { ($0.shortcut, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        customClashesByID = customClashes(hotKeys: hotKeys)
    }

    private func customClashes(hotKeys: [String: Any]?) -> [UUID: String] {
        var result: [UUID: String] = [:]
        for shortcut in customShortcuts.shortcuts {
            if let assigned = KeyboardShortcuts.getShortcut(for: shortcut.keyboardShortcutName),
               let clash = SystemScreenshotKeys.clash(for: assigned, hotKeys: hotKeys),
               clash.takenByMacOS {
                result[shortcut.id] = clash.keys
            }
        }
        return result
    }

    private func showClearedNotice(for cleared: [KeyboardShortcuts.Name], assignedTo target: KeyboardShortcuts.Name) {
        let message = Self.clearedNoticeText(for: cleared, customShortcuts: customShortcuts.shortcuts)
        clearedNotice = ShortcutNotice(target: target, message: message)
    }
}

/// Each edit replaces the old notice, including an edit that has nothing to report.
struct ShortcutNotice<Target>: Identifiable {
    let id = UUID()
    let target: Target
    let message: String

    init?(target: Target, message: String?) {
        guard let message else { return nil }
        self.target = target
        self.message = message
    }
}

extension View {
    func shortcutNotice<Target>(_ notice: Binding<ShortcutNotice<Target>?>) -> some View {
        let current = notice.wrappedValue
        return task(id: current?.id) {
            guard let current, notice.wrappedValue?.id == current.id, !Task.isCancelled else { return }
            AccessibilityNotification.Announcement(current.message).post()
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            if notice.wrappedValue?.id == current.id { notice.wrappedValue = nil }
        }
        .onDisappear { notice.wrappedValue = nil }
    }
}

struct ShortcutGroupHeading: View {
    let title: String
    let topics: [HelpTopic]
    var topPadding: CGFloat = 0

    var body: some View {
        GridRow {
            HStack(spacing: 6) {
                SettingsSectionLabel(title: title, isSearchRow: true)
                    .id(title)
                Spacer()
                GroupHelp(topics)
            }
            .gridCellColumns(2)
            .gridColumnAlignment(.leading)
            .padding(.top, topPadding)
            .padding(.bottom, 2)
            .settingsSection(title)
        }
    }
}

/// One user-defined custom capture shortcut row inside the Settings well.
private struct CustomShortcutRow: View {
    let shortcut: CustomCaptureShortcut
    let summary: String
    let clashKeys: String?
    let clearedNotice: String?
    let canMoveUp: Bool
    let canMoveDown: Bool
    let customShortcuts: () -> [CustomCaptureShortcut]
    let onRecord: ([KeyboardShortcuts.Name]) -> Void
    let edit: () -> Void
    let duplicate: () -> Void
    let moveUp: () -> Void
    let moveDown: () -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: shortcut.mode.symbolName)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(shortcut.displayTitle)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .layoutPriority(1)

                Spacer(minLength: 6)

                ShortcutRecorder(for: shortcut.keyboardShortcutName) { if $0 == nil { onRecord([]) } }
                    .resolvingConflicts(customShortcuts: customShortcuts, reassigned: onRecord)
                    .accessibilityLabel(Text(shortcut.displayTitle))

                if let clashKeys {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .help(String(localized: "\(clashKeys) is currently assigned to macOS Screenshots in System Settings.", bundle: .module))
                        .accessibilityLabel(Text("Conflicts with macOS Screenshots (\(clashKeys))", bundle: .module))
                }

                Button(action: edit) {
                    Text("Edit…", bundle: .module)
                }
                .controlSize(.small)

                SettingsMoreMenu {
                    menuItems
                }
            }

            if let clearedNotice {
                Text(clearedNotice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 28)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .editableSettingsRow(edit: edit) { menuItems }
    }

    @ViewBuilder
    private var menuItems: some View {
        Button(action: duplicate) { Text("Duplicate", bundle: .module) }
        if canMoveUp || canMoveDown {
            Divider()
            Button(action: moveUp) { Text("Move Up", bundle: .module) }
                .disabled(!canMoveUp)
            Button(action: moveDown) { Text("Move Down", bundle: .module) }
                .disabled(!canMoveDown)
        }
        Divider()
        Button(role: .destructive, action: remove) { Text("Remove…", bundle: .module) }
    }
}

extension CaptureShortcut {
    static func settingsGroups(_ shortcuts: [CaptureShortcut]) -> [[CaptureShortcut]] {
        Dictionary(grouping: shortcuts, by: \.group)
            .sorted { $0.key < $1.key }
            .map(\.value)
    }

    /// Which group of the Shortcuts pane the shortcut is listed in.
    fileprivate var group: Int {
        switch self {
        case .captureArea, .annotateArea, .pinArea, .captureAreaAndCopy, .captureAreaAndSave, .captureAreaAndAnnotate, .captureAreaAndUpload, .captureFullscreen,
             .captureFullscreenAndUpload, .captureWindow, .capturePreviousArea, .allInOne, .selfTimer, .scrollingCapture:
            0
        case .recordScreen, .recordAudio, .pauseRecording, .toggleRecordingMicrophone, .toggleReplay, .saveReplay, .toggleReplayOverlay:
            1
        case .captureText, .captureTextJoined, .captureTextInWindow, .captureFormula, .translateArea, .liveTranslate, .translateText:
            2
        case .pickColor, .measure, .drawOnScreen, .screenGuides, .toggleDesktopIcons, .togglePins:
            3
        case .openHistory, .copyLatestCapture, .annotateLatestCapture, .openFromClipboard, .pinFromClipboard, .recognizeClipboard, .restoreRecentlyClosed, .controlQuickAccess:
            4
        }
    }

    var groupTitle: String {
        switch group {
        case 0: String(localized: "Capture", bundle: .module)
        case 1: String(localized: "Recording", bundle: .module)
        case 2: String(localized: "Text", bundle: .module)
        case 3: String(localized: "Tools", bundle: .module)
        default: String(localized: "History & Clipboard", bundle: .module)
        }
    }
}
