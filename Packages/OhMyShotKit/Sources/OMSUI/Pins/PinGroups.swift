import AppKit
import OMSDesign

/// Membership lives on each pin. The group keeps its name and visibility independently of the global toggle.
nonisolated struct PinGroup: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var isHidden = false

    static var ungrouped: String { String(localized: "Ungrouped", bundle: .module) }
    var menuTitle: String { isHidden ? String(localized: "\(name) (Hidden)", bundle: .module) : name }
}

extension PinController {
    /// Rebuilt each time the menu opens, including groups whose pins are all locked or hidden.
    public func groupMenuEntries() -> [StatusItemController.Entry] {
        var entries: [StatusItemController.Entry] = [
            .header(String(localized: "Pin Groups", bundle: .module)),
            newGroupEntry(moving: nil),
        ]
        for group in groups {
            entries.append(.init(title: group.menuTitle, children: { [weak self] in
                self?.groupActions(for: group.id) ?? []
            }))
        }
        return entries
    }

    private func newGroupEntry(moving pinID: UUID?) -> StatusItemController.Entry {
        .init(title: String(localized: "New Group…", bundle: .module), perform: { [weak self] in
            self?.askGroupName(moving: pinID)
        })
    }

    private func groupActions(for id: UUID) -> [StatusItemController.Entry] {
        guard let group = group(id: id) else { return [] }
        let toggle = group.isHidden ? String(localized: "Show Group", bundle: .module) : String(localized: "Hide Group", bundle: .module)
        return [
            .init(title: toggle, isEnabled: { [weak self] in self?.areHidden == false }) { [weak self] in
                guard let self, !areHidden else { return }
                setGroupHidden(!group.isHidden, id: id)
                VoiceOver.announce(group.isHidden
                    ? String(localized: "Showing \(group.name).", bundle: .module)
                    : String(localized: "Hiding \(group.name).", bundle: .module))
            },
            .init(title: String(localized: "Rename Group…", bundle: .module)) { [weak self] in
                self?.askGroupName(renaming: id)
            },
            .init(title: String(localized: "Delete Group…", bundle: .module)) { [weak self] in
                self?.confirmDeleteGroup(id)
            },
        ]
    }

    func moveMenu(for pinID: UUID) -> NSMenu {
        let menu = NSMenu(title: String(localized: "Move to Group", bundle: .module))
        let current = window(for: pinID)?.groupID
        func destination(_ name: String, id: UUID?) {
            let entry = StatusItemController.Entry(title: name, isChecked: { current == id }) { [weak self] in
                guard let self, window(for: pinID) != nil else { return }
                movePin(pinID, to: id)
                VoiceOver.announce(String(localized: "Moved to \(name).", bundle: .module))
            }
            let item = groupMenuTarget.item(for: entry)
            item.state = current == id ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(groupMenuTarget.item(for: newGroupEntry(moving: pinID)))
        menu.addItem(.separator())
        destination(PinGroup.ungrouped, id: nil)
        for group in groups { destination(group.menuTitle, id: group.id) }
        if let current {
            menu.addItem(.separator())
            for action in groupActions(for: current) { menu.addItem(groupMenuTarget.item(for: action)) }
        }
        return menu
    }

    /// Present after the menu action returns. Running a modal loop inside the action's task would stall other
    /// main-actor tasks until the dialog closes.
    private func askGroupName(renaming groupID: UUID? = nil, moving pinID: UUID? = nil) {
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let group = groupID.flatMap { self.group(id: $0) }
                guard groupID == nil || group != nil else { return }
                let alert = NSAlert()
                alert.messageText = group == nil ? String(localized: "New Group", bundle: .module) : String(localized: "Rename Group", bundle: .module)
                alert.addButton(withTitle: group == nil ? String(localized: "Create", bundle: .module) : String(localized: "Rename", bundle: .module))
                alert.addButton(withTitle: String(localized: "Cancel", bundle: .module)).keyEquivalent = "\u{1b}"
                let field = NSTextField(string: group?.name ?? "")
                field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
                field.placeholderString = String(localized: "Group name", bundle: .module)
                field.setAccessibilityLabel(field.placeholderString)
                alert.accessoryView = field
                alert.window.initialFirstResponder = field
                NSApp.activate(ignoringOtherApps: true)
                while alert.runModal() == .alertFirstButtonReturn {
                    if let pinID, self.window(for: pinID) == nil { return }
                    if let groupID {
                        guard self.group(id: groupID) != nil else { return }
                        if self.renameGroup(groupID, to: field.stringValue) { return }
                    } else if let id = self.createGroup(named: field.stringValue, moving: pinID) {
                        if pinID != nil, let name = self.group(id: id)?.name {
                            VoiceOver.announce(String(localized: "Moved to \(name).", bundle: .module))
                        }
                        return
                    }
                    alert.informativeText = String(localized: "Enter a group name that isn’t already in use.", bundle: .module)
                    field.selectText(nil)
                    VoiceOver.announce(alert.informativeText)
                }
            }
        }
    }

    private func confirmDeleteGroup(_ id: UUID) {
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let group = self.group(id: id) else { return }
                let alert = NSAlert()
                alert.messageText = String(localized: "Delete “\(group.name)”?", bundle: .module)
                alert.informativeText = group.isHidden && !self.areHidden
                    ? String(localized: "Its pins will move to Ungrouped and become visible.", bundle: .module)
                    : String(localized: "Its pins will move to Ungrouped.", bundle: .module)
                alert.addButton(withTitle: String(localized: "Delete Group", bundle: .module))
                alert.addButton(withTitle: String(localized: "Cancel", bundle: .module)).keyEquivalent = "\u{1b}"
                NSApp.activate(ignoringOtherApps: true)
                if alert.runModal() == .alertFirstButtonReturn { self.deleteGroup(id) }
            }
        }
    }
}
