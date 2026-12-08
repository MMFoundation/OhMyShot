import AppKit
import Foundation
import Testing
@testable import OMSCapture
@testable import OMSCore

/// Settings › Capture › Windows › All-In-One captures a window in one click: a click on the window Auto highlights
/// captures it at once, as Capture on the bar would, without framing it first.
@MainActor
struct OverlayOneClickWindowTests: OverlayControllerTestSupport {
    private let frame = CGRect(x: 100_150, y: 220, width: 250, height: 180)

    private func begin(
        _ controller: OverlayController, capturesClickedWindow: Bool, outcome: @escaping (OverlayController.Outcome) -> Void
    ) {
        controller.freezesScreen = false
        controller.begin(options: .init(allInOne: .init(capturesClickedWindow: capturesClickedWindow))) { outcome($0) }
    }

    private func injectPixels(_ pixels: CapturedFrame, into controller: OverlayController, requests: (() -> Void)? = nil) {
        controller.injectWindowSnapshots { sessionID, target in
            requests?()
            let window = CapturedFrame(image: pixels.image, hdrImage: nil, displayID: Self.displayA.id, frame: target.frame)
            return WindowSnapshot(sessionID: sessionID, target: target, frame: window, pictureFrame: target.frame,
                                  pixelsPerPoint: 2, capturedAt: Date())
        }
    }

    private func click(_ view: OverlayView, on controller: OverlayController, at point: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        controller.overlayView(view, didMovePointerTo: point)
        controller.overlayView(view, didPressAt: point)
        controller.overlayView(view, didReleaseWith: modifiers)
    }

    @Test(arguments: [false, true])
    func aClickFramesTheWindowOrCapturesItAtOnce(capturesAtOnce: Bool) async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?
        begin(controller, capturesClickedWindow: capturesAtOnce) { outcome = $0 }
        let pixels = try Self.solidFrame(on: Self.displayA, red: 0, green: 1, blue: 0)
        injectPixels(pixels, into: controller)
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: "Window")
        controller.injectHoverWindows([target])
        let view = try #require(controller.overlayView(for: Self.displayA.id))

        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY), modifiers: [.option])

        guard capturesAtOnce else {
            #expect(controller.allInOneSetup?.area == frame)
            #expect(controller.isActive)
            #expect(outcome == nil)
            return
        }
        #expect(controller.allInOneSetup == nil)
        try await waitUntil(200, interval: .milliseconds(2)) { outcome != nil }
        guard case .allInOneWindowSnapshots(let snapshots, let choice, let area, let display, let attribution, let modifiers) = outcome else {
            Issue.record("Expected the clicked window's own pixels")
            return
        }
        #expect(snapshots.map(\.target) == [target])
        #expect(snapshots.first?.frame.image === pixels.image)
        #expect(choice == .screenshot(nil))
        // Kept as the area last taken, as the framed window's is once it is captured.
        #expect(area == frame)
        #expect(display?.id == Self.displayA.id)
        #expect(attribution == target)
        // Option as the window was clicked takes its background the other way round.
        #expect(modifiers.contains(.option))
        #expect(!controller.isActive)
    }

    @Test func withoutWindowPixelsTheClickedWindowIsCapturedOnceTheOverlayHasGone() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?
        begin(controller, capturesClickedWindow: true) { outcome = $0 }
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: "Window")
        controller.injectHoverWindows([target])
        let view = try #require(controller.overlayView(for: Self.displayA.id))

        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))

        #expect(controller.allInOneSetup == nil)
        guard case .allInOneWindows(.screenshot(nil), let targets, let area, let display, _) = outcome else {
            Issue.record("Expected the clicked window, taken as Capture takes it")
            return
        }
        #expect(targets == [target])
        #expect(area == frame)
        #expect(display.id == Self.displayA.id)
    }

    @Test func windowsChosenWithShiftAreCapturedWithTheClickThatEndsTheChoice() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?
        begin(controller, capturesClickedWindow: true) { outcome = $0 }
        injectPixels(try Self.solidFrame(on: Self.displayA, red: 0, green: 1, blue: 0), into: controller)
        let first = WindowTarget(id: 71, frame: frame, ownerName: "First", title: nil)
        let second = WindowTarget(id: 72, frame: frame.offsetBy(dx: 300, dy: 0), ownerName: "Second", title: nil)
        controller.injectHoverWindows([first, second])
        let view = try #require(controller.overlayView(for: Self.displayA.id))

        click(view, on: controller, at: CGPoint(x: first.frame.midX, y: first.frame.midY), modifiers: [.shift])
        #expect(outcome == nil)
        #expect(controller.allInOneSetup == nil)
        #expect(controller.isActive)

        click(view, on: controller, at: CGPoint(x: second.frame.midX, y: second.frame.midY))
        #expect(controller.allInOneSetup == nil)
        try await waitUntil(200, interval: .milliseconds(2)) { outcome != nil }
        guard case .allInOneWindowSnapshots(let snapshots, _, let area, _, let attribution, _) = outcome else {
            Issue.record("Expected both windows' own pixels")
            return
        }
        #expect(Set(snapshots.map(\.target.id)) == [first.id, second.id])
        // The first window chosen names the capture.
        #expect(attribution == first)
        #expect(area == first.frame.union(second.frame))
    }

    @Test func returnOnTheHighlightedWindowCapturesItAtOnce() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?
        begin(controller, capturesClickedWindow: true) { outcome = $0 }
        injectPixels(try Self.solidFrame(on: Self.displayA, red: 0, green: 1, blue: 0), into: controller)
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        controller.injectHoverWindows([target])
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.overlayView(view, didMovePointerTo: CGPoint(x: frame.midX, y: frame.midY))

        #expect(controller.overlayView(view, confirmAutomaticWindowWith: []))

        #expect(controller.allInOneSetup == nil)
        try await waitUntil(200, interval: .milliseconds(2)) { outcome != nil }
        guard case .allInOneWindowSnapshots(let snapshots, _, _, _, let attribution, _) = outcome else {
            Issue.record("Expected the highlighted window's own pixels")
            return
        }
        #expect(snapshots.map(\.target) == [target])
        #expect(attribution == target)
    }

    @Test func aModeChosenFirstStillTakesTheClickedWindowForItself() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?
        begin(controller, capturesClickedWindow: true) { outcome = $0 }
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        controller.injectHoverWindows([target])
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.overlayView(view, didChooseMode: .text)

        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))

        guard case .allInOneWindows(.text, let targets, let area, _, _) = outcome else {
            Issue.record("Expected the window's text")
            return
        }
        #expect(targets == [target])
        #expect(area == frame)
    }
}
