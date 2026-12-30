import Foundation

/// How the capture overlay's magnifier shows the pixels at the pointer before an area is chosen, in screenshots and
/// Annotate Area. Pick Color, Capture Text, recording, and scrolling keep the magnified lens, but for `off`.
public enum CaptureLoupeStyle: String, CaseIterable, Codable, Sendable {
    /// A round lens centered on the pointer, 15 captured pixels across at 8 pt each, with a grid, its center cell the target:
    /// for placing an edge on the exact pixel.
    case magnified
    /// A rounded square centered on the pointer, `CaptureLoupeSize.pixelsAcross` captured pixels across at 8 pt
    /// each, a cross through its middle leaving the target pixel clear.
    case square
    /// A lens centered on the pointer, the screen in it at its own scale and undimmed, its center cell the target; gone
    /// from the first press until a click with no drag, the crosshair staying.
    case actualSize
    /// No lens and no reading, the system's own crosshair alone. Pick Color keeps the magnified lens.
    case off

    public var title: String {
        switch self {
        case .magnified: String(localized: "Round", bundle: .module)
        case .square: String(localized: "Square", bundle: .module)
        case .actualSize: String(localized: "Actual Size", bundle: .module)
        case .off: String(localized: "Off", bundle: .module)
        }
    }

    /// Whether `CaptureLoupeSize` sizes it.
    public var hasSize: Bool { self == .square || self == .actualSize }
}

/// The size of the square and the actual-size lenses (`CaptureLoupeStyle.hasSize`).
public enum CaptureLoupeSize: String, CaseIterable, Codable, Sendable {
    case small
    case medium
    case large

    /// The actual-size picker's diameter in points; the screen itself stays at its original scale.
    public var diameter: CGFloat {
        switch self {
        case .small: 75
        case .medium: 90
        case .large: 120
        }
    }

    /// Captured pixels across the square lens: odd, so one is in the middle.
    public var pixelsAcross: Int {
        switch self {
        case .small: 11
        case .medium: 15
        case .large: 21
        }
    }

    public var title: String {
        switch self {
        case .small: String(localized: "Small", bundle: .module)
        case .medium: String(localized: "Medium", bundle: .module)
        case .large: String(localized: "Large", bundle: .module)
        }
    }
}
