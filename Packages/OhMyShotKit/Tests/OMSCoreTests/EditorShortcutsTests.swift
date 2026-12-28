import AppKit
import Foundation
import Synchronization
import Testing
@testable import OMSCore

/// The annotation editor's keys as Settings › Shortcuts keeps them: matched as the editor always matched its keys, each
/// key given to one action at a time, kept across launches, and put back by Restore Defaults.
@MainActor
struct EditorShortcutsTests {
    private func key(_ characters: String, ignoring: String? = nil, modifiers: NSEvent.ModifierFlags = [], keyCode: UInt16 = 0) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: ignoring ?? characters, isARepeat: false, keyCode: keyCode
        ))
    }

    @Test func inPlaceBackgroundDoesNotEraseTheWindowEditorBinding() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let binding = EditorKey("B", modifiers: [.command, .shift])
        #expect(EditorShortcuts.isInPlaceBackgroundKey(binding))
        #expect(!EditorShortcuts.isKept(binding))
        #expect(!EditorShortcuts.isInPlaceBackgroundKey(EditorKey("b", modifiers: [.command])))
        let shortcuts = EditorShortcuts(defaults: defaults)
        shortcuts.setKey(binding, for: .arrow)
        #expect(EditorShortcuts(defaults: defaults).action(for: binding) == .arrow)
    }

    @Test func theDefaultsAreTheKeysTheEditorAlwaysHad() {
        let shown = Dictionary(uniqueKeysWithValues: EditorShortcut.allCases.map { ($0, $0.defaultKey.displayString) })
        #expect(shown == [
            .select: "V", .arrow: "A", .line: "L", .rectangle: "R", .ellipse: "O", .pen: "P", .highlighter: "H", .highlightBox: "M",
            .text: "T", .counter: "N", .redact: "B", .spotlight: "S", .magnifier: "Z", .crop: "C", .background: "G",
            .pickColor: "I", .smaller: "[", .larger: "]", .copy: "⌘C", .save: "⌘S",
        ])
        #expect(Set(EditorShortcut.allCases.map(\.defaultKey)).count == EditorShortcut.allCases.count)
        #expect(EditorShortcut.allCases.filter(\.isTool).count == 15)
        #expect(!EditorShortcut.allCases.contains { EditorShortcuts.isKept($0.defaultKey) })
    }

    /// A key on its own is matched by what it types, Shift, Caps Lock, and Option making it as the layout needs; a key
    /// with ⌘ or ⌃ by its character and exactly its modifiers.
    @Test func keysAreMatchedAsTheEditorAlwaysMatchedThem() throws {
        let a = EditorKey("a")
        #expect(try a.matches(key("a")))
        #expect(try a.matches(key("A", modifiers: .shift)))
        #expect(try a.matches(key("A", ignoring: "a", modifiers: .capsLock)))
        #expect(try !a.matches(key("å", ignoring: "a", modifiers: .option)))
        #expect(try !a.matches(key("a", modifiers: .command)))
        let bracket = EditorKey("[")
        #expect(try bracket.matches(key("[")))
        // A layout that types [ with Option, as German's ⌥5.
        #expect(try bracket.matches(key("[", ignoring: "5", modifiers: .option)))
        #expect(try !bracket.matches(key("{", modifiers: .shift)))
        let save = EditorKey("s", modifiers: .command)
        #expect(try save.matches(key("s", modifiers: .command)))
        #expect(try save.matches(key("S", modifiers: [.command, .capsLock])))
        #expect(try !save.matches(key("S", modifiers: [.command, .shift])))
        #expect(try !save.matches(key("s")))
        #expect(try EditorKey("s", modifiers: [.shift, .command]).matches(key("S", modifiers: [.command, .shift])))
        // Shift and Option alone are part of what a key types, never modifiers of their own; Enter is Return.
        #expect(EditorKey("X", modifiers: [.shift, .option]) == EditorKey("x"))
        #expect(try EditorKey(event: key("\u{3}", keyCode: 76)) == EditorKey("\r"))
        // The keys the editor reads by where they are stay themselves whatever they type: Option-Space is Space.
        #expect(try EditorKey(event: key("\u{A0}", ignoring: " ", modifiers: .option, keyCode: 49)) == EditorKey(" "))
        #expect(try EditorKey(event: key("\u{19}", modifiers: .shift, keyCode: 48)) == EditorKey("\t"))
        #expect(try EditorKey(event: key("", ignoring: "´")) == nil)
    }

    @Test func keysShowAsMenusShowThem() {
        #expect(EditorKey("a").displayString == "A")
        #expect(EditorKey("s", modifiers: [.command, .shift]).displayString == "⇧⌘S")
        #expect(EditorKey("k", modifiers: [.option, .control]).displayString == "⌃⌥K")
        #expect(EditorKey("\r").displayString == "↩")
        #expect(EditorKey("\u{F704}").displayString == "F1")
        #expect(EditorKey("\u{F702}", modifiers: .command).displayString == "⌘←")
    }

    @Test func aKeyGivenToOneActionIsTakenFromAnyOtherThatHadIt() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcuts = EditorShortcuts(defaults: defaults)
        #expect(shortcuts.isDefault)
        #expect(try shortcuts.action(for: key("r")) == .rectangle)
        #expect(try shortcuts.action(for: key("c", modifiers: .command)) == .copy)
        #expect(shortcuts.setKey(EditorKey("r"), for: .arrow) == [.rectangle])
        #expect(shortcuts.key(for: .arrow) == EditorKey("r") && shortcuts.key(for: .rectangle) == nil)
        #expect(try shortcuts.action(for: key("R", modifiers: .shift)) == .arrow)
        #expect(try shortcuts.action(for: key("a")) == nil)
        #expect(!shortcuts.isDefault)
        // Given its own key back, an action is as it was; the one its key was taken from stays without one.
        #expect(shortcuts.setKey(EditorKey("a"), for: .arrow).isEmpty)
        #expect(shortcuts.key(for: .arrow) == EditorKey("a") && shortcuts.key(for: .rectangle) == nil)
        shortcuts.setKey(nil, for: .pickColor)
        #expect(shortcuts.key(for: .pickColor) == nil)
        #expect(try shortcuts.action(for: key("i")) == nil)
    }

    @Test func theKeysAreKeptAndRestoredToTheirDefaults() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcuts = EditorShortcuts(defaults: defaults)
        shortcuts.setKey(EditorKey("e"), for: .ellipse)
        shortcuts.setKey(nil, for: .counter)
        shortcuts.setKey(EditorKey("c", modifiers: [.shift, .command]), for: .copy)
        let reopened = EditorShortcuts(defaults: defaults)
        #expect(reopened.key(for: .ellipse) == EditorKey("e"))
        #expect(reopened.key(for: .counter) == nil)
        #expect(reopened.key(for: .copy) == EditorKey("c", modifiers: [.shift, .command]))
        #expect(reopened.key(for: .arrow) == EditorKey("a"))
        reopened.restoreDefaults()
        #expect(reopened.isDefault && reopened.key(for: .counter) == EditorKey("n") && reopened.key(for: .ellipse) == EditorKey("o"))
        #expect(defaults.object(forKey: "annotation.shortcuts") == nil)
        #expect(EditorShortcuts(defaults: defaults).isDefault)
    }

    /// What was kept is read forgivingly: actions it doesn't know are passed over, and two with one key leave it to the
    /// first Settings lists.
    @Test func whatWasKeptIsReadForgivingly() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let stored: [String: EditorKey?] = ["line": EditorKey("a"), "laser": EditorKey("x"), "text": nil]
        defaults.set(try JSONEncoder().encode(stored), forKey: "annotation.shortcuts")
        let shortcuts = EditorShortcuts(defaults: defaults)
        #expect(shortcuts.key(for: .text) == nil && shortcuts.key(for: .line) == EditorKey("a"))
        #expect(shortcuts.action(for: EditorKey("a")) == .arrow && shortcuts.action(for: EditorKey("x")) == nil)
        defaults.set(Data("nonsense".utf8), forKey: "annotation.shortcuts")
        #expect(EditorShortcuts(defaults: defaults).isDefault)
    }

    @Test func everyChangeIsAnnounced() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcuts = EditorShortcuts(defaults: defaults)
        let posts = Mutex(0)
        let observer = NotificationCenter.default.addObserver(forName: EditorShortcuts.didChange, object: shortcuts, queue: nil) { _ in
            posts.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        shortcuts.setKey(EditorKey("e"), for: .ellipse)
        shortcuts.restoreDefaults()
        shortcuts.restoreDefaults()
        #expect(posts.withLock { $0 } == 2)
    }

    /// Return, Escape, Delete, and the arrows whatever is held, Tab, 1 to 9, Q, and the ⌘ keys the canvas answers itself
    /// are the editor's own, each kept for what the editor does with it. Space is an action's to have, alone or with ⌘ or ⌃.
    @Test func theEditorKeepsItsOwnKeys() {
        let kept: [(EditorKey, EditorShortcuts.KeptUse)] = [
            (EditorKey("\r"), .finish), (EditorKey("\r", modifiers: .control), .finish), (EditorKey("\r", modifiers: .command), .insertMark),
            (EditorKey("\r", modifiers: [.shift, .command]), .insertMark), (EditorKey("\u{1b}"), .cancel),
            (EditorKey("\u{1b}", modifiers: .command), .cancel), (EditorKey("\u{7f}"), .delete), (EditorKey("\u{F728}", modifiers: .control), .delete),
            (EditorKey("\u{F702}"), .nudge), (EditorKey("\u{F703}", modifiers: [.shift, .command]), .nudge), (EditorKey("\t"), .selectMark),
            (EditorKey("\u{19}"), .selectMark), (EditorKey("1"), .color), (EditorKey("9"), .color), (EditorKey("q"), .codes),
            (EditorKey("d", modifiers: .command), .duplicate), (EditorKey("]", modifiers: .command), .bringForward),
            (EditorKey("[", modifiers: .command), .sendBackward), (EditorKey("}", modifiers: [.shift, .command]), .bringToFront),
            (EditorKey("[", modifiers: [.shift, .command]), .sendToBack), (EditorKey("=", modifiers: .command), .zoomIn),
            (EditorKey("+", modifiers: [.shift, .command]), .zoomIn), (EditorKey("-", modifiers: .command), .zoomOut),
            (EditorKey("0", modifiers: .command), .zoomToFit), (EditorKey("1", modifiers: .command), .actualSize),
            (EditorKey("e", modifiers: .command), .openInEditor), (EditorKey("p", modifiers: [.shift, .command]), .pin),
            (EditorKey("u", modifiers: [.shift, .command]), .upload),
        ]
        for (key, use) in kept {
            #expect(EditorShortcuts.isKept(key), "\(key.displayString)")
            #expect(EditorShortcuts.keptUse(of: key) == use, "\(key.displayString)")
        }
        let free = [
            EditorKey(" "), EditorKey(" ", modifiers: .control), EditorKey(" ", modifiers: .command), EditorKey(" ", modifiers: [.shift, .command]),
            EditorKey("e"), EditorKey("0"), EditorKey("k", modifiers: .command), EditorKey("c", modifiers: [.shift, .command]),
            EditorKey("f", modifiers: .control), EditorKey("\t", modifiers: .control), EditorKey("2", modifiers: .command),
        ]
        for key in free {
            #expect(!EditorShortcuts.isKept(key), "\(key.displayString)")
            #expect(EditorShortcuts.keptUse(of: key) == nil, "\(key.displayString)")
        }
    }
}
