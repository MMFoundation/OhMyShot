import AppKit
import OMSCore

/// Owns the model and pointer state for drawing an area selection.
struct OverlayRegionSelectionInteraction {
    struct Drag {
        /// Where the pointer is now, in global space, and the highest it went.
        var point: CGPoint
        var top: CGFloat
        /// Space held moves the selection instead of resizing it.
        var spaceHeld = false
        var crossedSelectionThreshold = false
        /// The keys held at the last move or change of keys.
        var modifiers: NSEvent.ModifierFlags = []
    }

    private(set) var selection = SelectionModel(bounds: .zero, pixelsPerPoint: 1)
    private(set) var dragDisplay: DisplayInfo?
    private(set) var drag: Drag?

    var hasActiveDrag: Bool { drag != nil }

    mutating func resetSession() {
        selection = SelectionModel(bounds: .zero, pixelsPerPoint: 1)
        dragDisplay = nil
        drag = nil
    }

    mutating func startSelection(
        on display: DisplayInfo,
        in layout: DisplayLayout,
        purpose: OverlayController.Purpose,
        isAllInOne: Bool,
        lockedAspectRatio: AspectRatio?,
        keptShape: AspectRatio?
    ) {
        let displays = purpose.selectsOnOneDisplay || isAllInOne ? [display] : layout.displays
        selection = SelectionModel(
            bounds: displays.reduce(CGRect.null) { $0.union($1.frame) },
            pixelsPerPoint: displays.map(\.pixelsPerPoint).max() ?? display.pixelsPerPoint,
            displays: displays.map { .init(frame: $0.frame, pixelsPerPoint: $0.pixelsPerPoint) }
        )
        selection.shape = (lockedAspectRatio ?? keptShape)?.value ?? 1
        dragDisplay = display
    }

    mutating func place(
        _ rect: CGRect,
        startingOn display: DisplayInfo,
        in layout: DisplayLayout,
        purpose: OverlayController.Purpose,
        isAllInOne: Bool,
        lockedAspectRatio: AspectRatio?,
        keptShape: AspectRatio?
    ) {
        startSelection(
            on: display,
            in: layout,
            purpose: purpose,
            isAllInOne: isAllInOne,
            lockedAspectRatio: lockedAspectRatio,
            keptShape: keptShape
        )
        selection.begin(at: CGPoint(x: rect.minX, y: rect.maxY))
        selection.drag(to: CGPoint(x: rect.maxX, y: rect.minY))
    }

    mutating func begin(
        on display: DisplayInfo,
        at point: CGPoint,
        usingKeyboard: Bool,
        in layout: DisplayLayout,
        purpose: OverlayController.Purpose,
        isAllInOne: Bool,
        lockedAspectRatio: AspectRatio?,
        keptShape: AspectRatio?
    ) {
        startSelection(
            on: display,
            in: layout,
            purpose: purpose,
            isAllInOne: isAllInOne,
            lockedAspectRatio: lockedAspectRatio,
            keptShape: keptShape
        )
        selection.begin(at: point, usingKeyboard: usingKeyboard)
        drag = Drag(point: point, top: point.y)
    }

    static func modifiers(
        for flags: NSEvent.ModifierFlags,
        purpose: OverlayController.Purpose,
        lockedAspectRatio: AspectRatio?
    ) -> SelectionModel.Modifiers {
        var modifiers: SelectionModel.Modifiers = []
        if flags.contains(.shift) || lockedAspectRatio != nil { modifiers.insert(.square) }
        if flags.contains(.option), purpose != .text { modifiers.insert(.fromCenter) }
        if flags.contains(.command) { modifiers.insert(.unsnapped) }
        return modifiers
    }

    mutating func updateDrag(
        to point: CGPoint,
        modifiers: NSEvent.ModifierFlags,
        selectionModifiers: SelectionModel.Modifiers,
        snapping: TextSnap?
    ) {
        guard var drag else { return }
        drag.modifiers = modifiers
        if drag.spaceHeld {
            selection.move(by: CGVector(dx: point.x - drag.point.x, dy: point.y - drag.point.y))
        } else {
            selection.drag(to: point, modifiers: selectionModifiers, snapping: snapping)
        }
        drag.point = point
        drag.top = max(drag.top, point.y)
        self.drag = drag
    }

    mutating func updateModifiers(
        _ modifiers: NSEvent.ModifierFlags,
        selectionModifiers: SelectionModel.Modifiers,
        snapping: TextSnap?
    ) {
        guard let drag, !drag.spaceHeld else { return }
        self.drag?.modifiers = modifiers
        selection.drag(to: drag.point, modifiers: selectionModifiers, snapping: snapping)
    }

    mutating func markAllInOneDragIfNeeded(isAllInOne: Bool) -> Bool {
        guard isAllInOne, drag?.crossedSelectionThreshold == false, !selection.isTooSmall else { return false }
        drag?.crossedSelectionThreshold = true
        return true
    }

    mutating func nudgeDraggedCorner(
        by pixels: CGVector,
        purpose: OverlayController.Purpose,
        lockedAspectRatio: AspectRatio?
    ) -> Drag? {
        guard let drag, !drag.spaceHeld else { return nil }
        let scale = selection.pixelsPerPoint
        selection.nudge(
            by: CGVector(dx: pixels.dx / scale, dy: -pixels.dy / scale),
            modifiers: Self.modifiers(for: drag.modifiers, purpose: purpose, lockedAspectRatio: lockedAspectRatio)
        )
        return drag
    }

    mutating func setSpaceHeld(_ isHeld: Bool) {
        drag?.spaceHeld = isHeld
    }

    mutating func cancelDrag() {
        drag = nil
    }

    mutating func clearStartingDisplay() {
        dragDisplay = nil
    }

    mutating func resetSelection() {
        selection.reset()
    }

    mutating func resetSelectionAndCancelDrag() {
        selection.reset()
        drag = nil
    }
}
