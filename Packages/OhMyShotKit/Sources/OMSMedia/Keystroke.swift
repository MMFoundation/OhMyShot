import AppKit
import CoreGraphics

/// One key pressed anywhere, as the keystroke display shows it.
public struct Keystroke: Equatable, Sendable {
    /// The key's virtual key code, the same on every keyboard layout.
    public let keyCode: UInt16
    /// Control, Option, Shift, and Command, as they were held.
    public let modifiers: NSEvent.ModifierFlags
    /// What the key types with the modifiers held ("A" with Shift); empty for keys that type nothing.
    public let characters: String
    /// What the key types without them ("a"), which names the key in a shortcut.
    public let keyCharacters: String
    /// Held down and repeating.
    public let isRepeat: Bool

    public init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String, keyCharacters: String, isRepeat: Bool = false) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection([.control, .option, .shift, .command])
        self.characters = characters
        self.keyCharacters = keyCharacters
        self.isRepeat = isRepeat
    }
}
