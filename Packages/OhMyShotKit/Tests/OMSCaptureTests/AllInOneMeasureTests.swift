import AppKit
import OMSCore
import Testing
@testable import OMSCapture

/// All-In-One's Measure: the overlay turns into Measure where it stands, on the frame it holds, without its bar.
@MainActor
struct AllInOneMeasureTests {
    /// A 2× display 800 × 600 points with its bottom-left corner at the origin, so its points are global ones.
    private static let display = OverlayPanelTestFixtures.retinaDisplay

    private static func whiteFrame() throws -> CapturedFrame {
        let context = try OverlayPanelTestFixtures.filledContext(width: 1600, height: 1200)
        return CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: display.id, frame: display.frame)
    }

    /// The frame All-In-One holds stays and holds still, on a live screen too; the bar goes, the help is Measure's, and
    /// the ruler measures in the unit given.
    @Test func theOverlayMeasuresOnTheFrameItHolds() throws {
        let frame = try Self.whiteFrame()
        for frozen in [true, false] {
            let view = OverlayView(display: Self.display)
            defer { view.clear() }
            view.reset(pointer: CGPoint(x: 400, y: 300), mode: .area, windows: [], showsToolbar: true, purpose: .screenshot, allInOne: true)
            view.show(frame, frozen: frozen)
            view.layoutSubtreeIfNeeded()
            let bar = view.toolbar.frame
            let onBar = CGPoint(x: bar.midX, y: bar.midY)
            #expect(view.wantsSystemCursor(at: onBar) && view.isFrozen == frozen)

            view.turnToMeasure(pointer: CGPoint(x: 400, y: 300), colorFormat: .hex, unit: .pixels, tolerance: .medium, snapsToContent: false)
            #expect(view.frame()?.image === frame.image, "frozen \(frozen)")
            #expect(view.isFrozen && !view.isAllInOne, "frozen \(frozen)")
            #expect(!view.wantsSystemCursor(at: onBar), "frozen \(frozen)")
            #expect(view.accessibilityHelp()?.hasPrefix("Point at something to measure it") == true)
            try view.dragMeasurementBox(CGRect(x: 100, y: 100, width: 100, height: 50))
            #expect(view.measure?.measurement == MeasureUnit.pixels.reading(width: 200, height: 100, pixelsPerPoint: 2), "frozen \(frozen)")
        }
    }

    /// Turned to before the display's frame has arrived, the ruler takes the frame when it does, held still.
    @Test func aFrameArrivingLaterIsMeasuredHeldStill() throws {
        let view = OverlayView(display: Self.display)
        defer { view.clear() }
        view.reset(pointer: CGPoint(x: 400, y: 300), mode: .area, windows: [], showsToolbar: true, purpose: .screenshot, allInOne: true)
        view.turnToMeasure(pointer: CGPoint(x: 400, y: 300), colorFormat: .hex, unit: .points, tolerance: .medium, snapsToContent: false)
        #expect(view.frame() == nil && !view.isFrozen)
        let frame = try Self.whiteFrame()
        view.show(frame, frozen: OverlayController.Purpose.measure.holdsStill(freezesScreen: false))
        #expect(view.frame()?.image === frame.image && view.isFrozen)
    }

    @Test func theOverlayTurnsToColorOnTheFrameItHolds() throws {
        let frame = try Self.whiteFrame()
        let view = OverlayView(display: Self.display)
        defer { view.clear() }
        view.reset(pointer: CGPoint(x: 400, y: 300), mode: .area, windows: [], showsToolbar: true, purpose: .screenshot, allInOne: true)
        view.show(frame, frozen: false)
        view.turnToColor(pointer: CGPoint(x: 400, y: 300), colorFormat: .hex)
        #expect(view.frame()?.image === frame.image)
        #expect(view.isFrozen && !view.isAllInOne)
        #expect(view.accessibilityHelp()?.hasPrefix("Click or press Return to copy the color") == true)
    }

    @Test func allInOneTogglesSelfTimerDelayBar() {
        let view = OverlayView(display: Self.display)
        defer { view.clear() }
        view.reset(pointer: CGPoint(x: 400, y: 300), mode: .area, windows: [], showsToolbar: true, purpose: .screenshot, allInOne: true)
        #expect(view.selfTimerDelay == nil)
        view.setSelfTimerBar(delay: 5)
        #expect(view.selfTimerDelay == 5)
        #expect(!view.selfTimerBar.isHidden && view.selfTimerBar.alphaValue > 0)
        view.setSelfTimerBar(delay: nil)
        #expect(view.selfTimerDelay == nil)
        #expect(view.selfTimerBar.isHidden || view.selfTimerBar.alphaValue == 0)
    }
}
