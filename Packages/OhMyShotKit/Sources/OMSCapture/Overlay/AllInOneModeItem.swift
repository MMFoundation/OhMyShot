import Foundation

/// A mode of the All-In-One bar at the foot of the screen, before an area is chosen, as Settings › Capture › All-In-One ›
/// Customize Toolbar… lists it: its name there (`rawValue`, the same from version to version), its title, and its symbol.
/// In their own order, the bar's until another is chosen. Auto, Area, Window, and Screen, how an area is chosen, aren't
/// among them: they always show, first and in their own order, so the bar always offers a way to capture and shows
/// which way is in hand.
public enum AllInOneModeItem: String, CaseIterable, Sendable {
    case markUp
    case text
    case translate
    case scroll
    case record
    case selfTimer
    case color
    case measure

    /// Its name: its chip's VoiceOver label and hover tag, and its row in Customize Toolbar….
    public var title: String {
        switch self {
        case .markUp: String(localized: "Mark Up", bundle: .module)
        case .text: String(localized: "Text", bundle: .module)
        case .translate: String(localized: "Translate", bundle: .module)
        case .scroll: String(localized: "Scrolling", bundle: .module)
        case .record: String(localized: "Record", bundle: .module)
        case .selfTimer: String(localized: "Self-Timer", bundle: .module)
        case .color: String(localized: "Pick Color", bundle: .module)
        case .measure: String(localized: "Measure", bundle: .module)
        }
    }

    /// Its chip's symbol.
    public var systemImage: String {
        switch self {
        case .markUp: "pencil.and.scribble"
        case .text: "text.viewfinder"
        case .translate: "translate"
        case .scroll: "arrow.up.and.down.text.horizontal"
        case .record: "record.circle"
        case .selfTimer: "timer"
        case .color: "eyedropper"
        case .measure: "ruler"
        }
    }

    /// What its chip does, and its letter, as its hover tag says.
    var help: String {
        switch self {
        case .markUp: String(localized: "Drag over an area to mark it up in place (E)", bundle: .module)
        case .text: String(localized: "Drag over text to copy it (O)", bundle: .module)
        case .translate: String(localized: "Drag over text to translate it (T)", bundle: .module)
        case .scroll: String(localized: "Drag over the part that scrolls to capture all of it (S)", bundle: .module)
        case .record: String(localized: "Drag over an area to record it (R)", bundle: .module)
        case .selfTimer: String(localized: "Capture after a countdown delay (D)", bundle: .module)
        case .color: String(localized: "Pick a color from the screen (I)", bundle: .module)
        case .measure: String(localized: "Point at something to measure it (M)", bundle: .module)
        }
    }

    /// Its chip on the bar.
    var choice: AllInOneBar.Choice {
        switch self {
        case .markUp: .markUp
        case .text: .text
        case .translate: .translate
        case .scroll: .scroll
        case .record: .record
        case .selfTimer: .selfTimer
        case .color: .color
        case .measure: .measure
        }
    }
}
