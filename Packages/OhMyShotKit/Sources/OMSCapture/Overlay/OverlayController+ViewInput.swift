import AppKit
import OMSCore
import OSLog

extension OverlayController: OverlayViewDelegate {}

extension OverlayController {

    func overlayView(_ view: OverlayView, didPressAt point: CGPoint) {
        beginSelection(on: view, at: point, usingKeyboard: false)
    }

    func overlayView(_ view: OverlayView, didAnchorKeyboardAt point: CGPoint) {
        beginSelection(on: view, at: point, usingKeyboard: true)
    }

    func minimumKeyboardAreaSide(for view: OverlayView) -> CGFloat {
        purpose == .scroll || (isAllInOne && allInOneMode == nil) ? options.overrides.minimumAreaSide(on: view.display) : 0
    }

    private func beginSelection(on view: OverlayView, at point: CGPoint, usingKeyboard: Bool) {
        Log.capture.notice("Selection began at \(NSStringFromPoint(point), privacy: .public) on display \(view.display.id, privacy: .public)")
        automaticWindowSelection.press(at: point, on: view.display, previousPointer: pointer)
        regionSelection.start(
            on: view.display,
            using: regionSelectionContext,
            as: .drag(at: point, usingKeyboard: usingKeyboard)
        )
        pointer = point
        nudged = false
        automaticWindowSelection.showHover()
        showSelection()
        updateCursorVisibility(at: point)
    }

    func overlayView(_ view: OverlayView, didDragTo point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard regionSelection.hasActiveDrag else { return }
        regionSelection.updateDrag(
            to: point,
            modifiers: modifiers,
            selectionModifiers: OverlayRegionSelectionInteraction.modifiers(
                for: modifiers, purpose: purpose, lockedAspectRatio: options.overrides.lockedAspectRatio
            ),
            snapping: dragSnap
        )
        commitRegionDragIfNeeded()
        showSelection()
        showCorner(pointer: point)
    }

    private func commitRegionDragIfNeeded() {
        guard regionSelection.markAllInOneDragIfNeeded(isAllInOne: isAllInOne) else { return }
        windowSnapshotSession.cancelStartupSnapshots()
        pressedWindow = nil
        allInOneSelectedWindows = []
        windowSnapshotSession.clearSelectionSnapshots(controller: self)
        automaticWindowSelection.showHover()
    }

    /// Puts the crosshair and magnifier on the corner being dragged: the pointer, or where the arrow keys moved the
    /// corner to. Drag events reach only the display the press began on, so they follow the corner onto whichever
    /// display it is over. The crosshair is what a color is taken at (C), so the controller's pointer is the corner too.
    private func showCorner(pointer point: CGPoint) {
        let shown = regionSelection.selection.isNudged ? (regionSelection.selection.corner ?? point) : point
        pointer = shown
        nudged = regionSelection.selection.isNudged
        for entry in entries.values {
            entry.view.movePointer(to: shown)
        }
        updateCursorVisibility(at: point)
    }

    func overlayView(_ view: OverlayView, didReleaseWith modifiers: NSEvent.ModifierFlags) {
        guard let drag = regionSelection.drag, let display = regionSelection.dragDisplay else { return }
        regionSelection.cancelDrag()
        let releasedWindow = automaticWindowSelection.release(after: regionSelection.selection)
        let clicked = drag.crossedSelectionThreshold ? nil : releasedWindow
        guard let rect = regionSelection.selection.rect, !regionSelection.selection.isTooSmall else {
            regionSelection.resetSelection()
            completeClickRelease(clicked, on: view, display: display, at: drag.point, modifiers: modifiers)
            return
        }
        allInOneSelectedWindows = []
        automaticWindowSelection.showHover()
        logSelection(rect, from: display, endingAt: drag.point, highest: drag.top)
        select(rect, startingOn: display, modifiers: modifiers)
    }

    private func completeClickRelease(
        _ clicked: HoveredWindow?, on view: OverlayView, display: DisplayInfo, at point: CGPoint,
        modifiers: NSEvent.ModifierFlags
    ) {
        guard let clicked else {
            finishEmptyClick(on: display, at: point)
            return
        }
        if isAllInOne, allInOneMode == nil, purpose == .screenshot, modifiers.contains(.shift) {
            automaticWindowSelection.toggle(clicked.window, on: view)
            automaticWindowSelection.updateHover(at: point)
            showSelection()
            return
        }
        if isAllInOne, allInOneMode == nil, !allInOneSelectedWindows.isEmpty {
            overlayView(
                view, didSelectWindows: selectedWindows(adding: clicked.window), modifiers: modifiers
            )
            return
        }
        automaticWindowSelection.frame(clicked, modifiers: modifiers)
    }

    private func finishEmptyClick(on display: DisplayInfo, at point: CGPoint) {
        showSelection()
        updateCursorVisibility(at: point)
        if purpose == .record { startRecordingSetup(on: display, target: .display) }
        automaticWindowSelection.updateHover(at: point)
    }

    private func selectedWindows(adding target: WindowTarget) -> [WindowTarget] {
        var targets = allInOneSelectedWindows
        if !targets.contains(target) { targets.append(target) }
        return targets
    }

    func overlayView(_ view: OverlayView, didChangeModifiers modifiers: NSEvent.ModifierFlags) {
        guard regionSelection.hasActiveDrag else { return }
        regionSelection.updateModifiers(
            modifiers,
            selectionModifiers: OverlayRegionSelectionInteraction.modifiers(
                for: modifiers, purpose: purpose, lockedAspectRatio: options.overrides.lockedAspectRatio
            ),
            snapping: dragSnap
        )
        commitRegionDragIfNeeded()
        showSelection()
    }

    func overlayView(_ view: OverlayView, didMovePointerTo point: CGPoint) {
        pointerSelectionWasCycled = false
        pointer = point
        nudged = false
        for entry in entries.values {
            entry.view.movePointer(to: point)
        }
        focusDisplay(at: point)
        updateCursorVisibility(at: point)
        automaticWindowSelection.updateHover(at: point)
    }

    func overlayView(_ view: OverlayView, didNudge pixels: CGVector) {
        if regionSelection.hasActiveDrag {
            nudgeDraggedCorner(by: pixels)
            return
        }
        let base = pointer ?? NSEvent.mouseLocation
        let layout = currentLayout
        guard let display = layout.display(at: base) ?? layout.primary else { return }
        let scale = entries[display.id]?.view.frame()?.pixelsPerPoint ?? display.pixelsPerPoint
        // Down is positive in pixels and negative in global space. Onto a neighboring display if there is one
        // that way, else kept on this one: a display holds y below its top edge, so the top row stays in reach.
        var next = CGPoint(x: base.x + pixels.dx / scale, y: base.y - pixels.dy / scale)
        if layout.display(at: next) == nil {
            next = CGPoint(
                x: min(max(next.x, display.frame.minX), display.frame.maxX - 0.5 / scale),
                y: min(max(next.y, display.frame.minY), display.frame.maxY - 0.5 / scale)
            )
        }
        pointer = next
        nudged = true
        // The hidden system pointer goes along, so the mouse's next move carries on from the crosshair
        // instead of throwing the nudge away.
        if presentsPanels, let primary = NSScreen.screens.first {
            CGWarpMouseCursorPosition(CGPoint(x: next.x, y: primary.frame.maxY - next.y))
        }
        for entry in entries.values {
            entry.view.movePointer(to: next)
        }
        focusDisplay(at: next)
        updateCursorVisibility(at: next)
        automaticWindowSelection.updateHover(at: next)
        if let under = layout.display(at: next) { entries[under.id]?.view.announceValue() }
    }

    /// Moves the corner being dragged by whole pixels (down positive) while the pointer stays where it is, so a selection
    /// can be set to the pixel. The corner stays that far from the pointer for the rest of the drag. Shift and Option
    /// keep their say: the shape still holds, and a selection from the center still grows both ways. While Space moves the
    /// selection, no corner is being set.
    private func nudgeDraggedCorner(by pixels: CGVector) {
        guard let drag = regionSelection.nudgeDraggedCorner(
            by: pixels,
            purpose: purpose,
            lockedAspectRatio: options.overrides.lockedAspectRatio
        ) else { return }
        let last = drag.point
        commitRegionDragIfNeeded()
        showSelection()
        showCorner(pointer: last)
        if regionSelection.selection.usesKeyboard, purpose == .text, presentsPanels, let corner = regionSelection.selection.corner {
            CGWarpMouseCursorPosition(currentLayout.flipped(corner))
        }
        // VoiceOver hears the size the corner made.
        let layout = currentLayout
        if let rect = regionSelection.selection.rect, let display = layout.display(at: CGPoint(x: rect.midX, y: rect.minY)) ?? layout.display(at: last) {
            entries[display.id]?.view.announceValue()
        }
    }

    func overlayViewDidResetDrag(_ view: OverlayView) {
        guard regionSelection.hasActiveDrag else { return }
        let wasKeyboardFraming = regionSelection.selection.usesKeyboard
        pressedWindow = nil
        regionSelection.resetSelectionAndCancelDrag()
        showSelection()
        if let pointer {
            if wasKeyboardFraming { focusDisplay(at: pointer) }
            updateCursorVisibility(at: pointer)
            automaticWindowSelection.updateHover(at: pointer)
        }
    }

    func overlayViewDidToggleKeys(_ view: OverlayView) {
        guard !overlayViewDidPutKeysAway(view) else { return }
        let mouse = NSEvent.mouseLocation
        let target = entries.values.first { $0.view.display.frame.contains(mouse) }?.view ?? view
        target.showKeys(view.keyHelp)
    }

    func overlayViewDidPutKeysAway(_ view: OverlayView) -> Bool {
        entries.values.map { $0.view.putKeysAway() }.contains(true)
    }

    func overlayViewDidCancel(_ view: OverlayView) {
        Log.capture.notice("Overlay cancelled with Escape\(self.regionSelection.hasActiveDrag ? " during a drag" : "", privacy: .public)")
        end(.cancelled)
    }
}
