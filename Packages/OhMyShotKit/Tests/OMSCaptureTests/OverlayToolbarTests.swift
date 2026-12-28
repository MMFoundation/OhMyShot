import AppKit
import OMSCore
import Testing
@testable import OMSCapture

/// The pointer over the overlay's bar: the system's arrow there, the drawn crosshair everywhere else.
@MainActor
struct OverlayToolbarTests {
    private static let display = DisplayInfo(
        id: 1, name: "Test", frame: CGRect(x: 1200, y: -200, width: 1440, height: 900),
        pixelSize: CGSize(width: 2880, height: 1800), backingScale: 2, maximumPotentialEDR: 1
    )

    private func makeView(showsToolbar: Bool = true) -> OverlayView {
        let view = OverlayView(display: Self.display)
        view.reset(pointer: CGPoint(x: 1800, y: 400), mode: .area, windows: [], showsToolbar: showsToolbar)
        return view
    }

    private func global(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x + Self.display.frame.minX, y: point.y + Self.display.frame.minY)
    }

    @Test func overTheBarTheArrowShowsInPlaceOfTheCrosshair() {
        let view = makeView()
        view.layoutSubtreeIfNeeded()
        let bar = view.toolbar.frame
        let onBar = global(CGPoint(x: bar.midX, y: bar.midY))
        view.movePointer(to: onBar)
        #expect(view.wantsSystemCursor(at: onBar))
        #if DEBUG
        #expect(!view.debugPointerLayers.crosshair && view.debugPointerLayers.loupe == nil && view.debugPointerLayers.colorReading == nil)
        #endif

        let offBar = global(CGPoint(x: bar.midX, y: bar.maxY + 200))
        view.movePointer(to: offBar)
        #expect(!view.wantsSystemCursor(at: offBar))
        #if DEBUG
        #expect(view.debugPointerLayers.crosshair)
        #endif
    }

    @Test func aDragOverTheFadedBarKeepsTheCrosshair() {
        let view = makeView()
        view.layoutSubtreeIfNeeded()
        let bar = view.toolbar.frame
        let onBar = global(CGPoint(x: bar.midX, y: bar.midY))
        var selection = SelectionModel(bounds: Self.display.frame, pixelsPerPoint: Self.display.pixelsPerPoint)
        selection.begin(at: global(CGPoint(x: bar.midX - 300, y: bar.maxY + 300)))
        selection.drag(to: onBar, modifiers: [], snapping: nil)
        view.show(selection: selection, showsReading: true, isDragging: true)
        view.movePointer(to: onBar)
        #expect(!view.wantsSystemCursor(at: onBar))
        #if DEBUG
        #expect(view.debugPointerLayers.crosshair)
        #endif
    }

    @Test func withoutABarThePointerIsAlwaysDrawn() {
        let view = makeView(showsToolbar: false)
        view.layoutSubtreeIfNeeded()
        let point = global(CGPoint(x: 720, y: 60))
        view.movePointer(to: point)
        #expect(!view.wantsSystemCursor(at: point))
        #if DEBUG
        #expect(view.debugPointerLayers.crosshair)
        #endif
    }

    #if DEBUG
    @Test(arguments: [1, 2], [OverlayController.Purpose.scroll, .screenshot])
    func narrowReleasesRestoreTheBarOnEveryDisplay(scale: Int, purpose: OverlayController.Purpose) throws {
        let displays = OverlayPanelTestFixtures.displays().prefix(2).map { display in
            DisplayInfo(id: display.id, name: display.name, frame: display.frame.offsetBy(dx: 100_000, dy: 0),
                        pixelSize: CGSize(width: 800 * scale, height: 600 * scale), backingScale: CGFloat(scale), maximumPotentialEDR: 1)
        }
        let controller = OverlayController(layoutProvider: { DisplayLayout(displays: displays) },
                                           capturer: ScreenCapturer(content: ShareableContentCache()))
        controller.presentsPanels = false
        controller.freezesScreen = false
        controller.injectHoverWindows([])
        var notices: [String] = []
        controller.onNotice = { notices.append($0) }
        var results: [OverlayController.Outcome] = []
        defer { controller.cancel() }
        let start = CGPoint(x: displays[0].frame.midX, y: displays[0].frame.midY)
        func begin() throws -> OverlayView {
            controller.injectedFrames = try OverlayPanelTestFixtures.frameDictionary(for: displays)
            controller.begin(purpose: purpose, options: .init(allInOne: purpose == .screenshot ? .init() : nil)) { results.append($0) }
            return try #require(controller.overlayView(for: displays[0].id))
        }
        func drag(_ view: OverlayView, width: CGFloat, height: CGFloat) {
            controller.overlayView(view, didMovePointerTo: start)
            controller.overlayView(view, didPressAt: start)
            controller.overlayView(view, didDragTo: CGPoint(x: start.x + width, y: start.y + height), modifiers: [])
            controller.overlayView(view, didReleaseWith: [])
        }
        for width in [CGFloat(16), 17] {
            let view = try begin()
            let other = try #require(controller.overlayView(for: displays[1].id))
            let before = notices.count
            drag(view, width: 10, height: 80)
            drag(view, width: 80, height: 15)
            #expect(!view.isDraggingSelection && !other.isDraggingSelection)
            #expect(view.toolbar.alphaValue == 1)
            #expect(notices.count == before + 2)
            #expect(notices.last?.contains("\(16 * scale)") == true)
            #expect(controller.allInOneSetup == nil && controller.scrollingSetup == nil)
            controller.overlayView(view, didPressAt: start)
            view.keyDown(with: try OverlayPanelTestFixtures.key(51))
            #expect(!view.isDraggingSelection && !other.isDraggingSelection)
            drag(view, width: width, height: 80)
            #expect((controller.allInOneSetup?.area ?? controller.scrollingSetup?.area)?.width == width)
            controller.cancel()
        }
        let view = try begin()
        drag(view, width: 15, height: 80)
        view.rightMouseDown(with: try overlayMouseEvent(.rightMouseDown, at: .zero))
        #expect(!controller.isActive && results.count == 3)
        controller.injectedFrames = try OverlayPanelTestFixtures.frameDictionary(for: displays)
        controller.begin { results.append($0) }
        let plain = try #require(controller.overlayView(for: displays[0].id))
        drag(plain, width: 10, height: 8)
        #expect(results.last?.takenArea?.size == CGSize(width: 10, height: 8))
    }
    #endif
}
