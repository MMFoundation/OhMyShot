import Foundation

/// Output resolution cap for screen and window recordings. `.native` records at the source's own framebuffer pixels;
/// presets proportionally downscale larger windows or displays into the preset's bounding box without ever upscaling.
public enum RecordingResolution: String, CaseIterable, Identifiable, Codable, Sendable {
    case native
    case p2160
    case p1440
    case p1080
    case p720

    public var id: String { rawValue }

    /// Maximum `(longSide, shortSide)` in pixels for this preset; nil for `.native` (uncapped).
    public var pixelBounds: (longSide: Int, shortSide: Int)? {
        switch self {
        case .native: nil
        case .p2160: (3840, 2160)
        case .p1440: (2560, 1440)
        case .p1080: (1920, 1080)
        case .p720: (1280, 720)
        }
    }

    /// Compact technical tag shown on the recording setup bar ("Original", "4K", "1440p", "1080p", "720p").
    public var shortTag: String {
        switch self {
        case .native: String(localized: "Original", bundle: .module)
        case .p2160: "4K"
        case .p1440: "1440p"
        case .p1080: "1080p"
        case .p720: "720p"
        }
    }

    /// Resolved even pixel dimensions for a source of `sourceWidth` × `sourceHeight`.
    /// Preserves aspect ratio, never upscales past the source, and rounds down to even dimensions >= 2.
    public func resolvedSize(sourceWidth: Int, sourceHeight: Int) -> (width: Int, height: Int) {
        let baseWidth = max(2, sourceWidth - sourceWidth % 2)
        let baseHeight = max(2, sourceHeight - sourceHeight % 2)
        guard let bounds = pixelBounds else { return (baseWidth, baseHeight) }
        let landscape = baseWidth >= baseHeight
        let maxW = landscape ? bounds.longSide : bounds.shortSide
        let maxH = landscape ? bounds.shortSide : bounds.longSide
        let scale = min(1.0, min(Double(maxW) / Double(baseWidth), Double(maxH) / Double(baseHeight)))
        guard scale < 1.0 else { return (baseWidth, baseHeight) }
        let scaledW = Int((Double(baseWidth) * scale).rounded())
        let scaledH = Int((Double(baseHeight) * scale).rounded())
        return (max(2, scaledW - scaledW % 2), max(2, scaledH - scaledH % 2))
    }

    /// Whether this preset actually reduces dimensions below the given native source size (`.native` is always applicable).
    public func isApplicable(toWidth sourceWidth: Int, height sourceHeight: Int) -> Bool {
        guard self != .native else { return true }
        let native = Self.native.resolvedSize(sourceWidth: sourceWidth, sourceHeight: sourceHeight)
        let resolved = resolvedSize(sourceWidth: sourceWidth, sourceHeight: sourceHeight)
        return resolved.width < native.width || resolved.height < native.height
    }

    /// All presets applicable to a source of `sourceWidth` × `sourceHeight` pixels, always starting with `.native`.
    public static func applicableOptions(forWidth sourceWidth: Int, height sourceHeight: Int) -> [RecordingResolution] {
        allCases.filter { $0.isApplicable(toWidth: sourceWidth, height: sourceHeight) }
    }
}
