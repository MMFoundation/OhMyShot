import AppKit
import Foundation
import Observation

/// A key of the annotation editor, as Settings › Shortcuts records it and the editor matches it. With neither ⌘ nor
/// ⌃ it is the character the key types, with whatever Shift and Option the keyboard layout needs to type it: a letter
/// is the same with Shift or Caps Lock, and [ is [ on a layout that types it with Option, as the editor's keys always
/// were. With ⌘ or ⌃ it is a character and exactly the modifiers held, as a menu item's key equivalent.
public struct EditorKey: Hashable, Codable, Sendable {
    /// The character, lowercased: "a", "[", or "\r" for Return and Enter alike.
    public let character: String
    private let modifierFlags: UInt

    /// None for a typed character; else ⌘ or ⌃, with any of ⌥ and ⇧.
    public var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifierFlags) }

    /// The modifiers a key is matched by. ⌥ and ⇧ count only beside ⌘ or ⌃; alone they are part of what is typed.
    private static let matched: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

    public init(_ character: String, modifiers: NSEvent.ModifierFlags = []) {
        let held = modifiers.intersection(Self.matched)
        self.character = character == "\u{3}" ? "\r" : character.lowercased()
        modifierFlags = held.isDisjoint(with: [.command, .control]) ? 0 : held.rawValue
    }

    /// The key `event` presses; nil for a key that types nothing, as a dead key does. The keys the editor reads by where
    /// they are on the keyboard are themselves whatever they type, so that Option-Space is Space.
    public init?(event: NSEvent) {
        guard event.type == .keyDown || event.type == .keyUp else { return nil }
        let held = event.modifierFlags.intersection(Self.matched)
        let typed = Self.placed[event.keyCode]
            ?? (held.isDisjoint(with: [.command, .control]) ? event.characters : event.charactersIgnoringModifiers)
        guard let typed, !typed.isEmpty else { return nil }
        self.init(typed, modifiers: held)
    }

    /// Space, Return, Enter, Tab, Escape, Delete, Forward Delete, and the arrows by their key codes, as each types alone.
    private static let placed: [UInt16: String] = [
        49: " ", 36: "\r", 76: "\r", 48: "\t", 53: "\u{1b}", 51: "\u{7f}", 117: "\u{F728}",
        123: "\u{F702}", 124: "\u{F703}", 125: "\u{F701}", 126: "\u{F700}",
    ]

    /// Whether `event` presses this key.
    public func matches(_ event: NSEvent) -> Bool {
        EditorKey(event: event) == self
    }

    /// As tags, menus, and Settings show it: "A", "[", "⇧⌘S", "↩".
    public var displayString: String {
        KeystrokeCaption.modifierSymbols(modifiers) + Self.name(of: character)
    }

    private static func name(of character: String) -> String {
        switch character {
        case "\r": return "↩"
        case "\t": return "⇥"
        case " ": return "␣"
        case "\u{7f}": return "⌫"
        case "\u{1b}": return "⎋"
        default: break
        }
        if character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first {
            switch scalar.value {
            case 0xF700: return "↑"
            case 0xF701: return "↓"
            case 0xF702: return "←"
            case 0xF703: return "→"
            case 0xF704...0xF726: return "F\(scalar.value - 0xF703)"
            case 0xF728: return "⌦"
            case 0xF729: return "↖"
            case 0xF72B: return "↘"
            case 0xF72C: return "⇞"
            case 0xF72D: return "⇟"
            default: break
            }
        }
        let upper = character.uppercased()
        return upper.count == 1 ? upper : character
    }
}

/// What Settings › Shortcuts gives the annotation editor's keys to, in place and in its window: the tools, by the
/// editor's own raw values for them, then the editing actions the editor has keys for, in the order Settings lists them.
public enum EditorShortcut: String, CaseIterable, Codable, Sendable {
    case select
    case arrow
    case line
    case rectangle
    case ellipse
    case pen
    case highlighter
    case highlightBox
    case text
    case counter
    case redact
    case spotlight
    case magnifier
    case crop
    case background
    /// The eyedropper, picking a color from the picture.
    case pickColor
    /// A step down the style capsule's sizes for the selected marks or the tool in hand: a width, or for text a type size.
    case smaller
    /// A step up them.
    case larger
    /// Copies the current picture. In-place Mark Up finishes, and the editor closes if requested in Settings.
    case copy
    /// The picture saved to the export folder.
    case save

    /// Whether it picks a tool rather than doing something.
    public var isTool: Bool {
        switch self {
        case .select, .arrow, .line, .rectangle, .ellipse, .pen, .highlighter, .highlightBox, .text, .counter, .redact,
             .spotlight, .magnifier, .crop, .background: true
        case .pickColor, .smaller, .larger, .copy, .save: false
        }
    }

    /// Its key until Settings changes it: the editor's keys as they have always been, the tools' as in CleanShot where
    /// they agree.
    public var defaultKey: EditorKey {
        switch self {
        case .select: EditorKey("v")
        case .arrow: EditorKey("a")
        case .line: EditorKey("l")
        case .rectangle: EditorKey("r")
        case .ellipse: EditorKey("o")
        case .pen: EditorKey("p")
        case .highlighter: EditorKey("h")
        case .highlightBox: EditorKey("m")
        case .text: EditorKey("t")
        case .counter: EditorKey("n")
        case .redact: EditorKey("b")
        case .spotlight: EditorKey("s")
        case .magnifier: EditorKey("z")
        case .crop: EditorKey("c")
        case .background: EditorKey("g")
        case .pickColor: EditorKey("i")
        case .smaller: EditorKey("[")
        case .larger: EditorKey("]")
        case .copy: EditorKey("c", modifiers: .command)
        case .save: EditorKey("s", modifiers: .command)
        }
    }
}

/// The annotation editor's keys: each action's default, with what Settings › Shortcuts changed over it, kept in the user
/// defaults. A key belongs to one action at most: given to one, it is taken from any other that had it.
@MainActor
@Observable
public final class EditorShortcuts {
    public static let shared = EditorShortcuts()

    /// Posted after any change, by whichever store changed, for views that show the keys without observing them.
    public static let didChange = Notification.Name("OhMyShot.EditorShortcutsDidChange")

    /// The actions whose key isn't their default, nil for one whose key was cleared.
    private var changes: [EditorShortcut: EditorKey?]
    @ObservationIgnored private var actions: [EditorKey: EditorShortcut] = [:]
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "annotation.shortcuts"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: EditorKey?].self, from: $0) } ?? [:]
        var changes: [EditorShortcut: EditorKey?] = [:]
        for (name, key) in stored {
            guard let action = EditorShortcut(rawValue: name), key != action.defaultKey else { continue }
            changes.updateValue(key, forKey: action)
        }
        self.changes = changes
        rebuild()
    }

    /// The key `action` has now; nil once it was cleared.
    public func key(for action: EditorShortcut) -> EditorKey? {
        if let changed = changes[action] { return changed }
        return action.defaultKey
    }

    /// The action `event` presses: the one way from a key to the editor's tools and actions, for every surface that
    /// answers the editor's keys.
    public func action(for event: NSEvent) -> EditorShortcut? {
        EditorKey(event: event).flatMap(action(for:))
    }

    /// The action that has `key`.
    public func action(for key: EditorKey) -> EditorShortcut? {
        actions[key]
    }

    /// Whether every action has its default key.
    public var isDefault: Bool { changes.isEmpty }

    /// Gives `action` `key`, or clears its key with nil. Returns the actions the key was taken from.
    @discardableResult
    public func setKey(_ key: EditorKey?, for action: EditorShortcut) -> [EditorShortcut] {
        var taken: [EditorShortcut] = []
        if let key {
            for other in EditorShortcut.allCases where other != action && self.key(for: other) == key {
                change(other, to: nil)
                taken.append(other)
            }
        }
        change(action, to: key)
        save()
        return taken
    }

    /// Every action's key back to its default.
    public func restoreDefaults() {
        guard !changes.isEmpty else { return }
        changes = [:]
        save()
    }

    /// What the editor does with a key it keeps for itself, in place or in its window, for Settings to say when it
    /// refuses the key.
    public enum KeptUse: Sendable {
        /// Return and Enter: a crop or a background done, the selected text opened to edit, or the picture copied and
        /// the editor finished.
        case finish
        /// Return with ⌘: a mark of the tool in hand, inserted where the keyboard placed it.
        case insertMark
        /// Escape: what is under way cancelled, or the selected marks let go.
        case cancel
        case delete
        /// The arrows: the selected marks moved a point, ten with Shift.
        case nudge
        /// Tab and Shift-Tab: the next or the previous mark picked up.
        case selectMark
        /// 1 to 9: the style capsule's colors.
        case color
        /// Q in place: the next code's card.
        case codes
        case duplicate
        case bringForward
        case sendBackward
        case bringToFront
        case sendToBack
        case zoomIn
        case zoomOut
        case zoomToFit
        case actualSize
        /// ⌘E in place.
        case openInEditor
        case pin
        case upload
    }

    /// Contextual only. A window editor or an in-place selection without a preset may still use this binding.
    public nonisolated static func isInPlaceBackgroundKey(_ key: EditorKey) -> Bool {
        key == EditorKey("b", modifiers: [.shift, .command])
    }

    /// Whether the editor keeps `key` for something Settings doesn't change, so that no action can have it: Return and
    /// Enter, Escape, Delete, and the arrows with any modifiers; Tab and Shift-Tab; 1 to 9 for the colors; Q for a
    /// selection's codes in place; and the ⌘ keys the canvas answers itself, for duplicating and arranging marks, for
    /// zoom, ⌘Return, and in place Open in Editor, Pin, and Upload. Space is not kept, alone or with ⌘ or ⌃: alone, given
    /// to an action, it does it when let go, and held for a drag it still moves around the picture, or in place the
    /// selection; with ⌘ or ⌃ it does its action as it is pressed, as any such key. The menu bar's keys are checked as it
    /// has them.
    public nonisolated static func isKept(_ key: EditorKey) -> Bool {
        keptUse(of: key) != nil
    }

    /// What the editor keeps `key` for; nil for a key it doesn't keep.
    public nonisolated static func keptUse(of key: EditorKey) -> KeptUse? {
        if key.character == "\r", key.modifiers.contains(.command) { return .insertMark }
        return keptCharacters[key.character] ?? keptKeys[key]
    }

    /// Kept whatever modifiers are held.
    private nonisolated static let keptCharacters: [String: KeptUse] = [
        "\r": .finish, "\u{1b}": .cancel, "\u{7f}": .delete, "\u{F728}": .delete,
        "\u{F700}": .nudge, "\u{F701}": .nudge, "\u{F702}": .nudge, "\u{F703}": .nudge,
    ]

    private nonisolated static let keptKeys: [EditorKey: KeptUse] = {
        var kept: [EditorKey: KeptUse] = [EditorKey("\t"): .selectMark, EditorKey("\u{19}"): .selectMark, EditorKey("q"): .codes]
        for digit in 1...9 { kept[EditorKey(String(digit))] = .color }
        let command: [String: KeptUse] = [
            "d": .duplicate, "[": .sendBackward, "]": .bringForward, "=": .zoomIn, "+": .zoomIn, "-": .zoomOut, "0": .zoomToFit,
            "1": .actualSize, "e": .openInEditor,
        ]
        let shiftCommand: [String: KeptUse] = [
            "[": .sendToBack, "{": .sendToBack, "]": .bringToFront, "}": .bringToFront, "=": .zoomIn, "+": .zoomIn, "-": .zoomOut,
            "p": .pin, "u": .upload,
        ]
        for (character, use) in command { kept[EditorKey(character, modifiers: .command)] = use }
        for (character, use) in shiftCommand { kept[EditorKey(character, modifiers: [.shift, .command])] = use }
        return kept
    }()

    private func change(_ action: EditorShortcut, to key: EditorKey?) {
        if key == action.defaultKey {
            changes[action] = nil
        } else {
            changes.updateValue(key, forKey: action)
        }
    }

    private func rebuild() {
        var actions: [EditorKey: EditorShortcut] = [:]
        for action in EditorShortcut.allCases {
            if let key = key(for: action), actions[key] == nil { actions[key] = action }
        }
        self.actions = actions
    }

    private func save() {
        rebuild()
        let stored = Dictionary(uniqueKeysWithValues: changes.map { ($0.key.rawValue, $0.value) })
        if stored.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: Self.key)
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
