import AppKit
import OMSCore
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
        allInOne: Bool = false, parts: [WindowElement]? = nil
    ) throws -> Session {
        let controller = try makeController()
        controller.freezesScreen = false
        controller.snapsToElements = snaps
        var made: Session?
        controller.begin(purpose: purpose, options: allInOne ? .init(allInOne: .init()) : .init()) { made?.outcome = $0 }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let chain = parts ?? [label, button, sidebar]
        view.canReadElements = { allowed }
        view.askForElements = { _ in false }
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

    @Test func aStillPointerPicksAPartThatArrivesOnceItsAppWasAsked() async throws {
        let session = try begin()
        defer { session.controller.cancel() }
        session.view.elementArrival = .seconds(30)
        let asked = Mutex(false), reads = Mutex(0), chain = [button, sidebar]
        session.view.askForElements = { _ in asked.withLock { let first = !$0; $0 = true; return first } }
        session.view.readElements = { _, _, _, _ in reads.withLock { $0 += 1; return $0 > 2 ? chain : [] } }
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        #expect(session.view.snappedElement == button)
    }

    /// Apps as `PartSharing` finds them: what each has on, by attribute, nil where one doesn't answer.
    private final class Apps: Sendable {
        let on = Mutex<[String: Bool?]>(["parts": false])
        var sharing: PartSharing {
            PartSharing(access: .init(
                isAllowed: { true }, attributes: { _ in ["parts"] },
                isOn: { attribute, _ in self.on.withLock { $0[attribute] ?? nil } },
                set: { attribute, isOn, _ in self.on.withLock { $0[attribute] = isOn } }
            ))
        }
        var isSharing: Bool? { on.withLock { $0["parts"] ?? nil } }
    }

    @Test func anAppAskedForItsPartsIsPutBackAndNotAskedForAnOverlayThatIsGone() {
        let apps = Apps(), sharing = apps.sharing, session = PartSharing.Session()
        #expect(sharing.ask(42, for: session) && apps.isSharing == true)
        #expect(!sharing.ask(42, for: session))
        sharing.restore(session)
        #expect(apps.isSharing == false)
        #expect(!sharing.ask(42, for: session) && apps.isSharing == false)
    }

    @Test func anAppTheNextOverlayUsesIsPutBackWithThatOne() {
        let apps = Apps(), sharing = apps.sharing, first = PartSharing.Session(), next = PartSharing.Session()
        #expect(sharing.ask(42, for: first))
        #expect(!sharing.ask(42, for: next))
        sharing.restore(first)
        #expect(apps.isSharing == true)
        sharing.restore(next)
        #expect(apps.isSharing == false)
    }

    @Test(arguments: [true, nil])
    func anAppThatSharesAlreadyOrGivesNoAnswerIsLeftAsItIs(state: Bool?) {
        let apps = Apps(), sharing = apps.sharing, session = PartSharing.Session()
        apps.on.withLock { $0["parts"] = .some(state) }
        #expect(!sharing.ask(42, for: session) && apps.isSharing == state)
        sharing.restore(session)
        #expect(apps.isSharing == state)
    }

    @Test func endingAnotherWayThanItBeganPutsAppsBack() async throws {
        let apps = Apps(), controller = try makeController()
        controller.freezesScreen = false
        controller.snapsToElements = true
        controller.partSharing = apps.sharing
        controller.begin(purpose: .screenshot, options: .init(allInOne: .init())) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        #expect(view.askForElements(42) && apps.isSharing == true)
        // As All-In-One does for Pick Color and Measure, which snap to nothing.
        controller.snapsToElements = false
        controller.cancel()
        try await waitUntil(2000, interval: .milliseconds(5)) { apps.isSharing == false }
        #expect(apps.isSharing == false)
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

    @Test func appsBuiltOnChromiumAreToldByTheirHelpers() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "PartSharing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func app(_ name: String, holding path: String) throws -> URL {
            let app = root.appending(path: name)
            try FileManager.default.createDirectory(at: app.appending(path: "Contents/Frameworks/\(path)"), withIntermediateDirectories: true)
            return app
        }
        #expect(PartSharing.engine(of: try app("Slack.app", holding: "Electron Framework.framework")) == .electron)
        #expect(PartSharing.engine(of: try app("Arc.app", holding: "ArcCore.framework/Helpers/Browser Helper (Renderer).app")) == .chromium)
        #expect(PartSharing.engine(of: try app("Spotify.app", holding: "Spotify Helper (Renderer).app")) == .chromium)
        #expect(PartSharing.engine(of: try app("Notes.app", holding: "Sparkle.framework")) == nil)
    }

    @Test func aDragBackToWhereItBeganTakesNothing() async throws {
        let session = try begin()
        defer { session.controller.cancel() }
        hover(session)
        try await waitUntil(2000, interval: .milliseconds(5)) { session.view.snappedElement == button }
        session.controller.overlayView(session.view, didPressAt: onButton)
        session.controller.overlayView(session.view, didDragTo: CGPoint(x: onButton.x + 50, y: onButton.y - 50), modifiers: [])
        session.controller.overlayView(session.view, didDragTo: onButton, modifiers: [])
        session.controller.overlayView(session.view, didReleaseWith: [])
        #expect(session.outcome == nil && session.controller.isActive)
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
