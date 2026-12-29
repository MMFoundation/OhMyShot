import AppKit
import Foundation
import KeyboardShortcuts
import OMSCore
import SwiftUI
import Testing
@testable import OMSUI

/// These fixtures never register global keys, change system preferences or send a capture.
@MainActor
struct EntryInterfaceTests {
    private typealias Entry = StatusItemController.Entry

    @Test func systemConflictsFollowMovesAndGesturesWithoutDisablingTheCommand() throws {
        let suite = "LauncherOwnership-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = LauncherShortcutSession()
        let input = ShortcutTestKeyboard()
        input.connect(session)
        session.defaults = defaults
        var hotKeys: [String: Any]?
        var reads = 0
        session.readHotKeys = { reads += 1; return hotKeys }
        let standard = KeyboardShortcuts.Shortcut(.four, modifiers: [.command, .shift])
        let other = KeyboardShortcuts.Shortcut(.four, modifiers: [.command, .shift, .option])
        input.keys[CaptureShortcut.captureArea.name] = standard
        input.keys[CaptureShortcut.openHistory.name] = other
        session.refreshSystemConflicts()
        #expect(session.systemConflicts == [.captureArea])
        let assigned = session.assignment(for: .captureArea)
        let conflict = InlineShortcutCapsule.spokenValue(assigned, taken: true, recording: false)
        #expect(conflict.contains("macOS") && conflict.contains(standard.description))
        #expect(InlineShortcutCapsule.spokenValue(assigned, taken: false, recording: false) == standard.description)
        #expect(reads == 1)
        hotKeys = ["30": ["enabled": true, "value": ["parameters": [52, 21, Int(other.modifiers.rawValue)]]]]
        session.refreshSystemConflicts()
        #expect(session.systemConflicts == [.openHistory])
        hotKeys = ["30": ["enabled": false]]
        session.refreshSystemConflicts()
        #expect(session.systemConflicts.isEmpty)
        HotkeyCenter.setAssignedShortcut(.doubleTap(.shift), for: CaptureShortcut.captureArea.name, in: defaults, keyboard: input.keyboard)
        hotKeys = nil
        session.refreshSystemConflicts()
        #expect(session.systemConflicts.isEmpty)
        #expect(InlineShortcutCapsule.spokenValue(session.assignment(for: .captureArea), taken: false, recording: false)
                == ModifierDoubleTap.shift.accessibilityDescription)
        #expect(!InlineShortcutCapsule.spokenValue(nil, taken: false, recording: false).isEmpty)
        #expect(reads == 4)
    }

    @Test func reassigningAHiddenOwnersDoubleTapSurvivesRelaunch() throws {
        let suite = "ReassignTap-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let input = ShortcutTestKeyboard()
        let existing = CaptureShortcut.captureFormula
        let target = CustomCaptureShortcut(name: "Invoice", mode: .area)
        let store = CustomCaptureShortcutStore(defaults: defaults)
        let name = target.keyboardShortcutName
        let key = AssignedShortcut.doubleTap(.option)
        HotkeyCenter.setAssignedShortcut(key, for: existing.name, in: defaults, keyboard: input.keyboard)
        var saves = 0
        func attempt(approve: Bool, canSave: Bool) -> [KeyboardShortcuts.Name]? {
            ShortcutReassignment.commit(key, for: name, customShortcuts: { store.shortcuts },
                                        defaults: defaults, keyboard: input.keyboard, confirm: { owner in
                #expect(owner == existing.title)
                return approve
            }, beforeCommit: {
                saves += 1
                return canSave && store.save(target) != nil
            })
        }
        #expect(attempt(approve: false, canSave: true) == nil)
        #expect(saves == 0 && store.shortcuts.isEmpty)
        #expect(attempt(approve: true, canSave: false) == nil)
        #expect(saves == 1 && HotkeyCenter.doubleTap(for: name, in: defaults) == nil)
        #expect(HotkeyCenter.doubleTap(for: existing.name, in: defaults) == .option)
        #expect(attempt(approve: true, canSave: true) == [existing.name])
        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(HotkeyCenter.doubleTap(for: existing.name, in: reopened) == nil)
        #expect(HotkeyCenter.doubleTap(for: name, in: reopened) == .option)
        let center = HotkeyCenter(profile: .release, defaults: reopened, keyboard: input.keyboard)
        var calls: [UUID] = []
        center.activate { _ in Issue.record("The prior owner must not run") }
        center.syncCustomShortcuts(CustomCaptureShortcutStore(defaults: reopened).shortcuts.map(\.id)) { calls.append($0) }
        input.trigger(.option)
        #expect(calls == [target.id])
    }

    @Test func anOwnerChangeDuringConfirmationCannotDisplaceAnotherShortcut() throws {
        let suite = "ShortcutChange-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let input = ShortcutTestKeyboard()
        let existing = CustomCaptureShortcut(name: "Receipt")
        let keys = KeyboardShortcuts.Shortcut(.k, modifiers: [.control, .command])
        input.keys[existing.keyboardShortcutName] = keys
        let replaced = ShortcutReassignment.commit(
            .keys(keys), for: CaptureShortcut.saveReplay.name, customShortcuts: { [existing] },
            defaults: defaults, keyboard: input.keyboard, confirm: { owner in
                #expect(owner == existing.displayTitle)
                input.keys[existing.keyboardShortcutName] = nil
                input.keys[CaptureShortcut.pinArea.name] = keys
                return true
            }
        )
        #expect(replaced == nil)
        #expect(input.keys == [CaptureShortcut.pinArea.name: keys])
        let alert = ShortcutReassignment.alert(owner: existing.displayTitle, keys: keys.description)
        #expect(alert.buttons.first?.title == String(localized: "Cancel", bundle: .module))
        #expect(alert.informativeText.contains(existing.displayTitle))
    }

    @Test func cardsAndPairedRowsVisitHistoryAndKeepItsIdentityDuringPromotion() throws {
        let captures = CaptureLauncherModel.captureShortcuts
        #expect(captures == [.captureArea, .captureWindow, .captureFullscreen, .scrollingCapture,
                             .recordScreen, .allInOne, .selfTimer, .pinArea])
        let tools: [CaptureShortcut] = [
            .annotateArea, .recordAudio, .toggleReplayOverlay, .captureText, .translateArea, .translateText, .liveTranslate,
            .pickColor, .measure, .drawOnScreen, .screenGuides, .toggleDesktopIcons, .pinFromClipboard, .togglePins,
            .annotateLatestCapture, .openHistory, .restoreRecentlyClosed,
        ]
        var drawing = false
        var launched: [CaptureShortcut] = []
        func entry(_ action: CaptureShortcut) -> Entry {
            Entry(title: action.title, shortcut: action, isEnabled: { action != .togglePins },
                  isActiveStatus: { action == .drawOnScreen && drawing }) { launched.append(action) }
        }
        var model = CaptureLauncherModel(captureEntries: captures.map(entry), toolEntries: tools.map(entry),
                                         imageEntries: [], historyEntries: [], priorityEntries: [], appEntries: [],
                                         debugEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {})
        let layout = model.layout
        #expect(layout.slices[0].isTileGrid && layout.slices[0].columns == 4)
        #expect(!layout.slices[1].isTileGrid && layout.slices[1].columns == 2)
        #expect(layout.slices[1].rows.count == 9 && layout.slices[1].rows.last?.entries.count == 1)
        #expect(layout.rows.prefix(11).flatMap(\.entries).compactMap(\.shortcut) == captures + tools)
        model.sectionLayout.order = ["tools", "capture"]
        model.tileLayout = ItemLayout(order: ["togglePins", "openHistory", "measure"], hidden: ["drawOnScreen", "captureText"])
        let focus = LauncherHighlight()
        focus.move(.down, in: model.rows, pointer: .zero)
        #expect(focus.cell == .init(row: 0, column: 1))
        drawing = true
        #expect(model.layout.active.map(\.shortcut) == [.drawOnScreen])
        #expect(focus.currentCell(in: model.rows) == .init(row: 1, column: 1))
        #expect(focus.press(in: model.rows) { $0.perform() })
        #expect(launched == [.openHistory])
        model.tileLayout.hidden.insert("openHistory")
        #expect(focus.press(in: model.rows) { $0.perform() })
        #expect(launched == [.openHistory])
        model.style = .compactList
        #expect(model.rows.allSatisfy { $0.columns == 1 })
    }

    @Test func longToolNamesWrapWithoutChangingTheColumnWidth() {
        let session = LauncherShortcutSession()
        ShortcutTestKeyboard().connect(session)
        func measure(_ title: String) -> CGSize {
            let row = CompactLauncherRow(
                paired: true, entry: Entry(title: title, systemImage: "clock", shortcut: .openHistory) {},
                isHighlighted: false, isRinged: false, highlight: LauncherHighlight(), shortcutSession: session,
                hover: { _ in }, perform: { _ in }, showMenu: { _, _ in }, editShortcutInSettings: { _ in },
                onHide: nil, onCustomize: nil
            )
            return NSHostingController(rootView: row).sizeThatFits(in: .init(width: 199, height: 500))
        }
        let short = measure("History")
        let long = measure("Ouvrir la dernière capture d’écran dans la fenêtre d’annotation…")
        #expect(short.width <= 199 && short.height >= 32)
        #expect(long.width == short.width && long.height > short.height)
    }

    @Test(arguments: ["en", "es", "fr", "ja", "zh-Hans", "zh-Hant"])
    func filenameActionsFitWithAndWithoutTheCounter(_ language: String) throws {
        let suite = "FilenameActions-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let locale = Locale(identifier: language)
        let pane = language == "es" ? 600 : language == "fr" ? 580 : 520
        // Reserve pane padding, the label column, two grid gaps and Help at the minimum window height.
        let available = CGSize(width: CGFloat(pane - 48 - 92 - 20 - 22), height: 420)
        for text in [false, true] {
            for counter in [false, true] {
                settings.fileNamePattern = counter ? "Photo-{counter}" : "Photo"
                let content = FileNameActions(settings: settings, editsAsText: .constant(text), restore: {})
                    .environment(\.locale, locale)
                let size = NSHostingController(rootView: content).sizeThatFits(in: available)
                #expect(size.width <= available.width)
                #expect(size.height > 0 && size.height < 90)
                if counter && (language == "fr" || language == "es") { #expect(size.height > 34) }
            }
        }
    }

    @Test(arguments: [CGSize(width: 540, height: 540), CGSize(width: 640, height: 720)])
    func theFirstReleaseDetailFitsAboveTheFooter(_ size: CGSize) {
        let artwork = NSImage(size: NSSize(width: 240, height: 70))
        let changes = [
            "### Des réglages plus faciles à trouver et des mises à jour plus simples\n\n- Consultez les réglages de capture.",
            "### 截图、历史和标注\n\n- 按下快捷键后即可拖动选择。",
            "This update includes improvements and fixes.",
        ]
        for (index, markdown) in changes.enumerated() {
            let row = ReleaseVersionRow(version: "0.13.4", artwork: index == 1 ? artwork : nil)
            let header = NSHostingController(rootView: row).sizeThatFits(in: CGSize(width: size.width - 56, height: .infinity))
            #expect(header.height <= 90)
            let content = ReleaseNotesDocument(edition: .init(version: "0.13.4", markdown: markdown), artwork: index == 1 ? artwork : nil)
                .environment(\.colorScheme, index == 1 ? .dark : .light)
            let measured = NSHostingController(rootView: content).sizeThatFits(in: CGSize(width: size.width, height: .infinity))
            #expect(measured.width <= size.width)
            #expect(measured.height > header.height && measured.height < size.height - 112)
        }
    }

    @Test func resetExplainsTheLossOfUnsavedReplayWhenEnabled() {
        let standard = GeneralSettingsView.resetMessage(stoppingReplay: false)
        let active = GeneralSettingsView.resetMessage(stoppingReplay: true)
        let warning = String(localized: "This change will clear the replay buffer. Cancel and save a clip first to keep the current footage.", bundle: .module)
        #expect(!standard.contains(warning))
        #expect(active.hasPrefix(warning) && active.hasSuffix(standard))
    }
}
