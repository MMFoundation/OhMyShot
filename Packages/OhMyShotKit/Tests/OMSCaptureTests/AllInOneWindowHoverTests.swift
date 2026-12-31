import AppKit
import OMSCore
import OMSDesign
import Testing
@testable import OMSCapture

/// All-In-One before anything is chosen: the window under the pointer is highlighted, cut to the display it is on, and a
/// click on it frames it, while a drag still chooses an area.
@MainActor
struct AllInOneWindowHoverTests {
    /// Two 2× displays side by side, 800 × 600 points each.
    private static let left = DisplayInfo(
        id: 1, name: "Left", frame: CGRect(x: 0, y: 0, width: 800, height: 600), pixelSize: CGSize(width: 1600, height: 1200),
        backingScale: 2, maximumPotentialEDR: 1
    )
    private static let right = DisplayInfo(
        id: 2, name: "Right", frame: CGRect(x: 800, y: 0, width: 800, height: 600), pixelSize: CGSize(width: 1600, height: 1200),
        backingScale: 2, maximumPotentialEDR: 1
    )
    /// Front to back, as the window list has them.
    private static let front = WindowTarget(id: 10, frame: CGRect(x: 100, y: 100, width: 300, height: 200), ownerName: "Notes", title: nil)
    private static let back = WindowTarget(id: 20, frame: CGRect(x: 50, y: 50, width: 600, height: 400), ownerName: "Safari", title: nil)
    private static let across = WindowTarget(id: 30, frame: CGRect(x: 700, y: 480, width: 300, height: 100), ownerName: "Terminal", title: nil)
    private static let windows = [front, back, across]

    @Test func theFrontmostWindowUnderThePointerIsHighlighted() {
        let onFront = OverlayController.hoveredWindow(at: CGPoint(x: 150, y: 150), in: Self.windows, on: Self.left)
        #expect(onFront?.window == Self.front && onFront?.area == Self.front.frame && onFront?.display == Self.left)
        let onBack = OverlayController.hoveredWindow(at: CGPoint(x: 600, y: 400), in: Self.windows, on: Self.left)
        #expect(onBack?.window == Self.back && onBack?.area == Self.back.frame)
        #expect(OverlayController.hoveredWindow(at: CGPoint(x: 20, y: 20), in: Self.windows, on: Self.left) == nil)
        #expect(OverlayController.hoveredWindow(at: CGPoint(x: 150, y: 150), in: [], on: Self.left) == nil)
    }

    /// A window across two displays is highlighted, and framed, only as far as the display the pointer is on.
    @Test func aWindowAcrossDisplaysIsCutToTheOneUnderThePointer() {
        let onLeft = OverlayController.hoveredWindow(at: CGPoint(x: 750, y: 500), in: Self.windows, on: Self.left)
        #expect(onLeft?.window == Self.across && onLeft?.area == CGRect(x: 700, y: 480, width: 100, height: 100))
        let onRight = OverlayController.hoveredWindow(at: CGPoint(x: 900, y: 500), in: Self.windows, on: Self.right)
        #expect(onRight?.window == Self.across && onRight?.area == CGRect(x: 800, y: 480, width: 200, height: 100))
        // The pointer is on the other display.
        #expect(OverlayController.hoveredWindow(at: CGPoint(x: 900, y: 500), in: Self.windows, on: Self.left) == nil)
    }

    /// Too little of a window on the display to frame as an area is not highlighted.
    @Test func aSliverOnTheDisplayIsNotHighlighted() {
        let edge = WindowTarget(id: 40, frame: CGRect(x: 790, y: 100, width: 400, height: 300), ownerName: "Mail", title: nil)
        #expect(OverlayController.hoveredWindow(at: CGPoint(x: 795, y: 200), in: [edge], on: Self.left) == nil)
        let onRight = OverlayController.hoveredWindow(at: CGPoint(x: 900, y: 200), in: [edge], on: Self.right)
        #expect(onRight?.area == CGRect(x: 800, y: 100, width: 390, height: 300))
    }

    @Test func multiWindowSetupUsesADisplayIntersectingTheTargets() {
        let onRight = WindowTarget(id: 41, frame: CGRect(x: 900, y: 100, width: 200, height: 120), ownerName: "Right", title: nil)
        let anotherOnRight = WindowTarget(id: 42, frame: CGRect(x: 1_150, y: 180, width: 240, height: 160), ownerName: "Also right", title: nil)
        let layout = DisplayLayout(displays: [Self.left, Self.right])
        #expect(OverlayController.displayForSetup(targets: [onRight, anotherOnRight], in: layout) == Self.right)
    }

    @Test func onlyAnUnchangedFramedWindowRetainsItsWindowTarget() {
        let framed = (window: Self.front, area: Self.front.frame)
        #expect(OverlayController.framedWindow(framed, matching: Self.front.frame) == Self.front)
        #expect(OverlayController.framedWindow(framed, matching: Self.front.frame.offsetBy(dx: 1, dy: 0)) == nil)
        #expect(OverlayController.framedWindow(nil, matching: Self.front.frame) == nil)
    }

    @Test func shiftSelectionAddsAndRemovesHoveredWindowsInOrder() {
        let selected = OverlayController.toggledWindow(Self.back, in: [])
        #expect(selected == [Self.back])
        let both = OverlayController.toggledWindow(Self.front, in: selected)
        #expect(both == [Self.back, Self.front])
        #expect(OverlayController.toggledWindow(Self.back, in: both) == [Self.front])
    }

    @Test func outlinesUseOnlyCompleteUniformCornerData() {
        #expect(WindowCorners.uniformRadius([0, 0, 0, 0]) == 0)
        #expect(WindowCorners.uniformRadius([16, 16, 16, 16]) == 16)
        #expect(WindowCorners.uniformRadius([16, 16, 0, 0]) == nil)
        #expect(WindowCorners.uniformRadius([16]) == nil)
        for value in [NSNumber(value: Double.infinity), NSNumber(value: Double.nan), -1, NSNumber(value: true)] {
            #expect(WindowCorners.uniformRadius(Array(repeating: value, count: 4)) == nil)
        }
        let targets = WindowCorners.applying(to: Self.windows) { ids in
            #expect(ids == [10, 20, 30])
            return [30: 16, 10: 0]
        }
        #expect(targets.map(\.cornerRadius) == [0, 12, 16])
        #expect(targets == Self.windows) // Corner metadata must not alter selection identity.
        #expect(targets[2].with(frame: Self.front.frame).cornerRadius == 16)
        let fallback = WindowCorners.applying(to: Self.windows) { _ in [:] }
        #expect(fallback.allSatisfy { $0.cornerRadius == 12 })
    }

    @Test func clippingAnOffscreenWindowDoesNotShiftTheNextRadius() throws {
        let frames = [Self.front.frame, Self.across.frame]
        let paths = OverlayView.windowPaths(frames, radii: [16, 0], on: Self.right, flipped: true)
        try #require(paths.count == 1)
        #expect(paths[0].contains(CGPoint(x: 199.5, y: 20.5)))
        let fallback = OverlayView.windowPaths(frames, radii: [16], on: Self.right, flipped: true)
        #expect(fallback.first?.contains(CGPoint(x: 199.5, y: 20.5)) == false)
    }

    @Test func windowHoverOutlineUsesContinuousRoundedCorners() throws {
        let rect = CGRect(x: 20, y: 30, width: 200, height: 140)
        let path = try #require(OverlayView.windowPath(rect, on: Self.left))
        #expect(path.boundingBox == rect)
        #expect(!path.contains(CGPoint(x: rect.minX, y: rect.minY)))
        #expect(path.contains(CGPoint(x: rect.midX, y: rect.minY)))
        // A window drawn with square corners has them, and one across displays is cut square where its display ends.
        let corner = CGPoint(x: rect.minX + 0.5, y: rect.minY + 0.5)
        #expect(try #require(OverlayView.windowPath(rect, radius: 0, on: Self.left)).contains(corner))
        let cut = try #require(OverlayView.windowPath(Self.across.frame, on: Self.left))
        #expect(cut.contains(CGPoint(x: 799.5, y: 480.5)) && !cut.contains(CGPoint(x: 700.5, y: 480.5)))
    }

    /// Window mode fills the window under the pointer with the accent, in the shape it is drawn with, and gives it an
    /// edge only while it is clicked.
    @Test(arguments: [OverlayController.Purpose.screenshot, .record, .text], [0, 16])
    func windowModeTintsTheHoveredWindowUntilItIsClicked(purpose: OverlayController.Purpose, radius: CGFloat) throws {
        let view = OverlayView(display: Self.left)
        defer { view.clear() }
        var window = Self.front
        window.cornerRadius = radius
        view.reset(pointer: CGPoint(x: 150, y: 150), mode: .window, windows: [window, Self.back], showsToolbar: false, purpose: purpose)
        // Just inside the corner of a 12 pt radius, so only the window's own tells.
        let corner = CGPoint(x: 104, y: 104), inside = CGPoint(x: 150, y: 101)
        #expect(view.windowTint.path?.contains(corner) == (radius == 0) && view.windowTint.path?.contains(inside) == true)
        #expect(view.border.path == nil && view.outline.path == nil)
        view.mouseDown(with: try overlayMouseEvent(.leftMouseDown, at: CGPoint(x: 150, y: 150)))
        #expect(view.border.path?.contains(corner) == (radius == 0) && view.border.path?.contains(inside) == true && view.windowTint.path == nil)
    }

    /// Return takes the window without a press: waiting for its picture, it shows as taken.
    @Test func aWindowWaitingForAnnotationHasItsEdge() {
        let view = OverlayView(display: Self.left)
        defer { view.clear() }
        view.reset(pointer: CGPoint(x: 150, y: 150), mode: .window, windows: [Self.front], showsToolbar: false, purpose: .annotate)
        #expect(view.windowTint.path != nil && view.border.path == nil)
        view.awaitAnnotation()
        #expect(view.windowTint.path == nil && view.border.path != nil)
    }

    @Test func waitingForLockedWindowsDoesNotTintTheUnselectedCandidate() {
        let view = OverlayView(display: Self.left)
        defer { view.clear() }
        view.reset(pointer: CGPoint(x: 150, y: 150), mode: .window, windows: Self.windows, showsToolbar: false, purpose: .annotate)
        view.setSelectedWindows([Self.across])
        #expect(view.windowTint.path != nil)
        view.awaitAnnotation()
        #expect(view.windowTint.path == nil)
        #expect(view.lockedBorder.path != nil)
        #expect(view.room.path?.contains(CGPoint(x: 150, y: 150), using: .evenOdd) == true)
    }

    /// A press keeps the window under it while it stays within the drag threshold (under 4 pixels either way), and lets
    /// it go for good once it is a drag, even when the drag comes back to where it began.
    @Test func aPressIsAClickUntilItIsDragged() throws {
        let pressed = try #require(OverlayController.hoveredWindow(at: CGPoint(x: 150, y: 150), in: Self.windows, on: Self.left))
        var selection = SelectionModel(bounds: Self.left.frame, pixelsPerPoint: Self.left.pixelsPerPoint)
        selection.begin(at: CGPoint(x: 150, y: 150))
        var kept: OverlayController.HoveredWindow? = OverlayController.pressedWindow(pressed, after: selection)
        #expect(kept == pressed)
        // A pixel's jitter is still a click.
        selection.drag(to: CGPoint(x: 151, y: 149))
        kept = OverlayController.pressedWindow(kept, after: selection)
        #expect(kept == pressed)
        // Wide but not tall is no drag either, as Capture Area counts it.
        selection.drag(to: CGPoint(x: 250, y: 149.5))
        kept = OverlayController.pressedWindow(kept, after: selection)
        #expect(kept == pressed)
        selection.drag(to: CGPoint(x: 250, y: 100))
        kept = OverlayController.pressedWindow(kept, after: selection)
        #expect(kept == nil)
        selection.drag(to: CGPoint(x: 150, y: 150))
        #expect(selection.isTooSmall)
        kept = OverlayController.pressedWindow(kept, after: selection)
        #expect(kept == nil)
    }

    /// The highlight is drawn as window mode draws its window, named with the size a click frames, until a drag makes a
    /// selection.
    @Test func theHighlightStandsForTheSelectionUntilADrag() throws {
        let view = OverlayView(display: Self.left)
        view.reset(pointer: CGPoint(x: 150, y: 150), mode: .area, windows: [], showsToolbar: false, purpose: .screenshot, allInOne: true)
        let hovered = try #require(OverlayController.hoveredWindow(at: CGPoint(x: 600, y: 400), in: Self.windows, on: Self.left))
        view.highlight(hovered)
        #expect(view.sizePill.text == "Safari  ·  1200 × 800")
        #expect(view.accessibilityValue() as? String == "Safari  ·  1200 × 800")

        var selection = SelectionModel(bounds: Self.left.frame, pixelsPerPoint: Self.left.pixelsPerPoint)
        selection.begin(at: CGPoint(x: 600, y: 400))
        selection.drag(to: CGPoint(x: 601, y: 399))
        view.show(selection: selection, showsReading: true, isDragging: true)
        #expect(view.sizePill.text == "Safari  ·  1200 × 800")

        selection.drag(to: CGPoint(x: 700, y: 350))
        view.highlight(nil)
        view.show(selection: selection, showsReading: true, isDragging: true)
        #expect(view.sizePill.text == "200 × 100")
    }

    @Test func shiftSelectedWindowsInAreaModeShowCountAndIgnoreEdgeTouchingWindows() throws {
        let view = OverlayView(display: Self.left)
        view.reset(pointer: CGPoint(x: 150, y: 150), mode: .area, windows: [], showsToolbar: false, purpose: .screenshot, allInOne: true)
        let touchingRight = WindowTarget(id: 50, frame: CGRect(x: 800, y: 100, width: 200, height: 150), ownerName: "Other", title: nil)
        let second = WindowTarget(id: 51, frame: CGRect(x: 150, y: 120, width: 300, height: 200), ownerName: "Mail", title: nil)
        view.setSelectedWindows([Self.front, touchingRight])
        #expect(view.sizePill.text == "2 windows  ·  600 × 400")

        view.setSelectedWindows([Self.back])
        #expect(view.sizePill.text == "Safari  ·  1200 × 800")
        #expect(view.accessibilityValue() as? String == "Safari  ·  1200 × 800")

        view.setSelectedWindows([second])
        let hovered = try #require(OverlayController.hoveredWindow(at: CGPoint(x: 150, y: 150), in: Self.windows, on: Self.left))
        view.highlight(hovered)
        #expect(view.sizePill.text == "2 windows  ·  700 × 440")

        view.highlight(nil)
        view.setSelectedWindows([second, Self.front])
        #expect(view.sizePill.text == "2 windows  ·  700 × 440")
    }
}
