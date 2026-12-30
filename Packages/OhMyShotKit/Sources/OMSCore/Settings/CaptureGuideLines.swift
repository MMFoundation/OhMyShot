import Foundation

/// When lines through the pointer cross the whole display while an area is chosen, for lining its edges up with what is
/// on screen (Settings › Capture › Guide Lines).
public enum CaptureGuideLines: String, CaseIterable, Codable, Sendable {
    case off
    /// Only while Command is down, which also keeps the edges from snapping.
    case whileCommandHeld
    case always

    public var title: String {
        switch self {
        case .off: String(localized: "Off", bundle: .module)
        case .whileCommandHeld: String(localized: "While ⌘ Is Held", bundle: .module)
        case .always: String(localized: "Always", bundle: .module)
        }
    }
}
