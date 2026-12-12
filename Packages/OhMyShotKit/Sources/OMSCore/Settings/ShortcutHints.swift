import Foundation

/// When the capture overlay lists the keys that work right then, each with a few words, in a small panel in a corner of
/// the pointer's display (Settings › Capture › Shortcut Hints). Whichever is chosen, ? shows the same keys in full
/// sentences, as VoiceOver's help says them.
public enum ShortcutHints: String, CaseIterable, Codable, Sendable {
    /// From the moment the overlay opens, following what is being chosen: the default, so the keys are found without
    /// knowing that ? lists them.
    case always
    /// Once ? is pressed; ? again shows the keys in full sentences instead, and any other key puts it away.
    case whenAsked
    /// Never: ? shows the keys in full sentences alone.
    case off

    /// Its name in Settings › Capture.
    public var title: String {
        switch self {
        case .always: String(localized: "Always", bundle: .module)
        case .whenAsked: String(localized: "When ? Is Pressed", bundle: .module)
        case .off: String(localized: "Off", bundle: .module)
        }
    }
}
