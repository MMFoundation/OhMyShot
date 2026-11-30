#if DEBUG
import AppKit
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
struct OverlayFrozenStartupTests {
    private let display = DisplayInfo(
        id: 1, name: "Preferred", frame: CGRect(x: 0, y: 0, width: 80, height: 60),
        pixelSize: CGSize(width: 80, height: 60), backingScale: 1, maximumPotentialEDR: 1
    )

    private func makeController() -> OverlayController {
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: [display]) },
            capturer: ScreenCapturer(content: ShareableContentCache())
        )
        controller.presentsPanels = false
        controller.freezesScreen = true
        return controller
    }

    private func makeFrame() throws -> CapturedFrame {
        let context = try #require(CGContext(
            data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: display.id, frame: display.frame)
    }

    @Test(arguments: [false, true], [false, true])
    func panelsWaitForTheRequiredStartupFrame(captureSuspends: Bool, holdsStill: Bool) async throws {
        let controller = makeController()
        defer { controller.cancel() }
        controller.freezesScreen = holdsStill
        if !holdsStill { controller.injectedPreFocusDisplays = [display.id] }
        let frame = try makeFrame()
        let (release, resume) = AsyncStream<Void>.makeStream()
        defer { resume.finish() }
        controller.injectedDisplayCapture = { display in
            #expect(display.id == frame.displayID)
            return await startupFrame(frame, waitsForRelease: captureSuspends, release: release)
        }
        controller.begin(mode: .window) { _ in }
        let panel = try #require(controller.debugPanel(for: display.id))
        if captureSuspends {
            try await waitForCaptureToSuspend(panel)
            #expect(panel.ignoresMouseEvents)
            #expect(!controller.hasFrames)
            resume.finish()
        }
        try await waitForFrame(controller, panel: panel)
        #expect(controller.hasFrames)
        #expect(!panel.ignoresMouseEvents)
    }

    private func startupFrame(
        _ frame: CapturedFrame, waitsForRelease: Bool, release: AsyncStream<Void>
    ) async -> CapturedFrame {
        if waitsForRelease {
            for await _ in release {}
        }
        return frame
    }

    private func waitForCaptureToSuspend(_ panel: OverlayPanel) async throws {
        for _ in 0..<100 where !panel.ignoresMouseEvents {
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private func waitForFrame(_ controller: OverlayController, panel: OverlayPanel) async throws {
        for _ in 0..<100 where !hasInteractiveFrame(controller, panel: panel) {
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private func hasInteractiveFrame(_ controller: OverlayController, panel: OverlayPanel) -> Bool {
        guard controller.hasFrames else { return false }
        return !panel.ignoresMouseEvents
    }

    @Test(arguments: [false, true], [(false, false), (false, true), (true, false), (true, true)])
    func watchdogKeepsOnlyAnInteractiveLiveWindowWithoutADisplayFrame(
        holdsStill: Bool, liveState: (hasInput: Bool, hasNativeWindowSnapshot: Bool)
    ) {
        let (hasInput, hasNativeWindowSnapshot) = liveState
        let dismiss = OverlayController.watchdogShouldDismiss(
            firstFrameArrived: false, windowPickerIsOpen: false, holdsStill: holdsStill,
            hasInput: hasInput, hasNativeWindowSnapshot: hasNativeWindowSnapshot
        )
        #expect(dismiss == (holdsStill || !hasInput || !hasNativeWindowSnapshot))
    }

    @Test(.timeLimit(.minutes(1)))
    func watchdogDismissesWhileThePreferredFrameIsBlocked() async throws {
        let controller = makeController()
        defer { controller.cancel() }
        let frame = try makeFrame()
        let (release, resume) = AsyncStream<Void>.makeStream()
        defer { resume.finish() }
        controller.injectedDisplayCapture = { _ in
            for await _ in release {}
            return frame
        }
        let (outcomes, completion) = AsyncStream<OverlayController.Outcome>.makeStream()
        defer { completion.finish() }
        controller.begin { completion.yield($0) }
        var iterator = outcomes.makeAsyncIterator()
        let outcome = await iterator.next()
        if case .cancelled? = outcome {} else {
            Issue.record("Expected the watchdog to cancel the frozen startup")
        }
        #expect(!controller.isActive)
        #expect(!controller.hasFrames)
    }
}
#endif
