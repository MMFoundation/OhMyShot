import AppKit
import OMSCore
import OSLog

/// Owns the candidates and transient state for All-In-One's automatic window hover and click selection.
@MainActor
final class OverlayAutomaticWindowSelection {
    private weak var controller: OverlayController?

    private(set) var candidates: [WindowTarget] = []
    var hovered: OverlayController.HoveredWindow?
    var pressed: OverlayController.HoveredWindow?
    var wasCycled = false

    private var catalogRequested = false
    private var catalogRequestID = UUID()
    private var pointerHitTester: WindowPointerHitTester?

    init(controller: OverlayController) {
        self.controller = controller
    }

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

    func pointerHitsWindow(_ target: WindowTarget, at point: CGPoint, usesPreciseHitTesting: Bool) -> Bool {
        guard usesPreciseHitTesting else { return target.frame.contains(point) }
        return pointerHitTester?.hits(target, at: point) ?? target.frame.contains(point)
    }

    func setHoveredWindow(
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

    func press(at point: CGPoint, on display: DisplayInfo, previousPointer: CGPoint?) {
        guard let controller else {
            pressed = nil
            return
        }
        let isEnabled = canSelectWindowAutomatically && !controller.wantsSystemCursor(at: point)
        press(
            at: point, on: display, previousPointer: previousPointer,
            isEnabled: isEnabled, hits: pointerHitsWindow
        )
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

    var canSelectWindowAutomatically: Bool {
        guard let controller else { return false }
        return controller.isActive && controller.isAllInOne && !controller.allInOneAreaOnly
            && controller.hasInputForKeyboardFocus && !controller.regionSelection.hasActiveDrag
            && controller.windowPicker == nil && controller.setup?.superview == nil && !controller.isAnnotating
            && controller.entries.values.allSatisfy { $0.view.mode == .area }
    }

    func updateHover(at point: CGPoint) {
        guard let controller else { return }
        setHoveredWindow(
            at: point,
            isEnabled: canSelectWindowAutomatically && !controller.wantsSystemCursor(at: point),
            in: controller.currentLayout,
            hits: pointerHitsWindow
        )
        showHover()
    }

    func cycleWindow(at point: CGPoint, on display: DisplayInfo, backward: Bool) -> Bool {
        cycle(at: point, on: display, backward: backward, hits: pointerHitsWindow)
    }

    func showHover() {
        guard let controller else { return }
        let shown = controller.regionSelection.hasActiveDrag ? pressed : hovered
        updateHoverViews(controller, shown: shown)
        updateWindowSnapshot(controller, shown: shown)
    }

    private func updateHoverViews(_ controller: OverlayController, shown: OverlayController.HoveredWindow?) {
        let syncSelection = controller.isAllInOne && controller.allInOneMode == nil
            && controller.entries.values.allSatisfy { $0.view.mode == .area }
        let pointsAtWindow = shown != nil || (syncSelection && !controller.allInOneSelectedWindows.isEmpty)
        for (id, entry) in controller.entries {
            updateHoverView(
                entry.view, displayID: id, controller: controller, shown: shown,
                syncSelection: syncSelection, pointsAtWindow: pointsAtWindow
            )
        }
    }

    private func updateHoverView(
        _ view: OverlayView, displayID: CGDirectDisplayID, controller: OverlayController,
        shown: OverlayController.HoveredWindow?, syncSelection: Bool, pointsAtWindow: Bool
    ) {
        if syncSelection { view.setSelectedWindows(controller.allInOneSelectedWindows) }
        view.highlight(displayID == shown?.display.id ? shown : nil)
        if controller.isAllInOne {
            view.markSelection(window: pointsAtWindow, areaOnly: controller.allInOneAreaOnly)
        }
    }

    private func updateWindowSnapshot(_ controller: OverlayController, shown: OverlayController.HoveredWindow?) {
        controller.windowSnapshotSession.updateHoverSnapshot(
            controller: controller,
            for: controller.allInOneMode == nil && controller.windowPicker == nil ? shown?.window : nil
        )
    }

    func toggle(_ target: WindowTarget, on view: OverlayView) {
        guard let controller else { return }
        controller.allInOneSelectedWindows = OverlayController.toggledWindow(
            target, in: controller.allInOneSelectedWindows
        )
        controller.windowSnapshotSession.acquireShiftSelectionSnapshots(
            controller: controller, controller.allInOneSelectedWindows
        )
        showHover()
        view.announceValue()
    }

    func frame(_ clicked: OverlayController.HoveredWindow, modifiers: NSEvent.ModifierFlags) {
        guard let controller, controller.validateLiveTargets([clicked.window]) else { return }
        hovered = nil
        showHover()
        controller.place(clicked.area, startingOn: clicked.display)
        guard let rect = controller.regionSelection.selection.rect,
              !controller.regionSelection.selection.isTooSmall else { return }
        controller.framed = (clicked.window, rect)
        Log.capture.notice("All-In-One window \(clicked.window.id, privacy: .public) clicked: \(NSStringFromRect(rect), privacy: .public) on display \(clicked.display.id, privacy: .public)")
        controller.select(rect, startingOn: clicked.display, modifiers: modifiers, targets: [clicked.window])
    }

    func pointerHitsWindow(_ target: WindowTarget, at point: CGPoint) -> Bool {
        guard let controller else { return target.frame.contains(point) }
        return pointerHitsWindow(
            target, at: point,
            usesPreciseHitTesting: controller.isActive && !controller.regionSelection.hasActiveDrag
                && controller.windowPicker == nil
        )
    }

    func refreshPointerHit() {
        guard let controller, controller.isActive, controller.hasInputForKeyboardFocus,
              !controller.regionSelection.hasActiveDrag, controller.windowPicker == nil,
              !wasCycled else { return }
        let point = controller.pointer ?? NSEvent.mouseLocation
        for entry in controller.entries.values where entry.view.mode == .window {
            entry.view.movePointer(to: point)
        }
        updateHover(at: point)
    }

    func cycleBackward(_ backward: Bool, on view: OverlayView) -> Bool {
        guard canSelectWindowAutomatically, let controller else { return false }
        let point = controller.pointer ?? NSEvent.mouseLocation
        guard cycleWindow(at: point, on: view.display, backward: backward) else { return false }
        controller.pointer = point
        showHover()
        view.announceValue()
        return true
    }

    func confirm(on view: OverlayView, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard canSelectWindowAutomatically, let hovered, hovered.display.id == view.display.id else { return false }
        frame(hovered, modifiers: modifiers)
        return true
    }

    func didCycle(to target: WindowTarget?, from view: OverlayView) {
        guard let controller else { return }
        wasCycled = true
        for entry in controller.entries.values where entry.view !== view {
            entry.view.setHoveredWindow(target)
        }
        if let targetDisplay = target?.display(in: controller.currentLayout), targetDisplay.id != view.display.id {
            controller.giveKeyboard(to: targetDisplay)
        }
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
            self.updateHover(at: point)
            if let display, let start {
                controller.windowSnapshotSession.startWindowPrefetch(
                    controller: controller, candidates.filter { !$0.isPopupMenu }, on: display, near: start
                )
            }
        }
    }
}
