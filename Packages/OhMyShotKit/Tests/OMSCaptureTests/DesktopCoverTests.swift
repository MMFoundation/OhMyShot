import CoreGraphics
import Testing
@testable import OMSCapture
@testable import OMSCore

@MainActor
struct DesktopCoverTests {
    /// A wallpaper read that completes on demand, even after its refresh was replaced.
    private func suspendRead(
        _ refresh: WallpaperRefresh, onReturn: @escaping @MainActor () -> Void
    ) async -> CheckedContinuation<Void, Never> {
        await withCheckedContinuation { started in
            refresh.start {
                await withCheckedContinuation { started.resume(returning: $0) }
                onReturn()
            }
        }
    }

    private func beginWaiting(_ refresh: WallpaperRefresh, onReturn: @escaping @MainActor () -> Void) async -> Task<Void, Never> {
        let (ready, started) = AsyncStream<Void>.makeStream()
        let waiter = Task {
            started.finish()
            await refresh.wait()
            onReturn()
        }
        for await _ in ready {}
        return waiter
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func replacementWallpaperMustBeReadyForCapture(oldFinishesFirst: Bool) async {
        let refresh = WallpaperRefresh()
        let (returned, oldFinished) = AsyncStream<Void>.makeStream()
        let old = await suspendRead(refresh) {
            #expect(Task.isCancelled)
            oldFinished.finish()
        }
        var visible = false
        let capture = await beginWaiting(refresh) { #expect(visible) }
        let latest = await suspendRead(refresh) { visible = !Task.isCancelled }
        if oldFinishesFirst {
            old.resume()
            for await _ in returned {}
        }
        latest.resume()
        await capture.value
        if !oldFinishesFirst {
            old.resume()
            for await _ in returned {}
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingOneCaptureKeepsOtherWaitersUntilTheCoverIsHidden() async {
        let refresh = WallpaperRefresh()
        let (returned, finished) = AsyncStream<Void>.makeStream()
        let read = await suspendRead(refresh) {
            #expect(Task.isCancelled)
            finished.finish()
        }
        var hidden = false
        let cancelled = await beginWaiting(refresh) { #expect(Task.isCancelled && !hidden) }
        let remaining = await beginWaiting(refresh) { #expect(!Task.isCancelled && hidden) }
        cancelled.cancel()
        await cancelled.value
        hidden = true
        refresh.cancel()
        await remaining.value
        read.resume()
        for await _ in returned {}
    }

    private func makeCover() -> DesktopCover {
        let cover = DesktopCover(topology: DisplayTopology(), capturer: ScreenCapturer(content: ShareableContentCache()))
        cover.canReadScreen = { false }
        return cover
    }

    @Test func withoutScreenAccessOnlyAnExplicitHideBuildsFileBackedPanels() async {
        let cover = makeCover()
        defer {
            cover.setShown(false)
            cover.staysReady = false
        }
        var changes = 0
        cover.onChange = { changes += 1 }
        cover.staysReady = true
        await cover.waitForRefresh()
        cover.refresh()
        await cover.waitForRefresh()
        #expect(changes == 0)
        #expect(cover.debugSummary == "no covers")
        cover.setShown(true)
        await cover.waitForRefresh()
        #expect(cover.isShown)
        #expect(cover.windowIDs.count == DisplayTopology.currentLayout().displays.count)
        cover.setShown(false)
        #expect(cover.debugSummary == "no covers")
    }

    private func testPicture() throws -> CGImage {
        try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
    }

    enum Revocation: CaseIterable { case beforeReuse, duringRead, whileShown, whileShownWithoutCache }

    @Test(arguments: Revocation.allCases)
    func losingScreenAccessDiscardsPreparedOrInFlightPixels(_ when: Revocation) async throws {
        let picture = try testPicture()
        var granted = true
        var reads = 0
        let cover = DesktopCover(topology: DisplayTopology()) { displays in
            reads += 1
            if when == .duringRead { granted = false }
            return Dictionary(uniqueKeysWithValues: displays.map { ($0.id, picture) })
        }
        cover.canReadScreen = { granted }
        defer {
            cover.setShown(false)
            cover.staysReady = false
        }
        cover.staysReady = when == .beforeReuse || when == .whileShown
        await cover.waitForRefresh()
        if when == .beforeReuse {
            #expect(cover.debugSummary.contains("picture=2x2"))
            granted = false
        }
        cover.setShown(true)
        await cover.waitForRefresh()
        if when == .whileShown || when == .whileShownWithoutCache {
            #expect(cover.debugSummary.contains("picture=2x2"))
            granted = false
            cover.staysReady = false
            await cover.waitForRefresh()
        }
        #expect(cover.isShown && !cover.windowIDs.isEmpty)
        #expect(!cover.debugSummary.contains("picture=2x2"))
        #expect(reads == 1)
        cover.setShown(false)
        #expect(cover.debugSummary == "no covers")
    }

    @Test func aReadyCoverKeepsItsWindowsBetweenHidesAndOffersThemOnlyWhileUp() async throws {
        let picture = try testPicture()
        var reads = 0
        let topology = DisplayTopology()
        let cover = DesktopCover(topology: topology) { displays in
            reads += 1
            return Dictionary(uniqueKeysWithValues: displays.map { ($0.id, picture) })
        }
        var time = ContinuousClock.now
        cover.now = { time }
        cover.canReadScreen = { true }
        defer {
            while cover.isTemporarilyHidden { cover.endTemporaryHide() }
            cover.staysReady = false
        }
        var changes = 0
        cover.onChange = { changes += 1 }
        cover.staysReady = true
        await cover.waitForRefresh()
        #expect(!cover.isShown && cover.windowIDs.isEmpty)
        #expect(reads == 1)
        let prepared = changes

        cover.beginTemporaryHide()
        await cover.waitForRefresh()
        let windows = cover.windowIDs
        #expect(cover.isShown)
        #expect(windows.count == topology.layout.displays.count)
        cover.endTemporaryHide()
        #expect(cover.windowIDs.isEmpty)
        cover.beginTemporaryHide()
        await cover.waitForRefresh()
        #expect(cover.windowIDs == windows)
        #expect(changes == prepared, "Showing kept covers leaves the capturable content as it is")
        #expect(reads == 1, "Two captures should reuse the prepared pictures")
        cover.endTemporaryHide()
        // The wallpaper can change while no capture is active, without a system notification.
        time += .seconds(600)
        cover.beginTemporaryHide()
        await cover.waitForRefresh()
        #expect(reads == 2, "Refresh expired pictures before the next capture")
        #expect(cover.windowIDs == windows)
        cover.endTemporaryHide()
        cover.refresh()
        await cover.waitForRefresh()
        #expect(reads == 3)
        cover.staysReady = false
        #expect(cover.debugSummary == "no covers")
    }

    @Test func aCaptureDuringASpaceSwitchStillRefreshesAfterItSettles() async throws {
        var reads = 0
        let cover = DesktopCover(topology: DisplayTopology()) { _ in
            reads += 1
            return [:]
        }
        cover.canReadScreen = { true }
        defer {
            cover.endTemporaryHide()
            cover.staysReady = false
        }
        cover.staysReady = true
        await cover.waitForRefresh()
        cover.refreshSoon()
        let settled = try #require(cover.pendingRefresh)
        cover.beginTemporaryHide()
        await cover.waitForRefresh()
        cover.endTemporaryHide()
        await settled.value
        await cover.waitForRefresh()
        #expect(reads == 3)
        #expect(cover.pendingRefresh == nil)
        #expect(cover.windowIDs.isEmpty)
    }

    @Test func temporaryHideIsReferenceCountedAndTearsDownCleanly() {
        let cover = makeCover()
        defer {
            cover.setShown(false)
            while cover.isTemporarilyHidden { cover.endTemporaryHide() }
        }

        #expect(!cover.isShown)
        #expect(!cover.isTemporarilyHidden)

        // Extra end before any begin is a safe no-op.
        cover.endTemporaryHide()
        #expect(!cover.isShown)

        cover.beginTemporaryHide()
        #expect(cover.isShown)
        #expect(cover.isTemporarilyHidden)

        // Nested temporary hides keep the cover up until every lease ends.
        cover.beginTemporaryHide()
        #expect(cover.isShown)

        cover.endTemporaryHide()
        #expect(cover.isShown)
        #expect(cover.isTemporarilyHidden)

        cover.endTemporaryHide()
        #expect(!cover.isShown)
        #expect(!cover.isTemporarilyHidden)
        #expect(cover.windowIDs.isEmpty)
    }

    @Test func temporaryHideDoesNotClobberPersistentDesktopHide() {
        let cover = makeCover()
        defer {
            cover.setShown(false)
            while cover.isTemporarilyHidden { cover.endTemporaryHide() }
        }

        // Persistent hide stays on after a temporary hide finishes.
        cover.setShown(true)
        #expect(cover.isShown)
        cover.beginTemporaryHide()
        cover.endTemporaryHide()
        #expect(cover.isShown)

        // Turning persistent hide off during a temporary hide waits until the temporary hide ends.
        cover.beginTemporaryHide()
        cover.setShown(false)
        #expect(cover.isShown)
        cover.endTemporaryHide()
        #expect(!cover.isShown)

        // Turning persistent hide on during a temporary hide keeps the cover up after temporary hide ends.
        cover.beginTemporaryHide()
        cover.setShown(true)
        cover.endTemporaryHide()
        #expect(cover.isShown)
        cover.setShown(false)
        #expect(!cover.isShown)
    }
}
