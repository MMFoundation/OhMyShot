#if DEBUG
import AppKit
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
@Suite(.serialized)
struct OverlayFrozenStartupTests {
    private let display = DisplayInfo(
        id: 1, name: "Preferred", frame: CGRect(x: 0, y: 0, width: 80, height: 60),
        pixelSize: CGSize(width: 80, height: 60), backingScale: 1, maximumPotentialEDR: 1
    )

    private func makeController() -> OverlayController {
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: [display]) },
            capturer: ScreenCapturer(content: ShareableContentCache()), spaceNotifications: NotificationCenter()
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

    @Test(arguments: [CGFloat(340), 800])
    func frozenChoicesFitAndLiveRequiresAnExplicitPress(width: CGFloat) throws {
        let host = NSView(frame: CGRect(x: 0, y: 0, width: width, height: 480))
        let prompt = FrozenAreaPrompt()
        host.addSubview(prompt)
        func buttons(in view: NSView) -> [NSButton] {
            view.subviews.compactMap { $0 as? NSButton } + view.subviews.flatMap { buttons(in: $0) }
        }
        var choices: [FrozenAreaPrompt.Choice] = []
        prompt.onChoice = { choices.append($0) }
        prompt.show(waiting: true)
        prompt.keyDown(with: try OverlayPanelTestFixtures.key(36, "\r"))
        #expect(choices.isEmpty)
        #expect(host.bounds.contains(prompt.frame))
        prompt.show(waiting: false)
        host.layoutSubtreeIfNeeded()
        let actions = buttons(in: prompt)
        #expect(host.bounds.contains(prompt.frame))
        #expect(actions.count == 3 && choices.isEmpty)
        for button in actions {
            let shown = prompt.convert(button.bounds, from: button)
            #expect(!button.isHidden && !shown.isEmpty && prompt.bounds.contains(shown))
        }
        let live = try #require(actions.first { $0.title == "Capture Live" })
        #expect(live.keyEquivalent.isEmpty)
        live.performClick(nil)
        #expect(choices == [.live])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true], [false, true])
    func panelsWaitForTheRequiredStartupFrame(captureSuspends: Bool, holdsStill: Bool) async throws {
        let controller = makeController()
        defer { controller.cancel() }
        controller.freezesScreen = holdsStill
        controller.disablesStartupWatchdogForTesting = true
        let frame = try makeFrame()
        let (release, resume) = AsyncStream<Void>.makeStream()
        defer { resume.finish() }
        let (captureStarted, signalCaptureStarted) = AsyncStream<CGDirectDisplayID>.makeStream()
        let (framePresented, signalFramePresented) = AsyncStream<CGDirectDisplayID>.makeStream()
        controller.injectedDisplayCapture = { display in
            signalCaptureStarted.yield(display.id)
            #expect(display.id == frame.displayID)
            return await startupFrame(frame, waitsForRelease: captureSuspends, release: release)
        }
        controller.injectedFramePresented = { signalFramePresented.yield($0) }
        var events: [String] = []
        let probe = HotkeyLatencyProbe(mode: .window, frozen: holdsStill, start: .now) { events.append($0) }
        controller.begin(mode: .window, options: .init(startup: probe)) { _ in }
        let panel = try #require(controller.debugPanel(for: display.id))
        if captureSuspends {
            var captureStartedIterator = captureStarted.makeAsyncIterator()
            #expect(await captureStartedIterator.next() == display.id)
            #expect(panel.ignoresMouseEvents == holdsStill)
            #expect(!controller.hasFrames)
            #expect(events.isEmpty == holdsStill)
            resume.finish()
        }
        var framePresentedIterator = framePresented.makeAsyncIterator()
        #expect(await framePresentedIterator.next() == display.id)
        #expect(controller.hasFrames)
        #expect(!panel.ignoresMouseEvents)
        #expect(events.count == 1)
        #expect(events.first?.contains(" success ") == true)
    }

    private func startupFrame(
        _ frame: CapturedFrame, waitsForRelease: Bool, release: AsyncStream<Void>
    ) async -> CapturedFrame {
        if waitsForRelease {
            for await _ in release {}
        }
        return frame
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
    func unrelatedDisplayCannotDelayTheSelectedArea() async throws {
        let displays = OverlayPanelTestFixtures.displays().map { item in
            DisplayInfo(id: item.id, name: item.name, frame: item.frame.offsetBy(dx: 100_000, dy: 0),
                        pixelSize: item.pixelSize, backingScale: 1, maximumPotentialEDR: 1)
        }
        let first = displays[0], unrelated = displays[1], selected = displays[2]
        let controller = OverlayController(layoutProvider: { DisplayLayout(displays: displays) },
                                           capturer: ScreenCapturer(content: ShareableContentCache()),
                                           spaceNotifications: NotificationCenter())
        controller.presentsPanels = false
        controller.freezesScreen = true
        controller.disablesStartupWatchdogForTesting = true
        controller.injectHoverWindows([])
        let (stream, release) = AsyncStream<Void>.makeStream()
        defer { release.finish(); controller.cancel() }
        let frames = try OverlayPanelTestFixtures.frameDictionary(for: displays)
        var requested: [CGDirectDisplayID] = []
        controller.injectedDisplayCapture = { target in
            requested.append(target.id)
            if target.id == unrelated.id { for await _ in stream {} }
            return try #require(frames[target.id])
        }
        var result: OverlayController.Outcome?
        controller.begin { result = $0 }
        for _ in 0..<200 where requested.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        try #require(requested == [first.id, unrelated.id])
        controller.select(selected.frame, startingOn: selected, modifiers: [])
        for _ in 0..<200 where result == nil { try await Task.sleep(for: .milliseconds(5)) }
        guard case .region(_, _, _, let frozen?) = result else { Issue.record("Waited for an unrelated screen"); return }
        #expect(frozen.displayID == selected.id && requested == displays.map(\.id))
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
        let (outcomes, completion) = AsyncStream<Bool>.makeStream()
        defer { completion.finish() }
        var events: [String] = []
        let probe = HotkeyLatencyProbe(mode: .area, frozen: true, start: .now) { events.append($0) }
        controller.begin(options: .init(startup: probe)) { value in
            if case .cancelled = value { completion.yield(true) }
            else { completion.yield(false) }
        }
        var outcomeIterator = outcomes.makeAsyncIterator()
        let result = await outcomeIterator.next()
        #expect(result == true, "Expected the watchdog to cancel the frozen startup")
        #expect(!controller.isActive)
        #expect(!controller.hasFrames)
        #expect(events.count == 1)
        #expect(events.first?.contains(" failed ") == true)
    }
}
#endif
