import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

struct SelfTimerCountdownTests {
    let display = CGRect(x: 0, y: 0, width: 1000, height: 800)

    @Test func theDiscSitsCenteredUnderTheArea() {
        let frame = SelfTimerCountdown.discFrame(for: CGRect(x: 100, y: 300, width: 200, height: 100), diameter: 64, displays: [display])
        #expect(frame == CGRect(x: 168, y: 224, width: 64, height: 64))
    }

    @Test func withNoRoomBelowItGoesAbove() {
        let frame = SelfTimerCountdown.discFrame(for: CGRect(x: 100, y: 20, width: 200, height: 100), diameter: 64, displays: [display])
        #expect(frame == CGRect(x: 168, y: 132, width: 64, height: 64))
    }

    @Test func withNoRoomEitherWayItGoesInsideTheBottomEdge() {
        let frame = SelfTimerCountdown.discFrame(for: CGRect(x: 100, y: 20, width: 200, height: 750), diameter: 64, displays: [display])
        #expect(frame == CGRect(x: 168, y: 32, width: 64, height: 64))
        // The whole screen: inside its bottom edge.
        #expect(SelfTimerCountdown.discFrame(for: display, diameter: 64, displays: [display]) == CGRect(x: 468, y: 12, width: 64, height: 64))
    }

    @Test func belowWhereNoDisplayIsItGoesAbove() {
        // A shorter display left of this one; the area crosses onto it, its bottom middle over the gap.
        let left = CGRect(x: -1000, y: 200, width: 1000, height: 600)
        let frame = SelfTimerCountdown.discFrame(for: CGRect(x: -300, y: 250, width: 400, height: 200), diameter: 64, displays: [display, left])
        #expect(frame == CGRect(x: -132, y: 462, width: 64, height: 64))
    }

    @Test func itStaysOnTheDisplay() {
        // At the right edge neither below nor above fits: inside, pulled back onto the display.
        let frame = SelfTimerCountdown.discFrame(for: CGRect(x: 950, y: 400, width: 40, height: 40), diameter: 64, displays: [display])
        #expect(frame == CGRect(x: 928, y: 412, width: 64, height: 64))
    }

    @MainActor
    @Test func clickingInsideRecordingCountdownSkipsWhileCancelBadgeCancels() throws {
        let disc = CountdownDisc(seconds: 3, allowsClickToSkip: true)
        disc.frame = CGRect(x: 0, y: 0, width: 112, height: 112)
        disc.layoutSubtreeIfNeeded()

        var skips = 0
        var cancels = 0
        disc.onSkip = { skips += 1 }
        disc.onCancel = { cancels += 1 }

        let center = CGPoint(x: disc.discRect.midX, y: disc.discRect.midY)
        #expect(disc.hitTarget(at: center) == .disc)
        disc.performAction(for: try #require(disc.hitTarget(at: center)))
        #expect(skips == 1 && cancels == 0)

        let cancelCenter = CGPoint(x: disc.cancelBadgeRect.midX, y: disc.cancelBadgeRect.midY)
        #expect(disc.hitTarget(at: cancelCenter) == .cancelBadge)
        disc.performAction(for: try #require(disc.hitTarget(at: cancelCenter)))
        #expect(skips == 1 && cancels == 1)
        #expect(disc.accessibilityPerformPress())
        #expect(skips == 2 && cancels == 1)

        // Screenshot self-timer (allowsClickToSkip == false) still cancels on clicking the disc.
        let photoDisc = CountdownDisc(seconds: 3, allowsClickToSkip: false)
        photoDisc.frame = CGRect(x: 0, y: 0, width: 112, height: 112)
        photoDisc.layoutSubtreeIfNeeded()
        var photoSkips = 0
        var photoCancels = 0
        photoDisc.onSkip = { photoSkips += 1 }
        photoDisc.onCancel = { photoCancels += 1 }
        let photoCenter = CGPoint(x: photoDisc.discRect.midX, y: photoDisc.discRect.midY)
        photoDisc.performAction(for: try #require(photoDisc.hitTarget(at: photoCenter)))
        #expect(photoSkips == 0 && photoCancels == 1)
        #expect(photoDisc.accessibilityPerformPress())
        #expect(photoSkips == 0 && photoCancels == 2)
    }

    @MainActor
    @Test func skipFromUserFinishesImmediatelyOnceAndStopsCountdown() {
        let countdown = SelfTimerCountdown()
        let layout = DisplayLayout(displays: [
            DisplayInfo(id: 1, name: "Main", frame: display, pixelSize: CGSize(width: 2000, height: 1600), backingScale: 2, maximumPotentialEDR: 1),
        ])
        var finished = 0
        var cancelled = 0
        countdown.start(
            seconds: 10,
            area: CGRect(x: 100, y: 100, width: 300, height: 200),
            layout: layout,
            outlinesArea: false,
            allowsClickToSkip: true,
            onCancel: { cancelled += 1 },
            finish: { finished += 1 }
        )
        #expect(countdown.isRunning)
        countdown.finishIfRunning()
        #expect(!countdown.isRunning)
        #expect(finished == 1 && cancelled == 0)
        // Second skip is a no-op.
        countdown.finishIfRunning()
        #expect(finished == 1)
    }
}
