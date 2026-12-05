import AppKit
import OMSCore

/// Owns the candidates and transient state for All-In-One's automatic window hover and click selection.
@MainActor
final class OverlayAutomaticWindowSelection {
    private(set) var candidates: [WindowTarget] = []
    var hovered: OverlayController.HoveredWindow?
    var pressed: OverlayController.HoveredWindow?
    var wasCycled = false

    private var catalogRequested = false
    private var catalogRequestID = UUID()
    private var pointerHitTester: WindowPointerHitTester?

    func beginSession() {
        candidates = []
        catalogRequested = false
        catalogRequestID = UUID()
        hovered = nil
        pressed = nil
        wasCycled = false
    }

    func setCandidates(_ targets: [WindowTarget], loadedByInjection: Bool = false) {
        catalogRequestID = UUID()
        candidates = targets
        catalogRequested = loadedByInjection
    }

    func mapCandidates(_ transform: (WindowTarget) -> WindowTarget) {
        candidates = candidates.map(transform)
    }

    func clearCandidates() {
        candidates = []
        catalogRequested = false
        catalogRequestID = UUID()
        hovered = nil
        pressed = nil
        wasCycled = false
    }

    func installPointerHitTester(_ tester: WindowPointerHitTester) {
        pointerHitTester?.close()
        pointerHitTester = tester
    }

    func closePointerHitTester() {
        pointerHitTester?.close()
        pointerHitTester = nil
        wasCycled = false
    }

    func pointerHitsWindow(
        _ target: WindowTarget, at point: CGPoint, isActive: Bool, hasActiveDrag: Bool, hasWindowPicker: Bool
    ) -> Bool {
        guard isActive, !hasActiveDrag, !hasWindowPicker else { return target.frame.contains(point) }
        return pointerHitTester?.hits(target, at: point) ?? target.frame.contains(point)
    }

    func updateHover(
        at point: CGPoint, isEnabled: Bool, in layout: DisplayLayout,
        hits: ((WindowTarget, CGPoint) -> Bool)? = nil
    ) {
        hovered = isEnabled
            ? layout.display(at: point).flatMap {
                OverlayWindowTargeting.hoveredWindow(at: point, in: candidates, on: $0, hits: hits)
            }
            : nil
    }

    func press(
        at point: CGPoint, on display: DisplayInfo, previousPointer: CGPoint?, isEnabled: Bool,
        hits: ((WindowTarget, CGPoint) -> Bool)? = nil
    ) {
        guard isEnabled else {
            pressed = nil
            return
        }
        if previousPointer == point, let hovered, hovered.display.id == display.id, hovered.area.contains(point) {
            pressed = hovered
        } else {
            pressed = OverlayWindowTargeting.hoveredWindow(at: point, in: candidates, on: display, hits: hits)
        }
    }

    func release(after selection: SelectionModel) -> OverlayController.HoveredWindow? {
        defer { pressed = nil }
        return OverlayWindowTargeting.pressedWindow(pressed, after: selection)
    }

    @discardableResult
    func cycle(
        at point: CGPoint, on display: DisplayInfo, backward: Bool,
        hits: ((WindowTarget, CGPoint) -> Bool)? = nil
    ) -> Bool {
        let visibleCandidates = candidates.filter { AreaFrame.fitted($0.frame, in: display.frame) != nil }
        let hitTest: (WindowTarget, CGPoint) -> Bool = hits ?? { $0.frame.contains($1) }
        guard let target = WindowCatalog.cycledTarget(
            from: hovered?.window, at: point, in: visibleCandidates, backward: backward, hits: hitTest
        ), let area = AreaFrame.fitted(target.frame, in: display.frame) else { return false }
        wasCycled = true
        hovered = OverlayController.HoveredWindow(window: target, area: area, display: display)
        return true
    }

    func loadCandidates(
        for controller: OverlayController, prefetchingOn display: DisplayInfo? = nil, near start: CGPoint? = nil
    ) {
        guard controller.isAllInOne, !controller.allInOneAreaOnly, !catalogRequested,
              controller.windowPicker == nil,
              controller.entries.values.allSatisfy({ $0.view.mode == .area }) else { return }
        catalogRequested = true
        let requestID = UUID()
        catalogRequestID = requestID
        let session = controller.session
        let layout = controller.currentLayout
        let snapshot = controller.windowSnapshot
        let probe = LatencyProbe("overlay.windows")
        let sceneTargets = controller.windowCaptureScene?.targets.filter { $0.pid != getpid() }
        Task { [weak self, weak controller] in
            let windows: [WindowTarget]
            if let sceneTargets {
                windows = sceneTargets
            } else {
                windows = await Task.detached(priority: .userInitiated) {
                    snapshot(layout, getpid())
                }.value
            }
            probe.end()
            guard let self, let controller, controller.isActive, session == controller.session,
                  catalogRequestID == requestID, controller.windowPicker == nil else { return }
            candidates = windows.map {
                OverlayWindowTargeting.resolvedTarget($0, pregrabbedWindow: controller.pregrabbedWindow(for: $0))
            }
            let point = controller.pointer ?? NSEvent.mouseLocation
            controller.updateHover(at: point)
            if let display, let start {
                controller.windowSnapshotSession.startWindowPrefetch(
                    controller: controller, candidates.filter { !$0.isPopupMenu }, on: display, near: start
                )
            }
        }
    }
}
