import Foundation
import OMSCore
import SwiftUI

/// Settings › Shortcuts › Annotation Editor: the keys that pick the annotation editor's tools and do its editing
/// actions, in place and in its window. Confirm before taking another action's key and explain a reserved key
/// under its row. Restore Defaults gives every action its own key back.
struct EditorShortcutsGroup: View {
    let shortcuts: EditorShortcuts
    var hasInPlaceBackground = false
    @State private var pendingChange: PendingChange?
    @State private var notice: ShortcutNotice<EditorShortcut>?

    static var title: String { String(localized: "Annotation Editor", bundle: .module) }

    var body: some View {
        let title = Self.title
        ShortcutGroupHeading(title: title, topics: [
            HelpTopic(
                title,
                Text("The keys of the annotation editor, in place and in its window. A key works on its own, as the tools’ letters do, or with ⌘ or ⌃. Given to an action, Space does it when you let go of it; held while you drag, it still moves around the picture, or in place the selection. Return, Escape, Tab, Delete, the arrow keys, 1 to 9, Q, and the editor’s other ⌘ keys keep what they do.", bundle: .module)
            ),
            HelpTopic(
                EditorShortcut.copy.title,
                Text("In the editor, Copy keeps the window open unless Close after Copy or Save is on. Return copies and closes. In place, both copy and finish.", bundle: .module)
            ),
        ], topPadding: 2)
        ForEach(EditorShortcut.allCases, id: \.self) { action in
            SettingsRow(Text(verbatim: action.title)) {
                VStack(alignment: .leading, spacing: 4) {
                    ShortcutRecorder(editorKey: key(for: action), defaultKey: action.defaultKey)
                        .validating { (key: EditorKey) in accepts(key, for: action) }
                        // The label beside it isn't tied to it, so VoiceOver would hear only "Record Shortcut".
                        .accessibilityLabel(Text(verbatim: action.title))
                    if let warning = Self.backgroundWarning(
                        for: shortcuts.key(for: action), offered: hasInPlaceBackground
                    ) {
                        SettingsWarning(Text(verbatim: warning)).fixedSize(horizontal: false, vertical: true)
                    }
                    if let notice, notice.target == action {
                        Text(notice.message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        SettingsRow {
            Button {
                restoreDefaults()
            } label: {
                Text("Restore Defaults", bundle: .module)
            }
            .disabled(shortcuts.isDefault)
        }
        .shortcutNotice($notice)
        .alert(
            Text(verbatim: pendingChange?.title ?? ""),
            isPresented: Binding(get: { pendingChange != nil }, set: { if !$0 { pendingChange = nil } }),
            presenting: pendingChange
        ) { change in
            Button(role: .cancel) {} label: { Text("Cancel", bundle: .module) }
                .keyboardShortcut(.defaultAction)
            Button {
                guard let taken = change.commit(in: shortcuts) else { return }
                notice = ShortcutNotice(target: change.target, message: Self.takenNotice(taken))
            } label: {
                if change.owners.isEmpty { Text("Use Anyway", bundle: .module) }
                else { Text("Reassign", bundle: .module) }
            }
        } message: { change in
            Text(verbatim: change.explanation)
        }
    }

    private func key(for action: EditorShortcut) -> Binding<EditorKey?> {
        Binding(get: { shortcuts.key(for: action) }, set: { record($0, for: action) })
    }

    /// Gives `action` the key recorded for it, and says which actions it was taken from.
    private func record(_ key: EditorKey?, for action: EditorShortcut) {
        let taken = shortcuts.setKey(key, for: action)
        notice = ShortcutNotice(target: action, message: Self.takenNotice(taken))
    }

    /// Refuses a key the editor keeps for itself, saying under the row what the editor does with it.
    private func accepts(_ key: EditorKey, for action: EditorShortcut) -> Bool {
        if let message = Self.keptNotice(key) {
            notice = ShortcutNotice(target: action, message: message)
            return false
        }
        guard let change = PendingChange(key, for: action, in: shortcuts, hasInPlaceBackground: hasInPlaceBackground)
        else { return true }
        // Finish recording before SwiftUI presents the alert so Return and Escape belong to the alert.
        pendingChange = change
        return false
    }

    /// Reassigning a key that is also used by Mark Up requires just one informed decision.
    @MainActor
    struct PendingChange {
        let key: EditorKey
        let target: EditorShortcut
        let original: EditorKey?
        let owners: [EditorShortcut]
        let explanation: String

        var title: String {
            owners.isEmpty ? String(localized: "Use ⇧⌘B for this action?", bundle: .module)
                : ShortcutReassignment.title(keys: key.displayString)
        }

        init?(_ key: EditorKey, for target: EditorShortcut, in shortcuts: EditorShortcuts, hasInPlaceBackground: Bool) {
            let owners = EditorShortcut.allCases.filter { $0 != target && shortcuts.key(for: $0) == key }
            var messages = [String]()
            if !owners.isEmpty {
                let names = ListFormatter.localizedString(byJoining: owners.map(\.title))
                messages.append(ShortcutReassignment.explanation(owner: names))
            }
            if let warning = EditorShortcutsGroup.backgroundWarning(for: key, offered: hasInPlaceBackground) {
                messages.append(warning)
            }
            guard !messages.isEmpty else { return nil }
            self.key = key
            self.target = target
            original = shortcuts.key(for: target)
            self.owners = owners
            explanation = messages.joined(separator: "\n\n")
        }

        func commit(in shortcuts: EditorShortcuts) -> [EditorShortcut]? {
            guard shortcuts.key(for: target) == original,
                  EditorShortcut.allCases.filter({ $0 != target && shortcuts.key(for: $0) == key }) == owners else { return nil }
            return shortcuts.setKey(key, for: target)
        }
    }

    private static var backgroundExplanation: String {
        String(localized: "In Mark Up, ⇧⌘B toggles the background when a preset is available. Choose another shortcut to use this action there.", bundle: .module)
    }

    static func backgroundWarning(for key: EditorKey?, offered: Bool) -> String? {
        guard offered, let key, EditorShortcuts.isInPlaceBackgroundKey(key) else { return nil }
        return backgroundExplanation
    }

    /// What the row says when its key was taken from `taken`; nil when it was taken from none.
    static func takenNotice(_ taken: [EditorShortcut]) -> String? {
        guard !taken.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: taken.map(\.title))
        return String(localized: "Cleared shortcut from \(list).", bundle: .module)
    }

    /// What the row says when the editor keeps `key` for itself: what the editor does with it. Nil for a key it doesn't
    /// keep.
    static func keptNotice(_ key: EditorKey) -> String? {
        guard let use = EditorShortcuts.keptUse(of: key) else { return nil }
        let key = key.displayString
        return switch use {
        case .finish: String(localized: "\(key) finishes, or edits the selected text.", bundle: .module)
        case .insertMark: String(localized: "\(key) inserts a mark with the tool in hand.", bundle: .module)
        case .cancel: String(localized: "\(key) cancels what’s under way, or deselects the marks.", bundle: .module)
        case .delete: String(localized: "\(key) deletes the selected marks.", bundle: .module)
        case .nudge: String(localized: "\(key) nudges the selected marks.", bundle: .module)
        case .selectMark: String(localized: "⇥ selects the next mark, and ⇧⇥ the previous one.", bundle: .module)
        case .color: String(localized: "\(key) picks a color for the marks.", bundle: .module)
        case .codes: String(localized: "In place, \(key) opens the next QR code’s or barcode’s card.", bundle: .module)
        case .duplicate: String(localized: "\(key) duplicates the selected marks.", bundle: .module)
        case .bringForward: String(localized: "\(key) brings the selected marks forward.", bundle: .module)
        case .sendBackward: String(localized: "\(key) sends the selected marks backward.", bundle: .module)
        case .bringToFront: String(localized: "\(key) brings the selected marks to the front.", bundle: .module)
        case .sendToBack: String(localized: "\(key) sends the selected marks to the back.", bundle: .module)
        case .zoomIn: String(localized: "\(key) zooms in.", bundle: .module)
        case .zoomOut: String(localized: "\(key) zooms out.", bundle: .module)
        case .zoomToFit: String(localized: "\(key) zooms to fit.", bundle: .module)
        case .actualSize: String(localized: "\(key) zooms to actual size.", bundle: .module)
        case .openInEditor: String(localized: "In place, \(key) opens the marked area in the editor.", bundle: .module)
        case .pin: String(localized: "\(key) pins the picture to the screen.", bundle: .module)
        case .upload: String(localized: "\(key) uploads the picture to the default destination.", bundle: .module)
        }
    }

    private func restoreDefaults() {
        shortcuts.restoreDefaults()
        notice = nil
    }
}

extension EditorShortcut {
    /// Its name in Settings, as the editor names the tool or the action.
    var title: String {
        switch self {
        case .select: String(localized: "Select", bundle: .module)
        case .arrow: String(localized: "Arrow", bundle: .module)
        case .line: String(localized: "Line", bundle: .module)
        case .rectangle: String(localized: "Rectangle", bundle: .module)
        case .ellipse: String(localized: "Ellipse", bundle: .module)
        case .pen: String(localized: "Pen", bundle: .module)
        case .highlighter: String(localized: "Highlighter", bundle: .module)
        case .highlightBox: String(localized: "Highlight Box", bundle: .module)
        case .text: String(localized: "Text", bundle: .module)
        case .counter: String(localized: "Counter", bundle: .module)
        case .redact: String(localized: "Redact", bundle: .module)
        case .spotlight: String(localized: "Spotlight", bundle: .module)
        case .magnifier: String(localized: "Magnifier", bundle: .module)
        case .crop: String(localized: "Crop", bundle: .module)
        case .background: String(localized: "Background", bundle: .module)
        case .pickColor: String(localized: "Pick Color from Canvas", bundle: .module)
        case .smaller: String(localized: "Smaller", bundle: .module)
        case .larger: String(localized: "Larger", bundle: .module)
        case .copy: String(localized: "Copy", bundle: .module)
        case .save: String(localized: "Save", bundle: .module)
        }
    }
}
