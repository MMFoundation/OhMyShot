#if DEBUG
import AppKit
import OMSCore
import Testing
@testable import OMSCapture

/// A press made while a frozen overlay still lets the pointer through, heard through an injected mouse source.
@MainActor
@Suite(.serialized)
struct OverlayStartupPressTests {
    private static let display = DisplayInfo(
        id: 1, name: "Preferred", frame: CGRect(x: 0, y: 0, width: 80, height: 60),
        pixelSize: CGSize(width: 80, height: 60), backingScale: 1, maximumPotentialEDR: 1
    )

    @MainActor
    private final class Session {
        let controller: OverlayController
        var handler: StartupPress.Handler?
        var installed = 0
        var removed = 0
        var outcomes: [OverlayController.Outcome] = []
        private let resume: AsyncStream<Void>.Continuation
        private let presented: AsyncStream<CGDirectDisplayID>
        private let started: AsyncStream<Void>

        init(
            purpose: OverlayController.Purpose = .screenshot, freezes: Bool = true,
            textBlocks: [CGRect]? = nil, snaps: Bool = false, begins: Bool = true
        ) throws {
            let display = OverlayStartupPressTests.display
            controller = OverlayController(
                layoutProvider: { DisplayLayout(displays: [display]) },
                capturer: ScreenCapturer(content: ShareableContentCache()), spaceNotifications: NotificationCenter()
            )
            controller.presentsPanels = false
            controller.textBlocks = textBlocks.map { blocks in TextBlockFinder(isOn: { true }, find: { _ in blocks }) }
            controller.freezesScreen = freezes
            controller.snapsToElements = snaps
            controller.disablesStartupWatchdogForTesting = true
            let context = try #require(CGContext(
                data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            let frame = CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: display.id, frame: display.frame)
            let (release, resume) = AsyncStream<Void>.makeStream()
            let (presented, signal) = AsyncStream<CGDirectDisplayID>.makeStream()
            let (started, signalStarted) = AsyncStream<Void>.makeStream()
            self.started = started
            self.resume = resume
            self.presented = presented
            controller.injectedDisplayCapture = { _ in
                signalStarted.yield()
                for await _ in release {}
                return frame
            }
            controller.injectedFramePresented = { signal.yield($0) }
            controller.injectedStartupPressSource = { [weak self] handler in
                self?.installed += 1
                self?.handler = handler
                return { self?.removed += 1 }
            }
            if begins { begin(purpose: purpose) }
            if snaps {
                controller.injectHoverWindows([WindowTarget(id: 7, frame: display.frame, ownerName: "App", title: nil)])
            }
        }

        func begin(purpose: OverlayController.Purpose = .screenshot, options: OverlayController.SessionOptions = .init()) {
            controller.begin(purpose: purpose, options: options) { [weak self] outcome, _ in self?.outcomes.append(outcome) }
        }

        @discardableResult
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, modifiers: NSEvent.ModifierFlags = []) -> Bool {
            handler?(type, CGPoint(x: x, y: y), modifiers) ?? false
        }

        /// Returns once the panels are up and the frame is still to come.
        func captureStarted() async {
            var iterator = started.makeAsyncIterator()
            _ = await iterator.next()
        }

        func takeInput() async {
            resume.finish()
            var iterator = presented.makeAsyncIterator()
            _ = await iterator.next()
        }

        var isDragging: Bool { controller.overlayView(for: OverlayStartupPressTests.display.id)?.isDraggingSelection == true }

        var region: CGRect? {
            guard outcomes.count == 1, case .region(let rect, _, _, _) = outcomes[0] else { return nil }
            return rect
        }
    }

    @Test(.timeLimit(.minutes(1))) func aHeldPressStartsTheSelectionAndItsReleaseEndsIt() async throws {
        let session = try Session()
        defer { session.controller.cancel() }
        #expect(session.mouse(.leftMouseDown, 10, 10))
        #expect(session.mouse(.leftMouseDragged, 30, 20))
        // The pointer still passes through until the frame is in, held press or not.
        await session.captureStarted()
        #expect(session.controller.debugPanel(for: Self.display.id)?.ignoresMouseEvents == true)
        await session.takeInput()
        #expect(session.isDragging)
        #expect(session.removed == 0)
        #expect(session.mouse(.leftMouseDragged, 50, 40))
        #expect(session.mouse(.leftMouseUp, 50, 40))
        #expect(session.region == CGRect(x: 10, y: 10, width: 40, height: 30))
        #expect(session.removed == 1)
    }

    /// Hiding the desktop icons comes between the shortcut and the overlay: a drag made then is the selection too.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aDragBegunBeforeTheOverlayIsTaken(released: Bool) async throws {
        let session = try Session(begins: false)
        defer { session.controller.cancel() }
        let options = OverlayController.SessionOptions()
        let cancel = try #require(session.controller.prepareStartupPress(for: options))
        #expect(session.mouse(.leftMouseDown, 10, 10))
        #expect(session.mouse(.leftMouseDragged, 30, 20))
        if released { session.mouse(.leftMouseUp, 50, 40) }
        session.begin(options: options)
        cancel()
        await session.takeInput()
        if !released {
            #expect(session.isDragging)
            session.mouse(.leftMouseUp, 50, 40)
        }
        #expect(session.region == CGRect(x: 10, y: 10, width: 40, height: 30))
        #expect(session.installed == 1 && session.removed == 1)
    }

    /// Cancelled before it began, or begun as a session that takes no early press: nothing goes on listening.
    @Test func listeningEndsWhenNoFrozenAreaBegins() throws {
        let cancelled = try Session(begins: false)
        let cancel = try #require(cancelled.controller.prepareStartupPress(for: .init()))
        cancel()
        cancel()
        #expect(cancelled.installed == 1 && cancelled.removed == 1)
        #expect(!cancelled.mouse(.leftMouseDown, 10, 10))
        let live = try Session(freezes: false, begins: false)
        defer { live.controller.cancel() }
        #expect(live.controller.prepareStartupPress(for: .init()) == nil)
        live.begin()
        #expect(live.installed == 0)
    }

    @Test func aPreselectedOrWindowCaptureNeverInterceptsTheMouse() throws {
        let session = try Session(begins: false)
        var fixed = OverlayController.SessionOptions()
        fixed.overrides.fixedPixelSize = CGSize(width: 30, height: 20)
        #expect(session.controller.prepareStartupPress(for: fixed) == nil)
        #expect(session.controller.prepareStartupPress(for: .init(), choosing: Self.display.frame) == nil)
        #expect(session.controller.prepareStartupPress(for: .init(), mode: .window) == nil)
        #expect(session.installed == 0)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [OverlayController.Purpose.text, .screenshot])
    func anUnrelatedOverlayCannotTakeThePendingDrag(purpose: OverlayController.Purpose) async throws {
        let session = try Session(begins: false)
        defer { session.controller.cancel() }
        let cancel = try #require(session.controller.prepareStartupPress(for: .init()))
        #expect(session.mouse(.leftMouseDown, 10, 10))
        #expect(session.mouse(.leftMouseDragged, 30, 20))
        #expect(session.mouse(.leftMouseUp, 50, 40))
        session.begin(purpose: purpose)
        cancel()
        #expect(session.installed == 2 && session.removed == 1)
        await session.takeInput()
        #expect(session.outcomes.isEmpty)
        #expect(session.controller.isActive)
        #expect(session.installed == 2 && session.removed == 2)
    }

    /// Command used before the overlay had input counts for the rest of the drag, as it does after.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func commandBeforeInputKeepsTheEdgesOffText(command: Bool) async throws {
        // In the frame's pixels, origin at the top left: x 10 to 50 and y 10 to 40 on the screen.
        let session = try Session(textBlocks: [CGRect(x: 10, y: 20, width: 40, height: 30)])
        defer { session.controller.cancel() }
        session.mouse(.leftMouseDown, 9, 9)
        session.mouse(.leftMouseDragged, 30, 20, modifiers: command ? .command : [])
        session.mouse(.leftMouseDragged, 31, 21)
        await session.takeInput()
        while session.controller.textSnap == nil { try await Task.sleep(for: .milliseconds(5)) }
        session.mouse(.leftMouseDragged, 52, 42)
        session.mouse(.leftMouseUp, 52, 42)
        let freely = CGRect(x: 9, y: 9, width: 43, height: 33)
        #expect((session.region == freely) == command)
    }

    @Test(.timeLimit(.minutes(1))) func aDragReleasedBeforeInputIsTaken() async throws {
        let session = try Session()
        defer { session.controller.cancel() }
        session.mouse(.leftMouseDown, 10, 10)
        session.mouse(.leftMouseDragged, 30, 20)
        session.mouse(.leftMouseUp, 50, 40)
        await session.takeInput()
        #expect(session.region == CGRect(x: 10, y: 10, width: 40, height: 30))
        #expect(session.removed == 1)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [OverlayController.Purpose.screenshot, .text])
    func aClickBeforeInputIsIgnored(purpose: OverlayController.Purpose) async throws {
        let session = try Session(purpose: purpose)
        defer { session.controller.cancel() }
        session.mouse(.leftMouseDown, 10, 10)
        session.mouse(.leftMouseUp, 11, 11)
        await session.takeInput()
        #expect(session.outcomes.isEmpty)
        #expect(session.controller.isActive)
        #expect(!session.isDragging)
        #expect(session.removed == 1)
    }

    @Test(.timeLimit(.minutes(1))) func aClickAcrossHandoffCannotTakeTheUnderlyingWindow() async throws {
        let session = try Session(snaps: true)
        defer { session.controller.cancel() }
        session.mouse(.leftMouseDown, 10, 10)
        await session.takeInput()
        #expect(session.mouse(.leftMouseUp, 10, 10))
        #expect(session.outcomes.isEmpty && session.controller.isActive && !session.isDragging)
        #expect(session.removed == 1)
    }

    @Test(.timeLimit(.minutes(1))) func theLastMovementCanArriveWithTheReleaseAfterHandoff() async throws {
        let session = try Session()
        defer { session.controller.cancel() }
        session.mouse(.leftMouseDown, 10, 10)
        session.mouse(.leftMouseDragged, 30, 20)
        await session.takeInput()
        #expect(session.mouse(.leftMouseUp, 50, 40))
        #expect(session.region == CGRect(x: 10, y: 10, width: 40, height: 30))
    }

    @Test(.timeLimit(.minutes(1))) func adoptingAnEarlyPressThenOpeningSizingStopsListening() async throws {
        let session = try Session()
        defer { session.controller.cancel() }
        session.mouse(.leftMouseDown, 10, 10)
        await session.takeInput()
        let view = try #require(session.controller.overlayView(for: Self.display.id))
        session.controller.overlayViewDidRequestSizing(view)
        #expect(session.removed == 1)
        #expect(!session.mouse(.leftMouseUp, 50, 40))
        #expect(session.outcomes.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aRightClickDropsThePressAndStaysWithItsWindow() async throws {
        let session = try Session()
        defer { session.controller.cancel() }
        session.mouse(.leftMouseDown, 10, 10)
        #expect(!session.mouse(.rightMouseDown, 10, 10))
        await session.takeInput()
        #expect(!session.isDragging)
        #expect(session.removed == 1)
    }

    @Test func theStartupMonitorEndsWithItsOwnerAndManualRemovalIsIdempotent() {
        var removed = 0
        do {
            let press = StartupPress()
            press.removeMonitors = { removed += 1 }
            press.stop()
            press.stop()
        }
        #expect(removed == 1)
        do {
            let press = StartupPress()
            press.removeMonitors = { removed += 1 }
            withExtendedLifetime(press) { #expect(removed == 1) }
        }
        #expect(removed == 2)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingStopsListening() throws {
        let session = try Session()
        session.mouse(.leftMouseDown, 10, 10)
        session.controller.cancel()
        #expect(session.installed == 1)
        #expect(session.removed == 1)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingAnAdoptedDragStopsListening() async throws {
        let session = try Session()
        session.mouse(.leftMouseDown, 10, 10)
        await session.takeInput()
        let view = try #require(session.controller.overlayView(for: Self.display.id))
        session.controller.overlayViewDidResetDrag(view)
        #expect(session.removed == 1)
        session.controller.cancel()
        #expect(session.removed == 1)
    }

    @Test(.timeLimit(.minutes(1))) func theViewsOwnNextPressIsLeftToIt() async throws {
        let session = try Session()
        defer { session.controller.cancel() }
        session.mouse(.leftMouseDown, 10, 10)
        await session.takeInput()
        #expect(!session.mouse(.leftMouseDown, 20, 20))
        #expect(session.removed == 1)
    }

    @Test(arguments: [(OverlayController.Purpose.color, true), (.measure, true), (.screenshot, false)])
    func nothingListensWhereNoSelectionWaitsToBegin(purpose: OverlayController.Purpose, freezes: Bool) throws {
        let session = try Session(purpose: purpose, freezes: freezes)
        defer { session.controller.cancel() }
        #expect(session.installed == 0)
    }
}
#endif
