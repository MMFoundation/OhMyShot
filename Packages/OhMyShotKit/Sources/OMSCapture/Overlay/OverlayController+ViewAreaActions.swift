import AppKit
import OMSCore
import OSLog

extension OverlayController {
    func overlayView(_ view: OverlayView, didPressAt point: CGPoint) {
        beginSelection(on: view, at: point, usingKeyboard: false)
    }

    func overlayViewDidRequestSizing(_ view: OverlayView) {
        guard isActive, hasInput, purpose.opensSizeControl(allInOne: isAllInOne), !isAnnotating else { return }
        let at = pointer ?? NSEvent.mouseLocation
        let display: DisplayInfo
        var dragged: CGRect?
        if let began = regionSelection.dragDisplay,
           regionSelection.hasActiveDrag,
           let rect = regionSelection.selection.rect.flatMap({ AreaFrame.fitted($0, in: began.frame) }) {
            // The drag in hand becomes the frame, on the display it began on.
            display = began
            dragged = rect
        } else {
            // Nothing dragged yet (or too little): a start around the crosshair, for the size to be typed.
            display = currentLayout.display(at: at) ?? view.display
        }
        let start = resolvedSizingStart(
            dragged: dragged,
            on: display,
            around: at,
            shiftHeld: regionSelection.drag?.modifiers.contains(.shift) ?? false
        )
        // The press that began the drag may still be down: its moves and its end are no longer the selection's.
        regionSelection.resetSelectionAndCancelDrag()
        showSelection()
        Log.capture.notice("Area framed to size: \(NSStringFromRect(start.area), privacy: .public) on display \(display.id, privacy: .public)")
        startAllInOneSetup(on: display, area: start.area, sizing: true, ratio: start.ratio)
    }

    func overlayViewDidRequestLastArea(_ view: OverlayView) {
        guard isActive, hasInput, !regionSelection.hasActiveDrag, purpose.recallsLastArea, !isAnnotating else {
            NSSound.beep()
            return
        }
        guard let rect = lastArea, let display = startDisplay(of: rect) else {
            NSSound.beep()
            onNotice?(String(localized: "No last area to bring back yet.", bundle: .module))
            return
        }
        switch purpose {
        case .screenshot, .annotate:
            if !startAllInOneSetup(on: display, area: rect, sizing: !isAllInOne, restoring: isAllInOne) {
                NSSound.beep()
            }
        case .record:
            guard let fitted = setupArea(rect, on: display) else {
                NSSound.beep()
                return
            }
            startRecordingSetup(on: display, target: fitted == display.frame ? .display : .area(fitted))
        case .scroll:
            if !startScrollingSetup(on: display, area: rect) {
                NSSound.beep()
            }
        case .text, .color, .measure:
            NSSound.beep()
        }
    }

    /// The area the size control opens on, and the shape it keeps. A drag in hand is framed as it is, free; one dragged
    /// with Shift held was kept to a shape, `kept` or a square, and keeps it. With no drag, an area around `point` is
    /// framed free.
    static func sizingStart(
        dragged: CGRect?, on display: DisplayInfo, around point: CGPoint, shapeLocked: Bool, kept: AspectRatio?
    ) -> (area: CGRect, ratio: AspectRatio?) {
        guard let dragged else { return (AreaFrame.starting(around: point, on: display, keeping: nil), nil) }
        let ratio: AspectRatio? = shapeLocked ? kept ?? .square : nil
        return (AreaFrame.framed(dragged, on: display, keeping: ratio), ratio)
    }

    func overlayViewDidRequestDisplayCapture(_ view: OverlayView) {
        framed = nil
        allInOneSelectedWindows = []
        allInOneCaptureWindows = []
        for entry in entries.values { entry.view.setSelectedWindows([]) }
        if isAllInOne, allInOneMode == nil {
            endAllInOne(.screenshot(nil), view.display.frame, on: view.display)
        } else {
            overlayView(view, didSelect: view.display.frame, modifiers: [])
        }
    }

    func overlayView(_ view: OverlayView, didSelect rect: CGRect, modifiers: NSEvent.ModifierFlags) {
        // All-In-One's Screen (or F) takes the whole display at once; a mode chosen before takes it too.
        if isAllInOne, allInOneMode == nil {
            return endAllInOne(.screenshot(nil), rect, on: view.display)
        }
        select(rect, startingOn: view.display, modifiers: modifiers)
    }

    func overlayView(_ view: OverlayView, didSelectElement rect: CGRect, modifiers: NSEvent.ModifierFlags) {
        if let target = view.hoveredWindow, !validateLiveTargets([target]) { return }
        let targetDisplay = !rect.intersection(view.display.frame).isEmpty ? view.display : (startDisplay(of: rect) ?? view.display)
        select(rect, startingOn: targetDisplay, modifiers: modifiers, scrollingWindowID: view.hoveredWindow?.id)
    }
}
