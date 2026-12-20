import CoreGraphics
import Foundation

/// An in-memory selection may span several displays. Reusing its global points is safe only while
/// exactly those screens still occupy the area. Moving a different, unrelated display is harmless.
public struct CaptureAreaSnapshot: Sendable {
    private let rect: CGRect
    private let displays: [DisplayInfo]

    public init(_ rect: CGRect, in layout: DisplayLayout) {
        self.rect = rect
        displays = layout.displays.filter { !$0.frame.intersection(rect).isEmpty }
    }

    public func area(in layout: DisplayLayout) -> CGRect? {
        guard !displays.isEmpty, layout.displays.filter({ !$0.frame.intersection(rect).isEmpty }) == displays else { return nil }
        return rect
    }
}

/// An area kept for next time (All-In-One's last selection), with the display it was on as it was then. It is
/// offered again only on that display, arranged as it was: after a display goes, moves, or changes resolution, the
/// same points would land somewhere else.
public struct RememberedArea: Codable, Equatable, Sendable {
    /// In AppKit's global space.
    public var area: CGRect
    public var displayID: CGDirectDisplayID
    public var displayFrame: CGRect
    /// Older records have no UUID. Keep the original ID and frame checks for them.
    private var displayUUID: UUID?

    public init(area: CGRect, on display: DisplayInfo) {
        self.area = area
        displayID = display.id
        displayFrame = display.frame
        displayUUID = display.identity?.uuid
    }

    /// The area, while its display is still there and where it was; nil after the arrangement changed.
    public func area(in layout: DisplayLayout) -> CGRect? {
        guard let display = layout.display(id: displayID), display.frame == displayFrame else { return nil }
        if let displayUUID, display.identity?.uuid != displayUUID { return nil }
        let kept = area.intersection(display.frame)
        guard !kept.isNull, kept.width >= 1, kept.height >= 1 else { return nil }
        return kept
    }
}
