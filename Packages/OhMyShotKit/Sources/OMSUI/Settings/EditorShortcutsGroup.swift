import Foundation
import OMSCore
import SwiftUI

/// Settings › Shortcuts › Annotation Editor: the keys that pick the annotation editor's tools and do its editing
/// actions, in place and in its window, a recorder for each as the pane's other groups have. A key given to one is
/// taken from any other that had it, and one the editor keeps for itself is refused with what the editor does with it,
/// each said under its row for a moment. Restore Defaults gives every one its own key back.
struct EditorShortcutsGroup: View {
    let shortcuts: EditorShortcuts
    @Environment(SettingsSearchTarget.self) private var searchTarget: SettingsSearchTarget?
    @State private var notice: (action: EditorShortcut, message: String)?
    @State private var noticeTask: Task<Void, Never>?

    static var title: String { String(localized: "Annotation Editor", bundle: .module) }

    var body: some View {
        let title = Self.title
        GridRow {
            HStack(spacing: 6) {
                Text(verbatim: title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(searchTarget?.lit == title ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .accessibilityAddTraits(.isHeader)
                    .id(title)
                Spacer()
                GroupHelp([
                    HelpTopic(
                        title,
                        Text("The keys of the annotation editor, in place and in its window. A key works on its own, as the tools’ letters do, or with ⌘ or ⌃. Given to an action, Space does it when you let go of it; held while you drag, it still moves around the picture, or in place the selection. Return, Escape, Tab, Delete, the arrow keys, 1 to 9, Q, and the editor’s other ⌘ keys keep what they do.", bundle: .module)
                    ),
                    HelpTopic(
                        EditorShortcut.copy.title,
                        Text("In the editor’s window, copies the picture without closing it; Return copies and closes. In place, copies and finishes, as Return does.", bundle: .module)
                    ),
                ])
            }
            .gridCellColumns(2)
            .gridColumnAlignment(.leading)
            .padding(.top, 2)
            .padding(.bottom, 2)
        }
        ForEach(EditorShortcut.allCases, id: \.self) { action in
            SettingsRow(Text(verbatim: action.title)) {
                VStack(alignment: .leading, spacing: 4) {
                    ShortcutRecorder(editorKey: key(for: action), defaultKey: action.defaultKey)
                        .validating { (key: EditorKey) in accepts(key, for: action) }
                        // The label beside it isn't tied to it, so VoiceOver would hear only "Record Shortcut".
                        .accessibilityLabel(Text(verbatim: action.title))
                    if let notice, notice.action == action {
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
        .onDisappear {
            noticeTask?.cancel()
            noticeTask = nil
        }
    }

    private func key(for action: EditorShortcut) -> Binding<EditorKey?> {
        Binding(get: { shortcuts.key(for: action) }, set: { record($0, for: action) })
    }

    /// Gives `action` the key recorded for it, and says which actions it was taken from.
    private func record(_ key: EditorKey?, for action: EditorShortcut) {
        let taken = shortcuts.setKey(key, for: action)
        if let message = Self.takenNotice(taken) {
            show(message, for: action)
        } else if notice?.action == action {
            notice = nil
        }
    }

    /// Refuses a key the editor keeps for itself, saying under the row what the editor does with it.
    private func accepts(_ key: EditorKey, for action: EditorShortcut) -> Bool {
        guard let message = Self.keptNotice(key) else { return true }
        show(message, for: action)
        return false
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

    private func show(_ message: String, for action: EditorShortcut) {
        noticeTask?.cancel()
        notice = (action, message)
        AccessibilityNotification.Announcement(message).post()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            if notice?.action == action { notice = nil }
        }
    }

    private func restoreDefaults() {
        shortcuts.restoreDefaults()
        noticeTask?.cancel()
        noticeTask = nil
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
