import AppKit
import CoreGraphics
import OMSCore
import OSLog

@MainActor
final class OverlayTransientCapture {
    struct CaptureRequest {
        let windows: [TransientWindow]
        let displays: [DisplayInfo]
        let fallbackDisplays: @MainActor () -> Set<CGDirectDisplayID>
        let requestedOwnWindowID: CGWindowID?
        let isCurrent: @MainActor () -> Bool
        let canCaptureOwnWindow: @MainActor (CGWindowID) async throws -> Bool
        let captureDisplay: @MainActor (DisplayInfo, CGWindowID?, Bool) async throws -> CapturedFrame
        let didCaptureFrame: @MainActor (CapturedFrame) -> Void
    }

    struct CaptureResult {
        let candidates: [TransientWindow]
        let frames: [CapturedFrame]
    }

    private(set) var snapshots: [TransientCaptureSnapshot] = []
    private(set) var wantsHDR = false

    func beginSession(wantsHDR: Bool) {
        self.wantsHDR = wantsHDR
        snapshots = []
    }

    func clear() {
        wantsHDR = false
        snapshots = []
    }

    @discardableResult
    func merge(_ additions: [TransientCaptureSnapshot], storing: Bool = true) -> [TransientCaptureSnapshot] {
        let merged = Self.mergingSnapshots(snapshots, with: additions)
        if storing { snapshots = merged }
        return merged
    }

    func capture(_ request: CaptureRequest) async -> CaptureResult? {
        guard request.isCurrent(),
              let candidates = await captureTargets(
                request.windows, requestedOwnWindowID: request.requestedOwnWindowID,
                canCaptureOwnWindow: request.canCaptureOwnWindow, isCurrent: request.isCurrent
              ) else { return nil }

        let frames = await captureDisplayFrames(candidates, request: request)
        guard request.isCurrent() else { return nil }
        return CaptureResult(candidates: candidates, frames: frames)
    }

    static func windowsToPreserve(
        layout: DisplayLayout, mode: OverlayController.Mode, purpose: OverlayController.Purpose,
        holdsStill: Bool, allInOne: Bool, fixedSize: Bool, presentsPanels: Bool,
        frontmostPID: pid_t?, includingOwnWindowID: CGWindowID?
    ) -> [TransientWindow] {
        guard presentsPanels, mode == .area, purpose == .screenshot, !holdsStill,
              !allInOne, !fixedSize else { return [] }
        return WindowCatalog.transientWindows(
            layout: layout, frontmostPID: frontmostPID, includingOwnWindowID: includingOwnWindowID
        )
    }

    static func shouldCaptureLiveContent(
        mode: OverlayController.Mode, purpose: OverlayController.Purpose, holdsStill: Bool,
        allInOne: Bool, windowCount: Int
    ) -> Bool {
        mode == .area && purpose == .screenshot && !holdsStill && !allInOne && windowCount > 0
    }

    static func shouldObserveDisappearance(
        _ candidates: [TransientWindow], onScreenOwners: [OnScreenWindowOwner]
    ) -> Bool {
        candidates.contains { candidate in
            !candidate.keepsWhenPresent && onScreenOwners.contains {
                $0.id == candidate.id && $0.ownerPID == candidate.ownerPID
            }
        }
    }

    #if DEBUG
    static func captureFrame(
        injected: CapturedFrame?, using capture: () async throws -> CapturedFrame
    ) async throws -> CapturedFrame {
        if let injected { return injected }
        return try await capture()
    }
    #endif

    static func scopedOwnWindowID(
        mode: OverlayController.Mode, purpose: OverlayController.Purpose, requested: CGWindowID?
    ) -> CGWindowID? {
        mode == .area && purpose == .screenshot ? requested : nil
    }

    static func makeSnapshots(
        for windows: [TransientWindow], capturedFrames: [CapturedFrame]
    ) -> [TransientCaptureSnapshot] {
        capturedFrames.flatMap { frame in
            windows.compactMap { window in
                let region = window.frame.intersection(frame.frame)
                guard !region.isNull, !region.isEmpty else { return nil }
                return TransientCaptureSnapshot(frame: frame, regions: [region], windowID: window.id)
            }
        }
    }

    static func mergingSnapshots(
        _ snapshots: [TransientCaptureSnapshot], with additions: [TransientCaptureSnapshot]
    ) -> [TransientCaptureSnapshot] {
        var merged = snapshots
        for addition in additions {
            let repeats = merged.contains {
                $0.regions == addition.regions && $0.frame.frame == addition.frame.frame
                    && $0.compositing == addition.compositing && $0.windowID == addition.windowID
            }
            guard !repeats else { continue }
            // A desktop patch already contains the popup composited with the desktop.
            // Blending the same translucent pixels over it would increase their opacity.
            let visible = addition.regions.filter { region in
                addition.compositing == .replace || !merged.contains { snapshot in
                    snapshot.compositing == .replace && snapshot.frame.frame.contains(region)
                        && snapshot.regions.contains { $0.contains(region) }
                }
            }
            guard !visible.isEmpty else { continue }
            merged.append(TransientCaptureSnapshot(
                frame: addition.frame, regions: visible, compositing: addition.compositing, windowID: addition.windowID
            ))
        }
        return merged
    }

    private func captureTargets(
        _ windows: [TransientWindow], requestedOwnWindowID: CGWindowID?,
        canCaptureOwnWindow: @MainActor (CGWindowID) async throws -> Bool,
        isCurrent: @MainActor () -> Bool
    ) async -> [TransientWindow]? {
        guard let requestedOwnWindowID, windows.contains(where: { $0.id == requestedOwnWindowID }) else {
            return windows
        }
        do {
            let canCapture = try await canCaptureOwnWindow(requestedOwnWindowID)
            guard isCurrent() else { return nil }
            if canCapture { return windows }
        } catch {
            guard isCurrent() else { return nil }
        }
        return windows.filter { $0.id != requestedOwnWindowID }
    }

    private func captureDisplayFrames(
        _ candidates: [TransientWindow], request: CaptureRequest
    ) async -> [CapturedFrame] {
        var capturedFrames: [CapturedFrame] = []
        let fallbackDisplays = request.fallbackDisplays()
        let ownWindowID = request.requestedOwnWindowID.flatMap { requestedID in
            candidates.contains(where: { $0.id == requestedID }) ? requestedID : nil
        }
        await OverlayWindowSnapshotSession.beforeTakingFocus {
            for display in request.displays {
                guard !Task.isCancelled, request.isCurrent() else { return }
                let regions = candidates.filter { $0.frame.intersects(display.frame) }.map(\.frame)
                if regions.isEmpty, !fallbackDisplays.contains(display.id) { continue }
                if let frame = await self.captureDisplayFrame(
                    display, hasWindowRegion: !regions.isEmpty, ownWindowID: ownWindowID, request: request
                ) {
                    capturedFrames.append(frame)
                }
            }
        }
        return capturedFrames
    }

    private func captureDisplayFrame(
        _ display: DisplayInfo, hasWindowRegion: Bool, ownWindowID: CGWindowID?, request: CaptureRequest
    ) async -> CapturedFrame? {
        do {
            let frame = try await request.captureDisplay(display, ownWindowID, wantsHDR)
            guard !Task.isCancelled, request.isCurrent() else { return nil }
            request.didCaptureFrame(frame)
            return hasWindowRegion ? frame : nil
        } catch {
            guard !Task.isCancelled, request.isCurrent() else { return nil }
            Log.capture.error("Transient frame for display \(display.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
