import AppKit
import OMSCore
import OMSDesign
import OSLog

extension OverlayController {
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
}
