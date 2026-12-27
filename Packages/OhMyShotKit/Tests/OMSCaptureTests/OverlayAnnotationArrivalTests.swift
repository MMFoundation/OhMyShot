#if DEBUG
import AppKit
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
@Suite(.serialized)
struct OverlayAnnotationArrivalTests: OverlayControllerTestSupport {
    private let area = CGRect(x: 100_120, y: 120, width: 300, height: 160)
    private let options = OverlayController.SessionOptions(allInOne: .init(marksUpChosenArea: true))

    /// A display request can finish even after ScreenCaptureKit has been asked to cancel it.
    @MainActor
    private final class PendingFrame {
        private var continuation: CheckedContinuation<CapturedFrame, any Error>?
        var pending: Bool { continuation != nil }
        private(set) var finished = false

        func capture() async throws -> CapturedFrame {
            defer { finished = true }
            return try await withCheckedThrowingContinuation { continuation = $0 }
        }

        func finish(with frame: CapturedFrame? = nil) {
            if let frame { continuation?.resume(returning: frame) }
            else { continuation?.resume(throwing: CaptureError.emptyResult) }
            continuation = nil
        }
    }

    private func controller(layout: @escaping () -> DisplayLayout) -> OverlayController {
        let controller = OverlayController(
            layoutProvider: layout, capturer: ScreenCapturer(content: ShareableContentCache()),
            spaceNotifications: NotificationCenter()
        )
        controller.presentsPanels = false
        // Other main-actor suites can occupy the event loop for longer than the startup timeout.
        // Drive the watchdog at the exact point of interest in the capture sequence.
        controller.disablesStartupWatchdogForTesting = true
        controller.annotationFrameDeadline = .seconds(60)
        controller.injectHoverWindows([])
        controller.injectedDisplayCapture = { _ in throw CaptureError.emptyResult }
        return controller
    }

    @Test(arguments: [true, false])
    func freshFrameOwnsTheBackdropEvenWhenStartupFinishesLast(lateStartup: Bool) async throws {
        let controller = controller { DisplayLayout(displays: [Self.displayA]) }
        let startup = PendingFrame()
        defer { controller.cancel(); startup.finish() }
        let red = try Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0)
        let blue = try Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 1)
        var captures = 0
        controller.injectedDisplayCapture = { _ in
            captures += 1
            return captures == 1 ? try await startup.capture() : blue
        }
        var annotations: [OverlayController.AnnotationRequest] = []
        var ended = false
        controller.onAnnotate = { annotations.append($0) }
        controller.begin(options: options) { _ in ended = true }
        try await waitUntil(200, interval: .milliseconds(2)) { startup.pending }
        try #require(startup.pending)
        if !lateStartup {
            startup.finish(with: red)
            try await waitUntil(200, interval: .milliseconds(2)) { controller.hasFrames }
            try #require(controller.hasFrames)
        }
        controller.simulateSelection(area)
        try await waitUntil(200, interval: .milliseconds(2)) { !annotations.isEmpty }
        let request = try #require(annotations.first)
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        #expect(request.frame.image === blue.image)
        #expect(view.isFrozen && controller.hasFrames)
        if lateStartup {
            controller.watchdog(session: controller.session)
            #expect(controller.isActive && !ended)
            startup.finish(with: red)
            try await waitUntil(200, interval: .milliseconds(2)) { startup.finished }
            try #require(startup.finished)
        }
        #expect(annotations.count == 1)
        #expect(view.frame()?.image === request.frame.image)
        #expect(controller.annotationDisplay == Self.displayA)
    }

    @Test func watchdogStillDismissesWithoutAUsableFrame() {
        let controller = controller { DisplayLayout(displays: [Self.displayA]) }
        defer { controller.cancel() }
        var cancelled = false
        controller.begin(options: options) { if case .cancelled = $0 { cancelled = true } }
        controller.watchdog(session: controller.session)
        #expect(!controller.isActive && cancelled)
    }

    @Test(arguments: [true, false])
    func cancelledMarkUpCannotUseTheNextSessionsFrame(fails: Bool) async throws {
        let controller = controller { DisplayLayout(displays: [Self.displayA]) }
        let fresh = PendingFrame()
        defer { controller.cancel(); fresh.finish() }
        let first = try Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0)
        let next = try Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 1)
        controller.injectedFrames = [Self.displayA.id: first]
        controller.injectedDisplayCapture = { _ in try await fresh.capture() }
        var annotations = 0
        var notices = 0
        controller.onAnnotate = { _ in annotations += 1 }
        controller.onNotice = { _ in notices += 1 }
        controller.begin(options: options) { _ in }
        try await waitUntil(200, interval: .milliseconds(2)) { controller.hasFrames }
        try #require(controller.hasFrames)
        controller.injectedFrames = nil
        controller.simulateSelection(area)
        try await waitUntil(200, interval: .milliseconds(2)) { fresh.pending }
        try #require(fresh.pending)
        controller.cancel()
        controller.injectedFrames = [Self.displayA.id: next]
        controller.begin { _ in }
        try await waitUntil(200, interval: .milliseconds(2)) { controller.hasFrames }
        try #require(controller.hasFrames)
        fresh.finish(with: fails ? nil : first)
        try await waitUntil(200, interval: .milliseconds(2)) { fresh.finished }
        try #require(fresh.finished)
        #expect(controller.isActive && !controller.isAnnotating)
        #expect(annotations == 0 && notices == 0)
        #expect(controller.overlayView(for: Self.displayA.id)?.frame()?.image === next.image)
    }

    @Test(arguments: [false, true], [false, true])
    func markUpUsesTheSelectedDisplayOrReportsFailure(initialSucceeds: Bool, freshSucceeds: Bool) async throws {
        let controller = controller { Self.layout }
        defer { controller.cancel() }
        let a = try Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0)
        let initial = try Self.solidFrame(on: Self.displayB, red: 0, green: 1, blue: 0)
        let fresh = try Self.solidFrame(on: Self.displayB, red: 0, green: 0, blue: 1)
        var attempts = 0
        controller.injectedDisplayCapture = { display in
            if display.id == Self.displayA.id { return a }
            attempts += 1
            if attempts == 1, initialSucceeds { return initial }
            if attempts == 2, freshSucceeds { return fresh }
            throw CaptureError.emptyResult
        }
        var annotated: CapturedFrame?
        var notices = 0
        var cancelled = false
        controller.onNotice = { _ in notices += 1 }
        controller.onAnnotate = { annotated = $0.frame }
        controller.begin(options: options) { if case .cancelled = $0 { cancelled = true } }
        try await waitUntil(200, interval: .milliseconds(2)) { attempts == 1 }
        try #require(attempts == 1)
        controller.simulateSelection(area.offsetBy(dx: 800, dy: 0))
        try await waitUntil(200, interval: .milliseconds(2)) { cancelled || annotated != nil }
        #expect(attempts == 2)
        if freshSucceeds || initialSucceeds {
            #expect(controller.isActive && !cancelled && notices == 0)
            #expect(annotated?.image === (freshSucceeds ? fresh : initial).image)
            #expect(controller.annotationDisplay == Self.displayB)
        } else {
            #expect(cancelled && !controller.isActive && notices == 1)
            #expect(annotated == nil)
        }
    }

    @Test func stalledRefreshFallsBackOnceAndIgnoresLatePixels() async throws {
        let controller = controller { DisplayLayout(displays: [Self.displayA]) }
        let refresh = PendingFrame()
        defer { controller.cancel(); refresh.finish() }
        let initial = try Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0)
        let late = try Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 1)
        controller.injectedFrames = [Self.displayA.id: initial]
        controller.injectedDisplayCapture = { _ in try await refresh.capture() }
        controller.annotationFrameDeadline = .milliseconds(50)
        var requests: [OverlayController.AnnotationRequest] = []
        controller.onAnnotate = { requests.append($0) }
        controller.begin(options: options) { _ in }
        try await waitUntil(200, interval: .milliseconds(2)) { controller.hasFrames }
        try #require(controller.hasFrames)
        controller.injectedFrames = nil
        controller.simulateSelection(area)
        try await waitUntil(200, interval: .milliseconds(2)) { !requests.isEmpty }
        try #require(refresh.pending)
        #expect(requests.first?.frame.image === initial.image)
        refresh.finish(with: late)
        try await waitUntil(200, interval: .milliseconds(2)) { refresh.finished }
        #expect(refresh.finished && requests.count == 1)
        #expect(controller.overlayView(for: Self.displayA.id)?.frame()?.image === initial.image)
    }

    @Test func disconnectedPanelKeepsItsAnnotationHostUntilTheAppEndsTheHandoff() async throws {
        var layout = Self.layout
        let controller = controller { layout }
        defer { controller.cancel() }
        controller.injectedFrames = [Self.displayA.id: try Self.solidFrame(on: Self.displayA, red: 0, green: 1, blue: 0)]
        let canvas = NSView()
        controller.onAnnotate = { $0.host.addSubview(canvas) }
        controller.begin(purpose: .annotate) { _ in }
        controller.simulateAnnotation(selection: area)
        try await waitUntil(200, interval: .milliseconds(2)) { controller.annotationDisplay != nil }
        let panel = try #require(controller.debugPanel(for: Self.displayA.id))
        try #require(canvas.window === panel)
        layout = DisplayLayout(displays: [Self.displayB])
        controller.prepare()
        #expect(controller.debugPanel(for: Self.displayA.id) === panel)
        #expect(canvas.window === panel && controller.isActive)
        controller.finishAnnotation()
        controller.prepare()
        #expect(controller.debugPanel(for: Self.displayA.id) == nil)
        #expect(canvas.window == nil)
    }
}
#endif
