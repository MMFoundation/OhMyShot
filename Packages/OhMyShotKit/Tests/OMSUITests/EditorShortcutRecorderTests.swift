import AppKit
import Carbon.HIToolbox
import Foundation
import KeyboardShortcuts
import OMSCore
import Testing
@testable import OMSUI

/// Settings › Shortcuts › Annotation Editor: its recorders take a single key as well as a combination, never a
/// double-tap; a key the editor keeps for itself is refused; and the group says what happened under the row.
@MainActor
@Suite(.serialized)
struct EditorShortcutRecorderTests {
    private func keyDown(_ characters: String, keyCode: Int, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 40, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(keyCode)
        ))
    }

    private func flags(_ flags: NSEvent.ModifierFlags, keyCode: Int, timestamp: TimeInterval) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: timestamp, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(keyCode)
        ))
    }

    @Test func theRecorderTakesASingleKeyAndRefusesTheEditorsOwn() throws {
        let savedEnabled = KeyboardShortcuts.isEnabled
        defer {
            KeyboardShortcuts.isEnabled = savedEnabled
            ModifierDoubleTapMonitor.isPausedForRecording = false
        }
        var recorded: [EditorKey?] = []
        let recorder = ShortcutRecorderField(editorKey: EditorShortcut.arrow.defaultKey) { recorded.append($0) }
        recorder.locale = Locale(identifier: "en")
        recorder.acceptsEditorKey = { !EditorShortcuts.isKept($0) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView?.addSubview(recorder)
        #expect(recorder.stringValue == "A")

        // A letter on its own, with Shift as typed.
        #expect(window.makeFirstResponder(recorder))
        _ = recorder.processRecordingEvent(try keyDown("E", keyCode: kVK_ANSI_E, modifiers: .shift))
        #expect(recorded == [EditorKey("e")])
        #expect(recorder.stringValue == "E" && recorder.recordedEditorKey == EditorKey("e"))
        #expect(KeyboardShortcuts.isEnabled == savedEnabled)

        // A modifier tapped twice is no editor key: the recorder waits on for a key.
        #expect(window.makeFirstResponder(recorder))
        _ = recorder.processRecordingEvent(try flags(.command, keyCode: 55, timestamp: 20.00))
        _ = recorder.processRecordingEvent(try flags([], keyCode: 55, timestamp: 20.06))
        _ = recorder.processRecordingEvent(try flags(.command, keyCode: 55, timestamp: 20.14))
        _ = recorder.processRecordingEvent(try flags([], keyCode: 55, timestamp: 20.20))
        #expect(recorded.count == 1)
        _ = recorder.processRecordingEvent(try keyDown("j", keyCode: kVK_ANSI_J, modifiers: [.control, .option, .command]))
        #expect(recorded.last == EditorKey("j", modifiers: [.control, .option, .command]))
        #expect(recorder.stringValue == "⌃⌥⌘J")

        // 1 chooses a color in the editor: refused, the key left as it was.
        #expect(window.makeFirstResponder(recorder))
        _ = recorder.processRecordingEvent(try keyDown("1", keyCode: kVK_ANSI_1))
        #expect(recorded.count == 2 && recorder.stringValue == "⌃⌥⌘J")
        // Space is an action's to have, and Option-Space is Space, whatever it types.
        #expect(window.makeFirstResponder(recorder))
        _ = recorder.processRecordingEvent(try keyDown("\u{A0}", keyCode: kVK_Space, modifiers: .option))
        #expect(recorded.count == 3 && recorded.last == EditorKey(" ") && recorder.stringValue == "␣")

        // Delete clears it; Escape leaves it.
        #expect(window.makeFirstResponder(recorder))
        _ = recorder.processRecordingEvent(try keyDown("\u{1B}", keyCode: kVK_Escape))
        #expect(recorded.count == 3 && recorder.stringValue == "␣")
        #expect(window.makeFirstResponder(recorder))
        _ = recorder.processRecordingEvent(try keyDown("\u{7F}", keyCode: kVK_Delete))
        #expect(recorded.last == .some(nil) && recorder.recordedEditorKey == nil && recorder.stringValue.isEmpty)
        recorder.endRecording()
    }

    /// A key taken from another action names the action; a key the editor keeps says what the editor does with it, and
    /// Space, alone or with ⌘ or ⌃, is no longer one of those.
    @Test func theGroupSaysWhatHappenedToAKey() {
        #expect(EditorShortcutsGroup.takenNotice([]) == nil)
        #expect(EditorShortcutsGroup.takenNotice([.rectangle]) == "Cleared shortcut from Rectangle.")
        let notices: [(EditorKey, String)] = [
            (EditorKey("\r"), "↩ finishes, or edits the selected text."),
            (EditorKey("\r", modifiers: .control), "⌃↩ finishes, or edits the selected text."),
            (EditorKey("\r", modifiers: .command), "⌘↩ inserts a mark with the tool in hand."),
            (EditorKey("\u{1b}"), "⎋ cancels what’s under way, or deselects the marks."),
            (EditorKey("\u{7f}"), "⌫ deletes the selected marks."),
            (EditorKey("\u{F728}"), "⌦ deletes the selected marks."),
            (EditorKey("\u{F702}", modifiers: .command), "⌘← nudges the selected marks."),
            (EditorKey("\t"), "⇥ selects the next mark, and ⇧⇥ the previous one."),
            (EditorKey("1"), "1 picks a color for the marks."),
            (EditorKey("q"), "In place, Q opens the next QR code’s or barcode’s card."),
            (EditorKey("d", modifiers: .command), "⌘D duplicates the selected marks."),
            (EditorKey("]", modifiers: .command), "⌘] brings the selected marks forward."),
            (EditorKey("[", modifiers: .command), "⌘[ sends the selected marks backward."),
            (EditorKey("]", modifiers: [.shift, .command]), "⇧⌘] brings the selected marks to the front."),
            (EditorKey("{", modifiers: [.shift, .command]), "⇧⌘{ sends the selected marks to the back."),
            (EditorKey("=", modifiers: .command), "⌘= zooms in."),
            (EditorKey("-", modifiers: .command), "⌘- zooms out."),
            (EditorKey("0", modifiers: .command), "⌘0 zooms to fit."),
            (EditorKey("1", modifiers: .command), "⌘1 zooms to actual size."),
            (EditorKey("e", modifiers: .command), "In place, ⌘E opens the marked area in the editor."),
            (EditorKey("p", modifiers: [.shift, .command]), "⇧⌘P pins the picture to the screen."),
            (EditorKey("u", modifiers: [.shift, .command]), "⇧⌘U uploads the picture to the default destination."),
        ]
        for (key, notice) in notices {
            #expect(EditorShortcutsGroup.keptNotice(key) == notice, "\(key.displayString)")
        }
        for key in [EditorKey(" "), EditorKey(" ", modifiers: .control), EditorKey(" ", modifiers: .command), EditorKey("k", modifiers: .command)] {
            #expect(EditorShortcutsGroup.keptNotice(key) == nil, "\(key.displayString)")
        }
    }

    /// Each action has a name of its own, and a search for one finds the group.
    @Test func everyActionIsNamedAndFound() {
        let titles = EditorShortcut.allCases.map(\.title)
        #expect(Set(titles).count == titles.count && !titles.contains(""))
        #expect(SettingsTab.shortcuts.row(matching: "Highlight Box") == EditorShortcutsGroup.title)
        #expect(SettingsTab.shortcuts.row(matching: "Pick Color from Canvas") == EditorShortcutsGroup.title)
        #expect(SettingsTab.shortcuts.row(matching: "markup") == EditorShortcutsGroup.title)
    }
}
