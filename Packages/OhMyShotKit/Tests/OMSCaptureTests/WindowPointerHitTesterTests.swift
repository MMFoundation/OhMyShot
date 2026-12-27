import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSCapture

// The synthetic scans share the executor with CPU-heavy stitching. Bound a missing
// callback independently of how long that work keeps the pool occupied.
@Suite(.timeLimit(.minutes(5)))
@MainActor
struct WindowPointerHitTesterTests {
    private enum Failure: Error { case captureUnavailable }

    private func image(width: Int, height: Int, alpha: (Int, Int) -> UInt8) -> CGImage {
        let bytes: [UInt8] = (0..<height).flatMap { y in
            (0..<width).flatMap { x -> [UInt8] in [0, 0, 0, alpha(x, y)] }
        }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * width,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }

    private func snapshot(
        session: UUID, target: WindowTarget, image: CGImage, displayID: CGDirectDisplayID = 1,
        contentFrame: CGRect? = nil, pictureFrame: CGRect? = nil
    ) -> WindowSnapshot {
        let frame = contentFrame ?? target.frame
        return WindowSnapshot(
            sessionID: session, target: target,
            frame: CapturedFrame(image: image, hdrImage: nil, displayID: displayID, frame: frame),
            pictureFrame: pictureFrame ?? frame, pixelsPerPoint: 1, capturedAt: Date()
        )
    }

    @Test func retinaMaskMapsTopLeftRowsInGlobalCoordinatesAndRejectsShadowPadding() throws {
        let frame = CGRect(x: -1440, y: 900, width: 8, height: 6)
        let source = image(width: 16, height: 12) { $0 == 3 && $1 == 2 ? 12 : 0 }
        let mask = try #require(WindowAlphaMask(image: source, frame: frame, scale: 2))
        #expect(mask.contains(CGPoint(x: -1438.25, y: 904.75), in: frame))
        #expect(!mask.contains(CGPoint(x: -1437.75, y: 904.75), in: frame))
        #expect(!mask.contains(CGPoint(x: -1438.25, y: 901.25), in: frame))
        #expect(!mask.contains(CGPoint(x: -1440.25, y: 904.75), in: frame))
        let padded = image(width: 24, height: 20) { _, _ in 255 }
        #expect(WindowAlphaMask(image: padded, frame: frame, scale: 2) == nil)
    }

    @Test
    func overlayPassesThroughClearPixelsAndKeepsItsSmallVisibleContent() async throws {
        let frame = CGRect(x: 2560, y: -378, width: 100, height: 80)
        var overlay = WindowTarget(id: 1, frame: frame, ownerName: "Overlay fixture", title: nil)
        overlay.isElevatedDisplayCovering = true
        let behind = WindowTarget(id: 2, frame: frame, ownerName: "Full screen fixture", title: nil)
        let session = UUID()
        let fixture = image(width: 100, height: 80) { x, y in x < 8 && y < 8 ? 255 : 0 }
        let opaque = image(width: 100, height: 80) { _, _ in 255 }
        let (updates, resolved) = AsyncStream<Void>.makeStream()
        var iterator = updates.makeAsyncIterator()
        var captured: [CGWindowID] = []
        let store = WindowSnapshotStore(sessionID: session, scheduler: WindowSnapshotScheduler()) { target in
            captured.append(target.id)
            return snapshot(session: session, target: target, image: target.id == 1 ? fixture : opaque)
        }
        let tester = WindowPointerHitTester(store: store) { resolved.yield(()) }
        defer { tester.close() }

        let content = CGPoint(x: frame.minX + 3, y: frame.maxY - 3)
        let clear = CGPoint(x: frame.midX, y: frame.midY)
        func target(at point: CGPoint) -> WindowTarget? {
            [overlay, behind].first { tester.hits($0, at: point) }
        }
        #expect(target(at: content) == behind)
        #expect(target(at: clear) == behind)
        #expect(captured.isEmpty)
        try #require(await iterator.next() != nil)
        #expect(target(at: content) == overlay)
        #expect(target(at: clear) == behind)
        try #require(await iterator.next() != nil)
        #expect(target(at: clear) == behind)
        #expect(captured == [1, 2])
    }

    /// NotchNook's window (#137): an accessory app's strip across the top of the display, above the menu bar.
    private func notchStrip(id: CGWindowID, at frame: CGRect) -> WindowTarget {
        var strip = WindowTarget(id: id, frame: frame, ownerName: "NotchNook", title: nil, pid: 10)
        strip.isElevatedHelperSurface = true
        return strip
    }

    /// The strip's pixels: clear but for the notch it draws, 80 × 12 at the top middle.
    private var notch: CGImage {
        image(width: 400, height: 40) { x, y in (160..<240).contains(x) && y < 12 ? 255 : 0 }
    }

    private func notchStore(session: UUID, capturing captured: @escaping @MainActor (CGWindowID) -> Void) -> WindowSnapshotStore {
        let notch = notch
        return WindowSnapshotStore(sessionID: session, scheduler: WindowSnapshotScheduler()) { target in
            captured(target.id)
            guard target.ownerName == "NotchNook" else { throw Failure.captureUnavailable }
            return snapshot(session: session, target: target, image: notch)
        }
    }

    @Test
    func helperStripWaitsForItsPixelsAndThenTakesOnlyWhatItDraws() async throws {
        let display = DisplayInfo(
            id: 1, name: "Display", frame: CGRect(x: 0, y: 0, width: 400, height: 300),
            pixelSize: CGSize(width: 400, height: 300), backingScale: 1, maximumPotentialEDR: 1
        )
        let strip = notchStrip(id: 1, at: CGRect(x: 0, y: 260, width: 400, height: 40))
        let finder = WindowTarget(id: 2, frame: CGRect(x: 20, y: 40, width: 200, height: 240), ownerName: "Finder", title: nil, pid: 11)
        let (updates, resolved) = AsyncStream<Void>.makeStream()
        var iterator = updates.makeAsyncIterator()
        var captured: [CGWindowID] = []
        let store = notchStore(session: UUID()) { captured.append($0) }
        let tester = WindowPointerHitTester(store: store, layout: DisplayLayout(displays: [display])) { resolved.yield(()) }
        defer { tester.close() }
        func highlighted(at point: CGPoint) -> WindowTarget? {
            OverlayController.hoveredWindow(at: point, in: [strip, finder], on: display, hits: tester.hits)?.window
        }
        let overFinder = CGPoint(x: 100, y: 270)
        let overDesktop = CGPoint(x: 320, y: 270)
        let onNotch = CGPoint(x: 200, y: 294)

        // Until the strip's pixels are read, the pointer reaches what is beneath it, even where the notch is drawn.
        #expect(highlighted(at: overFinder) == finder)
        #expect(highlighted(at: overDesktop) == nil)
        #expect(highlighted(at: onNotch) == nil)
        try #require(await iterator.next() != nil)
        #expect(captured.first == strip.id)
        #expect(highlighted(at: onNotch) == strip)
        #expect(highlighted(at: overFinder) == finder)
        #expect(highlighted(at: overDesktop) == nil)
    }

    @Test
    func prefetchReadsTheWindowsThatWaitNearestThePointerFirst() async throws {
        let near = notchStrip(id: 1, at: CGRect(x: 0, y: 260, width: 400, height: 40))
        let far = notchStrip(id: 2, at: CGRect(x: 400, y: 260, width: 400, height: 40))
        let finder = WindowTarget(id: 3, frame: CGRect(x: 20, y: 40, width: 200, height: 200), ownerName: "Finder", title: nil, pid: 11)
        let (updates, resolved) = AsyncStream<Void>.makeStream()
        var iterator = updates.makeAsyncIterator()
        var captured: [CGWindowID] = []
        let tester = WindowPointerHitTester(store: notchStore(session: UUID()) { captured.append($0) }) { resolved.yield(()) }
        defer { tester.close() }

        tester.prefetch([finder, far, near], near: CGPoint(x: 100, y: 100))
        try #require(await iterator.next() != nil)
        try #require(await iterator.next() != nil)
        // Only the strips are read, the nearer one first; a window that takes the pointer at once waits for the pointer.
        #expect(captured == [near.id, far.id])
        #expect(tester.hits(near, at: CGPoint(x: 200, y: 294)))
        #expect(tester.hits(far, at: CGPoint(x: 600, y: 294)))
        #expect(!tester.hits(far, at: CGPoint(x: 500, y: 270)))
    }

    @Test
    func theWindowUnderThePointerIsReadBeforeTheNextOneQueued() async throws {
        let near = notchStrip(id: 1, at: CGRect(x: 0, y: 260, width: 400, height: 40))
        let far = notchStrip(id: 2, at: CGRect(x: 400, y: 260, width: 400, height: 40))
        let finder = WindowTarget(id: 3, frame: CGRect(x: 20, y: 40, width: 200, height: 200), ownerName: "Finder", title: nil, pid: 11)
        let pointer = CGPoint(x: 100, y: 100)
        let (updates, resolved) = AsyncStream<Void>.makeStream()
        var iterator = updates.makeAsyncIterator()
        var captured: [CGWindowID] = []
        // As the overlay does, every window read refreshes the hover, which asks about the window under the pointer.
        var refreshHover: () -> Void = {}
        let tester = WindowPointerHitTester(store: notchStore(session: UUID()) { captured.append($0) }) {
            refreshHover()
            resolved.yield(())
        }
        defer { tester.close() }
        refreshHover = { [weak tester] in _ = tester?.hits(finder, at: pointer) }

        tester.prefetch([far, near], near: pointer)
        for _ in 0..<3 { try #require(await iterator.next() != nil) }
        #expect(captured == [near.id, finder.id, far.id])
    }

    @Test(arguments: [UInt8(0), 64, 255])
    func ordinaryOverlappingWindowsAndMenuBarPopoverRespectAlpha(_ alpha: UInt8) async throws {
        let frame = CGRect(x: 20, y: 500, width: 64, height: 32)
        let front = WindowTarget(id: 1, frame: frame, ownerName: "Menu bar popover fixture", title: nil)
        let behind = WindowTarget(id: 2, frame: frame, ownerName: "Ordinary window fixture", title: nil)
        let session = UUID()
        let (updates, resolved) = AsyncStream<Void>.makeStream()
        var iterator = updates.makeAsyncIterator()
        let fixture = image(width: 64, height: 32) { _, _ in alpha }
        let store = WindowSnapshotStore(sessionID: session, scheduler: WindowSnapshotScheduler()) { target in
            guard target == front else { throw Failure.captureUnavailable }
            return snapshot(session: session, target: target, image: fixture)
        }
        let tester = WindowPointerHitTester(store: store) { resolved.yield(()) }
        defer { tester.close() }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        let windows = [front, behind]
        #expect(windows.first { tester.hits($0, at: point) } == front)
        try #require(await iterator.next() != nil)
        #expect(windows.first { tester.hits($0, at: point) } == (alpha == 0 ? behind : front))
        if alpha == 0 {
            try #require(await iterator.next() != nil)
            #expect(windows.first { tester.hits($0, at: point) } == behind)
        }
    }

    @Test(arguments: [false, true])
    func paddedMenusResolveTheirVisibleBodyWithoutAPregrab(isTrimmed: Bool) async throws {
        let frame = CGRect(x: 20, y: 500, width: 64, height: 32)
        var menu = WindowTarget(id: 1, frame: frame, ownerName: "Menu fixture", title: nil)
        menu.isPopupMenu = true
        menu.isFocusSensitive = true
        menu.hasPaddedPopupBounds = true
        let body = isTrimmed ? frame.insetBy(dx: 4, dy: 4) : frame
        let fixture = image(width: Int(body.width), height: Int(body.height)) { _, _ in 255 }
        let session = UUID()
        let (updates, resolved) = AsyncStream<Void>.makeStream()
        var iterator = updates.makeAsyncIterator()
        let store = WindowSnapshotStore(sessionID: session, scheduler: WindowSnapshotScheduler()) { target in
            snapshot(session: session, target: target, image: fixture, contentFrame: body, pictureFrame: body)
        }
        let tester = WindowPointerHitTester(store: store) { resolved.yield(()) }
        defer { tester.close() }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let edge = CGPoint(x: frame.minX + 1, y: frame.midY)

        #expect(!tester.hits(menu, at: center))
        try #require(await iterator.next() != nil)
        #expect(tester.hits(menu, at: center))
        #expect(tester.hits(menu, at: edge) == !isTrimmed)
    }

    @Test
    func displaySizedBitmapUsesTheSameFullscreenOriginForPreviewAndHitTesting() async throws {
        let displayBounds = CGRect(x: 2560, y: -378, width: 100, height: 100)
        let display = DisplayInfo(id: 5, name: "Fullscreen", frame: displayBounds,
                                  pixelSize: displayBounds.size, backingScale: 1, maximumPotentialEDR: 1)
        let frame = CGRect(origin: displayBounds.origin, size: CGSize(width: 100, height: 80))
        var target = WindowTarget(id: 1, frame: frame, ownerName: "Fullscreen fixture", title: nil)
        target.isElevatedDisplayCovering = true
        let fixture = image(width: 100, height: 100) { x, y in x == 3 && y == 23 ? 255 : 0 }
        let session = UUID()
        let store = WindowSnapshotStore(sessionID: session, scheduler: WindowSnapshotScheduler()) { target in
            snapshot(
                session: session, target: target, image: fixture, displayID: display.id,
                contentFrame: frame, pictureFrame: displayBounds.offsetBy(dx: 0, dy: -10)
            )
        }
        let (updates, resolved) = AsyncStream<Void>.makeStream()
        defer { resolved.finish() }
        let tester = WindowPointerHitTester(store: store, layout: DisplayLayout(displays: [display])) { resolved.yield(()) }
        defer { tester.close() }
        let visible = CGPoint(x: displayBounds.minX + 3.5, y: displayBounds.maxY - 23.5)
        let transparent = CGPoint(x: visible.x, y: visible.y - 20)
        #expect(!tester.hits(target, at: visible))
        var iterator = updates.makeAsyncIterator()
        try #require(await iterator.next() != nil)
        #expect(tester.hits(target, at: visible))
        #expect(!tester.hits(target, at: transparent))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_TEST_CODEX_OVERLAY"] == "1"))
    func liveCodexOverlayOnDesktop() async throws {
        #expect(CGPreflightScreenCaptureAccess())
        let layout = DisplayTopology.currentLayout()
        let windows = WindowCatalog.snapshot(layout: layout, excludingPID: nil)
        let index = try #require(windows.firstIndex {
            $0.ownerName == "ChatGPT" && $0.isElevatedDisplayCovering
        })
        let overlay = windows[index]
        let display = try #require(overlay.display(in: layout))
        let underneath = Array(windows.dropFirst(index + 1))
        let source = ScreenCapturer.WindowSnapshotSource(
            sessionID: UUID(), layout: layout, shadow: false, showsCursor: false
        )
        let snapshot = try await source.capture(overlay)
        let mask = try #require(WindowAlphaMask(image: snapshot.frame.image, frame: overlay.frame, scale: snapshot.pixelsPerPoint))

        var visible: CGPoint?
        var transparent: (CGPoint, WindowTarget)?
        let frame = overlay.frame.intersection(display.frame)
        for y in stride(from: frame.minY + 0.5, to: frame.maxY, by: 2) {
            for x in stride(from: frame.minX + 0.5, to: frame.maxX, by: 2) {
                let point = CGPoint(x: x, y: y)
                if mask.contains(point, in: overlay.frame) {
                    visible = visible ?? point
                } else if transparent == nil, let window = WindowCatalog.target(at: point, in: underneath) {
                    transparent = (point, window)
                }
                if visible != nil, transparent != nil { break }
            }
            if visible != nil, transparent != nil { break }
        }
        let visiblePoint = try #require(visible)
        let (clearPoint, behind) = try #require(transparent)
        let (updates, resolved) = AsyncStream<Void>.makeStream()
        var iterator = updates.makeAsyncIterator()
        let store = WindowSnapshotStore(sessionID: snapshot.sessionID, scheduler: WindowSnapshotScheduler()) { target in
            guard target == overlay else { throw Failure.captureUnavailable }
            return snapshot
        }
        let tester = WindowPointerHitTester(store: store) { resolved.yield(()) }
        defer { tester.close() }
        _ = tester.hits(overlay, at: visiblePoint)
        await iterator.next()
        #expect(OverlayController.hoveredWindow(
            at: visiblePoint, in: [overlay, behind], on: display, hits: tester.hits
        )?.window == overlay)
        #expect(OverlayController.hoveredWindow(
            at: clearPoint, in: [overlay, behind], on: display, hits: tester.hits
        )?.window == behind)
    }

}
