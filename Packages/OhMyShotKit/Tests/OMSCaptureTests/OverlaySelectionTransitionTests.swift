#if DEBUG
import AppKit
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
@Suite(.serialized)
struct OverlaySelectionTransitionTests: OverlayControllerTestSupport {
    private let area = CGRect(x: 100_120, y: 120, width: 300, height: 160)

    @Test(arguments: ["area", "scroll", "allInOne", "fixed"])
    func recallAppliesTheCurrentShortcutBeforeConfirmation(route: String) throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.injectHoverWindows([])
        var overrides = OverlayController.SessionOverrides()
        if route == "fixed" { overrides.fixedPixelSize = CGSize(width: 321, height: 129) }
        else { overrides.lockedAspectRatio = .square }
        let allInOne = route == "allInOne" || route == "fixed"
        controller.lastArea = area
        var result: OverlayController.Outcome?
        controller.begin(
            purpose: route == "scroll" ? .scroll : .screenshot,
            options: .init(allInOne: allInOne ? .init() : nil, overrides: overrides)
        ) { result = $0 }
        if route == "fixed" { _ = try #require(controller.allInOneSetup).debugAct("backspace") }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        view.keyDown(with: try key("l", code: 37))
        if route == "scroll" {
            let setup = try #require(controller.scrollingSetup)
            setup.keyDown(with: try key("\r", code: 36))
        } else {
            _ = try #require(controller.allInOneSetup).debugAct("return")
        }
        let taken = try #require(result?.takenArea)
        if route == "fixed" {
            #expect(taken.width * Self.displayA.pixelsPerPoint == 321)
            #expect(taken.height * Self.displayA.pixelsPerPoint == 129)
        } else {
            #expect(taken == area.insetBy(dx: 70, dy: 0))
        }
    }

    @Test(arguments: ["framedColor", "windowColor", "windowMeasure"])
    func pixelToolsReacquireOneCursorHideAndReleaseItOnEscape(route: String) throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.injectHoverWindows([])
        // Start with a centered lens so the overlay owns a cursor hide before changing tools.
        controller.captureLoupeLook.position = .centered
        var balance = 0
        controller.injectedCursorVisibility = OverlayCursorVisibility(
            hide: { balance += 1 }, unhide: { balance -= 1 }, keepHidden: {}
        )
        controller.begin(options: .init(allInOne: .init())) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.overlayView(view, didMovePointerTo: CGPoint(x: area.midX, y: area.midY))
        #expect(balance == 1)
        if route == "framedColor" {
            controller.simulateSelection(area)
            #expect(balance == 0)
            _ = try #require(controller.allInOneSetup).debugAct("c")
        } else {
            controller.overlayView(view, didSwitchTo: .window)
            #expect(balance == 0)
            view.keyDown(with: try key(route == "windowMeasure" ? "m" : "i", code: route == "windowMeasure" ? 46 : 34))
        }
        #expect(view.mode == .area && !view.isAllInOne)
        #expect(controller.purpose == (route == "windowMeasure" ? .measure : .color))
        #expect(balance == 1)
        controller.overlayView(view, didMovePointerTo: CGPoint(x: area.midX + 10, y: area.midY))
        #expect(balance == 1)
        view.keyDown(with: try key("\u{1b}", code: 53))
        #expect(!controller.isActive && balance == 0)
    }

    @Test(arguments: [true, false])
    func leavingWindowSelectionDiscardsAnInFlightPreview(measures: Bool) async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        let window = WindowTarget(id: 88, frame: area, ownerName: "Test", title: nil)
        controller.injectHoverWindows([window])
        controller.onWindowSnapshotError = { _ in Issue.record("The discarded preview cannot report errors") }
        controller.begin(options: .init(allInOne: .init())) { _ in }
        controller.injectHoverWindows([window])
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let (waiting, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var started = false
        var finished = false
        controller.injectWindowSnapshots { _, _ in
            started = true
            for await _ in waiting {}
            finished = true
            throw CaptureError.emptyResult
        }
        let point = CGPoint(x: area.midX, y: area.midY)
        controller.overlayView(view, didMovePointerTo: point)
        controller.overlayView(view, didPressAt: point)
        controller.overlayView(view, didReleaseWith: .shift)
        try await waitUntil(200, interval: .milliseconds(2)) { started }
        try #require(started)
        if measures { controller.overlayViewDidRequestMeasure(view) }
        else { controller.overlayViewDidRequestColor(view) }
        release.finish()
        try await waitUntil(200, interval: .milliseconds(2)) { finished }
        #expect(finished && controller.isActive)
        #expect(view.debugWindowPreviewCount == 0 && view.selectedWindows.isEmpty)
        #expect(controller.purpose == (measures ? .measure : .color))
    }

    @Test(arguments: ["space", "moved", "closed", "unchanged"])
    func frozenAllInOneRecordingSetupRechecksTheLiveScene(change: String) async throws {
        let notifications = NotificationCenter()
        let controller = try makeController(spaceNotifications: notifications)
        defer { controller.cancel() }
        let window = WindowTarget(id: 42, frame: area, ownerName: "Test", title: nil, pid: 52)
        controller.injectHoverWindows([window])
        controller.freezesScreen = true
        var result: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init())) { result = $0 }
        try await waitUntil(200, interval: .milliseconds(2)) { controller.hasFrames }
        try #require(controller.hasFrames)
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        view.keyDown(with: try key("r", code: 15))
        if change == "space" { controller.simulateSelection(area) }
        else { controller.overlayView(view, didSelectWindow: window, modifiers: []) }
        let setup = try #require(controller.recordingSetup)
        #expect(!controller.holdsStill && !view.isFrozen)
        switch change {
        case "space": notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        case "moved":
            controller.injectHoverWindows([window.with(frame: area.offsetBy(dx: 30, dy: 0))])
            setup.debugRecord()
        case "closed":
            controller.injectHoverWindows([])
            setup.debugRecord()
        default: setup.debugRecord()
        }
        #expect(!controller.isActive)
        if change == "unchanged" {
            guard case .record(.window(let confirmed), _, _) = result else {
                Issue.record("An unchanged window should be confirmed")
                return
            }
            #expect(confirmed == window)
        } else if case .cancelled = result {
            #expect(controller.recordingSetup == nil)
        } else {
            Issue.record("A live recording setup with stale content must cancel")
        }
    }

    @Test func setupDisplayUsesTotalOverlapAndKeepsOrderOnTies() {
        let span = CGRect(x: Self.displayA.frame.maxX - 80, y: 100, width: 160, height: 100)
        let target = WindowTarget(id: 42, frame: span, ownerName: "Across", title: nil)
        #expect(OverlayController.displayForSetup(targets: [target], in: Self.layout) == Self.displayA)
        #expect(OverlayController.displayForSetup(targets: [target.with(frame: .zero)], in: Self.layout) == nil)
        let shifted = span.offsetBy(dx: 30, dy: 0)
        #expect(OverlayController.displayForSetup(targets: [target.with(frame: shifted)], in: Self.layout) == Self.displayB)
    }

    @Test func scrollingAnElementKeepsItsWindowIDWithoutSelectingTheWholeWindow() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        let window = WindowTarget(id: 42, frame: area, ownerName: "Test", title: nil)
        controller.injectHoverWindows([window])
        var result: OverlayController.Outcome?
        var scrollID: CGWindowID?
        controller.begin(options: .init(allInOne: .init())) { result = $0; scrollID = $1 }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        view.keyDown(with: try key("s", code: 1))
        view.keyDown(with: try key("w", code: 13))
        view.setHoveredWindow(window)
        let element = area.insetBy(dx: 10, dy: 10)
        controller.overlayView(view, didSelectElement: element, in: window, modifiers: [])
        guard case .allInOne(.scroll, let taken, _, _) = result else {
            Issue.record("Expected a scrolling area")
            return
        }
        #expect(scrollID == window.id && taken == element)
    }
}
#endif
