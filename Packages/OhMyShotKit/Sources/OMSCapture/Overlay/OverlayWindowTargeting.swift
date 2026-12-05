import AppKit
import OMSCore

/// Resolves selectable window geometry and pointer hits independently of capture-session routing.
enum OverlayWindowTargeting {
    static func filterSelectionTargets(
        _ targets: [WindowTarget], purpose: OverlayController.Purpose, allInOneMode: AllInOneChoice?
    ) -> [WindowTarget] {
        targets.filter {
            !($0.isOnScreenPopup && (purpose == .record || purpose == .scroll || allInOneMode == .record || allInOneMode == .scroll))
        }
    }

    static func resolvedTarget(
        _ target: WindowTarget, pregrabbedWindow: WindowSnapshot?
    ) -> WindowTarget {
        guard target.hasPaddedPopupBounds, let snapshot = pregrabbedWindow,
              snapshot.frame.frame != snapshot.target.frame else { return target }
        var tight = WindowTarget(id: target.id, frame: snapshot.frame.frame, ownerName: target.ownerName,
                                 title: target.title, pid: target.pid)
        tight.isPopupMenu = target.isPopupMenu
        tight.hasPaddedPopupBounds = target.hasPaddedPopupBounds
        tight.isFocusSensitive = target.isFocusSensitive
        tight.isElevatedDisplayCovering = target.isElevatedDisplayCovering
        return tight
    }

    /// The frontmost target under `point`, clipped to the display and large enough to frame.
    static func hoveredWindow(
        at point: CGPoint, in windows: [WindowTarget], on display: DisplayInfo,
        hits: ((WindowTarget, CGPoint) -> Bool)? = nil
    ) -> OverlayController.HoveredWindow? {
        guard display.frame.contains(point) else { return nil }
        for window in windows where hits?(window, point) ?? window.frame.contains(point) {
            if let area = AreaFrame.fitted(window.frame, in: display.frame) {
                return OverlayController.HoveredWindow(window: window, area: area, display: display)
            }
        }
        return nil
    }

    /// Keeps a pressed target while its selection remains a click, and releases it once the pointer drags.
    static func pressedWindow(
        _ window: OverlayController.HoveredWindow?, after selection: SelectionModel
    ) -> OverlayController.HoveredWindow? {
        selection.isTooSmall ? window : nil
    }
}
