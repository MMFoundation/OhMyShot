import AppKit
import Foundation
import KeyboardShortcuts
import OMSCore

/// All global shortcut surfaces use the same preflight. A draft has no effect until Save succeeds.
enum ShortcutReassignment {
    typealias Name = KeyboardShortcuts.Name

    static func owners(
        of shortcut: AssignedShortcut?, excluding target: Name, custom: [CustomCaptureShortcut],
        defaults: UserDefaults = .standard, keyboard: ShortcutKeyboard = .system
    ) -> [Name] {
        guard let shortcut else { return [] }
        return HotkeyCenter.allShortcutNames(customShortcuts: custom).filter {
            $0 != target && HotkeyCenter.assignedShortcut(for: $0, in: defaults, keyboard: keyboard) == shortcut
        }
    }

    /// Returns nil on cancellation, including an ownership change while the confirmation was open.
    static func commit(
        _ shortcut: AssignedShortcut?, for target: Name, customShortcuts: () -> [CustomCaptureShortcut],
        defaults: UserDefaults = .standard, keyboard: ShortcutKeyboard = .system,
        confirm: ((String) -> Bool)? = nil, beforeCommit: () -> Bool = { true }
    ) -> [Name]? {
        let custom = customShortcuts()
        let conflicts = owners(of: shortcut, excluding: target, custom: custom, defaults: defaults, keyboard: keyboard)
        if let shortcut, !conflicts.isEmpty {
            let original = HotkeyCenter.assignedShortcut(for: target, in: defaults, keyboard: keyboard)
            let titles = ShortcutsSettingsView.shortcutTitles(for: conflicts, customShortcuts: custom)
            let names = ListFormatter.localizedString(byJoining: titles)
            guard !names.isEmpty, confirm?(names) ?? ask(owner: names, keys: shortcut.displayString),
                  HotkeyCenter.assignedShortcut(for: target, in: defaults, keyboard: keyboard) == original else { return nil }
            // A modal confirmation runs a nested event loop. Revalidate the owners and target before writing.
            let current = customShortcuts()
            guard owners(of: shortcut, excluding: target, custom: current, defaults: defaults, keyboard: keyboard) == conflicts,
                  ShortcutsSettingsView.shortcutTitles(for: conflicts, customShortcuts: current) == titles,
                  !custom.contains(where: { $0.keyboardShortcutName == target })
                    || current.contains(where: { $0.keyboardShortcutName == target }) else { return nil }
        }
        guard beforeCommit() else { return nil }
        let cleared = HotkeyCenter.clearOtherAssignments(
            of: shortcut, keeping: target, among: conflicts, in: defaults, keyboard: keyboard
        )
        HotkeyCenter.setAssignedShortcut(shortcut, for: target, in: defaults, keyboard: keyboard)
        return cleared
    }

    static func title(keys: String) -> String {
        String(localized: "Reassign \(keys)?", bundle: .module)
    }

    static func explanation(owner: String) -> String {
        String(localized: "This shortcut is assigned to “\(owner)”. Reassigning it removes it from that action.", bundle: .module)
    }

    static func alert(owner: String, keys: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title(keys: keys)
        alert.informativeText = explanation(owner: owner)
        alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        alert.addButton(withTitle: String(localized: "Reassign", bundle: .module))
        return alert
    }

    static func ask(owner: String, keys: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        return alert(owner: owner, keys: keys).runModal() == .alertSecondButtonReturn
    }
}
