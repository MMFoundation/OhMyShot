import AppKit
import OMSCore
import OMSDesign
import OSLog

extension OverlayController: OverlayViewDelegate {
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
            showSelection()
            updateCursorVisibility(at: point)
            if purpose == .record { startRecordingSetup(on: display, target: .display) }
            automaticWindowSelection.updateHover(at: point)
            return
        }
        if isAllInOne, allInOneMode == nil, purpose == .screenshot, modifiers.contains(.shift) {
            automaticWindowSelection.toggle(clicked.window, on: view)
            automaticWindowSelection.updateHover(at: point)
            showSelection()
            return
        }
        if isAllInOne, allInOneMode == nil, !allInOneSelectedWindows.isEmpty {
            var targets = allInOneSelectedWindows
            if !targets.contains(clicked.window) { targets.append(clicked.window) }
            overlayView(view, didSelectWindows: targets, modifiers: modifiers)
            return
        }
        automaticWindowSelection.frame(clicked, modifiers: modifiers)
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

    func overlayView(_ view: OverlayView, didPickColorAt point: CGPoint, modifiers: NSEvent.ModifierFlags, keyboard: Bool) {
        // After the arrow keys the crosshair says where the color is.
        let location = nudged ? (pointer ?? point) : point
        guard isActive, let display = currentLayout.display(at: location), let color = entries[display.id]?.view.color(at: location) else { return }
        Log.capture.notice("Picked \(color.hex, privacy: .public) (\(color.displayP3, privacy: .public)\(color.isInSRGB ? "" : ", outside sRGB", privacy: .public)) at \(NSStringFromPoint(location), privacy: .public)")
        end(.color(color, at: location, display: display, modifiers: modifiers, keyboard: keyboard))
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

    func overlayView(_ view: OverlayView, didCopyMeasurement text: String, ending: Bool) {
        onCopyMeasurement?(text, pointer ?? NSEvent.mouseLocation, ending)
        if ending { end(.cancelled) }
    }

    func overlayView(_ view: OverlayView, didChangeColorFormat format: ColorFormat) {
        guard isActive, purpose == .color else { return }
        colorFormat = format
        for entry in entries.values {
            entry.view.setColorFormat(format)
        }
        onColorFormatChange?(format)
    }

    func overlayView(_ view: OverlayView, didChangeSelfTimerDelay seconds: Int) {
        guard isActive, currentSelfTimerDelay != nil else { return }
        let clamped = max(seconds, 1)
        currentSelfTimerDelay = clamped
        options.selfTimerDelay = clamped
        for entry in entries.values {
            entry.view.setSelfTimerDelay(clamped)
        }
        onSelfTimerDelayChange?(clamped)
    }

    func overlayView(_ view: OverlayView, didChangeSelectedWindows targets: [WindowTarget]) {
        selectedWindows = targets
        for entry in entries.values where entry.view !== view {
            entry.view.setSelectedWindows(targets)
        }
    }

    func overlayView(_ view: OverlayView, didCaptureMeasurement measurement: RulerMeasurement, of frame: CapturedFrame) {
        // The overlay goes first, so the screen comes back at once; the capture is kept after. Ending the session lets
        // its handlers go, so this one is held first.
        let capture = onCaptureMeasurement
        end(.cancelled)
        capture?(frame, measurement)
    }

    func overlayView(_ view: OverlayView, didChangeUnit unit: MeasureUnit) {
        measureUnit = unit
        for entry in entries.values {
            entry.view.setMeasureUnit(unit, announce: entry.view === view)
        }
        onMeasureUnitChange?(unit)
    }

    func overlayView(_ view: OverlayView, didChangeTolerance tolerance: MeasureTolerance) {
        guard isActive, purpose == .measure else { return }
        measureTolerance = tolerance
        for entry in entries.values {
            entry.view.setMeasureTolerance(tolerance, announce: entry.view === view)
        }
        onMeasureToleranceChange?(tolerance)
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

    func overlayView(_ view: OverlayView, didPressSpace isRepeat: Bool) {
        if regionSelection.hasActiveDrag {
            regionSelection.setSpaceHeld(true)
        } else if !isRepeat {
            if isAllInOne, view.mode == .area {
                setAllInOneSelection(areaOnly: !allInOneAreaOnly, purpose: allInOneMode, from: view)
            } else {
                overlayView(view, didSwitchTo: view.mode == .area ? .window : .area)
            }
        }
    }

    func overlayViewDidReleaseSpace(_ view: OverlayView) {
        regionSelection.setSpaceHeld(false)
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

    func overlayView(_ view: OverlayView, didChooseMode choice: AllInOneChoice) {
        if case .screenshot = choice {
            setAllInOneSelection(areaOnly: true, purpose: nil, from: view, returnsToArea: true)
        } else {
            setAllInOneSelection(areaOnly: allInOneAreaOnly, purpose: choice == allInOneMode ? nil : choice, from: view)
        }
    }

    func overlayViewDidRequestAutomaticSelection(_ view: OverlayView) {
        setAllInOneSelection(areaOnly: false, purpose: allInOneMode, from: view, returnsToArea: true)
    }

    private func setAllInOneSelection(
        areaOnly: Bool, purpose next: AllInOneChoice?, from view: OverlayView, returnsToArea: Bool = false
    ) {
        guard isAllInOne, !regionSelection.hasActiveDrag else { return }
        let leavesWindowMode = returnsToArea && view.mode == .window
        guard leavesWindowMode || areaOnly != allInOneAreaOnly || next != allInOneMode else { return }
        allInOneAreaOnly = areaOnly
        pointerSelectionWasCycled = false
        allInOneSelectedWindows = []
        windowSnapshotSession.cancelStartupSnapshots()
        allInOneCaptureWindows = []
        windowSnapshotSession.clearSelectionSnapshots(controller: self)
        for entry in entries.values { entry.view.setSelectedWindows([]) }
        allInOneMode = next
        refreshAllInOneWindowSelection(leavingWindowMode: leavesWindowMode)
        if leavesWindowMode { overlayView(view, didSwitchTo: .area) }
        let mark = next.flatMap(AllInOneBar.Choice.init(purpose:))
        for entry in entries.values { entry.view.markPurpose(mark) }
        loadHoverWindows()
        automaticWindowSelection.updateHover(at: pointer ?? NSEvent.mouseLocation)
        VoiceOver.announce(allInOneSelectionAnnouncement, from: view)
    }

    private func refreshAllInOneWindowSelection(leavingWindowMode: Bool) {
        guard !leavingWindowMode, entries.values.contains(where: { $0.view.mode == .window }) else { return }
        windows = windowSelectionTargets(in: currentLayout)
        for entry in entries.values where entry.view.mode == .window {
            entry.view.switchMode(to: .window, windows: windows)
            if windowCaptureScene?.targets.contains(where: \.isFocusSensitive) == true {
                showPreservedTransientWindows(on: entry.view)
            }
        }
    }

    private var allInOneSelectionAnnouncement: String {
        switch allInOneMode {
        case nil where allInOneAreaOnly: String(localized: "Area only. Press Space or click Auto for automatic selection.", bundle: .module)
        case .text?: String(localized: "Text. Drag over text to copy it.", bundle: .module)
        case .scroll?: String(localized: "Scrolling capture. Drag over the part that scrolls.", bundle: .module)
        case .record?: String(localized: "Record. Drag over an area to record it.", bundle: .module)
        case .screenshot?, nil: String(localized: "Capture. Click a window or drag over an area, then choose what to do with it.", bundle: .module)
        }
    }

    func overlayViewDidRequestMeasure(_ view: OverlayView) {
        guard isAllInOne, !regionSelection.hasActiveDrag else { return }
        turnToMeasure()
    }

    /// All-In-One's Measure: the session measures from here on, in place, so no second session takes the keyboard back
    /// and the screen stays as it was frozen (a live one holds still as the magnifier showed it, since the ruler reads
    /// that frame). Whatever the next area was for is let go, with the bar, the highlighted window, and any text found
    /// to snap to; Escape, Return, and C end the session as they end Measure's.
    private func turnToMeasure() {
        onWillMeasure?()
        purpose = .measure
        options.allInOne = nil
        windowSnapshotSession.clearSelectionSnapshots(controller: self)
        automaticWindowSelection.closePointerHitTester()
        pointerSelectionWasCycled = false
        windowSnapshotSession.close()
        allInOneMode = nil
        regionSelection.resetSession()
        automaticWindowSelection.clearCandidates()
        allInOneSelectedWindows = []
        allInOneCaptureWindows = []
        selectedWindows = []
        framed = nil
        textSnapSession.cancel()
        let point = pointer ?? NSEvent.mouseLocation
        for entry in entries.values {
            entry.view.turnToMeasure(
                pointer: point, colorFormat: colorFormat, unit: measureUnit, tolerance: measureTolerance, snapsToContent: measureSnapsToContent
            )
        }
        giveKeyboard(to: currentLayout.display(at: point))
        updateCursorVisibility(at: point)
        Log.capture.notice("All-In-One turned to Measure")
        if let display = currentLayout.display(at: point), let view = entries[display.id]?.view {
            VoiceOver.announce(announcement, from: view)
        }
    }

    func overlayViewDidRequestWindowPicker(_ view: OverlayView) {
        guard isActive, windowPicker == nil, !regionSelection.hasActiveDrag, !isAnnotating,
              purpose == .screenshot || purpose == .record else { return }
        if allInOneMode == .text || allInOneMode == .scroll {
            overlayView(view, didSwitchTo: .window)
            return
        }
        noteCaptureMethod(.window)
        showWindowPicker(on: view.display, returningTo: view.mode == .area ? .area : .window)
    }

    /// Tells how Capture Area was left, for it to open that way next time: only a session begun to remember it, which
    /// is a plain Capture Area's (never All-In-One's, whose Auto already points at windows and areas both).
    private func noteCaptureMethod(_ method: CaptureMethod) {
        guard options.remembersMethod, !isAllInOne, purpose == .screenshot else { return }
        onCaptureMethodChange?(method)
    }

    func showWindowPicker(on display: DisplayInfo, returningTo mode: Mode? = nil) {
        windowPickerSession.show(on: display, returningTo: mode)
    }

    func presentWindowPicker(_ picker: WindowPickerController, on display: DisplayInfo) {
        windowPicker = picker
        // Choosing an off-Space window needs no screen-sized overlay and no frame over the wrong app.
        cursorVisibility.end()
        if presentsPanels { NSCursor.arrow.set() }
        for entry in entries.values {
            entry.panel.orderOut(nil)
            entry.view.clear()
        }
        frameLeases.removeAll()
        textSnapSession.cancel()
        if presentsPanels { picker.show(on: display) }
    }

    func configureWindowPickerReturn(_ picker: WindowPickerController, mode: Mode?) {
        guard let completion else { return }
        let purpose = purpose
        let options = options
        let chosenMode = allInOneMode
        let areaOnly = allInOneAreaOnly
        let restart: (Mode) -> Void = { [weak self] mode in
            guard let self else { return }
            let handoff = windowCaptureScene?.targets.compactMap { target -> WindowSnapshot? in
                guard target.isFocusSensitive else { return nil }
                return pregrabbedWindow(for: target) ?? frozenWindowSnapshot(for: target)
            } ?? []
            self.completion = nil
            end(.cancelled)
            windowSnapshotSession.preservePickerHandoff(handoff)
            beginSession(
                mode: mode, purpose: purpose, options: options, choosing: nil,
                includingOwnWindowID: nil, transientCaptureWantsHDR: false,
                restoringAllInOneMode: chosenMode, restoringAllInOneAreaOnly: areaOnly,
                completion: completion
            )
            for entry in entries.values {
                entry.view.markPurpose(chosenMode.flatMap(AllInOneBar.Choice.init(purpose:)))
            }
            automaticWindowSelection.updateHover(at: pointer ?? NSEvent.mouseLocation)
        }
        picker.onSelectOnScreen = { restart(.window) }
        if let mode { picker.onBack = { restart(mode) } }
    }

    func overlayView(_ view: OverlayView, didSwitchTo mode: OverlayView.Mode) {
        pointerSelectionWasCycled = false
        // Once an area is chosen for annotation, even while its frame is still on the way, it stays chosen.
        guard pendingAnnotation == nil, !isAnnotating else { return }
        noteCaptureMethod(mode == .window ? .window : .area)
        regionSelection.resetSelectionAndCancelDrag()
        selectedWindows = []
        allInOneSelectedWindows = []
        windowSnapshotSession.clearSelectionSnapshots(controller: self)
        automaticWindowSelection.showHover()
        if mode == .window {
            windows = windowSelectionTargets(in: currentLayout)
        }
        for entry in entries.values {
            entry.view.switchMode(to: mode, windows: windows)
            showTransientWindowsAfterModeSwitch(on: entry.view, mode: mode)
        }
        let point = pointer ?? NSEvent.mouseLocation
        configureCursorForModeSwitch(mode, at: point)
        loadHoverWindows()
        automaticWindowSelection.updateHover(at: point)
    }

    private func configureCursorForModeSwitch(_ mode: OverlayView.Mode, at point: CGPoint) {
        guard presentsPanels else { return }
        if mode == .window { NSCursor.arrow.set() }
        cursorVisibility.begin(drawsPointer: purpose != .text && mode == .area, overControls: wantsSystemCursor(at: point))
    }

    private func showTransientWindowsAfterModeSwitch(on view: OverlayView, mode: OverlayView.Mode) {
        guard mode == .window, !holdsStill,
              windowCaptureScene?.targets.contains(where: \.isFocusSensitive) == true else { return }
        showPreservedTransientWindows(on: view)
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
