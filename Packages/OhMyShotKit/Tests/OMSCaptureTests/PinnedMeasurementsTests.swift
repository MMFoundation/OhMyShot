import AppKit
import OMSCore
import OMSDesign
import Testing
@testable import OMSCapture

/// Measurements pinned from Measure: kept on the display they were measured on, drawn as the ruler drew them in a window
/// over that display that clicks go through, and cleared all at once. Windows are made, never shown.
@MainActor
struct PinnedMeasurementsTests {
    private static let box = RulerMarks.box(CGRect(x: 10, y: 10, width: 20, height: 10), reading: "20 × 10 pt")
    private static let line = RulerMarks.lines(across: RulerLine(at: 5.5, from: 0, to: 40, reading: "40 pt"), down: nil)

    private func display(_ id: CGDirectDisplayID, scale: CGFloat = 2, at origin: CGPoint = .zero, size: CGSize = CGSize(width: 100, height: 60)) -> DisplayInfo {
        DisplayInfo(
            id: id, name: "Display \(id)", frame: CGRect(origin: origin, size: size),
            pixelSize: CGSize(width: size.width * scale, height: size.height * scale), backingScale: scale, maximumPotentialEDR: 1
        )
    }

    /// `display`'s frame: white, with a dark block 40 × 20 points large at (30, 30) from its bottom-left corner.
    private func frame(of display: DisplayInfo) throws -> CapturedFrame {
        let scale = Int(display.backingScale)
        let width = Int(display.frame.width) * scale, height = Int(display.frame.height) * scale
        let context = try OverlayPanelTestFixtures.filledContext(width: width, height: height)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 30 * scale, y: 30 * scale, width: 40 * scale, height: 20 * scale))
        return CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: display.id, frame: display.frame)
    }

    /// The ruler on `display`, its lines out from inside the block once its pixels are in.
    private func ruler(on display: DisplayInfo) async throws -> MeasureOverlay {
        let ruler = MeasureOverlay(display: display)
        ruler.show(try frame(of: display))
        ruler.movePointer(to: CGPoint(x: 45.25, y: 40.25))
        for _ in 0..<200 where !ruler.showsLines {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(ruler.showsLines, "The fixture's pixels did not load")
        return ruler
    }

    private func readings(in layer: CALayer) -> [CATextLayer] {
        let own = (layer as? CATextLayer).map { [$0] } ?? []
        return own + (layer.sublayers ?? []).filter { !$0.isHidden }.flatMap { readings(in: $0) }
    }

    @Test func eachMeasurementStaysOnItsDisplayUntilAllAreCleared() throws {
        let store = PinnedMeasurements(presentsWindows: false)
        let left = display(1), right = display(2, scale: 1, at: CGPoint(x: 100, y: 0))
        #expect(store.isEmpty && !store.clearsOnShortcut(overlayIsUp: false))

        store.pin(Self.line, on: left)
        store.pin(Self.box, on: left)
        store.pin(Self.box, on: right)
        // The same measurement again is pinned already.
        store.pin(Self.box, on: left)
        #expect(store.count == 3)
        #expect(store.marks(on: left.id) == [Self.line, Self.box])
        #expect(store.marks(on: right.id) == [Self.box])
        #expect(Set(store.debugPanels.keys) == [left.id, right.id])
        #expect(store.debugPanels[left.id]?.marks == [Self.line, Self.box])
        #expect(store.debugPanels.values.allSatisfy { !$0.isVisible })

        store.clear()
        #expect(store.isEmpty && store.count == 0 && store.debugPanels.isEmpty)
        #expect(store.marks(on: left.id).isEmpty)
    }

    /// The window lies over its whole display as pins lie over the screen (`PinnedWindow`): above apps' windows, on every
    /// Space and over full-screen apps, and still in Mission Control; clear, and every click goes through it.
    @Test func theWindowLetsEveryClickThroughAndSitsAsPinsDo() throws {
        let store = PinnedMeasurements(presentsWindows: false)
        let display = display(7, at: CGPoint(x: -100, y: 400))
        store.pin(Self.box, on: display)
        let panel = try #require(store.debugPanels[display.id])
        #expect(panel.ignoresMouseEvents)
        #expect(panel.contentView?.hitTest(CGPoint(x: 20, y: 15)) == nil)
        #expect(panel.level == PinnedWindow.level && panel.level == .floating)
        #expect(panel.collectionBehavior == [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary])
        #expect(!panel.isOpaque && panel.backgroundColor == .clear && !panel.hasShadow)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.styleMask.isDisjoint(with: [.titled, .closable, .miniaturizable, .resizable]))
        #expect(!panel.canBecomeKey && !panel.canBecomeMain && !panel.hidesOnDeactivate)
        #expect(panel.frame == display.frame)
    }

    /// What is pinned lies on the live screen where the ruler drew it: in the display's points, in a window over that
    /// display, at a Retina display's device pixels and drawn at its scale, on a display left of and above the main one.
    @Test func aPinnedMeasurementLiesOnScreenWhereTheRulerDrewIt() async throws {
        let store = PinnedMeasurements(presentsWindows: false)
        let retina = display(1, scale: 2), side = display(2, scale: 1, at: CGPoint(x: -100, y: 25))
        for display in [retina, side] {
            let ruler = try await ruler(on: display)
            defer { ruler.clear() }
            let marks = try #require(ruler.pinnable(.all))
            store.pin(marks, on: display)
            guard case .lines(let across?, let down?) = marks else {
                Issue.record("Expected both lines, got \(marks)")
                continue
            }
            // Out to the block's edges, through the middle of the pointer's pixel, on whole device pixels.
            #expect(across.from == 30 && across.to == 70 && down.from == 30 && down.to == 50)
            #expect((across.at * display.backingScale).rounded() == across.at * display.backingScale)
            #expect((down.at * display.backingScale).rounded() == down.at * display.backingScale)
            #expect(across.reading == "40 pt" && down.reading == "20 pt")

            let panel = try #require(store.debugPanels[display.id])
            #expect(panel.marks == [marks])
            #expect(panel.frame == display.frame)
            // The line across starts where the ruler drew it on the screen: the display's left edge plus 30 points.
            #expect(panel.frame.minX + across.from == display.frame.minX + 30)
            #expect(panel.frame.minY + across.at == display.frame.minY + across.at)
            let texts = readings(in: try #require(panel.contentView?.layer))
            #expect(texts.count == 2)
            #expect(texts.allSatisfy { $0.contentsScale == display.backingScale })
        }
        #expect(store.marks(on: retina.id).count == 1 && store.marks(on: side.id).count == 1)
        store.clear()
    }

    /// A display that only moved keeps its measurements, its window going with it; one gone, or another size, takes
    /// them with it.
    @Test func displayChangesKeepMeasurementsOnlyWhereTheyStillLineUp() throws {
        let store = PinnedMeasurements(presentsWindows: false)
        let moved = display(1), resized = display(2, at: CGPoint(x: 100, y: 0)), gone = display(3, at: CGPoint(x: 200, y: 0))
        for display in [moved, resized, gone] { store.pin(Self.box, on: display) }

        let movedNow = display(1, at: CGPoint(x: -100, y: 60))
        store.displaysChanged(to: [movedNow, display(2, at: CGPoint(x: 100, y: 0), size: CGSize(width: 120, height: 60))])
        #expect(store.count == 1)
        #expect(store.marks(on: moved.id) == [Self.box])
        #expect(Set(store.debugPanels.keys) == [moved.id])
        #expect(store.debugPanels[moved.id]?.frame == movedNow.frame)

        store.displaysChanged(to: [movedNow])
        #expect(store.count == 1 && store.debugPanels[moved.id]?.frame == movedNow.frame)
        store.clear()
    }

    /// A reading said for a moment stands in for the box's size, or else for the length across, or the length down when
    /// it tells of that; a line left out stays out.
    @Test func aReadingSaidForAMomentStandsInForTheOneItTellsOf() {
        let across = RulerLine(at: 5.5, from: 0, to: 40, reading: "40 pt"), down = RulerLine(at: 20.5, from: 0, to: 30, reading: "30 pt")
        var saidAcross = across, saidDown = down
        saidAcross.reading = "Copied"
        saidDown.reading = "Copied"
        let lines = RulerMarks.lines(across: across, down: down)
        #expect(lines.saying("Copied", onDown: false) == .lines(across: saidAcross, down: down))
        #expect(lines.saying("Copied", onDown: true) == .lines(across: across, down: saidDown))
        #expect(Self.line.saying("Copied", onDown: true) == Self.line)
        #expect(Self.box.saying("Copied", onDown: true) == .box(CGRect(x: 10, y: 10, width: 20, height: 10), reading: "Copied"))
    }

    /// Pinning one line says so for a moment in that line's reading alone.
    @Test func pinningALineSaysSoInItsReadingAlone() async throws {
        let ruler = try await ruler(on: display(1))
        #expect(ruler.flashPinned(.down) == "Pinned 20 pt")
        let texts = readings(in: ruler.layer).compactMap { $0.string as? String }
        #expect(texts.contains("Pinned 20 pt") && texts.contains("40 pt") && !texts.contains("20 pt"))
    }
}

#if DEBUG
/// Measure's session with measurements pinned: P and the right-click menu pin, the frozen screen shows what is pinned,
/// the measurements outlive the session, and Measure's keys do as they did.
@MainActor
struct MeasurePinningSessionTests {
    private typealias Fixtures = OverlayPanelTestFixtures
    private static let display = DisplayInfo(
        id: 301, name: "Fixture", frame: CGRect(x: 2_000, y: -300, width: 400, height: 300), pixelSize: CGSize(width: 800, height: 600),
        backingScale: 2, maximumPotentialEDR: 1
    )
    /// Inside the block, in global points.
    private static let inside = CGPoint(x: 2_000 + 150.25, y: -300 + 150.25)

    private func controller(pinningInto store: PinnedMeasurements?) -> OverlayController {
        let display = Self.display
        let controller = OverlayController(layoutProvider: { DisplayLayout(displays: [display]) }, capturer: ScreenCapturer(content: ShareableContentCache()))
        controller.presentsPanels = false
        controller.pinnedMeasurements = store
        return controller
    }

    /// The display's frame: white, with a dark block 120 × 60 points large at (100, 100) from its bottom-left corner.
    private func frame() throws -> CapturedFrame {
        let context = try OverlayPanelTestFixtures.filledContext(width: 800, height: 600)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 200, y: 200, width: 240, height: 120))
        return CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: Self.display.id, frame: Self.display.frame)
    }

    /// Measure on the fixture's display, its lines out from inside the block. A session's frames are its own, so each is
    /// handed the fixture's.
    private func measure(with controller: OverlayController) async throws -> OverlayView {
        controller.injectedFrames = [Self.display.id: try frame()]
        controller.begin(mode: .area, purpose: .measure) { _ in }
        let view = try #require(controller.overlayView(for: Self.display.id))
        for _ in 0..<200 where view.frame() == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(view.frame() != nil, "The fixture's frame did not arrive")
        controller.overlayView(view, didMovePointerTo: Self.inside)
        for _ in 0..<200 where view.debugMeasurement == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(view.debugMeasurement == "120 × 60 pt", "Measured \(view.debugMeasurement ?? "nothing")")
        return view
    }

    private func choose(_ title: String, in view: OverlayView) throws {
        let menu = try #require(view.measureMenu())
        let index = menu.indexOfItem(withTitle: title)
        try #require(index >= 0, "No \(title) in \(menu.items.map(\.title))")
        menu.performActionForItem(at: index)
    }

    @Test func onlyConfirmedMeasurementsCanLeaveTheRuler() async throws {
        let store = PinnedMeasurements(presentsWindows: false)
        let controller = controller(pinningInto: store)
        defer { controller.cancel() }
        var copies: [String] = []
        var captures: [RulerMeasurement] = []
        controller.onCopyMeasurement = { text, _, _ in copies.append(text) }
        controller.onCaptureMeasurement = { _, value in captures.append(value) }
        let view = try await measure(with: controller)
        let ruler = try #require(view.measure)
        let copy = try Fixtures.key(8, "c", modifiers: .command)
        let pin = try Fixtures.key(35, "p")
        let capture = try Fixtures.key(3, "f")
        ruler.beginBox(at: CGPoint(x: 15, y: 20))
        ruler.dragBox(to: CGPoint(x: 380, y: 280))
        for pending in [false, true] {
            if pending { view.finishMeasureBox(with: []) }
            try #require(ruler.isFindingEdges == pending)
            #expect(view.performKeyEquivalent(with: copy))
            view.keyDown(with: pin)
            view.keyDown(with: capture)
            view.keyDown(with: try Fixtures.key(36, "\r"))
            try #require(controller.isActive && copies.isEmpty && store.isEmpty && captures.isEmpty)
        }
        view.keyDown(with: try Fixtures.key(36, "\r", modifiers: .option))
        try #require(ruler.isReadyForOutput && !ruler.isFindingEdges)
        #expect(view.performKeyEquivalent(with: copy))
        view.keyDown(with: pin)
        view.keyDown(with: capture)
        #expect(copies == ["365 × 260 pt"] && store.count == 1)
        #expect(captures.first?.shape == .box(CGRect(x: 30, y: 40, width: 730, height: 520)))
        #expect(!controller.isActive)
    }

    @Test func pinnedMeasurementsOutliveTheSessionUntilMeasuresShortcutClearsThem() async throws {
        let store = PinnedMeasurements(presentsWindows: false)
        let controller = controller(pinningInto: store)
        defer { controller.cancel() }
        var view = try await measure(with: controller)
        #expect(view.keyHelp.contains("P pins the measurement to the screen."))

        view.keyDown(with: try Fixtures.key(35, "p"))
        #expect(store.count == 1)
        #expect(view.debugPinnedMarks == store.marks(on: Self.display.id))
        // While Measure is up, its shortcut closes it rather than clear what is pinned.
        #expect(!store.clearsOnShortcut(overlayIsUp: controller.isActive))

        controller.cancel()
        #expect(!controller.isActive && store.count == 1)
        #expect(store.clearsOnShortcut(overlayIsUp: controller.isActive))

        // Measure again: the frozen screen shows what is pinned, and more can be pinned beside it. A right-click opens the
        // menu rather than cancel.
        view = try await measure(with: controller)
        #expect(view.debugPinnedMarks.count == 1)
        view.rightMouseDown(with: try overlayMouseEvent(.rightMouseDown, at: CGPoint(x: 150, y: 150)))
        #expect(controller.isActive)
        #expect(try #require(view.measureMenu()).items.map(\.title) == [
            "Pin Measurement", "Pin Width", "Pin Height", "", "Clear Pinned Measurements",
        ])
        try choose("Pin Height", in: view)
        #expect(store.count == 2 && view.debugPinnedMarks.count == 2)
        guard case .lines(nil, let down?) = store.marks(on: Self.display.id).last else {
            Issue.record("Pin Height pins the line down alone")
            return
        }
        #expect(down.reading == "60 pt")

        try choose("Clear Pinned Measurements", in: view)
        #expect(store.isEmpty && view.debugPinnedMarks.isEmpty && controller.isActive)
        #expect(try #require(view.measureMenu()).items.map(\.title) == ["Pin Measurement", "Pin Width", "Pin Height"])
        controller.cancel()
        #expect(!store.clearsOnShortcut(overlayIsUp: controller.isActive))
    }

    /// F still captures the display with the ruler's measurement, what is pinned left out of it; P pins nothing then.
    @Test func measuresKeysDoAsTheyDidWithMeasurementsPinned() async throws {
        let store = PinnedMeasurements(presentsWindows: false)
        let controller = controller(pinningInto: store)
        defer { controller.cancel() }
        var captured: RulerMeasurement?
        controller.onCaptureMeasurement = { _, measurement in captured = measurement }
        let view = try await measure(with: controller)
        view.keyDown(with: try Fixtures.key(35, "p"))
        let pinned = store.marks(on: Self.display.id)

        view.keyDown(with: try Fixtures.key(17, "t"))
        #expect(controller.measureTolerance == MeasureTolerance.medium.next)
        view.keyDown(with: try Fixtures.key(32, "u"))
        #expect(controller.measureUnit == .pixels)
        #expect(store.marks(on: Self.display.id) == pinned)

        view.keyDown(with: try Fixtures.key(3, "f"))
        #expect(!controller.isActive)
        guard case .lines(_, _, let across, let down)? = captured?.shape else {
            Issue.record("F captures the ruler's lines, got \(String(describing: captured))")
            return
        }
        #expect(across.count == 240 && down.count == 120)
        #expect(store.marks(on: Self.display.id) == pinned)
    }

    /// Without anywhere to pin, P and a right-click do what they did: P nothing, a right-click cancels.
    @Test func withoutAStoreMeasureHasNoMenuAndPinsNothing() async throws {
        let controller = controller(pinningInto: nil)
        defer { controller.cancel() }
        let view = try await measure(with: controller)
        #expect(view.measureMenu() == nil)
        #expect(!view.keyHelp.contains("P pins"))
        view.keyDown(with: try Fixtures.key(35, "p"))
        #expect(view.debugPinnedMarks.isEmpty && controller.isActive)
        view.rightMouseDown(with: try overlayMouseEvent(.rightMouseDown, at: CGPoint(x: 150, y: 150)))
        #expect(!controller.isActive)
    }
}
#endif
