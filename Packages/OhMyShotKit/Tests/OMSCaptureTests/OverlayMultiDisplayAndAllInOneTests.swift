import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

#if DEBUG
@MainActor
protocol OverlayControllerTestSupport {
    static var displayA: DisplayInfo { get }
    static var displayB: DisplayInfo { get }
    static var layout: DisplayLayout { get }
    static func solidFrame(on display: DisplayInfo, red: CGFloat, green: CGFloat, blue: CGFloat) throws -> CapturedFrame
    func makeController() throws -> OverlayController
}

@MainActor
extension OverlayControllerTestSupport {
    /// Two synthetic displays placed far from real screen coordinates so `NSEvent.mouseLocation` never
    /// interferes with deterministic startup on `displayA` (`layout.primary`).
    static var displayA: DisplayInfo {
        DisplayInfo(
            id: 101, name: "Left", frame: CGRect(x: 100_000, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1
        )
    }

    static var displayB: DisplayInfo {
        DisplayInfo(
            id: 102, name: "Right", frame: CGRect(x: 100_800, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1
        )
    }

    static var layout: DisplayLayout { DisplayLayout(displays: [displayA, displayB]) }

    static func solidFrame(on display: DisplayInfo, red: CGFloat, green: CGFloat, blue: CGFloat) throws -> CapturedFrame {
        let width = Int(display.pixelSize.width)
        let height = Int(display.pixelSize.height)
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: display.id, frame: display.frame)
    }

    func makeController() throws -> OverlayController {
        try makeController(spaceNotifications: NotificationCenter())
    }

    func makeController(spaceNotifications: NotificationCenter) throws -> OverlayController {
        let controller = OverlayController(layoutProvider: { Self.layout }, capturer: ScreenCapturer(content: ShareableContentCache()), spaceNotifications: spaceNotifications)
        controller.presentsPanels = false
        controller.injectedFrames = [
            Self.displayA.id: try Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0),
            Self.displayB.id: try Self.solidFrame(on: Self.displayB, red: 0, green: 0, blue: 1),
        ]
        return controller
    }

    func key(
        _ character: String, code: UInt16, type: NSEvent.EventType = .keyDown, repeating: Bool = false,
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: repeating, keyCode: code
        ))
    }

    func waitUntil(_ attempts: Int, interval: Duration, predicate: () -> Bool) async throws {
        for _ in 0..<attempts where !predicate() {
            try await Task.sleep(for: interval)
        }
    }

    func samplePixel(_ image: CGImage, x: Int, y: Int) -> [UInt8]? {
        guard let colorSpace = image.colorSpace else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4)
        return bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
            return Array(buffer.bindMemory(to: UInt8.self))
        }
    }
}

@MainActor
struct OverlayMultiDisplayAndAllInOneTests: OverlayControllerTestSupport {
    @Test func transientPopupPatchesJoinCaptureSnapshotsWithoutDuplicates() throws {
        let displayFrame = try Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0)
        let popupArea = CGRect(x: 100_100, y: 120, width: 220, height: 140)
        let popupFrame = CapturedFrame(
            image: displayFrame.image, hdrImage: nil, displayID: Self.displayA.id, frame: popupArea
        )
        let captured = TransientCaptureSnapshot(frame: displayFrame, regions: [popupArea])
        let popup = TransientCaptureSnapshot(frame: popupFrame, regions: [popupArea], compositing: .over)

        let merged = OverlayController.mergingTransientCaptureSnapshots([captured], with: [popup])

        #expect(merged.count == 1)
        #expect(merged.first?.compositing == .replace)
        let partial = TransientCaptureSnapshot(frame: displayFrame, regions: [popupArea.insetBy(dx: 1, dy: 1)])
        #expect(OverlayController.mergingTransientCaptureSnapshots([partial], with: [popup]).count == 2)
        let truncatedFrame = CapturedFrame(
            image: displayFrame.image, hdrImage: nil, displayID: Self.displayA.id,
            frame: popupArea.insetBy(dx: 1, dy: 1)
        )
        let incomplete = TransientCaptureSnapshot(frame: truncatedFrame, regions: [popupArea])
        #expect(OverlayController.mergingTransientCaptureSnapshots([incomplete], with: [popup]).count == 2)
        #expect(OverlayController.mergingTransientCaptureSnapshots(merged, with: [popup]).count == 1)
    }

    @Test func crossDisplayReplacementCoverageRemovesNativePopupOverlap() throws {
        let popupArea = CGRect(x: 100_100, y: 120, width: 220, height: 140)
        let leftArea = CGRect(x: popupArea.minX, y: popupArea.minY, width: 110, height: popupArea.height)
        let rightArea = CGRect(x: popupArea.midX, y: popupArea.minY, width: 110, height: popupArea.height)
        let leftPixels = try #require(Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0).cropped(to: leftArea))
        let rightPixels = try #require(Self.solidFrame(on: Self.displayA, red: 0, green: 1, blue: 0).cropped(to: rightArea))
        let right = CapturedFrame(image: rightPixels.image, hdrImage: nil, displayID: Self.displayB.id, frame: rightArea)
        let displayPixels = try #require(Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 0).cropped(to: popupArea))
        let nativePopup = TransientCaptureSnapshot(
            frame: displayPixels, regions: [popupArea], compositing: .over
        )
        let replacements = [
            TransientCaptureSnapshot(frame: leftPixels, regions: [popupArea]),
            TransientCaptureSnapshot(frame: right, regions: [popupArea]),
        ]

        let merged = OverlayController.mergingTransientCaptureSnapshots(replacements, with: [nativePopup])
        let partial = OverlayController.mergingTransientCaptureSnapshots([replacements[0]], with: [nativePopup])
        let repeatedPartial = OverlayController.mergingTransientCaptureSnapshots(partial, with: [nativePopup])

        #expect(merged.count == 2)
        #expect(merged.allSatisfy { $0.compositing == .replace })
        #expect(repeatedPartial.count == 2)
        #expect(repeatedPartial.filter { $0.compositing == .over }.count == 1)
        #expect(repeatedPartial.last?.regions == [rightArea])
        let base = try #require(Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 0).cropped(to: popupArea))
        let restored = try #require(base.restoringTransientContent(from: merged))
        #expect(samplePixel(restored.image, x: 10, y: 10) == [255, 0, 0, 255])
        #expect(samplePixel(restored.image, x: 330, y: 10) == [0, 255, 0, 255])
    }

    @Test func cancelledFrameTaskDoesNotPresentCapturedPixels() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.begin(options: .init()) { _ in }
        let frame = try Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0)
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let task = Task { @MainActor in
            _ = started.continuation.yield(())
            _ = await release.stream.first(where: { _ in true })
            return controller.presentLoadedFrameIfCurrent(
                frame, on: Self.displayA, index: 0, focusIndex: 0, session: 1,
                acceptInput: {}, scheduleFocusDeadline: {}
            )
        }
        _ = await started.stream.first(where: { _ in true })
        task.cancel()
        _ = release.continuation.yield(())

        #expect(await task.value == false)
    }


    @Test(arguments: [false, true])
    func switchingSpacesCancelsOnlyTheLiveOverlay(frozen: Bool) throws {
        let notifications = NotificationCenter()
        let controller = try makeController(spaceNotifications: notifications)
        defer { controller.cancel() }
        controller.freezesScreen = frozen
        var cancelled = false
        controller.begin(options: .init(allInOne: .init())) { if case .cancelled = $0 { cancelled = true } }
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
        #expect(controller.isActive == frozen)
        #expect(cancelled == !frozen)
    }

    @Test(arguments: [false, true])
    func aWindowNoLongerVisibleCannotBeFramedOrCaptured(alreadyFramed: Bool) throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var cancelled = false
        controller.begin(options: .init(allInOne: .init())) { if case .cancelled = $0 { cancelled = true } }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let target = WindowTarget(id: 42, frame: Self.displayA.frame.insetBy(dx: 100, dy: 100), ownerName: "Quick Look", title: nil)
        controller.injectHoverWindows([target])
        controller.overlayView(view, didMovePointerTo: CGPoint(x: target.frame.midX, y: target.frame.midY))
        if alreadyFramed {
            try #require(controller.overlayView(view, confirmAutomaticWindowWith: []))
            let setup = try #require(controller.allInOneSetup)
            controller.injectHoverWindows([])
            _ = setup.debugAct("return")
        } else {
            controller.injectHoverWindows([])
            #expect(controller.overlayView(view, confirmAutomaticWindowWith: []))
        }
        #expect(cancelled && !controller.isActive)
    }

    @Test(arguments: [false, true])
    func aCrossDisplaySetupGetsTheHostedDisplaysFrozenPixels(choosesAhead: Bool) async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = true
        let area = Self.displayB.frame.insetBy(dx: 330, dy: 260)
        var outcome: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init()), choosing: choosesAhead ? area : nil) { outcome = $0 }
        if !choosesAhead { controller.simulateSelection(area) }
        let view = try #require(controller.overlayView(for: Self.displayB.id))
        let deadline = ContinuousClock.now + .seconds(2)
        while !view.isFrozen {
            guard controller.isActive, ContinuousClock.now < deadline else { break }
            await Task.yield()
        }
        try #require(view.isFrozen)
        #expect(controller.keyDisplayID == (choosesAhead ? Self.displayB.id : Self.displayA.id))
        let setup = try #require(controller.allInOneSetup)
        #expect(setup.display.id == Self.displayB.id)
        _ = setup.debugAct("return")
        guard case .allInOne(.screenshot(nil), let selected, let display, let frozen) = outcome else {
            Issue.record("Expected a frozen All-In-One capture")
            return
        }
        #expect(selected == area && display == Self.displayB)
        #expect(frozen?.displayID == Self.displayB.id)
        #expect(frozen?.image.width == Int(area.width * Self.displayB.pixelsPerPoint))
    }

    @Test(arguments: [false, true])
    func scrollingWindowSelectionCarriesItsIdentityThroughStart(startsAtOnce: Bool) throws {
        let controller = try makeController()
        defer { controller.cancel() }
        let target = WindowTarget(id: 54, frame: Self.displayB.frame.insetBy(dx: 200, dy: 150), ownerName: "QuickLookUIService", title: nil)
        controller.injectHoverWindows([target])
        var outcome: OverlayController.Outcome?
        var windowID: CGWindowID?
        controller.begin(mode: .window, purpose: .scroll, options: .init(startsScrollingAtOnce: startsAtOnce)) {
            outcome = $0
            windowID = $1
        }
        let view = try #require(controller.overlayView(for: Self.displayB.id))
        controller.overlayView(view, didSelectWindow: target, modifiers: [])
        if !startsAtOnce {
            let setup = try #require(controller.scrollingSetup)
            #expect(setup.windowID == target.id)
            setup.debugStart(autoScrolls: true)
        }
        guard case .scroll(let area, let display, let auto) = outcome else {
            Issue.record("Expected scrolling capture")
            return
        }
        #expect(area == target.frame && display.id == Self.displayB.id)
        #expect(auto == !startsAtOnce && windowID == target.id)
    }

    @Test func restoringAnAllInOneAreaCropsItToTheLockedRatioBeforeReturn() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var overrides = OverlayController.SessionOverrides()
        overrides.lockedAspectRatio = .square
        let remembered = CGRect(x: Self.displayA.frame.minX + 100, y: 180, width: 300, height: 160)
        var outcome: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init(), overrides: overrides), choosing: remembered) { outcome = $0 }
        let setup = try #require(controller.allInOneSetup)
        #expect(setup.area.size == CGSize(width: 160, height: 160))
        #expect(setup.area.midX == remembered.midX && setup.area.midY == remembered.midY)
        _ = setup.debugAct("return")
        #expect(outcome?.takenArea == setup.area)
    }

    @Test func aTinyRetinaPresetCanBePositionedAndCapturedAtItsExactSize() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var overrides = OverlayController.SessionOverrides()
        overrides.fixedPixelSize = CGSize(width: 16, height: 17)
        var outcome: OverlayController.Outcome?
        controller.begin(options: .init(overrides: overrides)) { outcome = $0 }
        let setup = try #require(controller.allInOneSetup)
        let before = setup.area
        let key = before.maxX < Self.displayA.frame.maxX ? "right" : "left"
        _ = setup.debugAct(key)
        #expect(setup.area.origin != before.origin)
        _ = setup.debugAct("return")
        #expect(outcome?.takenArea?.size == CGSize(width: 8, height: 8.5))
    }

}

@MainActor
private final class StartupSnapshotGate {
    let pixels: CapturedFrame
    let updatedFrame: CGRect
    var captureCount = 0
    var finishStartup: CheckedContinuation<Void, Never>?

    init(pixels: CapturedFrame, updatedFrame: CGRect) {
        self.pixels = pixels
        self.updatedFrame = updatedFrame
    }

    func capture(sessionID: UUID, target: WindowTarget) async -> WindowSnapshot {
        captureCount += 1
        if captureCount == 1 {
            await withCheckedContinuation { finishStartup = $0 }
        }
        let frame = CapturedFrame(image: pixels.image, hdrImage: nil, displayID: pixels.displayID, frame: updatedFrame)
        return WindowSnapshot(
            sessionID: sessionID, target: target, frame: frame, pictureFrame: updatedFrame,
            pixelsPerPoint: 2, capturedAt: Date()
        )
    }
}

private enum CatalogRefreshError: Error {
    case unavailable
}

@MainActor
struct OverlayStartupTests: OverlayControllerTestSupport {

    @Test func retryContinuesWhenCatalogRefreshFails() async throws {
        var didRefresh = false
        try await OverlayController.refreshSnapshotCatalogBestEffort {
            didRefresh = true
            throw CatalogRefreshError.unavailable
        }
        #expect(didRefresh)
    }

    @Test func retryPropagatesCatalogRefreshCancellation() async {
        do {
            try await OverlayController.refreshSnapshotCatalogBestEffort { throw CancellationError() }
            Issue.record("Expected cancellation to propagate")
        } catch is CancellationError {
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func recordingWindowTargetsExcludePopupsAndKeepOrdinaryWindows() {
        var popup = WindowTarget(id: 1, frame: .zero, ownerName: "Menu", title: nil, pid: 10)
        popup.isPopupMenu = true
        let ordinary = WindowTarget(id: 2, frame: .zero, ownerName: "App", title: nil, pid: 11)
        let filtered = OverlayController.filterWindowSelectionTargets(
            [popup, ordinary], purpose: .screenshot, allInOneMode: .record
        )
        #expect(filtered.map(\.id) == [ordinary.id])
        let scrolling = OverlayController.filterWindowSelectionTargets(
            [popup, ordinary], purpose: .scroll, allInOneMode: nil
        )
        #expect(scrolling.map(\.id) == [ordinary.id])
    }

    @Test func cursorPreviewFallsBackToOrdinarySnapshotAfterCaptureFailure() async throws {
        let session = UUID()
        let target = WindowTarget(
            id: 10, frame: CGRect(x: 100_100, y: 100, width: 100, height: 80), ownerName: "App", title: nil, pid: 10
        )
        let cursorStore = WindowSnapshotStore(sessionID: session, scheduler: WindowSnapshotScheduler()) { _ in
            throw CatalogRefreshError.unavailable
        }
        let image = try Self.solidFrame(on: Self.displayA, red: 0, green: 1, blue: 0).image
        let fallback = WindowSnapshot(
            sessionID: session, target: target,
            frame: CapturedFrame(image: image, hdrImage: nil, displayID: Self.displayA.id, frame: target.frame),
            pictureFrame: target.frame, pixelsPerPoint: 1, capturedAt: Date(timeIntervalSince1970: 1)
        )
        let store = WindowSnapshotStore(sessionID: session, scheduler: WindowSnapshotScheduler()) { _ in fallback }
        let snapshot = try await OverlayController.previewSnapshot(for: target, store: store, cursorStore: cursorStore)
        #expect(snapshot.capturedAt == fallback.capturedAt)
        #expect(store.cached(target)?.capturedAt == fallback.capturedAt)
        #expect(cursorStore.cached(target) == nil)
    }

    @Test func startupPrefetchPrioritizesUnobscuredWindowsWithinThePointerDisplaysBudget() {
        let display = Self.displayA
        func window(_ id: CGWindowID, _ x: CGFloat, _ y: CGFloat, width: CGFloat = 100, height: CGFloat = 100) -> WindowTarget {
            WindowTarget(id: id, frame: CGRect(x: x, y: y, width: width, height: height), ownerName: "App", title: nil)
        }
        let front = window(1, 100_100, 100)
        let covered = window(2, 100_150, 150)
        let underPointer = window(3, 100_400, 100)
        let otherDisplay = window(4, 100_900, 100)
        let third = window(5, 100_600, 100)
        let fourth = window(6, 100_100, 400)
        let tooLarge = window(7, 100_000, 500, width: 4_000, height: 4_000)
        let pointer = CGPoint(x: 100_450, y: 150)
        #expect(OverlayController.startupWindowTargets(
            [front, covered, underPointer, otherDisplay, tooLarge, third, fourth], on: display, near: pointer, shadow: true
        ) == [underPointer, front, third])
    }

    @Test func pregrabPrioritizesFocusSensitiveCandidatesNearThePointer() {
        let point = CGPoint(x: 100_200, y: 200)
        func window(_ id: CGWindowID, x: CGFloat, focusSensitive: Bool = true) -> WindowTarget {
            var target = WindowTarget(
                id: id, frame: CGRect(x: x, y: 150, width: 100, height: 100), ownerName: "App", title: nil
            )
            target.isFocusSensitive = focusSensitive
            return target
        }
        let ordinary = window(1, x: 100_150, focusSensitive: false)
        let elsewhere = window(2, x: 100_900)
        let nearby = window(3, x: 100_350)
        let atPointer = window(4, x: 100_150)
        let alsoAtPointer = window(5, x: 100_160)
        #expect(OverlayController.transientPregrabTargets(
            [ordinary, elsewhere, nearby, atPointer, alsoAtPointer], near: point, on: Self.displayA
        ) == [atPointer, alsoAtPointer, nearby])
    }

    @Test func thePickerWaitsForTransientCaptureBeforeTakingFocus() async {
        var captureCompleted = false
        await OverlayController.beforeTakingFocus {
            try? await Task.sleep(for: .milliseconds(10))
            captureCompleted = !Task.isCancelled
        }
        #expect(captureCompleted)
    }

    @Test func livePointerDisplayFailureStillPresentsAPrioritizedFrame() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.injectedFrames = nil
        controller.injectedPreFocusDisplays = [Self.displayB.id]
        let secondFrame = try Self.solidFrame(on: Self.displayB, red: 0, green: 1, blue: 0)
        controller.injectedDisplayCapture = { display in
            guard display.id != Self.displayA.id else { throw CaptureError.emptyResult }
            return secondFrame
        }
        controller.begin(options: .init(allInOne: .init())) { _ in }
        for _ in 0..<100 where controller.overlayView(for: Self.displayB.id)?.frame() == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.isActive)
        #expect(controller.overlayView(for: Self.displayB.id)?.frame() != nil)
    }

    @Test func theFocusDeadlineReleasesInputWhileAMenuRequestIsStillPending() async {
        let (release, signal) = AsyncStream<Void>.makeStream()
        let (done, completion) = AsyncStream<Bool>.makeStream()
        await OverlayController.beforeTakingFocus(timeout: .milliseconds(35)) {
            for await _ in release {}
            completion.yield(Task.isCancelled)
            completion.finish()
        }
        signal.finish()
        var iterator = done.makeAsyncIterator()
        #expect(await iterator.next() == true)
    }

    @Test func confirmingAWindowReusesTheStartupRequestAlreadyInFlight() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = true
        var outcome: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init())) { outcome = $0 }
        let pixels = try Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0)
        let target = WindowTarget(id: 71, frame: CGRect(x: 100_150, y: 220, width: 250, height: 180), ownerName: "App", title: nil)
        let point = CGPoint(x: target.frame.midX, y: target.frame.midY)
        let updatedFrame = target.frame.offsetBy(dx: 30, dy: 15)
        let gate = StartupSnapshotGate(pixels: pixels, updatedFrame: updatedFrame)
        controller.injectWindowSnapshots { sessionID, target in
            await gate.capture(sessionID: sessionID, target: target)
        }
        defer { gate.finishStartup?.resume() }
        try await waitUntil(100, interval: .milliseconds(2)) { controller.keyDisplayID != nil }
        controller.injectHoverWindows([target])
        controller.startWindowPrefetch([target], on: Self.displayA, near: point)
        try await waitUntil(100, interval: .milliseconds(2)) { gate.finishStartup != nil }
        let resume = try #require(gate.finishStartup)
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.overlayView(view, didMovePointerTo: point)
        #expect(view.highlightedWindow?.window == target)
        controller.overlayView(view, didPressAt: point)
        controller.overlayView(view, didReleaseWith: [])
        let setup = try #require(controller.allInOneSetup)
        _ = setup.debugAct("return")
        #expect(outcome == nil)
        gate.finishStartup = nil
        resume.resume()
        try await waitUntil(100, interval: .milliseconds(2)) { outcome != nil }
        assertStartupSnapshot(outcome, captureCount: gate.captureCount, pixels: pixels, updatedFrame: updatedFrame)
    }

    private func assertStartupSnapshot(
        _ outcome: OverlayController.Outcome?, captureCount: Int, pixels: CapturedFrame, updatedFrame: CGRect
    ) {
        guard case .allInOneWindowSnapshots(let snapshots, _, let area, _, _, _) = outcome else {
            Issue.record("Expected the startup window snapshot")
            return
        }
        #expect(captureCount == 1)
        #expect(snapshots.first?.frame.image === pixels.image)
        #expect(area == updatedFrame)
    }

    @Test func selectingSeveralWindowsRequestsTheCursorOnlyForTheTopmostTarget() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        var outcome: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init())) { outcome = $0 }

        let frame = CGRect(x: 100_150, y: 220, width: 250, height: 180)
        let front = WindowTarget(id: 71, frame: frame, ownerName: "Front", title: nil)
        let back = WindowTarget(id: 72, frame: frame.offsetBy(dx: 40, dy: 40), ownerName: "Back", title: nil)
        let clean = try Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0)
        let cursor = try Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 1)
        var cleanRequests: [CGWindowID] = []
        var cursorRequests: [CGWindowID] = []
        func snapshot(_ sessionID: UUID, target: WindowTarget, image: CGImage) -> WindowSnapshot {
            let pixels = CapturedFrame(image: image, hdrImage: nil, displayID: Self.displayA.id, frame: target.frame)
            return WindowSnapshot(sessionID: sessionID, target: target, frame: pixels, pictureFrame: target.frame,
                                  pixelsPerPoint: 2, capturedAt: Date())
        }
        controller.injectWindowSnapshots { sessionID, target in
            cleanRequests.append(target.id)
            return snapshot(sessionID, target: target, image: clean.image)
        }
        controller.injectWindowSnapshots(includesCursor: true) { sessionID, target in
            cursorRequests.append(target.id)
            return snapshot(sessionID, target: target, image: cursor.image)
        }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let point = CGPoint(x: frame.midX, y: frame.midY)
        controller.injectHoverWindows([front, back])
        controller.startWindowPrefetch([front], on: Self.displayA, near: point)
        for _ in 0..<100 where cleanRequests.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(cleanRequests == [front.id])
        #expect(cursorRequests.isEmpty)

        controller.overlayView(view, didMovePointerTo: point)
        controller.overlayView(view, didSelectWindows: [front, back], modifiers: [])
        let setup = try #require(controller.allInOneSetup)
        _ = setup.debugAct("return")
        for _ in 0..<100 where outcome == nil { try await Task.sleep(for: .milliseconds(2)) }
        guard case .allInOneWindowSnapshots(let captures, _, _, _, let attribution, _) = outcome else {
            Issue.record("Expected native window snapshots")
            return
        }
        #expect(cursorRequests == [front.id])
        #expect(cleanRequests == [front.id, back.id])
        #expect(captures.map(\.target.id) == [back.id, front.id])
        #expect(attribution == front)
        #expect(captures.first?.frame.image === clean.image)
        #expect(captures.last?.frame.image === cursor.image)
    }

}

#endif
