import AppKit
import OMSCore
import Testing
@testable import OMSCapture

/// The overlay's panels and views are reused between sessions, so what one session hides a new one must bring back.
@MainActor
struct OverlayEdgeLayersTests {
    private static let display = OverlayPanelTestFixtures.retinaDisplay

    private func reset(_ view: OverlayView) {
        view.reset(pointer: CGPoint(x: 400, y: 300), mode: .area, windows: [], showsToolbar: false, snapsToText: true)
    }

    @Test func aNewSessionShowsTheSelectionsEdgesInPlaceAnnotationHid() {
        let view = OverlayView(display: Self.display)
        reset(view)
        #expect(!view.border.isHidden && !view.snapEdges.isHidden)
        view.enterAnnotation()
        #expect(view.border.isHidden && view.snapEdges.isHidden)
        view.clear()
        reset(view)
        #expect(!view.border.isHidden && !view.snapEdges.isHidden)
    }

    @Test(arguments: [OverlayController.Purpose.screenshot, .annotate])
    func appearanceChangesRespectTheHostAndConfirmedOutlines(purpose: OverlayController.Purpose) {
        let view = OverlayView(display: Self.display)
        defer { view.clear() }
        let point = CGPoint(x: 400, y: 300)
        view.reset(pointer: point, mode: .area, windows: [], showsToolbar: false, purpose: purpose)
        view.awaitAnnotation()
        view.viewDidChangeEffectiveAppearance()
        #expect(!view.room.isHidden && !view.outline.isHidden)
        view.enterAnnotation()
        view.viewDidChangeEffectiveAppearance()
        #expect(view.room.isHidden && view.outline.isHidden && view.border.isHidden)
        view.showConfirmedWindowOutlines([Self.display.frame.insetBy(dx: 100, dy: 80)])
        view.viewDidChangeEffectiveAppearance()
        #expect(view.room.isHidden && !view.outline.isHidden && !view.border.isHidden)
        view.leaveAnnotation(mode: .area, windows: [], showsToolbar: false, pointer: point)
        #expect(!view.room.isHidden && !view.outline.isHidden && !view.snapEdges.isHidden)
        #expect(view.outline.path == nil && view.border.path == nil)
        view.reset(pointer: point, mode: .area, windows: [], showsToolbar: false, purpose: .text)
        view.viewDidChangeEffectiveAppearance()
        #expect(view.room.isHidden && view.outline.isHidden)
    }
}
