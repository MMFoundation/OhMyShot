import AppKit
import Foundation
import OMSCore
import Testing
@testable import OMSCapture

#if DEBUG
/// Settings › Capture › All-In-One › Go straight to Mark Up: a window clicked or an area dragged over with nothing chosen
/// first is marked up in place at once, as Mark Up chosen first would have it, instead of framed with the bar.
@MainActor
struct OverlayStraightToMarkUpTests: OverlayControllerTestSupport {
    private let frame = CGRect(x: 100_150, y: 220, width: 250, height: 180)

    /// All-In-One over a screen held still, so marking up starts at once rather than once a frame has come.
    private func begin(
        _ controller: OverlayController, marksUp: Bool = true, capturesClickedWindow: Bool = false, windows: [WindowTarget] = [],
        annotated: @escaping (OverlayController.AnnotationRequest) -> Void, outcome: @escaping (OverlayController.Outcome) -> Void = { _ in }
    ) throws -> OverlayView {
        controller.freezesScreen = false
        controller.onAnnotate = annotated
        controller.begin(options: .init(allInOne: .init(capturesClickedWindow: capturesClickedWindow, marksUpChosenArea: marksUp))) { outcome($0) }
        controller.injectHoverWindows(windows)
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        view.show(try Self.solidFrame(on: Self.displayA, red: 0, green: 1, blue: 0), frozen: true)
        return view
    }

    private func drag(_ view: OverlayView, on controller: OverlayController, from start: CGPoint, to end: CGPoint) {
        controller.overlayView(view, didMovePointerTo: start)
        controller.overlayView(view, didPressAt: start)
        controller.overlayView(view, didDragTo: end, modifiers: [])
        controller.overlayView(view, didReleaseWith: [])
    }

    @Test(arguments: [false, true], [false, true])
    func autoAnnouncementsMatchTheWindowAndAreaActions(oneClick: Bool, marksUp: Bool) throws {
        let automatic: String? = switch (oneClick, marksUp) {
        case (false, false): nil
        case (false, true): String(localized: "All-In-One. Click a window or drag over an area to mark it up in place.", bundle: .module)
        case (true, true): String(localized: "All-In-One. Click a window to capture it, or drag over an area to mark it up in place.", bundle: .module)
        case (true, false): String(localized: "All-In-One. Click a window to capture it immediately, or drag over an area and choose what to do with it.", bundle: .module)
        }
        let opening = automatic ?? String(localized: "All-In-One. Click a window or drag over an area, then choose what to do with it.", bundle: .module)
        let returning = automatic ?? String(localized: "Capture. Click a window or drag over an area, then choose what to do with it.", bundle: .module)
        for drags in [false, true] {
            let controller = try makeController()
            defer { controller.cancel() }
            let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
            var annotated: CGRect?
            var outcome: OverlayController.Outcome?
            let view = try begin(
                controller, marksUp: marksUp, capturesClickedWindow: oneClick, windows: [target],
                annotated: { annotated = $0.area }, outcome: { outcome = $0 }
            )
            #expect(controller.announcement == opening)
            view.keyDown(with: try key("o", code: 31))
            #expect(controller.allInOneMode == .text)
            view.keyDown(with: try key("o", code: 31))
            #expect(controller.allInOneMode == nil)
            #expect(controller.allInOneSelectionAnnouncement == returning)
            if drags {
                drag(view, on: controller, from: frame.origin, to: CGPoint(x: frame.maxX, y: frame.maxY))
            } else {
                click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))
            }
            if oneClick && !drags {
                guard case .allInOneWindows(.screenshot(nil), let chosen, let taken, _, _) = outcome else {
                    Issue.record("A one-click window capture should complete immediately")
                    return
                }
                #expect(chosen == [target] && taken == frame && annotated == nil)
            } else {
                #expect(outcome == nil && controller.isActive)
                #expect(annotated == (marksUp ? frame : nil))
                #expect(controller.allInOneSetup?.area == (marksUp ? nil : frame))
            }
        }
    }

    @Test(arguments: [false, true])
    func aClickedWindowIsFramedOrMarkedUpAtOnce(marksUp: Bool) throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        var outcome: OverlayController.Outcome?
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: "Window")
        let view = try begin(controller, marksUp: marksUp, windows: [target], annotated: { annotated.append($0) }, outcome: { outcome = $0 })

        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))

        #expect(outcome == nil)
        #expect(controller.isActive)
        guard marksUp else {
            #expect(controller.allInOneSetup?.area == frame)
            #expect(annotated.isEmpty)
            return
        }
        #expect(controller.allInOneSetup == nil)
        #expect(annotated.map(\.area) == [frame])
        #expect(annotated.first?.display == Self.displayA)
    }

    /// One-click window capture or not: it takes only a window clicked.
    @Test(arguments: [false, true])
    func aDraggedAreaIsMarkedUpAtOnce(capturesClickedWindow: Bool) throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        var outcome: OverlayController.Outcome?
        let view = try begin(
            controller, capturesClickedWindow: capturesClickedWindow, annotated: { annotated.append($0) }, outcome: { outcome = $0 }
        )

        drag(view, on: controller, from: CGPoint(x: 100_200, y: 200), to: CGPoint(x: 100_400, y: 350))

        #expect(outcome == nil)
        #expect(controller.allInOneSetup == nil)
        #expect(annotated.map(\.area) == [CGRect(x: 100_200, y: 200, width: 200, height: 150)])
        #expect(controller.isActive)
    }

    @Test func windowsChosenWithShiftAreMarkedUpWithTheClickThatEndsTheChoice() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let first = WindowTarget(id: 71, frame: frame, ownerName: "First", title: nil)
        let second = WindowTarget(id: 72, frame: frame.offsetBy(dx: 300, dy: 0), ownerName: "Second", title: nil)
        let view = try begin(controller, windows: [first, second], annotated: { annotated.append($0) })

        click(view, on: controller, at: CGPoint(x: first.frame.midX, y: first.frame.midY), modifiers: [.shift])
        #expect(annotated.isEmpty)
        #expect(controller.allInOneSetup == nil)

        click(view, on: controller, at: CGPoint(x: second.frame.midX, y: second.frame.midY))
        #expect(controller.allInOneSetup == nil)
        #expect(annotated.map(\.area) == [first.frame.union(second.frame)])
    }

    @Test func returnOnTheHighlightedWindowMarksItUp() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        let view = try begin(controller, windows: [target], annotated: { annotated.append($0) })
        controller.overlayView(view, didMovePointerTo: CGPoint(x: frame.midX, y: frame.midY))

        #expect(controller.overlayView(view, confirmAutomaticWindowWith: []))

        #expect(controller.allInOneSetup == nil)
        #expect(annotated.map(\.area) == [frame])
    }

    /// One-click window capture takes a window clicked as Capture would, and a mode chosen first (Text) takes it for
    /// itself: neither marks it up.
    @Test(arguments: [(true, nil), (false, .text)] as [(Bool, AllInOneChoice?)])
    func aClickedWindowOneClickCaptureOrAModeTakesIsNotMarkedUp(capturesClickedWindow: Bool, mode: AllInOneChoice?) throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        var outcome: OverlayController.Outcome?
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        let view = try begin(
            controller, capturesClickedWindow: capturesClickedWindow, windows: [target], annotated: { annotated.append($0) },
            outcome: { outcome = $0 }
        )
        if let mode { controller.overlayView(view, didChooseMode: mode) }

        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))

        #expect(annotated.isEmpty)
        guard case .allInOneWindows(let choice, let targets, let area, _, _) = outcome else {
            Issue.record("Expected the clicked window, taken as Capture or the mode takes it")
            return
        }
        #expect(choice == mode ?? .screenshot(nil))
        #expect(targets == [target])
        #expect(area == frame)
    }

    /// An area given to the session (the URL API's, or the one All-In-One remembers) comes framed to adjust, and E marks
    /// it up from there as before.
    @Test func anAreaChosenAheadIsStillFramed() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let area = CGRect(x: 100_100, y: 120, width: 320, height: 200)
        controller.onAnnotate = { annotated.append($0) }
        controller.begin(mode: .area, purpose: .screenshot, options: .init(allInOne: .init(marksUpChosenArea: true)), choosing: area) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        view.show(try Self.solidFrame(on: Self.displayA, red: 0, green: 1, blue: 0), frozen: true)
        let setup = try #require(controller.allInOneSetup)
        #expect(setup.area == area)
        #expect(annotated.isEmpty)

        _ = setup.debugAct("e")

        #expect(controller.allInOneSetup == nil)
        #expect(annotated.map(\.area) == [area])
    }

    @Test func theLastAreaLBringsBackIsStillFramed() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let area = CGRect(x: 100_120, y: 120, width: 320, height: 200)
        controller.lastArea = area
        let view = try begin(controller, annotated: { annotated.append($0) })

        controller.overlayViewDidRequestLastArea(view)

        #expect(controller.allInOneSetup?.area == area)
        #expect(annotated.isEmpty)
    }
}
#endif
