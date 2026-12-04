import AppKit
import OMSCore
import OSLog

@MainActor
protocol OverlayDisplayFrameLoaderDelegate: AnyObject {
    func canLoadOverlayFrame(at index: Int, session: Int) -> Bool
    func needsOverlayFrame(on displayID: CGDirectDisplayID) -> Bool
    func captureOverlayFrame(
        on display: DisplayInfo, showsCursor: Bool, includingOwnWindowID: CGWindowID?
    ) async throws -> CapturedFrame
    func retainOverlayFrameBeforeInput(_ frame: CapturedFrame, session: Int)
    func presentOverlayFrame(_ frame: CapturedFrame, on display: DisplayInfo, session: Int)
    func didPresentOverlayFrame(_ frame: CapturedFrame, on display: DisplayInfo, session: Int)
    func cancelOverlayAfterFirstFrameFailure(session: Int) -> Bool
    func acceptOverlayInput(
        session: Int, probe: LatencyProbe, focusDeadline: Task<Void, Never>?, onFirstFrame: () -> Void
    )
}

/// Loads displays in capture priority order while pre-capturing the preferred frame for a frozen selection.
@MainActor
final class OverlayDisplayFrameLoader {
    private weak var delegate: (any OverlayDisplayFrameLoaderDelegate)?

    init(delegate: any OverlayDisplayFrameLoaderDelegate) {
        self.delegate = delegate
    }

    func loadFrames(
        for displays: [DisplayInfo], session: Int, probe: LatencyProbe, showsCursor: Bool,
        includingOwnWindowID: CGWindowID?, cancelsOnFirstFailure: Bool,
        preFocusDisplays: Set<CGDirectDisplayID>, onFirstFrame: @escaping () -> Void
    ) async {
        guard !Task.isCancelled, delegate?.canLoadOverlayFrame(at: 0, session: session) == true else { return }
        let focusIndex = displays.lastIndex { preFocusDisplays.contains($0.id) } ?? 0
        let earlyCaptures = startEarlyFrameCaptures(
            for: displays, through: focusIndex, session: session,
            showsCursor: showsCursor, includingOwnWindowID: includingOwnWindowID
        )
        var focusDeadline: Task<Void, Never>?
        var didAcceptInput = false
        func acceptInput() {
            guard !didAcceptInput, focusDeadline?.isCancelled != true else { return }
            didAcceptInput = true
            delegate?.acceptOverlayInput(
                session: session, probe: probe, focusDeadline: focusDeadline, onFirstFrame: onFirstFrame
            )
        }
        func scheduleFocusDeadline() {
            focusDeadline = Task {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                acceptInput()
            }
        }
        defer {
            focusDeadline?.cancel()
            for capture in earlyCaptures.values { capture.cancel() }
        }
        await loadFramesInOrder(
            displays, session: session, probe: probe, focusIndex: focusIndex, earlyCaptures: earlyCaptures,
            showsCursor: showsCursor, includingOwnWindowID: includingOwnWindowID,
            cancelsOnFirstFailure: cancelsOnFirstFailure, acceptInput: acceptInput,
            scheduleFocusDeadline: scheduleFocusDeadline
        )
    }

    func presentLoadedFrameIfCurrent(
        _ frame: CapturedFrame, on display: DisplayInfo, index: Int, focusIndex: Int, session: Int,
        acceptInput: () -> Void, scheduleFocusDeadline: () -> Void
    ) -> Bool {
        guard canLoadFrames(at: index, session: session) else { return false }
        guard !shouldSkipFrame(index: index, displayID: display.id) else { return true }
        delegate?.presentOverlayFrame(frame, on: display, session: session)
        if index == focusIndex {
            acceptInput()
        } else if index == 0 {
            scheduleFocusDeadline()
        }
        delegate?.didPresentOverlayFrame(frame, on: display, session: session)
        return true
    }

    private func loadFramesInOrder(
        _ displays: [DisplayInfo], session: Int, probe: LatencyProbe, focusIndex: Int,
        earlyCaptures: [CGDirectDisplayID: Task<CapturedFrame, Error>], showsCursor: Bool,
        includingOwnWindowID: CGWindowID?, cancelsOnFirstFailure: Bool,
        acceptInput: () -> Void, scheduleFocusDeadline: () -> Void
    ) async {
        for (index, display) in displays.enumerated() {
            guard canLoadFrames(at: index, session: session) else { return }
            guard !shouldSkipFrame(index: index, displayID: display.id) else { continue }
            if let frame = await captureFrame(
                on: display, index: index, earlyCaptures: earlyCaptures,
                showsCursor: showsCursor, includingOwnWindowID: includingOwnWindowID
            ) {
                guard presentLoadedFrameIfCurrent(
                    frame, on: display, index: index, focusIndex: focusIndex, session: session,
                    acceptInput: acceptInput, scheduleFocusDeadline: scheduleFocusDeadline
                ) else { return }
            } else if !continueAfterFailure(
                at: index, focusIndex: focusIndex, session: session,
                cancelsOnFirstFailure: cancelsOnFirstFailure, acceptInput: acceptInput
            ) {
                return
            }
        }
    }

    private func shouldSkipFrame(index: Int, displayID: CGDirectDisplayID) -> Bool {
        index > 0 && delegate?.needsOverlayFrame(on: displayID) != true
    }

    private func canLoadFrames(at index: Int, session: Int) -> Bool {
        !Task.isCancelled && delegate?.canLoadOverlayFrame(at: index, session: session) == true
    }

    private func captureFrame(
        on display: DisplayInfo, index: Int, earlyCaptures: [CGDirectDisplayID: Task<CapturedFrame, Error>],
        showsCursor: Bool, includingOwnWindowID: CGWindowID?
    ) async -> CapturedFrame? {
        let capturing = index == 0 ? LatencyProbe("overlay.capture") : nil
        do {
            let frame: CapturedFrame
            if let early = earlyCaptures[display.id] {
                frame = try await early.value
            } else if let delegate {
                frame = try await delegate.captureOverlayFrame(
                    on: display, showsCursor: showsCursor, includingOwnWindowID: includingOwnWindowID
                )
            } else {
                return nil
            }
            capturing?.end()
            return frame
        } catch {
            Log.capture.error("Overlay frame for display \(display.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func continueAfterFailure(
        at index: Int, focusIndex: Int, session: Int, cancelsOnFirstFailure: Bool, acceptInput: () -> Void
    ) -> Bool {
        guard !Task.isCancelled else { return false }
        if cancelsOnFirstFailure, index == 0, delegate?.cancelOverlayAfterFirstFrameFailure(session: session) == true {
            return false
        }
        if index == focusIndex {
            acceptInput()
        } else if index == 0, !cancelsOnFirstFailure {
            acceptInput()
        }
        return true
    }

    private func startEarlyFrameCaptures(
        for displays: [DisplayInfo], through focusIndex: Int, session: Int,
        showsCursor: Bool, includingOwnWindowID: CGWindowID?
    ) -> [CGDirectDisplayID: Task<CapturedFrame, Error>] {
        Dictionary(uniqueKeysWithValues: displays.dropFirst().prefix(focusIndex).map { display in
            (display.id, Task { [weak self] in
                guard let self, let delegate = self.delegate else { throw CancellationError() }
                let frame = try await delegate.captureOverlayFrame(
                    on: display, showsCursor: showsCursor, includingOwnWindowID: includingOwnWindowID
                )
                guard !Task.isCancelled else { return frame }
                delegate.retainOverlayFrameBeforeInput(frame, session: session)
                return frame
            })
        })
    }
}
