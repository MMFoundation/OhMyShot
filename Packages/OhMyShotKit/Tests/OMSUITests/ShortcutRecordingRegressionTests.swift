import AppKit
import KeyboardShortcuts
import OMSCore
import Testing
@testable import OMSUI

@MainActor
struct ShortcutRecordingRegressionTests {
    private func command(_ down: Bool, at time: TimeInterval) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: down ? .command : [],
            timestamp: time, windowNumber: 0, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55
        ))
    }

    @Test func gapExpiryDuringTheSecondPressKeepsBothRecordersArmed() throws {
        var changes: [AssignedShortcut?] = []
        let field = ShortcutRecorderField(shortcut: nil) { changes.append($0) }
        field.activityProvider = { .zero }
        let launcher = LauncherShortcutSession()

        // Drive the launcher recorder directly, without starting an event monitor or persisting a key.
        for event in try [command(true, at: 1), command(false, at: 1.05), command(true, at: 1.35)] {
            #expect(field.processRecordingEvent(event) != nil)
            #expect(launcher.doubleTapRecorder.record(event, activity: .zero) == nil)
        }
        field.doubleTapRecorder.expireGap()
        launcher.doubleTapRecorder.expireGap()
        #expect(field.placeholderString == "⌘…")
        #expect(launcher.pendingModifier == .command)
        #expect(changes.isEmpty)

        let release = try command(false, at: 1.55)
        #expect(field.processRecordingEvent(release) == nil)
        #expect(launcher.doubleTapRecorder.record(release, activity: .zero) == .command)
        #expect(launcher.pendingModifier == nil)
        #expect(changes == [.doubleTap(.command)])
        #expect(field.stringValue == "⌘⌘")
    }

    @Test func aMissingSecondPressExpiresAndALongSecondHoldIsRejected() throws {
        let field = ShortcutRecorderField(shortcut: .doubleTap(.option))
        field.activityProvider = { .zero }
        let launcher = LauncherShortcutSession()
        for event in try [command(true, at: 1), command(false, at: 1.05)] {
            _ = field.processRecordingEvent(event)
            _ = launcher.doubleTapRecorder.record(event, activity: .zero)
        }
        #expect(field.placeholderString == "⌘…")
        #expect(launcher.pendingModifier == .command)
        field.doubleTapRecorder.expireGap()
        launcher.doubleTapRecorder.expireGap()
        #expect(field.stringValue == "⌥⌥")
        #expect(launcher.pendingModifier == nil)

        for event in try [command(true, at: 2), command(false, at: 2.05), command(true, at: 2.35)] {
            _ = field.processRecordingEvent(event)
            _ = launcher.doubleTapRecorder.record(event, activity: .zero)
        }
        field.doubleTapRecorder.expireGap()
        launcher.doubleTapRecorder.expireGap()
        let late = try command(false, at: 2.71)
        #expect(field.processRecordingEvent(late) != nil)
        #expect(launcher.doubleTapRecorder.record(late, activity: .zero) == nil)
        #expect(launcher.pendingModifier == nil)
        #expect(field.stringValue == "⌥⌥")
    }

    @Test func anInterruptionSuppressesAHeldModifierUntilRelease() throws {
        let recorder = ModifierDoubleTapRecorder()
        for event in try [command(true, at: 1), command(false, at: 1.05), command(true, at: 1.15)] {
            _ = recorder.record(event, activity: .zero)
        }
        recorder.cancelForInterveningEvent()
        #expect(recorder.pendingModifier == nil)
        for event in try [command(true, at: 1.16), command(false, at: 1.20)] {
            #expect(recorder.record(event, activity: .zero) == nil)
        }
        #expect(recorder.pendingModifier == nil)
        for event in try [command(true, at: 1.30), command(false, at: 1.35)] {
            #expect(recorder.record(event, activity: .zero) == nil)
        }
        #expect(recorder.pendingModifier == .command)
        recorder.cancelForInterveningEvent()
        #expect(recorder.pendingModifier == nil)
    }

    @Test func bothGlobalRecordersRequireAModifierExceptOnFunctionKeys() {
        let shift = ShortcutRecordingKeys.modifiers(from: [.shift, .capsLock, .numericPad])
        #expect(shift == .shift)
        #expect(!ShortcutRecordingKeys.allows(nil, modifiers: shift))
        #expect(!ShortcutRecordingKeys.allows(.upArrow, modifiers: [.shift, .function]))
        #expect(ShortcutRecordingKeys.allows(nil, modifiers: [.command, .shift]))
        #expect(ShortcutRecordingKeys.allows(.f1, modifiers: []))
        #expect(ShortcutRecordingKeys.allows(.f35, modifiers: [.shift, .function]))
    }

    @Test func menuMatchingPrefersNestedItemsAndExemptsCurrentAndDefaultEditorKeys() throws {
        let menu = NSMenu()
        let group = menu.addItem(withTitle: "Group", action: nil, keyEquivalent: "")
        let nested = NSMenu()
        group.submenu = nested
        let upper = nested.addItem(withTitle: "Upper", action: nil, keyEquivalent: "S")
        upper.keyEquivalentModifierMask = .command
        let key = EditorKey("s", modifiers: [.command, .shift])
        let editor = ShortcutRecorderField(editorKey: nil)
        #expect(editor.menuItemMatching(key, in: menu) === upper)
        #expect(editor.menuItemMatching(EditorKey("s", modifiers: .command), in: menu) == nil)
        #expect(editor.menuItemMatching(EditorKey("", modifiers: .command), in: menu) == nil)
        editor.editorDefaultKey = key
        #expect(editor.menuItemMatching(key, in: menu) == nil)
        editor.editorDefaultKey = nil
        editor.recordedEditorKey = key
        #expect(editor.menuItemMatching(key, in: menu) == nil)

        let combination = KeyboardShortcuts.Shortcut(.space, modifiers: .control)
        let equivalent = try #require(combination.nsMenuItemKeyEquivalent)
        let first = nested.addItem(withTitle: "First", action: nil, keyEquivalent: equivalent)
        first.keyEquivalentModifierMask = .control
        menu.addItem(withTitle: "Later", action: nil, keyEquivalent: equivalent).keyEquivalentModifierMask = .control
        #expect(ShortcutRecorderField.findMenuItem(matching: combination, in: menu) === first)
    }

    @Test(arguments: [true, false])
    func newDevelopmentDefaultRespectsExistingCustomShortcutOwners(_ customOwnsReplay: Bool) throws {
        let suite = "ShortcutUpgrade-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previous = CaptureShortcut.allCases.filter { $0 != .saveReplay }.map(\.rawValue)
        defaults.set(previous, forKey: "installedDefaultShortcuts")
        let custom = CustomCaptureShortcut(name: "My capture", mode: .area)
        CustomCaptureShortcutStore(defaults: defaults).save(custom)
        let replay = KeyboardShortcuts.Shortcut(.minus, modifiers: [.control, .option, .command])
        let center = HotkeyCenter(profile: .development, defaults: defaults)
        var assigned: [KeyboardShortcuts.Name: AssignedShortcut] = [:]
        if customOwnsReplay { assigned[custom.keyboardShortcutName] = .keys(replay) }
        center.installDefaultShortcutsIfNeeded(assignment: { assigned[$0] }, install: { assigned[$1] = .keys($0) })

        let owner = customOwnsReplay ? custom.keyboardShortcutName : CaptureShortcut.saveReplay.name
        #expect(assigned == [owner: .keys(replay)])
        #expect(defaults.stringArray(forKey: "installedDefaultShortcuts")?.contains("saveReplay") == true)
        #expect(HotkeyCenter(profile: .release, defaults: defaults).defaultShortcut(for: .saveReplay) == nil)

        // A skipped or subsequently cleared default must stay unset on later launches.
        assigned.removeAll()
        center.installDefaultShortcutsIfNeeded(assignment: { assigned[$0] }, install: { assigned[$1] = .keys($0) })
        #expect(assigned.isEmpty)
    }
}
