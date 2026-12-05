import AppKit
import OMSCore
import OSLog

// MARK: - Selecting

extension OverlayController {
    /// Sets the selection to `rect`, as a drag from its top-left corner to its bottom-right would.
    func place(_ rect: CGRect, startingOn display: DisplayInfo) {
        regionSelection.start(on: display, using: regionSelectionContext, as: .place(rect))
        showSelection()
    }

    var regionSelectionContext: OverlayRegionSelectionInteraction.SelectionContext {
        .init(
            layout: currentLayout,
            purpose: purpose,
            isAllInOne: isAllInOne,
            lockedAspectRatio: options.overrides.lockedAspectRatio,
            keptShape: keptShape
        )
    }

    /// The display a drag over `rect` from its top-left corner would begin on.
    func startDisplay(of rect: CGRect) -> DisplayInfo? {
        let layout = currentLayout
        return layout.display(at: CGPoint(x: rect.minX + 1, y: rect.maxY - 1))
            ?? layout.displays.first { !$0.frame.intersection(rect).isEmpty }
    }

    /// Draws the selection on every display, each its own part. The size reading goes on the display
    /// under the middle of the selection's bottom edge, or else the pointer's.
    func showSelection() {
        let layout = currentLayout
        let reading = regionSelection.selection.rect.flatMap { rect in
            layout.display(at: CGPoint(x: rect.midX, y: rect.minY))
                ?? regionSelection.drag.flatMap { layout.display(at: $0.point) }
                ?? regionSelection.dragDisplay
        }
        for (id, entry) in entries {
            entry.view.show(
                selection: regionSelection.selection,
                showsReading: id == reading?.id,
                isDragging: regionSelection.hasActiveDrag
            )
        }
    }

    /// What a drag snaps to now.
    var dragSnap: TextSnap? {
        Self.snap(textSnapSession.snap, whileChoosing: allInOneMode)
    }

    /// `snap`, unless All-In-One's first drag is choosing a recording's or a scrolling capture's area: that
    /// area is live, so it snaps to nothing.
    static func snap(_ snap: TextSnap?, whileChoosing choice: AllInOneChoice?) -> TextSnap? {
        switch choice {
        case .record?, .scroll?: nil
        case .screenshot?, .text?, nil: snap
        }
    }

    /// Ends the session with an area: handed to in-place annotation, or kept as it was frozen on screen,
    /// or captured once the overlay has gone. `display` is where the drag began; the outcome names the
    /// display holding most of the area.
    func select(
        _ rect: CGRect, startingOn display: DisplayInfo, modifiers: NSEvent.ModifierFlags,
        targets: [WindowTarget] = [], scrollingWindowID: CGWindowID? = nil
    ) {
        if isAllInOne {
            selectAllInOne(rect, on: display, targets: targets, scrollingWindowID: scrollingWindowID)
            return
        }
        switch purpose {
        case .annotate:
            return startAnnotating(on: display.id, area: rect)
        case .record:
            return startRecordingSetup(on: display, target: rect == display.frame ? .display : .area(rect))
        case .scroll:
            startScrollingSetup(on: display, area: rect, windowID: scrollingWindowID)
            return
        case .screenshot, .text, .color, .measure:
            break
        }
        let involved = currentLayout.displays.filter { !$0.frame.intersection(rect).isEmpty }
        let main = involved.max { Self.area(of: $0.frame.intersection(rect)) < Self.area(of: $1.frame.intersection(rect)) } ?? display
        // What was frozen on screen is what is kept: cut from the frames the selection was made on, not
        // captured again once the overlay has gone and whatever it held still has closed.
        let frozen = holdsStill ? frozenArea(rect, on: involved) : nil
        end(.region(rect, display: main, modifiers: modifiers, frozen: frozen))
    }

    /// The area as it was frozen on screen: cut from one display's frame, or put together from each
    /// display's part. Nil when a display's frame has not arrived; the area is then captured live, by
    /// which time a popup may have closed, so that is logged.
    func frozenArea(_ rect: CGRect, on displays: [DisplayInfo]) -> CapturedFrame? {
        let parts = displays.compactMap { entries[$0.id]?.view.frame()?.cropped(to: rect) }
        guard !parts.isEmpty, parts.count == displays.count else {
            Log.capture.notice("Frozen area incomplete, \(parts.count, privacy: .public) of \(displays.count, privacy: .public) display(s): captured live")
            return nil
        }
        guard parts.count > 1 else { return parts[0] }
        let scale = displays.map(\.pixelsPerPoint).max() ?? parts[0].pixelsPerPoint
        return CapturedFrame.stitched(parts, covering: rect, pixelsPerPoint: scale)
    }

    private static func area(of rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }

    /// One line per selection, for telling where a drag stopped: the area, the last and highest points
    /// the drag reached, and whether each panel covers its whole display.
    func logSelection(_ rect: CGRect, from display: DisplayInfo, endingAt point: CGPoint, highest top: CGFloat) {
        let panels = entries.values.map { entry in
            entry.panel.frame == entry.view.display.frame
                ? "\(entry.view.display.id) covers its display"
                : "\(entry.view.display.id) at \(NSStringFromRect(entry.panel.frame)) on \(NSStringFromRect(entry.view.display.frame))"
        }.sorted().joined(separator: ", ")
        Log.capture.notice("Selection \(NSStringFromRect(rect), privacy: .public) from display \(display.id, privacy: .public), last point \(NSStringFromPoint(point), privacy: .public), highest y \(top, privacy: .public); panels: \(panels, privacy: .public)")
    }
}
