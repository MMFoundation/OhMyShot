import CoreGraphics
import Foundation

/// How much recent screen activity Instant Replay retains in its rolling hardware-encoded ring buffer.
public enum ReplayDuration: Int, CaseIterable, Identifiable, Codable, Sendable {
    case seconds15 = 15
    case seconds30 = 30
    case minute1 = 60
    case minutes2 = 120
    case minutes3 = 180
    case minutes5 = 300

    public var id: Int { rawValue }

    /// Rolling window duration in seconds.
    public var seconds: TimeInterval { TimeInterval(rawValue) }

    public func limited(to buffer: Self) -> Self {
        rawValue <= buffer.rawValue ? self : buffer
    }

    /// Compact technical label for badges, HUD pills, and quick-slice chips ("15s", "30s", "1m", "2m", "3m", "5m").
    public var shortLabel: String {
        switch self {
        case .seconds15: "15s"
        case .seconds30: "30s"
        case .minute1: "1m"
        case .minutes2: "2m"
        case .minutes3: "3m"
        case .minutes5: "5m"
        }
    }

    /// Human-readable localized label for Settings pickers and menus.
    public var localizedTitle: String {
        switch self {
        case .seconds15: String(localized: "15 seconds", bundle: .module)
        case .seconds30: String(localized: "30 seconds", bundle: .module)
        case .minute1: String(localized: "1 minute", bundle: .module)
        case .minutes2: String(localized: "2 minutes", bundle: .module)
        case .minutes3: String(localized: "3 minutes", bundle: .module)
        case .minutes5: String(localized: "5 minutes", bundle: .module)
        }
    }

    /// Quick-save sub-durations offered inside the Instant Replay Overlay when buffering longer clips.
    public var quickSliceOptions: [ReplayDuration] {
        Self.allCases.filter { $0.rawValue <= rawValue }
    }

    /// Formats an arbitrary clip length in seconds compactly ("15s", "30s", "1m", "1m 15s", "2m").
    public static func formatCompact(seconds: TimeInterval) -> String {
        let total = max(1, Int(seconds.rounded()))
        if total < 60 { return "\(total)s" }
        let minutes = total / 60
        let remainder = total % 60
        return remainder == 0 ? "\(minutes)m" : "\(minutes)m \(remainder)s"
    }
}

/// Where the unobtrusive ShadowPlay-style Instant Replay corner status badge sits while armed.
public enum ReplayHUDPosition: String, CaseIterable, Identifiable, Codable, Sendable {
    case off
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    public var id: String { rawValue }

    /// Whether the on-screen corner indicator is shown while Instant Replay is active.
    public var isVisible: Bool { self != .off }

    /// Localized title for Settings and menus.
    public var localizedTitle: String {
        switch self {
        case .off: String(localized: "Off", bundle: .module)
        case .topLeft: String(localized: "Top Left", bundle: .module)
        case .topRight: String(localized: "Top Right", bundle: .module)
        case .bottomLeft: String(localized: "Bottom Left", bundle: .module)
        case .bottomRight: String(localized: "Bottom Right", bundle: .module)
        }
    }
}

/// Which display(s) Instant Replay buffers continuously in the background.
public enum ReplayTargetMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Automatically follows the display of the frontmost app / pointer, keeping one clean rolling buffer.
    case activeDisplay
    /// Always buffers the primary display.
    case primaryDisplay
    /// Buffers the specific displays chosen in the menu bar / overlay (supports multi-display capture).
    case selectedDisplays

    public var id: String { rawValue }

    /// Localized title for Settings and menus.
    public var localizedTitle: String { String(localized: titleResource) }

    public var titleResource: LocalizedStringResource {
        switch self {
        case .activeDisplay: LocalizedStringResource("Active Display", bundle: .atURL(Bundle.module.bundleURL))
        case .primaryDisplay: LocalizedStringResource("Primary Display", bundle: .atURL(Bundle.module.bundleURL))
        case .selectedDisplays: LocalizedStringResource("Selected Displays", bundle: .atURL(Bundle.module.bundleURL))
        }
    }
}
