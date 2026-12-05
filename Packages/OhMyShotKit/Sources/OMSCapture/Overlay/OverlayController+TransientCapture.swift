import AppKit
import CoreGraphics
import OMSCore
import OSLog

extension OverlayController {
    private func windowFallbackDisplays(in layout: DisplayLayout, onlyFocusSensitive: Bool = false) -> Set<CGDirectDisplayID> {
        Set(windowCaptureScene?.unobscured.compactMap { target in
            guard !onlyFocusSensitive || target.isFocusSensitive else { return nil }
            return layout.displays.first { $0.frame.contains(target.frame) }?.id
        } ?? [])
    }

    func retainFrozenWindowDisplay(_ frame: CapturedFrame) {
        windowSnapshotSession.retainFrozenWindowDisplay(
            frame, scene: windowCaptureScene, layout: currentLayout,
            overlayWindowIDs: Set(entries.values.map { CGWindowID(clamping: $0.panel.windowNumber) })
        )
    }

    func updateAfterTransientPregrab() {
        automaticWindowSelection.mapCandidates {
            OverlayWindowTargeting.resolvedTarget($0, pregrabbedWindow: pregrabbedWindow(for: $0))
        }
        windows = windows.map {
            OverlayWindowTargeting.resolvedTarget($0, pregrabbedWindow: pregrabbedWindow(for: $0))
        }
        for entry in entries.values { updateAfterTransientPregrab(entry.view) }
    }

    private func updateAfterTransientPregrab(_ view: OverlayView) {
        if view.mode == .window { view.switchMode(to: .window, windows: windows) }
        guard !holdsStill else { return }
        if isAllInOne {
            showPreservedTransientWindows(on: view)
            return
        }
        if view.mode == .window { showPreservedTransientWindows(on: view) }
    }

    func takeInputAfterTransientPregrab(pointerDisplay: DisplayInfo?, session: Int) {
        guard isActive, session == self.session, !hasInput, windowPicker == nil else { return }
        guard windowSnapshotSession.hasTransientWindowTask else {
            takeInput(pointerDisplay: pointerDisplay)
            return
        }
        Task { [weak self] in
            await self?.windowSnapshotSession.waitForTransientWindowPregrab()
            guard let self, isActive, session == self.session, windowPicker == nil else { return }
            takeInput(pointerDisplay: pointerDisplay)
        }
    }

    public func pregrabbedWindow(for target: WindowTarget) -> WindowSnapshot? {
        windowSnapshotSession.pregrabbedWindow(for: target)
    }

    public func frozenWindowSnapshot(for target: WindowTarget) -> WindowSnapshot? {
        windowSnapshotSession.frozenWindowSnapshot(for: target)
    }

    func showPreservedTransientWindows(on view: OverlayView) {
        let patches = windowCaptureScene?.targets.filter(\.isPopupMenu).reversed().compactMap { target -> TransientCaptureSnapshot? in
            if let snapshot = pregrabbedWindow(for: target) {
                let frame = CapturedFrame(
                    image: snapshot.frame.image, hdrImage: snapshot.frame.hdrImage,
                    displayID: snapshot.frame.displayID, frame: snapshot.pictureFrame
                )
                let visible = snapshot.frame.frame.intersection(view.display.frame)
                guard !visible.isEmpty else { return nil }
                return TransientCaptureSnapshot(frame: frame, regions: [visible], compositing: .over, windowID: target.id)
            }
            guard let frame = frozenWindowSnapshot(for: target)?.frame, frame.displayID == view.display.id else { return nil }
            return TransientCaptureSnapshot(frame: frame, regions: [frame.frame], windowID: target.id)
        } ?? []
        let visiblePatches = transientCapture.merge(patches, storing: !holdsStill)
        view.showTransientContent(from: visiblePatches, showsInWindowMode: true)
    }

    func showPreservedTransientWindows(on view: OverlayView, whenReturningTo mode: OverlayView.Mode) {
        guard mode == .window else { return }
        showPreservedTransientWindows(on: view)
    }

    func captureTransientFrames(
        _ windows: [TransientWindow], displays: [DisplayInfo], pointerDisplay: DisplayInfo?,
        session: Int, probe: LatencyProbe, requestedOwnWindowID: CGWindowID?
    ) async {
        guard isActive, session == self.session else { return }
        let transientProbe = LatencyProbe("overlay.transient")
        let request = OverlayTransientCapture.CaptureRequest(
            windows: windows, displays: displays,
            fallbackDisplays: { [weak self] in
                guard let self else { return [] }
                return self.windowFallbackDisplays(in: self.currentLayout)
            },
            requestedOwnWindowID: requestedOwnWindowID,
            isCurrent: { [weak self] in
                guard let self else { return false }
                return self.isActive && self.session == session
            },
            canCaptureOwnWindow: { [capturer] windowID in
                try await capturer.hasOwnWindow(withID: windowID)
            },
            captureDisplay: { [weak self] display, ownWindowID, wantsHDR in
                guard let self else { throw CancellationError() }
                #if DEBUG
                return try await OverlayTransientCapture.captureFrame(injected: self.injectedFrames?[display.id]) {
                    try await self.capturer.captureDisplay(
                        display,
                        dynamicRange: ScreenCapturer.dynamicRange(wantsHDR: wantsHDR, on: display),
                        includingOwnWindowID: ownWindowID, hiding: self.sessionHiddenChrome
                    )
                }
                #else
                return try await self.capturer.captureDisplay(
                    display,
                    dynamicRange: ScreenCapturer.dynamicRange(wantsHDR: wantsHDR, on: display),
                    includingOwnWindowID: ownWindowID, hiding: self.sessionHiddenChrome
                )
                #endif
            },
            didCaptureFrame: { [weak self] frame in
                guard let self else { return }
                self.retainFrozenWindowDisplay(frame)
                self.displayFrameArrived = true
            }
        )
        guard let capture = await transientCapture.capture(request), isActive, session == self.session else { return }
        await finishTransientCapture(
            capture, displays: displays, pointerDisplay: pointerDisplay,
            session: session, probe: probe, transientProbe: transientProbe
        )
    }

    private func finishTransientCapture(
        _ capture: OverlayTransientCapture.CaptureResult, displays: [DisplayInfo],
        pointerDisplay: DisplayInfo?, session: Int, probe: LatencyProbe, transientProbe: LatencyProbe
    ) async {
        guard isActive, session == self.session else { return }
        await windowSnapshotSession.waitForTransientWindowPregrab()
        guard isActive, session == self.session else { return }
        takeInput(pointerDisplay: pointerDisplay, suppressingInput: true)
        await nextAppKitEventLoopTurn()
        guard isActive, session == self.session else { return }
        var visibleOwners = WindowCatalog.onScreenWindowOwners()
        if OverlayTransientCapture.shouldObserveDisappearance(capture.candidates, onScreenOwners: visibleOwners) {
            try? await Task.sleep(for: .milliseconds(100))
            guard isActive, session == self.session else { return }
            visibleOwners = WindowCatalog.onScreenWindowOwners()
        }
        let retainedWindows = WindowCatalog.transientWindowsToRestore(capture.candidates, onScreenOwners: visibleOwners)
        let snapshots = OverlayTransientCapture.makeSnapshots(for: retainedWindows, capturedFrames: capture.frames)
        transientProbe.end()
        guard isActive, session == self.session else { return }
        transientCapture.merge(snapshots)
        for entry in entries.values { entry.view.showTransientContent(from: transientCaptureSnapshots) }
        for entry in entries.values {
            entry.panel.configureInput(acceptingInput: true, suppressingInputUntilComparison: false)
        }
        let prioritized = preFocusDisplays(fallback: pointerDisplay)
        frameLoadingTask?.cancel()
        frameLoadingTask = Task { [weak self] in
            await self?.loadFrames(
                for: displays, session: session, probe: probe, cancelsOnFirstFailure: false,
                preFocusDisplays: prioritized
            ) {}
        }
    }

    private func nextAppKitEventLoopTurn() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
