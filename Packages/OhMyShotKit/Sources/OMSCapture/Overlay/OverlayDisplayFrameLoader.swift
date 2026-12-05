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
    struct FramePresentation {
        let index: Int
        let focusIndex: Int
        let session: Int
        let acceptInput: () -> Void
        let scheduleFocusDeadline: () -> Void
    }

    @MainActor
    private final class LoadContext {
        let displays: [DisplayInfo]
        let session: Int
        let probe: LatencyProbe
        let focusIndex: Int
        let showsCursor: Bool
        let includingOwnWindowID: CGWindowID?
        let cancelsOnFirstFailure: Bool
        let onFirstFrame: () -> Void
        var earlyCaptures: [CGDirectDisplayID: Task<CapturedFrame, Error>] = [:]
        var focusDeadline: Task<Void, Never>?
        var didAcceptInput = false

        init(
            displays: [DisplayInfo], session: Int, probe: LatencyProbe, focusIndex: Int,
            showsCursor: Bool, includingOwnWindowID: CGWindowID?, cancelsOnFirstFailure: Bool,
            onFirstFrame: @escaping () -> Void
        ) {
            self.displays = displays
            self.session = session
            self.probe = probe
            self.focusIndex = focusIndex
            self.showsCursor = showsCursor
            self.includingOwnWindowID = includingOwnWindowID
            self.cancelsOnFirstFailure = cancelsOnFirstFailure
            self.onFirstFrame = onFirstFrame
        }
    }

    private weak var delegate: (any OverlayDisplayFrameLoaderDelegate)?

    init(delegate: any OverlayDisplayFrameLoaderDelegate) {
        self.delegate = delegate
    }

    func loadFrames(
        for displays: [DisplayInfo], session: Int, probe: LatencyProbe, showsCursor: Bool,
        includingOwnWindowID: CGWindowID?, cancelsOnFirstFailure: Bool,
        preFocusDisplays: Set<CGDirectDisplayID>, onFirstFrame: @escaping () -> Void
    ) async {
        guard canLoadFrames(at: 0, session: session) else { return }
        let focusIndex = displays.lastIndex { preFocusDisplays.contains($0.id) } ?? 0
        let context = LoadContext(
            displays: displays, session: session, probe: probe, focusIndex: focusIndex,
            showsCursor: showsCursor, includingOwnWindowID: includingOwnWindowID,
            cancelsOnFirstFailure: cancelsOnFirstFailure, onFirstFrame: onFirstFrame
        )
        context.earlyCaptures = startEarlyFrameCaptures(context)
        defer {
            context.focusDeadline?.cancel()
            for capture in context.earlyCaptures.values { capture.cancel() }
        }
        await loadFramesInOrder(context)
    }

    func presentLoadedFrameIfCurrent(
        _ frame: CapturedFrame, on display: DisplayInfo, presentation: FramePresentation
    ) -> Bool {
        guard canLoadFrames(at: presentation.index, session: presentation.session) else { return false }
        guard !shouldSkipFrame(index: presentation.index, displayID: display.id) else { return true }
        delegate?.presentOverlayFrame(frame, on: display, session: presentation.session)
        if presentation.index == presentation.focusIndex {
            presentation.acceptInput()
        } else if presentation.index == 0 {
            presentation.scheduleFocusDeadline()
        }
        delegate?.didPresentOverlayFrame(frame, on: display, session: presentation.session)
        return true
    }

    private func loadFramesInOrder(_ context: LoadContext) async {
        for (index, display) in context.displays.enumerated() {
            guard await loadFrame(on: display, at: index, context: context) else { return }
        }
    }

    private func loadFrame(on display: DisplayInfo, at index: Int, context: LoadContext) async -> Bool {
        guard canLoadFrames(at: index, session: context.session) else { return false }
        guard !shouldSkipFrame(index: index, displayID: display.id) else { return true }
        guard let frame = await captureFrame(on: display, at: index, context: context) else {
            return continueAfterFailure(at: index, context: context)
        }
        return presentLoadedFrameIfCurrent(frame, on: display, presentation: presentation(at: index, context: context))
    }

    private func presentation(at index: Int, context: LoadContext) -> FramePresentation {
        FramePresentation(
            index: index, focusIndex: context.focusIndex, session: context.session,
            acceptInput: { [weak self, weak context] in
                guard let self, let context else { return }
                self.acceptInput(context)
            },
            scheduleFocusDeadline: { [weak self, weak context] in
                guard let self, let context else { return }
                self.scheduleFocusDeadline(for: context)
            }
        )
    }

    private func shouldSkipFrame(index: Int, displayID: CGDirectDisplayID) -> Bool {
        index > 0 && delegate?.needsOverlayFrame(on: displayID) != true
    }

    private func canLoadFrames(at index: Int, session: Int) -> Bool {
        !Task.isCancelled && delegate?.canLoadOverlayFrame(at: index, session: session) == true
    }

    private func captureFrame(
        on display: DisplayInfo, at index: Int, context: LoadContext
    ) async -> CapturedFrame? {
        let capturing = index == 0 ? LatencyProbe("overlay.capture") : nil
        do {
            let frame: CapturedFrame
            if let early = context.earlyCaptures[display.id] {
                frame = try await early.value
            } else if let delegate {
                frame = try await delegate.captureOverlayFrame(
                    on: display, showsCursor: context.showsCursor,
                    includingOwnWindowID: context.includingOwnWindowID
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

    private func continueAfterFailure(at index: Int, context: LoadContext) -> Bool {
        guard !Task.isCancelled else { return false }
        guard !shouldCancelAfterFirstFrameFailure(at: index, context: context) else { return false }
        if shouldAcceptInputAfterFailure(at: index, context: context) {
            acceptInput(context)
        }
        return true
    }

    private func shouldCancelAfterFirstFrameFailure(at index: Int, context: LoadContext) -> Bool {
        guard context.cancelsOnFirstFailure else { return false }
        guard index == 0 else { return false }
        return delegate?.cancelOverlayAfterFirstFrameFailure(session: context.session) == true
    }

    private func shouldAcceptInputAfterFailure(at index: Int, context: LoadContext) -> Bool {
        if index == context.focusIndex { return true }
        guard index == 0 else { return false }
        return !context.cancelsOnFirstFailure
    }

    private func acceptInput(_ context: LoadContext) {
        guard !context.didAcceptInput, context.focusDeadline?.isCancelled != true else { return }
        context.didAcceptInput = true
        delegate?.acceptOverlayInput(
            session: context.session, probe: context.probe,
            focusDeadline: context.focusDeadline, onFirstFrame: context.onFirstFrame
        )
    }

    private func scheduleFocusDeadline(for context: LoadContext) {
        context.focusDeadline = Task { @MainActor [weak self, weak context] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, let context else { return }
            self.acceptInput(context)
        }
    }

    private func startEarlyFrameCaptures(
        _ context: LoadContext
    ) -> [CGDirectDisplayID: Task<CapturedFrame, Error>] {
        Dictionary(uniqueKeysWithValues: context.displays.dropFirst().prefix(context.focusIndex).map { display in
            let session = context.session
            let showsCursor = context.showsCursor
            let includingOwnWindowID = context.includingOwnWindowID
            return (display.id, Task { [weak self] in
                guard let self, let delegate = self.delegate else { throw CancellationError() }
                let frame = try await delegate.captureOverlayFrame(
                    on: display, showsCursor: showsCursor,
                    includingOwnWindowID: includingOwnWindowID
                )
                guard !Task.isCancelled else { return frame }
                delegate.retainOverlayFrameBeforeInput(frame, session: session)
                return frame
            })
        })
    }
}
