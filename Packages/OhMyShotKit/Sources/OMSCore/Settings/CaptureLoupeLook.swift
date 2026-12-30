import CoreGraphics
import Foundation

/// How the capture overlay's magnifier is drawn, and which one Command brings up with the guide lines (Settings › Capture ›
/// Magnifier Style and Guide Lines). Pick Color's lens keeps the standard look.
public struct CaptureLoupeLook: Codable, Equatable, Sendable {
    /// The magnifier while Command shows the guide lines (`CaptureGuideLines.whileCommandHeld`), whatever is chosen for the
    /// rest of the time.
    public var withCommand = CaptureLoupeStyle.square
    public var zoom = Zoom.medium
    public var border = Border.thick
    /// The cross in the square lens and the grid in the round one.
    public var showsLines = true
    /// The capsule with the pixel's position and color.
    public var showsReading = true

    public init() {}

    /// How large the round and the square lens draw each captured pixel.
    public enum Zoom: String, CaseIterable, Codable, Sendable {
        case low, medium, high

        /// Points to a captured pixel: whole, so the lens's lines sit on device pixels.
        public var cell: CGFloat {
            switch self {
            case .low: 4
            case .medium: 8
            case .high: 12
            }
        }

        /// Captured pixels across a lens of about `size` at any zoom: odd, so one is in the middle.
        public func pixelsAcross(_ size: CaptureLoupeSize) -> Int {
            let across = Int(CGFloat(size.pixelsAcross) * Self.medium.cell / cell)
            return across.isMultiple(of: 2) ? across - 1 : across
        }

        public var title: String {
            switch self {
            case .low: String(localized: "Low", bundle: .module)
            case .medium: String(localized: "Medium", bundle: .module)
            case .high: String(localized: "High", bundle: .module)
            }
        }
    }

    public enum Border: String, CaseIterable, Codable, Sendable {
        case none, thin, thick

        public var width: CGFloat {
            switch self {
            case .none: 0
            case .thin: 1
            case .thick: 3
            }
        }

        /// How dark the lens's shadow is, which goes with its border.
        public var shadowOpacity: Float {
            switch self {
            case .none: 0
            case .thin: 0.16
            case .thick: 0.28
            }
        }

        public var title: String {
            switch self {
            case .none: String(localized: "None", bundle: .module)
            case .thin: String(localized: "Thin", bundle: .module)
            case .thick: String(localized: "Thick", bundle: .module)
            }
        }
    }
}
