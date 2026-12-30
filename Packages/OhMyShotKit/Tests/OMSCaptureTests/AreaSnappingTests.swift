import AppKit
import OMSCore
import OMSDesign
import Synchronization
import Testing
@testable import OMSCapture

#if DEBUG
/// Settings › Capture › Selecting › Snap to windows and panels: while an area is chosen, what is under the pointer is
/// highlighted and a click takes it, while a drag chooses freely.
@MainActor
struct AreaSnappingTests: OverlayControllerTestSupport {
    // Global points, y up: a window, and in it a label under the pointer, the button holding it, and a sidebar.
    private let window = WindowTarget(
        id: 71, frame: CGRect(x: 100_100, y: 100, width: 500, height: 400), ownerName: "Notes", title: nil, pid: 42
    )
    private let label = WindowElement(frame: CGRect(x: 100_170, y: 295, width: 40, height: 14), name: "text")
    private let button = WindowElement(frame: CGRect(x: 100_150, y: 280, width: 80, height: 30), name: "button")
    private let sidebar = WindowElement(frame: CGRect(x: 100_100, y: 100, width: 160, height: 400), name: "group")
    private let onButton = CGPoint(x: 100_180, y: 300)

    private final class Session {
        let controller: OverlayController
        let view: OverlayView
        var outcome: OverlayController.Outcome?
        init(controller: OverlayController, view: OverlayView) {
            self.controller = controller
            self.view = view
        }
    }

    private func begin(
        purpose: OverlayController.Purpose = .screenshot, snaps: Bool = true, allowed: Bool = true,
        allInOne: Bool = false, parts: [WindowElement]? = nil,
        guideLines: CaptureGuideLines = .off
    ) throws -> Session {
        let controller = try makeController()
        controller.freezesScreen = false
        controller.snapsToElements = snaps
        controller.shortcutHints = .always
        controller.captureGuideLines = guideLines
        var made: Session?
        controller.begin(purpose: purpose, options: allInOne ? .init(allInOne: .init()) : .init()) { made?.outcome = $0 }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let chain = parts ?? [label, button, sidebar]
        view.canReadElements = { allowed }
        view.readElements = { _, _, _, _ in chain }
        controller.injectHoverWindows([window])
        let session = Session(controller: controller, view: view)
        made = session
        return session
    }

    private func hover(_ session: Session, at point: CGPoint? = nil) {
        session.controller.overlayView(session.view, didMovePointerTo: point ?? onButton)
    }

    private func click(_ session: Session, at point: CGPoint? = nil, modifiers: NSEvent.ModifierFlags = []) {
        session.controller.overlayView(session.view, didPressAt: point ?? onButton)
        session.controller.overlayView(session.view, didReleaseWith: modifiers)
    }

    private func region(_ outcome: OverlayController.Outcome?) -> CGRect? {
        guard case .region(let rect, _, _, _) = outcome else { return nil }
        return rect
    }

    @Test func hoverHighlightsThePartAndAClickTakesItsRectangle() async throws {
        let session = try begin()
        defer { session.controller.cancel() }
        hover(session)
        // The label is too small to mean; the button holding it is picked.
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        #expect(session.view.debugSizeReading == "button  ·  160 × 60")
        click(session)
        #expect(region(session.outcome) == button.frame)
    }

    @Test(arguments: [OverlayController.Purpose.text, .screenshot])
    func aDragIgnoresTheHighlightedPart(purpose: OverlayController.Purpose) async throws {
        let session = try begin(purpose: purpose)
        defer { session.controller.cancel() }
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        let end = CGPoint(x: onButton.x + 120, y: onButton.y - 90)
        session.controller.overlayView(session.view, didPressAt: onButton)
        session.controller.overlayView(session.view, didDragTo: end, modifiers: [])
        #expect(session.view.snappedElement == nil)
        session.controller.overlayView(session.view, didReleaseWith: [])
        #expect(region(session.outcome) == CGRect(x: onButton.x, y: end.y, width: 120, height: 90))
    }

    /// Highlights the button (80 × 30) and holds `keys` with the pointer at `onButton`.
    private func beginAdjusting(_ keys: NSEvent.ModifierFlags, purpose: OverlayController.Purpose = .screenshot) async throws -> Session {
        let session = try begin(purpose: purpose)
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        // Whatever is held on the keyboard the tests run at is let go first.
        press(session, [])
        press(session, keys)
        return session
    }

    private func press(_ session: Session, _ keys: NSEvent.ModifierFlags) {
        session.controller.overlayView(session.view, didChangeModifiers: keys)
    }

    private func move(_ session: Session, by dx: CGFloat, _ dy: CGFloat) {
        hover(session, at: CGPoint(x: onButton.x + dx, y: onButton.y + dy))
    }

    /// `rect` with its left, bottom, right, and top sides moved out.
    private func grown(_ rect: CGRect, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0, top: CGFloat = 0) -> CGRect {
        CGRect(x: rect.minX - left, y: rect.minY - bottom, width: rect.width + left + right, height: rect.height + bottom + top)
    }

    @Test func shiftMovesEverySideOutAndBackIn() async throws {
        let session = try await beginAdjusting(.shift)
        defer { session.controller.cancel() }
        // Every size on the way, a point for a point, and in past where it began: it never turns around by itself.
        for out in [12, 5, 1, 0, -4, -11] as [CGFloat] {
            move(session, by: out, 2)
            #expect(session.view.adjusted == button.frame.insetBy(dx: -out, dy: -out))
        }
        // 8 points is the least a side is brought in to.
        move(session, by: -60, 2)
        #expect(session.view.adjusted?.height == 8)
        move(session, by: 7, 0)
        click(session, at: CGPoint(x: onButton.x + 7, y: onButton.y), modifiers: .shift)
        #expect(region(session.outcome) == button.frame.insetBy(dx: -7, dy: -7))
    }

    @Test func optionMovesTwoOppositeSidesAndCommandOne() async throws {
        let ways: [(CGFloat, CGFloat, CGRect, CGRect)] = [
            (10, 3, grown(button.frame, left: 10, right: 10), grown(button.frame, right: 10)),
            (-10, 3, grown(button.frame, left: 10, right: 10), grown(button.frame, left: 10)),
            (3, 10, grown(button.frame, bottom: 10, top: 10), grown(button.frame, top: 10)),
            (3, -10, grown(button.frame, bottom: 10, top: 10), grown(button.frame, bottom: 10)),
        ]
        for (dx, dy, pair, one) in ways {
            for (keys, expected) in [(NSEvent.ModifierFlags.option, pair), (.command, one), (.control, one)] {
                let session = try await beginAdjusting(keys)
                move(session, by: dx, dy)
                #expect(session.view.adjusted == expected)
                // Once set off, moving across changes nothing, and coming back past the start brings the same sides in.
                move(session, by: dx == 3 ? 40 : dx, dy == 3 ? 40 : dy)
                #expect(session.view.adjusted == expected)
                move(session, by: dx == 3 ? 3 : -dx / 5, dy == 3 ? 3 : -dy / 5)
                let size = try #require(session.view.adjusted?.size), change: CGFloat = keys == .option ? 4 : 2
                #expect(dx == 3 ? size == CGSize(width: 80, height: 30 - change) : size == CGSize(width: 80 - change, height: 30))
                session.controller.cancel()
            }
        }
    }

    /// With the guide lines on Command, it puts the highlight away while held, and a click then takes nothing; Control
    /// resizes one side, and what it resized stays.
    @Test func commandPutsTheHighlightAwayWhereItShowsTheGuideLines() async throws {
        let session = try begin(guideLines: .whileCommandHeld)
        defer { session.controller.cancel() }
        func command(_ held: Bool) {
            session.controller.overlayView(session.view, didSeeCommandHeld: held)
            press(session, held ? .command : [])
        }
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        #expect(session.view.keyHelp.contains("Control") && !session.view.keyHelp.contains("Command"))
        command(false)
        command(true)
        #expect(session.view.highlightedWindow == nil && session.view.adjusted == nil)
        move(session, by: 1, 0)
        #expect(session.view.highlightedWindow == nil)
        click(session)
        #expect(session.outcome == nil)
        command(false)
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        press(session, .control)
        move(session, by: 10, 3)
        #expect(session.view.adjusted == grown(button.frame, right: 10))
        press(session, [])
        command(true)
        #expect(session.view.adjusted == grown(button.frame, right: 10))
    }

    /// The pointer is independent of magnifier painting as long as its target is the physical mouse.
    @Test(arguments: [CaptureLoupeStyle.magnified, .square, .off])
    func nativeCrosshairTracksThePointerAcrossDisplaysUntilTheCornerIsNudged(style: CaptureLoupeStyle) throws {
        let controller = try makeController()
        let cursor = OverlayCursorVisibility(hide: {}, unhide: {}, keepHidden: {})
        controller.injectedCursorVisibility = cursor
        controller.freezesScreen = false
        controller.captureLoupeStyle = style
        controller.begin(purpose: .screenshot) { _ in }
        defer { controller.cancel() }
        let left = try #require(controller.overlayView(for: Self.displayA.id))
        let right = try #require(controller.overlayView(for: Self.displayB.id))
        let end = CGPoint(x: 101_100, y: 100)
        for point in [onButton, end, onButton] {
            controller.overlayView(left, didMovePointerTo: point)
            #expect(!cursor.isHidden)
            #expect(!left.debugPointerLayers.crosshair)
            #expect(!right.debugPointerLayers.crosshair)
        }
        controller.overlayView(left, didPressAt: onButton)
        controller.overlayView(left, didDragTo: end, modifiers: [])
        #expect(!cursor.isHidden)
        #expect(!right.debugPointerLayers.crosshair)
        controller.overlayView(left, didNudge: CGVector(dx: 1, dy: 0))
        #expect(cursor.isHidden)
        #expect(right.debugPointerLayers.crosshair)
        #expect(controller.debugPointer == CGPoint(x: end.x + 0.5, y: end.y))
        right.show(try Self.solidFrame(on: Self.displayB, red: 0, green: 0, blue: 1), frozen: true)
        left.keyDown(with: try key("z", code: 6))
        #expect(cursor.isHidden)
        #expect(right.debugPointerLayers.crosshair)
        right.keyUp(with: try key("z", code: 6, type: .keyUp))
        controller.overlayViewDidResetDrag(left)
        controller.overlayView(left, didMovePointerTo: onButton)
        #expect(!cursor.isHidden)
        #expect(!left.debugPointerLayers.crosshair)
    }

    /// The system's crosshair stays in the middle of the guide lines unless Command brings a lens over it, and is back after.
    @Test(arguments: [CaptureLoupeStyle.off, .square])
    func theSystemCrosshairStaysWhereCommandBringsNoLens(withCommand: CaptureLoupeStyle) throws {
        let controller = try makeController()
        let cursor = OverlayCursorVisibility(hide: {}, unhide: {}, keepHidden: {})
        controller.injectedCursorVisibility = cursor
        controller.freezesScreen = false
        controller.captureLoupeStyle = .off
        controller.captureLoupeLook.position = .centered
        controller.captureLoupeLook.withCommand = withCommand
        controller.captureGuideLines = .whileCommandHeld
        controller.begin(purpose: .screenshot) { _ in }
        defer { controller.cancel() }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        #expect(!cursor.isHidden)
        for _ in 0..<2 {
            controller.overlayView(view, didSeeCommandHeld: true)
            controller.overlayView(view, didMovePointerTo: onButton)
            #expect(cursor.isHidden == (withCommand == .square))
            controller.overlayView(view, didSeeCommandHeld: false)
            controller.overlayView(view, didMovePointerTo: onButton)
            #expect(!cursor.isHidden)
        }
    }

    /// Z puts the highlight away while its lens is up, and brings it back.
    @Test func zPutsTheHighlightAway() async throws {
        let session = try begin()
        defer { session.controller.cancel() }
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        session.controller.overlayView(session.view, didHoldMagnifier: true)
        move(session, by: 1, 0)
        #expect(session.view.highlightedWindow == nil && session.view.snappedElement == nil)
        session.controller.overlayView(session.view, didHoldMagnifier: false)
        #expect(session.view.highlightedWindow != nil)
    }

    /// Z down brings the lens with the system's crosshair over it, repeats and a drag changing nothing; Z up puts both back.
    @Test(arguments: [CaptureLoupeStyle.off, .square])
    func zHoldsTheMagnifier(style: CaptureLoupeStyle) throws {
        let controller = try makeController()
        let cursor = OverlayCursorVisibility(hide: {}, unhide: {}, keepHidden: {})
        controller.injectedCursorVisibility = cursor
        controller.freezesScreen = false
        controller.captureLoupeLook.position = .centered
        controller.captureLoupeStyle = style
        controller.begin(purpose: .screenshot) { _ in }
        defer { controller.cancel() }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        #expect(cursor.isHidden == (style == .square))
        func key(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6
            ))
        }
        for _ in 0..<2 { view.keyDown(with: try key(.keyDown)) }
        controller.overlayView(view, didMovePointerTo: onButton)
        #expect(view.magnifierHeld && !cursor.isHidden)
        view.keyUp(with: try key(.keyUp))
        #expect(!view.magnifierHeld && cursor.isHidden == (style == .square))
    }

    /// A Control-click AppKit hands over as a right-click takes the highlight instead of closing the overlay.
    @Test func aControlClickIsAClick() async throws {
        let session = try await beginAdjusting(.control)
        move(session, by: 10, 3)
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: 190, y: 303), modifierFlags: .control, timestamp: 0, windowNumber: 0,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        session.view.rightMouseDown(with: try mouse(.leftMouseDown))
        #expect(session.outcome == nil)
        session.view.rightMouseUp(with: try mouse(.leftMouseUp))
        #expect(region(session.outcome) == grown(button.frame, right: 10))
    }

    @Test func sidesAreSetOneAfterAnotherAndOneBeyondThePointerComesIn() async throws {
        let session = try await beginAdjusting(.command)
        defer { session.controller.cancel() }
        move(session, by: 70, 0)
        press(session, [])
        #expect(session.view.adjusted == grown(button.frame, right: 70))
        // Another press, another side, from the size there is.
        press(session, .command)
        move(session, by: 70, 9)
        #expect(session.view.adjusted == grown(button.frame, right: 70, top: 9))
        press(session, [])
        // Beyond the right side, going left takes hold of the right one.
        move(session, by: 200, 0)
        #expect(session.view.adjusted == grown(button.frame, right: 70, top: 9))
        press(session, .command)
        move(session, by: 194, 0)
        #expect(session.view.adjusted == grown(button.frame, right: 64, top: 9))
    }

    @Test func shortcutsAndSpokenSizeFollowTheHighlightAcrossDisplays() async throws {
        let session = try await beginAdjusting([], purpose: .text)
        defer { session.controller.cancel() }
        let view = session.view
        #expect(view.keyHelp.contains("Shift, Option or Command"))
        #expect(view.debugShortcuts.map(\.key).starts(with: ["⇧", "⌥", "⌘", "Space", "⇧Space"]))
        #expect(view.debugShortcuts.contains { $0.key == "Scroll" })
        #expect(view.debugShortcuts.contains { $0.key == "⇧↩" })
        #expect(view.accessibilityValue() as? String == "button  ·  160 × 60")
        press(session, .shift)
        move(session, by: 10, 0)
        press(session, [])
        #expect(view.accessibilityValue() as? String == "200 × 100")
        #expect(view.debugShortcuts.contains { $0.key == "↩" })
        #expect(!view.debugShortcuts.contains { $0.key == "⇧↩" || $0.key == "Scroll" })
        let other = try #require(session.controller.overlayView(for: Self.displayB.id))
        hover(session, at: CGPoint(x: Self.displayB.frame.midX, y: Self.displayB.frame.midY))
        #expect(other.debugShortcuts.contains { $0.key == "↩" })
        #expect(other.debugShortcuts.last?.label == "Start over")
        other.keyDown(with: try key("\u{1b}", code: 53))
        #expect(other.debugShortcuts.last?.label == "Cancel")
        #expect(other.debugShortcuts.contains { $0.key == "⇧↩" })
        #expect(!other.debugShortcuts.contains { $0.key == "↩" })
    }

    @Test func allInOneKeepsItsOwnShiftAndSpaceActionsWhileSnapping() async throws {
        let session = try begin(allInOne: true)
        defer { session.controller.cancel() }
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        let rows = session.view.debugShortcuts
        #expect(rows.contains { $0.key == "Scroll" })
        #expect(rows.contains { $0.key == "⇧" && $0.label == "Click to add windows" })
        #expect(rows.contains { $0.key == "Space" && $0.label == "Area only" })
        #expect(!session.view.keyHelp.contains("resize all edges"))
    }

    @Test func ownWindowsAndDeniedPermissionsDoNotStartAXReads() throws {
        for own in [true, false] {
            let session = try begin(allowed: own)
            defer { session.controller.cancel() }
            if own {
                session.controller.injectHoverWindows([
                    WindowTarget(id: 7, frame: window.frame, ownerName: "OhMyShot", title: nil, pid: getpid())
                ])
            }
            hover(session)
            #expect(session.view.elementLookup == nil)
            #expect(session.view.snappedElement == nil)
            #expect(session.view.highlightedWindow?.area == window.frame)
        }
    }

    @Test func returnFromAnotherDisplayTakesTheAdjustedArea() async throws {
        let session = try await beginAdjusting(.shift)
        defer { session.controller.cancel() }
        move(session, by: 15, 0)
        press(session, [])
        let other = try #require(session.controller.overlayView(for: Self.displayB.id))
        hover(session, at: CGPoint(x: Self.displayB.frame.midX, y: Self.displayB.frame.midY))
        #expect(session.controller.firstResponder(on: Self.displayB.id) === other)
        #expect(other.adjusted == nil)
        other.keyDown(with: try key("\r", code: 36))
        #expect(region(session.outcome) == button.frame.insetBy(dx: -15, dy: -15))
    }

    @Test func shiftReturnConfirmsAChangedHighlightBeforeAnchoringAKeyboardFrame() async throws {
        let session = try await beginAdjusting(.shift, purpose: .text)
        defer { session.controller.cancel() }
        move(session, by: 12, 0)
        session.view.keyDown(with: try key("\r", code: 36, modifiers: .shift))
        #expect(region(session.outcome) == button.frame.insetBy(dx: -12, dy: -12))
        #expect(!session.view.isKeyboardFraming)
    }

    @Test func shiftReturnWithoutResizingStillAnchorsAKeyboardFrame() async throws {
        let session = try await beginAdjusting(.shift, purpose: .text)
        defer { session.controller.cancel() }
        session.view.keyDown(with: try key("\r", code: 36, modifiers: .shift))
        #expect(session.view.isKeyboardFraming && session.outcome == nil && session.view.adjusted == nil)
    }

    @Test func carryingAnElementAtTheDisplayEdgeRetainsOnlyTheVisiblePart() async throws {
        let edge = WindowElement(frame: CGRect(x: 100_700, y: 200, width: 150, height: 80), name: "group")
        let session = try begin(parts: [edge])
        defer { session.controller.cancel() }
        session.controller.injectHoverWindows([window.with(frame: CGRect(x: 100_600, y: 180, width: 300, height: 200))])
        hover(session, at: CGPoint(x: 100_740, y: 220))
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == edge }
        try #require(session.view.snappedElement == edge)
        press(session, [])
        press(session, .shift)
        try space(session, down: true)
        hover(session, at: CGPoint(x: 100_730, y: 220))
        press(session, [])
        try space(session, down: false)
        let expected = edge.frame.intersection(Self.displayA.frame).offsetBy(dx: -10, dy: 0)
        #expect(session.view.adjusted == expected)
        session.view.keyDown(with: try key("\r", code: 36))
        #expect(region(session.outcome) == expected)
    }

    @Test func spaceAfterResizingSwitchesToWindowSelection() async throws {
        let session = try await beginAdjusting(.command)
        defer { session.controller.cancel() }
        move(session, by: 10, 0)
        press(session, [])
        try space(session, down: true)
        #expect(session.view.mode == .window && session.view.adjusted == nil && !session.view.showsHand)
        try space(session, down: false)
        #expect(session.view.mode == .window)
    }

    @Test func cancellingAPressOnAnAdjustmentRestoresTracking() async throws {
        let session = try await beginAdjusting(.shift)
        defer { session.controller.cancel() }
        move(session, by: 15, 0)
        press(session, [])
        session.controller.overlayView(session.view, didPressAt: onButton)
        session.controller.overlayViewDidResetDrag(session.view)
        hover(session)
        #expect(session.view.adjusted == nil)
        try await waitUntil(200, interval: .milliseconds(5)) { session.view.snappedElement == button }
        #expect(session.view.snappedElement == button)
    }

    @Test func spaceCarriesAChangedHighlight() async throws {
        let session = try await beginAdjusting(.command)
        defer { session.controller.cancel() }
        let controller = session.controller, view = session.view
        move(session, by: 20, 0)
        press(session, [])
        let sized = grown(button.frame, right: 20)
        press(session, .shift)
        controller.overlayView(view, didPressSpace: false)
        press(session, [])
        #expect(view.showsHand && view.mode == .area)
        move(session, by: 50, 15)
        #expect(view.adjusted == sized.offsetBy(dx: 30, dy: 15))
        // With the button down too it goes on, after Space is let go as well, and letting go takes nothing.
        controller.overlayView(view, didPressAt: CGPoint(x: onButton.x + 50, y: onButton.y + 15))
        controller.overlayViewDidReleaseSpace(view)
        controller.overlayView(view, didDragTo: CGPoint(x: onButton.x + 10, y: onButton.y + 5), modifiers: [])
        #expect(view.adjusted == sized.offsetBy(dx: -10, dy: 5))
        controller.overlayView(view, didReleaseWith: [])
        #expect(session.outcome == nil && controller.isActive && !view.showsHand)
        // Put down, it stays there, and a click takes it.
        move(session, by: 0, 40)
        #expect(view.adjusted == sized.offsetBy(dx: -10, dy: 5))
        click(session)
        #expect(region(session.outcome) == sized.offsetBy(dx: -10, dy: 5))
    }

    @Test func carryingStopsAtTheDisplaysEdgesAndEscapePutsTheHandAway() async throws {
        let session = try await beginAdjusting(.shift)
        defer { session.controller.cancel() }
        move(session, by: 5, 0)
        press(session, [])
        press(session, .shift)
        session.controller.overlayView(session.view, didPressSpace: false)
        press(session, [])
        move(session, by: -5000, 0)
        #expect(session.view.adjusted?.minX == Self.displayA.frame.minX)
        #expect(session.view.adjusted?.size == CGSize(width: 90, height: 40))
        session.controller.overlayViewDidCancel(session.view)
        #expect(session.controller.isActive && session.view.adjusted == nil && !session.view.showsHand)
        // Let go after Escape, Space does nothing more.
        session.controller.overlayViewDidReleaseSpace(session.view)
        #expect(session.view.mode == .area)
    }

    private func space(_ session: Session, down: Bool, isRepeat: Bool = false) throws {
        let event = try #require(NSEvent.keyEvent(
            with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: isRepeat, keyCode: 49
        ))
        if down { session.view.keyDown(with: event) } else { session.view.keyUp(with: event) }
    }

    @Test func shiftAndSpaceHeldCarryAHighlightLeftAsItWas() async throws {
        let session = try await beginAdjusting(.shift)
        defer { session.controller.cancel() }
        try space(session, down: true)
        #expect(session.view.mode == .area && session.view.showsHand)
        try space(session, down: true, isRepeat: true)
        move(session, by: 60, -25)
        #expect(session.view.adjusted == button.frame.offsetBy(dx: 60, dy: -25))
        press(session, [])
        try space(session, down: false)
        #expect(session.view.mode == .area && !session.view.showsHand)
        // It stays where it was put, and a click takes it.
        move(session, by: 0, 0)
        click(session)
        #expect(region(session.outcome) == button.frame.offsetBy(dx: 60, dy: -25))
    }

    @Test(arguments: [OverlayController.Purpose.screenshot, .record])
    func spaceChoosesAWindowAtOnceHoweverThePointerMoves(purpose: OverlayController.Purpose) async throws {
        let session = try await beginAdjusting([], purpose: purpose)
        defer { session.controller.cancel() }
        try space(session, down: true)
        #expect(session.view.mode == .window && session.view.adjusted == nil && !session.view.showsHand)
        move(session, by: 40, 15)
        try space(session, down: true, isRepeat: true)
        try space(session, down: false)
        #expect(session.view.mode == .window && session.view.adjusted == nil)
        try space(session, down: true)
        try space(session, down: false)
        #expect(session.view.mode == .area)
        // Hovered, the whole window is highlighted, and a click takes it.
        try space(session, down: true)
        try space(session, down: false)
        session.view.movePointer(to: onButton)
        #expect(session.view.hoveredWindow?.id == window.id && session.view.pickedElement == nil)
        #expect(session.view.confirmWindowSelection(target: session.view.hoveredWindow, element: nil, modifiers: []))
        #expect(chosenWindow(in: session, purpose: purpose)?.id == window.id)
    }

    private func chosenWindow(in session: Session, purpose: OverlayController.Purpose) -> WindowTarget? {
        switch (purpose, session.controller.recordingSetup?.target, session.outcome) {
        case (.record, .window(let target), _): target
        case (.record, _, _): nil
        case (_, _, .window(let target, _)): target
        default: nil
        }
    }

    @Test func spaceWithTheKeysOfTheShortcutStillDownChoosesAWindow() async throws {
        let session = try await beginAdjusting([.shift, .option, .control, .command])
        defer { session.controller.cancel() }
        try space(session, down: true)
        #expect(session.view.mode == .window && session.view.adjusted == nil)
    }

    @Test func aHighlightCarriedNowhereFollowsThePointerAgain() async throws {
        let session = try await beginAdjusting(.shift)
        defer { session.controller.cancel() }
        try space(session, down: true)
        press(session, [])
        #expect(session.view.showsHand && session.view.adjusted == button.frame)
        try space(session, down: false)
        #expect(session.view.mode == .area && session.view.adjusted == nil)
    }

    @Test func theSizeStaysWithTheKeysLetGoAndEscapeGoesBackAStep() async throws {
        let session = try await beginAdjusting(.shift)
        defer { session.controller.cancel() }
        move(session, by: 20, 0)
        press(session, [])
        move(session, by: 90, 40)
        #expect(session.view.adjusted == button.frame.insetBy(dx: -20, dy: -20))
        hover(session)
        session.controller.overlayViewDidCancel(session.view)
        #expect(session.controller.isActive && session.view.adjusted == nil)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        #expect(session.view.snappedElement == button)
        session.controller.overlayViewDidCancel(session.view)
        #expect(!session.controller.isActive)
    }

    @Test(arguments: [true, false])
    func aChangedSizeIsTakenByAClickAnywhereOrReturn(clicks: Bool) async throws {
        let session = try await beginAdjusting(.option, purpose: .text)
        defer { session.controller.cancel() }
        move(session, by: 10, 0)
        let elsewhere = CGPoint(x: 100_120, y: 120)
        if clicks {
            // Option was for the size, not for Capture Text's panel.
            click(session, at: CGPoint(x: onButton.x + 10, y: onButton.y), modifiers: .option)
        } else {
            press(session, [])
            hover(session, at: elsewhere)
            session.view.keyDown(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
            )))
        }
        guard case .region(let rect, _, let modifiers, _) = session.outcome else { Issue.record("Nothing taken"); return }
        #expect(rect == grown(button.frame, left: 10, right: 10) && modifiers.isEmpty)
    }

    @Test func optionWithNothingChangedStillReachesCaptureText() async throws {
        let session = try begin(purpose: .text)
        defer { session.controller.cancel() }
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        session.controller.overlayView(session.view, didChangeModifiers: .option)
        click(session, modifiers: .option)
        guard case .region(let rect, _, let modifiers, _) = session.outcome else { Issue.record("Nothing taken"); return }
        #expect(rect == button.frame && modifiers == .option)
    }

    @Test func shiftLetGoFollowsThePointerAgainAndTheShortcutsShiftDoesNothing() async throws {
        let session = try begin()
        defer { session.controller.cancel() }
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        session.controller.overlayView(session.view, didChangeModifiers: [.control, .shift])
        session.controller.overlayView(session.view, didChangeModifiers: .shift)
        #expect(session.view.adjusted == nil)
        session.controller.overlayView(session.view, didChangeModifiers: [])
        session.controller.overlayView(session.view, didChangeModifiers: .shift)
        #expect(session.view.adjusted == button.frame)
        session.controller.overlayView(session.view, didChangeModifiers: [])
        #expect(session.view.adjusted == nil && session.view.snappedElement == button)
    }

    @Test func shiftReachesEveryDisplayInAllInOne() async throws {
        let session = try begin(allInOne: true)
        defer { session.controller.cancel() }
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        // The key panel hears it, whichever display it is on.
        let other = try #require(session.controller.overlayView(for: Self.displayB.id))
        session.controller.overlayView(other, didSeeShiftHeld: true)
        #expect(session.view.snappedElement == nil)
        session.controller.overlayView(other, didSeeShiftHeld: false)
        #expect(session.view.snappedElement == button)
    }

    @Test(arguments: [OverlayController.Purpose.screenshot, .record])
    func aDragBackToWhereItBeganTakesNothing(purpose: OverlayController.Purpose) async throws {
        let session = try begin(purpose: purpose)
        defer { session.controller.cancel() }
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        session.controller.overlayView(session.view, didPressAt: onButton)
        session.controller.overlayView(session.view, didDragTo: CGPoint(x: onButton.x + 50, y: onButton.y - 50), modifiers: [])
        session.controller.overlayView(session.view, didDragTo: onButton, modifiers: [])
        session.controller.overlayView(session.view, didReleaseWith: [])
        #expect(session.outcome == nil && session.controller.isActive && session.controller.recordingSetup == nil)
    }

    @Test func scrollingSetupCanAlwaysAcceptTheResizedHighlight() async throws {
        let session = try await beginAdjusting(.shift, purpose: .scroll)
        defer { session.controller.cancel() }
        move(session, by: 10, 0)
        move(session, by: -30, 0)
        #expect(session.view.adjusted?.height == AreaFrame.smallest)
        session.view.keyDown(with: try key("\r", code: 36, modifiers: .shift))
        #expect(session.controller.scrollingSetup != nil)
    }

    @Test func losingTheLiveWindowCancelsEvenAfterResizing() async throws {
        let session = try await beginAdjusting(.shift)
        defer { session.controller.cancel() }
        move(session, by: 10, 0)
        session.controller.injectHoverWindows([])
        session.view.keyDown(with: try key("\r", code: 36))
        guard case .cancelled = session.outcome else {
            Issue.record("The adjusted window was no longer visible")
            return
        }
    }

    @Test func withTheSettingOffNothingIsHighlightedAndAClickTakesNothing() throws {
        let session = try begin(snaps: false)
        defer { session.controller.cancel() }
        hover(session)
        #expect(session.view.highlightedWindow == nil && session.view.snappedElement == nil)
        click(session)
        #expect(session.outcome == nil && session.controller.isActive)
    }

    @Test func withoutAccessibilityTheWholeWindowIsTaken() throws {
        let session = try begin(allowed: false)
        defer { session.controller.cancel() }
        hover(session)
        #expect(session.view.highlightedWindow?.window == window && session.view.snappedElement == nil)
        #expect(session.view.debugSizeReading == "Notes  ·  1000 × 800")
        click(session)
        #expect(region(session.outcome) == window.frame)
    }

    @Test func aPartReadForWhereThePointerNoLongerIsIsDropped() async throws {
        let session = try begin()
        defer { session.controller.cancel() }
        let (gate, release) = AsyncStream<Void>.makeStream()
        let (started, didStart) = AsyncStream<Void>.makeStream()
        let chain = [button, sidebar]
        let other = WindowElement(frame: CGRect(x: 100_400, y: 150, width: 100, height: 80), name: "image")
        session.view.readElements = { point, _, _, _ in
            guard point.x < 100_300 else { return [other] }
            didStart.yield()
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                for await _ in gate { break }
                done.signal()
            }
            done.wait()
            return chain
        }
        hover(session)
        for await _ in started { break }
        // The pointer moves on while the app is still answering.
        hover(session, at: CGPoint(x: 100_450, y: 200))
        release.yield()
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement != nil }
        #expect(session.view.snappedElement == other)
    }

    @Test func aClickBeforeTheNextPartIsReadTakesWhatHoldsTheLastOne() async throws {
        let session = try begin(parts: [button, sidebar])
        defer { session.controller.cancel() }
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        click(session, at: CGPoint(x: 100_120, y: 450))
        #expect(region(session.outcome) == sidebar.frame)
    }

    @Test(arguments: [OverlayController.Purpose.color, .measure])
    func pickingAColorAndMeasuringAreLeftAlone(purpose: OverlayController.Purpose) throws {
        let session = try begin(purpose: purpose)
        defer { session.controller.cancel() }
        hover(session)
        #expect(session.view.highlightedWindow == nil && session.view.snappedElement == nil)
    }

    @Test(arguments: [true, false])
    func recordScreensHelpSaysWhatAClickRecords(snaps: Bool) throws {
        let session = try begin(purpose: .record, snaps: snaps)
        defer { session.controller.cancel() }
        let help = try #require(session.view.accessibilityHelp())
        #expect(help.contains("what is highlighted") == snaps)
        #expect(help.contains("click to record the whole screen") != snaps)
    }

    @Test func allInOneFramesThePartClicked() async throws {
        let session = try begin(allInOne: true)
        defer { session.controller.cancel() }
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        click(session)
        #expect(session.controller.allInOneSetup?.area == button.frame)
    }

    private func notch(_ lines: Int32) throws -> NSEvent {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0))
        return try #require(NSEvent(cgEvent: event))
    }

    @Test func theWheelReadsTheChildAtTheNewPointInsideTheSelectedGroup() async throws {
        let session = try begin()
        defer { session.controller.cancel() }
        let sibling = WindowElement(frame: button.frame.offsetBy(dx: 0, dy: -80), name: "other")
        let next = CGPoint(x: onButton.x, y: onButton.y - 80)
        let group = sidebar, original = button
        session.view.readElements = { point, _, _, _ in [point == next ? sibling : original, group] }
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        let probe = try notch(1)
        let out: Int32 = (probe.isDirectionInvertedFromDevice ? -probe.scrollingDeltaY : probe.scrollingDeltaY) > 0 ? 1 : -1
        session.view.scrollWheel(with: try notch(out))
        #expect(session.view.snappedElement == sidebar)
        hover(session, at: next)
        session.view.scrollWheel(with: try notch(-out))
        await session.view.elementLookup?.value
        #expect(session.view.snappedElement == sibling)
        click(session, at: next)
        #expect(region(session.outcome) == sibling.frame)
    }

    @Test func theWheelGoesOutToTheWindowAndInToTheSmallestPart() async throws {
        let session = try begin()
        defer { session.controller.cancel() }
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        let probe = try notch(1)
        let out: Int32 = (probe.isDirectionInvertedFromDevice ? -probe.scrollingDeltaY : probe.scrollingDeltaY) > 0 ? 1 : -1
        session.view.scrollWheel(with: try notch(out))
        #expect(session.view.snappedElement == sidebar)
        session.view.scrollWheel(with: try notch(out))
        #expect(session.view.snappedElement == nil)
        // Out at the window, a move anywhere in it keeps the window.
        hover(session, at: CGPoint(x: 100_550, y: 450))
        try await Task.sleep(for: .milliseconds(150))
        #expect(session.view.snappedElement == nil)
        hover(session)
        for _ in 0..<3 { session.view.scrollWheel(with: try notch(-out)) }
        #expect(session.view.snappedElement == label)
        // A move within the part chosen keeps it.
        hover(session, at: CGPoint(x: onButton.x + 2, y: onButton.y))
        #expect(session.view.snappedElement == label)
    }
}
#endif
