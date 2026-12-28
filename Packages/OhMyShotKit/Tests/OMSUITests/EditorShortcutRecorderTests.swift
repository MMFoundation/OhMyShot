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
        let rectangle = String(localized: "Rectangle", bundle: .module)
        #expect(EditorShortcutsGroup.takenNotice([.rectangle]) == String(localized: "Cleared shortcut from \(rectangle).", bundle: .module))
        // Keep the expected glyphs independent of EditorKey.displayString.
        let notices: [(EditorKey, String.LocalizationValue)] = [
            (EditorKey("\r"), "\("↩") finishes, or edits the selected text."),
            (EditorKey("\r", modifiers: .control), "\("⌃↩") finishes, or edits the selected text."),
            (EditorKey("\r", modifiers: .command), "\("⌘↩") inserts a mark with the tool in hand."),
            (EditorKey("\u{1b}"), "\("⎋") cancels what’s under way, or deselects the marks."),
            (EditorKey("\u{7f}"), "\("⌫") deletes the selected marks."),
            (EditorKey("\u{F728}"), "\("⌦") deletes the selected marks."),
            (EditorKey("\u{F702}", modifiers: .command), "\("⌘←") nudges the selected marks."),
            (EditorKey("\t"), "⇥ selects the next mark, and ⇧⇥ the previous one."),
            (EditorKey("1"), "\("1") picks a color for the marks."),
            (EditorKey("q"), "In place, \("Q") opens the next QR code’s or barcode’s card."),
            (EditorKey("d", modifiers: .command), "\("⌘D") duplicates the selected marks."),
            (EditorKey("]", modifiers: .command), "\("⌘]") brings the selected marks forward."),
            (EditorKey("[", modifiers: .command), "\("⌘[") sends the selected marks backward."),
            (EditorKey("]", modifiers: [.shift, .command]), "\("⇧⌘]") brings the selected marks to the front."),
            (EditorKey("{", modifiers: [.shift, .command]), "\("⇧⌘{") sends the selected marks to the back."),
            (EditorKey("=", modifiers: .command), "\("⌘=") zooms in."),
            (EditorKey("-", modifiers: .command), "\("⌘-") zooms out."),
            (EditorKey("0", modifiers: .command), "\("⌘0") zooms to fit."),
            (EditorKey("1", modifiers: .command), "\("⌘1") zooms to actual size."),
            (EditorKey("e", modifiers: .command), "In place, \("⌘E") opens the marked area in the editor."),
            (EditorKey("p", modifiers: [.shift, .command]), "\("⇧⌘P") pins the picture to the screen."),
            (EditorKey("u", modifiers: [.shift, .command]), "\("⇧⌘U") uploads the picture to the default destination."),
        ]
        for (key, notice) in notices {
            #expect(EditorShortcutsGroup.keptNotice(key) == String(localized: notice, bundle: .module), "\(key.displayString)")
        }
        for key in [EditorKey(" "), EditorKey(" ", modifiers: .control), EditorKey(" ", modifiers: .command), EditorKey("k", modifiers: .command)] {
            #expect(EditorShortcutsGroup.keptNotice(key) == nil, "\(key.displayString)")
        }
    }

    @Test func editorReassignmentWaitsForConsentAndRechecksBothBindings() throws {
        let suite = "EditorReassignment-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = EditorShortcuts(defaults: defaults)
        typealias Change = EditorShortcutsGroup.PendingChange
        let key = EditorShortcut.arrow.defaultKey
        #expect(Change(key, for: .arrow, in: keys, hasInPlaceBackground: true) == nil)
        let proposal = try #require(Change(key, for: .pen, in: keys, hasInPlaceBackground: false))
        #expect(proposal.owners == [.arrow] && proposal.explanation.contains(EditorShortcut.arrow.title))
        // Cancelling leaves the action and existing owner unchanged on disk.
        let untouched = EditorShortcuts(defaults: defaults)
        #expect(untouched.key(for: .pen) == EditorShortcut.pen.defaultKey && untouched.action(for: key) == .arrow)
        keys.setKey(EditorKey("j"), for: .pen)
        #expect(proposal.commit(in: keys) == nil)
        keys.restoreDefaults()
        keys.setKey(key, for: .ellipse)
        #expect(proposal.commit(in: keys) == nil && keys.action(for: key) == .ellipse)
        let accepted = try #require(Change(key, for: .pen, in: keys, hasInPlaceBackground: false))
        #expect(accepted.commit(in: keys) == [.ellipse])
        let reopened = EditorShortcuts(defaults: defaults)
        #expect(reopened.action(for: key) == .pen && reopened.key(for: .ellipse) == nil)

        let background = EditorKey("b", modifiers: [.shift, .command])
        keys.setKey(background, for: .line)
        let combined = try #require(Change(background, for: .text, in: keys, hasInPlaceBackground: true))
        #expect(combined.explanation.contains("⇧⌘B") && combined.explanation.contains(EditorShortcut.line.title))
        #expect(combined.commit(in: keys) == [.line])
    }

    @Test func backgroundWarningOnlyAppliesWhereThePresetCanBeToggled() throws {
        let key = EditorKey("b", modifiers: [.shift, .command])
        let message = try #require(EditorShortcutsGroup.backgroundWarning(for: key, offered: true))
        #expect(message.contains("⇧⌘B"))
        #expect(EditorShortcutsGroup.backgroundWarning(for: key, offered: false) == nil)
        #expect(EditorShortcutsGroup.backgroundWarning(for: EditorKey("b"), offered: true) == nil)
        #expect(EditorShortcutsGroup.backgroundWarning(for: nil, offered: true) == nil)
    }

    /// Each action has a name of its own, and a search for one finds the group.
    @Test func everyActionIsNamedAndFound() {
        let titles = EditorShortcut.allCases.map(\.title)
        #expect(Set(titles).count == titles.count && !titles.contains(""))
        for term in [String(localized: "Highlight Box", bundle: .module), String(localized: "Pick Color from Canvas", bundle: .module)] {
            #expect(SettingsTab.shortcuts.row(matching: term) == EditorShortcutsGroup.title)
        }
        let terms = String(localized: "SEARCH_KEYWORDS_EDITOR_SHORTCUTS", defaultValue: "markup", bundle: .module)
        let keywords = Bundle.module.preferredLocalizations.first == "en" ? ["markup"] : SettingsSearchRow.words(in: terms)
        #expect(keywords.contains { SettingsTab.shortcuts.row(matching: $0) == EditorShortcutsGroup.title })
    }
}
