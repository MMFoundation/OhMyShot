import AppKit
import OMSCore
import OMSDesign
import Testing
@testable import OMSCapture

@MainActor
struct AreaAdjustmentTests: OverlayControllerTestSupport {
    private typealias Fixtures = OverlayPanelTestFixtures

    private func dragOutside(_ view: NSView) throws {
        let start = view.convert(CGPoint(x: 450, y: 100), to: nil)
        let end = view.convert(CGPoint(x: 650, y: 300), to: nil)
        view.mouseDown(with: try overlayMouseEvent(.leftMouseDown, at: start))
        view.mouseDragged(with: try overlayMouseEvent(.leftMouseDragged, at: end))
    }

    @Test(arguments: [false, true])
    func cancellingAnOutsideDragRestoresTheWindowRecording(rightClick: Bool) throws {
        let window = WindowTarget(id: 9, frame: CGRect(x: 100, y: 100, width: 200, height: 200),
                                  ownerName: "Browser", title: "Docs", pid: 77)
        let view = RecordingSetupView(display: Fixtures.retinaDisplay, target: .window(window), choices: .init())
        let originalReading = view.chrome.reading
        var preview: RecordingTarget?
        var records: [RecordingTarget] = []
        view.onChange = { target, _ in preview = target }
        view.onRecord = { target, _ in records.append(target) }
        view.onCancel = { Issue.record("Cancelling the drag should leave the setup open") }
        try dragOutside(view)
        try #require(view.adjustableArea != nil && !view.bar.recordsWindow)
        if rightClick {
            view.rightMouseDown(with: try overlayMouseEvent(.rightMouseDown, at: .zero))
        } else {
            view.keyDown(with: try Fixtures.key(53))
        }
        view.mouseUp(with: try overlayMouseEvent(.leftMouseUp, at: .zero))
        #expect(view.adjustment == nil && view.adjustableArea == nil)
        #expect(view.target == .window(window) && preview == .window(window))
        #expect(!view.bar.isHidden && view.bar.recordsWindow)
        #expect(!view.chrome.showsHandles && view.chrome.reading == originalReading)
        view.keyDown(with: try Fixtures.key(36))
        #expect(records == [.window(window)])
    }

    @Test(arguments: [false, true], [false, true])
    func scrollingResizeKeepsTheLockAtAnEdge(right: Bool, shifted: Bool) throws {
        let display = Fixtures.retinaDisplay
        let area = CGRect(x: right ? 700 : 100, y: right ? 200 : 0, width: 100, height: 100)
        let view = ScrollingSetupView(display: display, area: area, ratio: .square)
        let flags: NSEvent.ModifierFlags = shifted ? [.option, .shift] : .option
        var started: CGRect?
        view.onStart = { area, _, _ in started = area }
        view.keyDown(with: try Fixtures.key(right ? 124 : 125, modifiers: flags))
        view.keyDown(with: try Fixtures.key(36))
        #expect(view.area == area && started == area)

        view.keyDown(with: try Fixtures.key(right ? 123 : 126, modifiers: flags))
        let side: CGFloat = shifted ? 90 : 99
        #expect(view.area.size == CGSize(width: side, height: side))
        view.keyDown(with: try Fixtures.key(right ? 124 : 125, modifiers: flags))
        #expect(view.area == area)

        let free = ScrollingSetupView(display: display, area: area)
        free.keyDown(with: try Fixtures.key(right ? 125 : 124, modifiers: flags))
        #expect(free.area.width != free.area.height)
    }

    #if DEBUG
    enum Arrival: CaseIterable, Sendable { case beforeDrag, duringDrag, afterDrag }

    @Test(arguments: Arrival.allCases, [false, true])
    func aDragOnlyReplacesIsolatedWindowsWhenCommitted(arrival: Arrival, commits: Bool) async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        var outcome: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init())) { outcome = $0 }
        let first = WindowTarget(id: 71, frame: CGRect(x: 100_100, y: 120, width: 200, height: 100),
                                 ownerName: "First", title: nil)
        let second = WindowTarget(id: 72, frame: first.frame.offsetBy(dx: 800, dy: 0), ownerName: "Second", title: nil)
        let moved = first.frame.offsetBy(dx: 40, dy: 20)
        let left = try #require(Self.solidFrame(on: Self.displayA, red: 0, green: 1, blue: 0).cropped(to: moved))
        let right = try #require(Self.solidFrame(on: Self.displayB, red: 1, green: 1, blue: 0).cropped(to: second.frame))
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        var requests: [CGWindowID] = []
        var returned = false
        controller.injectHoverWindows([first, second])
        controller.injectWindowSnapshots { session, target in
            requests.append(target.id)
            if target.id == first.id {
                for await _ in gate.stream {}
                returned = true
            }
            let pixels = target.id == first.id ? left : right
            return WindowSnapshot(sessionID: session, target: target, frame: pixels, pictureFrame: pixels.frame,
                                  pixelsPerPoint: 2, capturedAt: Date())
        }
        try #require(controller.startAllInOneSetup(on: Self.displayA, area: first.frame, targets: [first, second]))
        let view = try #require(controller.allInOneSetup)
        let primary = try #require(controller.overlayView(for: Self.displayA.id))
        let secondary = try #require(controller.overlayView(for: Self.displayB.id))
        try await waitUntil(500, interval: .milliseconds(2)) { requests.contains(first.id) }
        try #require(requests.contains(first.id))

        func releaseSnapshots() async throws {
            gate.continuation.finish()
            try await waitUntil(500, interval: .milliseconds(2)) {
                returned && (controller.allInOneCaptureWindows.isEmpty || controller.allInOneCaptureWindows.first?.frame == moved)
            }
            try #require(returned)
            if arrival != .afterDrag || !commits {
                try #require(controller.allInOneCaptureWindows.first?.frame == moved)
            }
        }
        if arrival == .beforeDrag {
            try await releaseSnapshots()
            #expect(primary.debugWindowPreviewUses(left.image) && secondary.debugWindowPreviewUses(right.image))
        } else {
            view.primaryAction()
            #expect(outcome == nil)
        }
        try dragOutside(view)
        let proposed = view.area
        try #require(proposed != first.frame && proposed != moved)
        if arrival == .duringDrag { try await releaseSnapshots() }
        #expect(view.area == proposed && view.chrome.selectionPath == nil)
        #expect(primary.debugWindowPreviewCount == 0 && secondary.debugWindowPreviewCount == 0)
        if commits {
            view.mouseUp(with: try overlayMouseEvent(.leftMouseUp, at: .zero))
        } else {
            view.keyDown(with: try Fixtures.key(53))
        }
        if arrival == .afterDrag { try await releaseSnapshots() }
        #expect(outcome == nil)
        if commits {
            #expect(controller.allInOneCaptureWindows.isEmpty && view.area == proposed)
            #expect(primary.debugWindowPreviewCount == 0 && secondary.debugWindowPreviewCount == 0)
            view.primaryAction()
            guard case .allInOne(.screenshot(nil), let area, _, _) = outcome else {
                Issue.record("The committed drag should capture the new area")
                return
            }
            #expect(area == proposed)
        } else {
            #expect(view.area == moved && view.chrome.selectionPath != nil)
            #expect(primary.debugWindowPreviewUses(left.image) && secondary.debugWindowPreviewUses(right.image))
            #expect(view.codeSource(in: primary)?.image === left.image)
            view.primaryAction()
            guard case .allInOneWindowSnapshots(let snapshots, .screenshot(nil), let area, _, let attribution, _) = outcome else {
                Issue.record("Cancelling the drag should keep the previously selected windows")
                return
            }
            #expect(area == moved && attribution.id == first.id)
            #expect(snapshots.count == 2 && requests.count == 2)
            #expect(snapshots.first?.frame.image === right.image && snapshots.last?.frame.image === left.image)
        }
    }
    #endif
}
