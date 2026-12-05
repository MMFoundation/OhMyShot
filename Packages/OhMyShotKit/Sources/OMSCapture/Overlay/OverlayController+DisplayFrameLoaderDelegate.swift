import AppKit
import OMSCore

extension OverlayController: OverlayDisplayFrameLoaderDelegate {
    func canLoadOverlayFrame(at index: Int, session: Int) -> Bool {
        guard isActive, session == self.session, windowPicker == nil else { return false }
        guard index > 0 else { return true }
        // Continue to the frozen setup's host. The loader skips intervening displays.
        if setup is AllInOneSetupView { return holdsStill }
        guard setup == nil else { return false }
        return !isAnnotating
    }

    func needsOverlayFrame(on displayID: CGDirectDisplayID) -> Bool {
        needsFrame(on: displayID)
    }

    func captureOverlayFrame(
        on display: DisplayInfo, showsCursor: Bool, includingOwnWindowID: CGWindowID?
    ) async throws -> CapturedFrame {
        try await captureOverlayDisplay(display, showsCursor: showsCursor, includingOwnWindowID: includingOwnWindowID)
    }

    func retainOverlayFrameBeforeInput(_ frame: CapturedFrame, session: Int) {
        guard isActive, session == self.session, !hasInput else { return }
        retainFrozenWindowDisplay(frame)
    }

    func presentOverlayFrame(_ frame: CapturedFrame, on display: DisplayInfo, session: Int) {
        presentFrame(frame, on: display)
    }

    func didPresentOverlayFrame(_ frame: CapturedFrame, on display: DisplayInfo, session: Int) {
        #if DEBUG
        injectedFramePresented?(display.id)
        #endif
        // The next display's frame does not wait for text detection on this one.
        textSnapSession.findTextBlocks(in: frame, on: display.id, session: session, finder: textBlocks)
        if let pending = pendingAnnotation, pending.display == display.id {
            pendingAnnotation = nil
            startAnnotating(on: display.id, area: pending.area)
        }
    }

    func cancelOverlayAfterFirstFrameFailure(session: Int) -> Bool {
        guard isActive, session == self.session, windowPicker == nil else { return false }
        end(.cancelled)
        return true
    }

    func acceptOverlayInput(
        session: Int, probe: LatencyProbe, focusDeadline: Task<Void, Never>?, onFirstFrame: () -> Void
    ) {
        guard focusDeadline?.isCancelled != true else { return }
        guard isActive, session == self.session, windowPicker == nil else { return }
        focusDeadline?.cancel()
        probe.end()
        onFirstFrame()
    }
}
