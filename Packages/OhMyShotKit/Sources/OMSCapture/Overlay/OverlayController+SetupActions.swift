import AppKit
import CoreGraphics
import OMSCore
import OMSDesign
import OSLog

extension OverlayController {
    /// Hands `entry`'s display over to what is set up on it, a frame with its bar or in-place annotation: the pointer
    /// is the system's again (for the frame's resize cursors; marks need the arrow, the I-beam, and the resize
    /// cursors), only this display stays (the others would start selections of their own), and the overlay's own
    /// selection, readings, crosshair, and bar step aside, since what is set up draws its own.
    func keepOnly(_ entry: Entry, windowFrames: [CGRect] = []) {
        cursorVisibility.end()
        if windowFrames.isEmpty {
            for (id, other) in entries where id != entry.view.display.id {
                other.panel.orderOut(nil)
                other.view.clear()
                frameLeases[id] = nil
            }
        } else {
            updateSecondaryWindowOutlines(windowFrames, excluding: entry.view.display.id)
        }
        entry.view.enterAnnotation()
        entry.panel.configureInput(acceptingInput: true, suppressingInputUntilComparison: false)
        entry.panel.level = OverlayPanel.annotationLevel
        keyDisplayID = entry.view.display.id
        if presentsPanels { entry.panel.makeKey() }
    }

    func updateSecondaryWindowOutlines(_ frames: [CGRect], excluding setupDisplay: CGDirectDisplayID) {
        for (id, entry) in entries where id != setupDisplay {
            guard frames.contains(where: { $0.intersects(entry.view.display.frame) }) else {
                entry.panel.orderOut(nil)
                continue
            }
            entry.panel.configureInput(acceptingInput: false, suppressingInputUntilComparison: false)
            entry.view.enterAnnotation()
            entry.view.showConfirmedWindowOutlines(frames)
            if presentsPanels, !entry.panel.isVisible { entry.panel.orderFrontRegardless() }
        }
    }

    /// Puts `setup` over `entry`'s display, which `keepOnly` has handed over, and gives it the keyboard; Escape there
    /// cancels the session.
    func host<Bar>(_ setup: AreaSetupView<Bar>, in entry: Entry, begins: Bool = true) {
        setup.minimumSide = min(options.overrides.minimumAreaSide(on: entry.view.display),
                                setup.adjustableArea.map { min($0.width, $0.height) } ?? AreaFrame.smallest)
        setup.frame = entry.view.bounds
        setup.onCancel = { [weak self] in self?.cancel() }
        setup.onNotice = { [weak self] text in self?.onNotice?(text) }
        entry.view.addSubview(setup)
        entry.panel.makeFirstResponder(setup)
        self.setup = setup
        if begins { setup.begin() }
        setup.refreshCodes()
    }

    func setupArea(_ area: CGRect, on display: DisplayInfo) -> CGRect? {
        AreaFrame.fitted(area, in: display.frame, minimum: options.overrides.minimumAreaSide(on: display), pixelsPerPoint: display.pixelsPerPoint)
    }

    /// Frames what is to be recorded on its display, with the recording bar under it.
    func startRecordingSetup(on display: DisplayInfo, target: RecordingTarget) {
        if case .window(let window) = target, window.isOnScreenPopup { return }
        guard let entry = entries[display.id] else { return }
        keepOnly(entry)
        let setup = RecordingSetupView(display: display, target: target, choices: recordingChoices)
        setup.onChange = { [weak self] target, choices in
            self?.recordingChoices = choices
            self?.onRecordingSetupChange?(target, display, choices)
        }
        setup.onRecord = { [weak self] target, choices in
            guard let self else { return }
            if case .window(let window) = target, !validateLiveTargets([window]) { return }
            end(.record(target, display: display, choices: choices))
        }
        setup.onCameraCommand = { [weak self] command in self?.onRecordingCameraCommand?(command) }
        setup.cameraFills = { [weak self] in self?.recordingCameraFills() ?? false }
        host(setup, in: entry)
    }

    /// Frames the area of a scrolling capture on its display, with the scrolling bar under it, as a recording's
    /// choice is framed. False, and nothing framed, when too little of the area is on the display.
    @discardableResult
    func startScrollingSetup(
        on display: DisplayInfo, area: CGRect, windowID: CGWindowID? = nil, windowTarget: WindowTarget? = nil
    ) -> Bool {
        let validationFrame = area
        guard let entry = entries[display.id], let area = setupArea(area, on: display) else { return false }
        if options.startsScrollingAtOnce {
            end(.scroll(area, display: display, autoScrolls: false), scrollingWindowID: windowID)
            return true
        }
        keepOnly(entry)
        let setup = ScrollingSetupView(display: display, area: area, ratio: options.overrides.lockedAspectRatio, windowID: windowID)
        setup.onStart = { [weak self] area, autoScrolls, windowID in
            guard let self else { return }
            if let windowID {
                let target = windowTarget ?? WindowTarget(
                    id: windowID, frame: validationFrame, ownerName: "", title: nil
                )
                guard validateLiveTargets([target]) else { return }
            }
            end(.scroll(area, display: display, autoScrolls: autoScrolls), scrollingWindowID: windowID)
        }
        host(setup, in: entry)
        return true
    }

    /// Exits All-In-One's framed area without ending the session, restoring the selection overlay across all
    /// displays in `mode` (`.area` for Delete/Backspace, `.window` for Space) while keeping the display's frozen frame.
    func returnToAllInOneSelection(mode: OverlayView.Mode, from display: DisplayInfo) {
        guard isActive else { return }
        setup?.removeFromSuperview()
        setup = nil
        regionSelection.resetSelectionAndCancelDrag()
        selectedWindows = []
        hovered = nil
        pressedWindow = nil
        allInOneSelectedWindows = []
        allInOneCaptureWindows = []
        framed = nil
        regionSelection.clearStartingDisplay()
        allInOneMode = nil
        let pointer = NSEvent.mouseLocation
        self.pointer = pointer
        nudged = false
        let layout = currentLayout
        let pointerDisplay = layout.display(at: pointer) ?? display
        if mode == .window, windows.isEmpty {
            windows = windowSnapshot(layout, windowsExcluded)
        }
        CATransaction.flush()
        for (id, entry) in entries {
            entry.panel.level = OverlayPanel.selectionLevel
            entry.panel.configureInput(acceptingInput: true, suppressingInputUntilComparison: false)
            entry.view.leaveAnnotation(
                mode: mode,
                windows: windows,
                showsToolbar: id == pointerDisplay.id && purpose.showsModeBar,
                pointer: pointer
            )
            showPreservedTransientWindows(on: entry.view, whenReturningTo: mode)
            entry.view.markPurpose(nil)
            if presentsPanels, !entry.panel.isVisible {
                entry.panel.orderFrontRegardless()
            }
        }
        if let active = entries[pointerDisplay.id] {
            keyDisplayID = pointerDisplay.id
            if presentsPanels { active.panel.makeKey() }
            active.panel.makeFirstResponder(active.view)
            let announcement = mode == .window
                ? String(localized: "Click a window to capture it, or press Space to select an area.", bundle: .module)
                : self.announcement
            VoiceOver.announce(announcement, from: active.view)
        }
        if presentsPanels {
            BackgroundCursor.allow(true)
            NSCursor.arrow.set()
            cursorVisibility.begin(drawsPointer: purpose != .text && mode == .area, overControls: wantsSystemCursor(at: pointer))
        }
        if isAllInOne {
            loadHoverWindows()
            automaticWindowSelection.updateHover(at: pointer)
        }
        CATransaction.flush()
        let missing = layout.displays.filter { entries[$0.id]?.view.frame() == nil }
        if !missing.isEmpty {
            let session = self.session
            Task { [weak self] in
                await self?.loadFrames(for: missing, session: session, probe: LatencyProbe("overlay.refreeze"), cancelsOnFirstFailure: false) {}
            }
        }
    }


    func setupForWindowSnapshotCapture(_ choice: AllInOneChoice) -> AllInOneSetupView? {
        guard choice.usesWindowSnapshots else { return nil }
        guard windowSnapshotSession.snapshotStore != nil else { return nil }
        guard !allInOneCaptureWindows.isEmpty else { return nil }
        return allInOneSetup
    }

    func finishWindowSnapshotCapture(
        _ choice: AllInOneChoice, area: CGRect, display: DisplayInfo, setup: AllInOneSetupView
    ) {
        if let snapshots = windowSnapshotSession.setupSnapshots {
            windowSnapshotSession.endWithSetupSnapshots(
                controller: self, snapshots, choice: choice,
                context: OverlayWindowSnapshotSession.SetupCaptureContext(area: area, display: display)
            )
            return
        }
        windowSnapshotSession.deferredCapture = choice
        if !windowSnapshotSession.hasSelectionTask {
            windowSnapshotSession.prepareSetupSnapshots(
                controller: self, setup, targets: allInOneCaptureWindows, retrying: true
            )
        }
    }


    /// A recording chosen in All-In-One, set up in the same session (another would have to take the keyboard back):
    /// the screen goes live again, as a recording shows it, and the recording bar frames what is chosen.
    func setUpRecording(on display: DisplayInfo, target: RecordingTarget) {
        onWillSetUpRecording?()
        didSetUpRecording = true
        entries[display.id]?.view.showLive()
        startRecordingSetup(on: display, target: target)
    }

    /// Hands the chosen area to in-place annotation, once its display's frozen frame is there.
    func startAnnotating(on displayID: CGDirectDisplayID, area: CGRect) {
        guard let entry = entries[displayID] else { return }
        guard let frame = entry.view.frame(), let onAnnotate else {
            pendingAnnotation = (displayID, area)
            return
        }
        keepOnly(entry)
        annotatedDisplay = displayID
        onAnnotate(AnnotationRequest(
            host: entry.view, display: entry.view.display, area: area, frame: frame,
            showEdgeLoupe: { [weak view = entry.view] point in view?.showEdgeLoupe(at: point) },
            codes: codes
        ))
    }
}
