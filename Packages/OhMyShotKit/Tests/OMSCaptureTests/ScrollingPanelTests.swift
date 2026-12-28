import AppKit
import CoreGraphics
import Testing
@testable import OMSCapture

struct ScrollingPanelTests {
    let area = CGRect(x: 100, y: 100, width: 400, height: 500)

    @Test func theWindowHasRoomForTheShadowsAllRound() {
        // Far from the area: the room on every side, twice the card shadow's blur and its drop.
        let frame = CGRect(x: 700, y: 300, width: 200, height: 300)
        #expect(ScrollingPanel.withShadowRoom(frame, clear: area) == frame.insetBy(dx: -34, dy: -34))
    }

    @Test func theRoomStopsAtTheAreaItStandsBeside() {
        // 12 pt right of the area: the room on its left ends at the area's edge.
        let right = CGRect(x: 512, y: 300, width: 200, height: 300)
        #expect(ScrollingPanel.withShadowRoom(right, clear: area) == CGRect(x: 500, y: 266, width: 246, height: 368))
        let left = CGRect(x: -112, y: 300, width: 200, height: 300)
        #expect(ScrollingPanel.withShadowRoom(left, clear: area) == CGRect(x: -146, y: 266, width: 246, height: 368))
        let below = CGRect(x: 100, y: -212, width: 300, height: 300)
        #expect(ScrollingPanel.withShadowRoom(below, clear: area) == CGRect(x: 66, y: -246, width: 368, height: 346))
        let above = CGRect(x: 100, y: 612, width: 300, height: 200)
        #expect(ScrollingPanel.withShadowRoom(above, clear: area) == CGRect(x: 66, y: 600, width: 368, height: 246))
    }

    @Test func insideTheAreaTheRoomIsAllRound() {
        let inside = CGRect(x: 288, y: 288, width: 200, height: 300)
        #expect(ScrollingPanel.withShadowRoom(inside, clear: area) == inside.insetBy(dx: -34, dy: -34))
    }

    @Test func placePinnedKeepsUserTopLeftAsPanelGrowsAndClampsInsideDisplay() {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let topLeft = CGPoint(x: 920, y: 740)
        let initial = ScrollingPanel.placePinned(CGSize(width: 220, height: 200), topLeft: topLeft, on: display)
        #expect(initial.minX == 920 && initial.maxY == 740 && initial.height == 200)

        let grown = ScrollingPanel.placePinned(CGSize(width: 220, height: 360), topLeft: topLeft, on: display)
        #expect(grown.minX == 920 && grown.maxY == 740 && grown.height == 360)

        // Near the bottom-right corner, it clamps cleanly inside the 8 pt margin.
        let clamped = ScrollingPanel.placePinned(CGSize(width: 220, height: 360), topLeft: CGPoint(x: 1350, y: 200), on: display)
        #expect(display.insetBy(dx: 8, dy: 8).contains(clamped))
    }

    #if DEBUG
    @MainActor
    @Test func emptyCaptureCancelsImmediatelyAndPendingProgressProtectsThePicture() {
        let empty = ScrollingPanel()
        var cancelled = 0
        empty.onCancel = { cancelled += 1 }
        empty.debugPressCancel()
        #expect(cancelled == 1)
        let waitingForPreview = ScrollingPanel(hasPendingPicture: { true })
        waitingForPreview.onCancel = { cancelled += 1 }
        waitingForPreview.requestCancel()
        #expect(waitingForPreview.isConfirmingCancellation)
        #expect(cancelled == 1)
        waitingForPreview.debugPressCancel()
        #expect(cancelled == 2)
    }

    @MainActor
    @Test func delayedExpiryNeverAllowsALatePressToDiscardThePicture() {
        let panel = ScrollingPanel()
        panel.update(.init(step: .started, axis: nil, pictureWidth: 400, pictureHeight: 500,
                           lostInARow: 0, isFull: false, preview: nil, views: 1))
        var cancelled = 0
        panel.onCancel = { cancelled += 1 }
        let start = ContinuousClock.now
        panel.requestCancel(at: start)
        panel.requestCancel(at: start.advanced(by: .seconds(3)))
        #expect(cancelled == 0 && panel.isConfirmingCancellation)
        panel.requestCancel(at: start.advanced(by: .milliseconds(5999)))
        #expect(cancelled == 1 && !panel.isConfirmingCancellation)
        panel.requestCancel()
        panel.debugPressCancel()
        #expect(cancelled == 1)
    }

    @MainActor
    @Test func doneAfterACancellationRequestStillKeepsThePictureOnce() {
        let panel = ScrollingPanel(hasPendingPicture: { true })
        var kept = 0
        var cancelled = 0
        panel.onDone = { kept += 1 }
        panel.onCancel = { cancelled += 1 }
        panel.requestCancel()
        panel.debugPressDone()
        panel.debugPressDone()
        panel.requestCancel()
        #expect(kept == 1 && cancelled == 0)
        #expect(!panel.isConfirmingCancellation)
    }

    @MainActor
    @Test func finishingOnePanelLeavesTheNextCaptureIndependent() {
        let first = ScrollingPanel(hasPendingPicture: { true })
        let second = ScrollingPanel(hasPendingPicture: { true })
        var results: [Int] = []
        first.onDone = { results.append(1) }
        second.onDone = { results.append(2) }
        first.debugPressDone()
        first.close()
        first.debugPressDone()
        #expect(results == [1])
        second.debugPressDone()
        #expect(results == [1, 2])
        second.close()
    }

    @MainActor
    @Test func closingThePanelDoesNotArmTheNextCapture() {
        let first = ScrollingPanel(hasPendingPicture: { true })
        first.debugPressCancel()
        #expect(first.isConfirmingCancellation)
        first.close()
        #expect(!first.isConfirmingCancellation)
        let second = ScrollingPanel(hasPendingPicture: { true })
        var cancelled = 0
        second.onCancel = { cancelled += 1 }
        second.requestCancel()
        #expect(second.isConfirmingCancellation && cancelled == 0)
        second.close()
    }

    @MainActor
    @Test func progressBeforePresentationPositionsThePanelAndLocksTheDirection() {
        let panel = ScrollingPanel()
        let area = CGRect(x: 150, y: 450, width: 480, height: 200)
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        var chosen: [AutoScroller.Direction] = []
        panel.onDirectionChanged = { chosen.append($0) }
        panel.update(.init(step: .scrolled(offset: 25), axis: .horizontal, pictureWidth: 985,
                           pictureHeight: 400, lostInARow: 0, isFull: false, preview: nil, views: 2))
        panel.prepareToShow(beside: area, displayFrame: display, doneKeys: nil)
        #expect(!panel.isShowing)
        #expect(panel.debugWindow.frame.maxY <= area.minY)
        panel.debugSelectDirection(.down)
        panel.debugSelectDirection(.right)
        #expect(chosen == [.right])
        panel.close()

        panel.prepareToShow(beside: area, displayFrame: display, doneKeys: nil)
        #expect(panel.debugWindow.frame.minX >= area.maxX)
        panel.debugSelectDirection(.up)
        #expect(chosen == [.right, .up])
        panel.close()
    }

    @MainActor
    @Test func directionSelectorUpdatesDirectionAndNotifiesCallback() {
        let panel = ScrollingPanel()
        var chosen: [AutoScroller.Direction] = []
        panel.onDirectionChanged = { chosen.append($0) }
        panel.debugSelectDirection(.right)
        panel.debugSelectDirection(.up)
        #expect(chosen == [.right, .up])
    }
    #endif
}
