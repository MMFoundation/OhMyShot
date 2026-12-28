import AppKit
import Dispatch
import OMSCore
import OMSDesign
import Synchronization
import Testing
@testable import OMSCapture

/// Window mode's wheel goes into the parts of the hovered window and back out; their reading names them.
@MainActor
struct WindowPartsTests {
    private let display = OverlayPanelTestFixtures.retinaDisplay
    private let window = WindowTarget(id: 7, frame: CGRect(x: 100, y: 100, width: 500, height: 400), ownerName: "Notes", title: nil, pid: 42)
    // Global points, y up: a sidebar, and a button in it, under the pointer at (180, 300).
    private let chain = [
        WindowElement(frame: CGRect(x: 150, y: 280, width: 80, height: 30), name: "button"),
        WindowElement(frame: CGRect(x: 100, y: 100, width: 160, height: 400), name: "group"),
    ]

    private func notch(_ lines: Int32) throws -> NSEvent {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0))
        return try #require(NSEvent(cgEvent: event))
    }

    /// The wheel value that goes in: toward you, as the device moves.
    private func inward() throws -> Int32 {
        let probe = try notch(1)
        let travel = probe.isDirectionInvertedFromDevice ? -probe.scrollingDeltaY : probe.scrollingDeltaY
        return travel > 0 ? -1 : 1
    }

    private func view(allowed: Bool) -> OverlayView {
        let view = OverlayView(display: display)
        view.canReadElements = { allowed }
        let chain = self.chain
        view.readElements = { _, _, _, _ in chain }
        view.displayLayout = DisplayLayout(displays: [display])
        view.reset(pointer: CGPoint(x: 180, y: 300), mode: .window, windows: [window], showsToolbar: false)
        return view
    }

    @Test func theWheelGoesIntoThePartsOfTheWindowAndBackOut() async throws {
        let view = view(allowed: true)
        defer { view.clear() }
        #expect(view.hoveredWindow == window && view.pickedElement == nil)
        let into = try inward()
        view.scrollWheel(with: try notch(into))
        await view.elementLookup?.value
        // In one step: the largest part first.
        #expect(view.pickedElement == chain[1])
        #expect(view.sizePill.text == "group  ·  320 × 800")
        view.scrollWheel(with: try notch(into))
        #expect(view.pickedElement == chain[0])
        // No further in than the smallest part.
        view.scrollWheel(with: try notch(into))
        #expect(view.pickedElement == chain[0])
        view.scrollWheel(with: try notch(-into))
        view.scrollWheel(with: try notch(-into))
        #expect(view.pickedElement == nil)
        #expect(view.sizePill.text.hasPrefix("Notes"))
    }

    @Test func withoutAccessibilityTheReadingSaysHowToAllowIt() throws {
        let view = view(allowed: false)
        defer { view.clear() }
        view.scrollWheel(with: try notch(try inward()))
        #expect(view.pickedElement == nil)
        #expect(view.sizePill.text.contains("Accessibility"))
    }

    @Test func pressingReturnWithAPickedElementSelectsThatElementInsteadOfTheWholeWindow() async throws {
        let view = view(allowed: true)
        defer { view.clear() }
        let delegate = OverlayEventRecorder()
        view.delegate = delegate
        view.scrollWheel(with: try notch(try inward()))
        await view.elementLookup?.value
        #expect(view.pickedElement == chain[1])
        view.keyDown(with: try OverlayPanelTestFixtures.key(36, "\r"))
        #expect(delegate.selectedElements == [chain[1].frame])
        #expect(delegate.elementOwners == [window])
        #expect(delegate.selectedWindows.isEmpty)
    }

    @Test func aDelayedReadCannotSelectTheOldSidebarAfterMovingInsideTheWindow() async throws {
        let view = view(allowed: true)
        defer { view.clear() }
        let delegate = OverlayEventRecorder()
        view.delegate = delegate
        let started = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let chain = self.chain
        view.readElements = { _, _, _, _ in
            started.withLock { $0 = true }
            _ = release.wait(timeout: .now() + 2)
            return chain
        }
        view.scrollWheel(with: try notch(try inward()))
        let lookup = try #require(view.elementLookup)
        for _ in 0..<200 where !started.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(started.withLock { $0 })
        view.movePointer(to: CGPoint(x: 500, y: 300))
        release.signal()
        await lookup.value
        #expect(view.hoveredWindow == window && view.pickedElement == nil)
        view.keyDown(with: try OverlayPanelTestFixtures.key(36, "\r"))
        #expect(delegate.selectedWindows == [window])
        #expect(delegate.selectedElements.isEmpty)
    }

    @Test(arguments: [false, true])
    func movingInsideAGroupRereadsItsChildrenBeforeSteppingIn(hasSibling: Bool) async throws {
        let view = view(allowed: true)
        defer { view.clear() }
        let delegate = OverlayEventRecorder()
        view.delegate = delegate
        let group = chain[1]
        let sibling = WindowElement(frame: chain[0].frame.offsetBy(dx: 0, dy: -50), name: "sibling")
        let destination = CGPoint(x: 180, y: 250)
        let original = chain
        view.readElements = { point, _, _, _ in
            point == destination && hasSibling ? [sibling, group] : original
        }
        let into = try inward()
        view.scrollWheel(with: try notch(into))
        await view.elementLookup?.value
        view.movePointer(to: destination)
        #expect(view.pickedElement == group)
        view.scrollWheel(with: try notch(into))
        await view.elementLookup?.value
        let expected = hasSibling ? sibling : group
        #expect(view.pickedElement == expected)
        view.keyDown(with: try OverlayPanelTestFixtures.key(36, "\r"))
        #expect(delegate.selectedElements == [expected.frame])
        #expect(delegate.elementOwners == [window])
    }

    @Test func aPressOnEmptySpaceDoesNotFallBackToTheLaterHover() throws {
        let view = view(allowed: true)
        defer { view.clear() }
        let delegate = OverlayEventRecorder()
        view.delegate = delegate
        let point = CGPoint(x: 180, y: 300)
        view.setHoveredWindow(nil)
        view.mouseDown(with: try overlayMouseEvent(.leftMouseDown, at: point))
        view.setHoveredWindow(window)
        view.mouseUp(with: try overlayMouseEvent(.leftMouseUp, at: point))
        #expect(delegate.selectedWindows.isEmpty && delegate.selectedElements.isEmpty)
    }
}

#if DEBUG
extension WindowPartsTests: OverlayControllerTestSupport {
    @Test(arguments: [CGFloat(8), 15, 16], ["plainClick", "plainReturn", "allClick", "allReturn"])
    func windowWheelOnlyOffersPartsTheCurrentSetupCanAccept(side: CGFloat, route: String) async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        let offset = Self.displayA.frame.minX
        let target = window.with(frame: window.frame.offsetBy(dx: offset, dy: 0))
        controller.injectHoverWindows([target])
        let child = WindowElement(frame: CGRect(x: offset + 176, y: 291, width: side, height: 22), name: "icon")
        let parent = WindowElement(frame: chain[0].frame.offsetBy(dx: offset, dy: 0), name: "button")
        let all = route.hasPrefix("all")
        var result: OverlayController.Outcome?
        controller.begin(mode: .window, options: .init(allInOne: all ? .init() : nil)) { result = $0 }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let point = CGPoint(x: 180, y: 300)
        controller.overlayView(view, didMovePointerTo: view.global(point))
        try #require(view.hoveredWindow == target)
        view.canReadElements = { true }
        view.readElements = { _, _, _, _ in [child, parent] }
        let step = try inward()
        view.scrollWheel(with: try notch(step))
        await view.elementLookup?.value
        try #require(view.pickedElement == parent)
        view.scrollWheel(with: try notch(step))
        let expected = all && side < 16 ? parent : child
        #expect(view.pickedElement == expected)
        if route.hasSuffix("Click") {
            view.mouseDown(with: try overlayMouseEvent(.leftMouseDown, at: point))
            view.mouseUp(with: try overlayMouseEvent(.leftMouseUp, at: point))
        } else {
            view.keyDown(with: try key("\r", code: 36))
        }
        if all {
            #expect(controller.allInOneSetup?.area == expected.frame && controller.isActive)
        } else {
            #expect(result?.takenArea == child.frame && !controller.isActive)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func scrollingUsesAndValidatesTheWindowAtMouseDown(delayedAlpha: Bool, closed: Bool) async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        let dx = Self.displayA.frame.minX
        let front = window.with(frame: window.frame.offsetBy(dx: dx, dy: 0))
        let back = WindowTarget(id: 81, frame: front.frame, ownerName: "Back", title: nil, pid: 43)
        let element = WindowElement(frame: chain[1].frame.offsetBy(dx: dx, dy: 0), name: "group")
        var result: OverlayController.Outcome?
        var scrollID: CGWindowID?
        controller.begin(options: .init(allInOne: .init())) { result = $0; scrollID = $1 }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let (waiting, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        if delayedAlpha {
            controller.injectPointerHitTesting { sessionID, target in
                guard target == front else { throw CaptureError.emptyResult }
                for await _ in waiting {}
                let context = try OverlayPanelTestFixtures.filledContext(
                    width: Int(target.frame.width), height: Int(target.frame.height), color: CGColor(gray: 0, alpha: 0)
                )
                let frame = CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: Self.displayA.id, frame: target.frame)
                return WindowSnapshot(sessionID: sessionID, target: target, frame: frame, pictureFrame: target.frame, pixelsPerPoint: 1, capturedAt: Date())
            }
        }
        controller.injectHoverWindows([front, back])
        view.keyDown(with: try key("s", code: 1))
        view.keyDown(with: try key("w", code: 13))
        let localPoint = CGPoint(x: 180, y: 300)
        controller.overlayView(view, didMovePointerTo: view.global(localPoint))
        try #require(view.mode == .window && view.hoveredWindow == front)
        view.canReadElements = { true }
        view.readElements = { _, _, _, _ in [element] }
        view.scrollWheel(with: try notch(try inward()))
        await view.elementLookup?.value
        try #require(view.pickedElement == element)
        view.mouseDown(with: try overlayMouseEvent(.leftMouseDown, at: localPoint))
        if delayedAlpha {
            release.finish()
            try await waitUntil(200, interval: .milliseconds(5)) { view.hoveredWindow == back }
        } else {
            view.keyDown(with: try key("]", code: 30))
        }
        try #require(view.hoveredWindow == back && view.pickedElement == nil)
        controller.injectHoverWindows(closed ? [back] : [front])
        view.mouseUp(with: try overlayMouseEvent(.leftMouseUp, at: localPoint))
        if closed {
            guard case .cancelled = result else {
                Issue.record("The pressed window was closed")
                return
            }
            #expect(scrollID == nil)
        } else {
            guard case .allInOne(.scroll, let taken, _, _) = result else {
                Issue.record("Expected a scrolling area")
                return
            }
            #expect(taken == element.frame && scrollID == front.id)
        }
    }
}
#endif
