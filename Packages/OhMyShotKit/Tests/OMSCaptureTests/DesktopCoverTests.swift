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

    @Test func aReadyCoverKeepsItsWindowsBetweenHidesAndOffersThemOnlyWhileUp() async {
        let cover = makeCover()
        defer {
            while cover.isTemporarilyHidden { cover.endTemporaryHide() }
            cover.staysReady = false
        }
        var changes = 0
        cover.onChange = { changes += 1 }
        cover.staysReady = true
        await cover.waitForRefresh()
        #expect(!cover.isShown && cover.windowIDs.isEmpty)
        let prepared = changes

        cover.beginTemporaryHide()
        await cover.waitForRefresh()
        let windows = cover.windowIDs
        #expect(cover.isShown)
        cover.endTemporaryHide()
        #expect(cover.windowIDs.isEmpty)
        cover.beginTemporaryHide()
        await cover.waitForRefresh()
        #expect(cover.windowIDs == windows)
        #expect(changes == prepared, "Showing kept covers leaves the capturable content as it is")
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
