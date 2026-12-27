import AppKit
import CoreGraphics
import Foundation
import OMSCore
import QuartzCore
import Testing
@testable import OMSUI

/// When a swipe closes a Quick Access card, and how a swipe stays on the card it began on.
struct CardSwipeTests {
    /// Stands in for the scroll-event watchers a swipe keeps while it's going on.
    private final class Watchers {
        private(set) var handler: ((SwipeStep) -> Bool)?
        private(set) var started = 0
        private(set) var stopped = 0

        func watch(_ handler: @escaping (SwipeStep) -> Bool) -> () -> Void {
            started += 1
            self.handler = handler
            return { [self] in
                stopped += 1
                self.handler = nil
            }
        }

        /// Hands `step` to the watchers, as an event the pointer took elsewhere; says whether the swipe kept it.
        func see(_ step: SwipeStep) -> Bool? {
            handler?(step)
        }
    }

    private func card(edgeOnLeft: Bool = true) -> CaptureCardView {
        let context = CGContext(
            data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let item = QuickAccessItem(
            id: UUID(), kind: .screenshot, fileURL: URL(filePath: "/tmp/swipe.png"),
            thumbnail: context.makeImage()!, pixelWidth: 40, pixelHeight: 30, displayID: 1
        )
        let card = CaptureCardView(item: item, size: .medium)
        card.frame = CGRect(x: 0, y: 0, width: 220, height: 140)
        card.slidesFromLeft = edgeOnLeft
        return card
    }

    private func closes(_ card: CaptureCardView, _ act: () throws -> Void) rethrows -> Bool {
        var closed = false
        card.onCommand = { if $0 == .close { closed = true } }
        try act()
        return closed
    }

    @Test func aSlowSwipePastAThirdOfTheCardClosesIt() {
        let card = card()
        #expect(closes(card) { card.swipe(by: -70, moves: 50, every: 0.008) })
    }

    @Test func aShortSlowSwipeSpringsBack() {
        let card = card()
        #expect(!closes(card) { card.swipe(by: -50, moves: 40, every: 0.008) })
        #expect(card.swipeTranslation == 0)
    }

    @Test func aShortQuickFlickClosesIt() {
        let card = card()
        #expect(closes(card) { card.swipe(by: -40, moves: 4, every: 0.008) })
    }

    @Test func aTwitchClosesNothingHoweverQuick() {
        let card = card()
        #expect(!closes(card) { card.swipe(by: -12, moves: 2, every: 0.004) })
    }

    @Test func aSwipeThatGoesNowhereClosesNothingWhateverTheCardsWidth() {
        let card = card()
        card.frame = .zero
        #expect(!closes(card) {
            card.applySwipePhase(.began, deltaX: 0, at: 1)
            card.applySwipePhase(.ended, deltaX: 0, at: 1.01)
        })
    }

    @Test func aQuickSwipeThatStopsBeforeLiftingGoesByDistance() {
        let card = card()
        #expect(!closes(card) { card.swipe(by: -50, moves: 5, every: 0.008, pause: 0.2) })
    }

    @Test func aSwipeAwayFromTheEdgeNeverClosesTheCard() {
        let left = card(edgeOnLeft: true)
        #expect(!closes(left) { left.swipe(by: 150, moves: 5, every: 0.008) })
        #expect(!closes(left) { left.swipe(by: 150, moves: 100, every: 0.008) })
        let right = card(edgeOnLeft: false)
        #expect(!closes(right) { right.swipe(by: -150, moves: 5, every: 0.008) })
        #expect(closes(right) { right.swipe(by: 40, moves: 4, every: 0.008) })
        #expect(closes(right) { right.swipe(by: 70, moves: 50, every: 0.008) })
    }

    @Test(arguments: [true, false])
    func aCardTossedTowardItsEdgeCloses(edgeOnLeft: Bool) throws {
        let card = card(edgeOnLeft: edgeOnLeft)
        let edge: CGFloat = edgeOnLeft ? -1 : 1
        let closed = try closes(card) { try card.toss(by: CGVector(dx: 45 * edge, dy: 6), every: 0.008) }
        #expect(closed)
        // It flies on from where it was let go, and faster than an ordinary close.
        #expect(card.swipeTranslation == 45 * edge)
        #expect(card.layer?.shadowOffset.width == 45 * edge)
        let flight = try #require(card.flyOff(over: 260))
        #expect(flight >= 0.12 && flight <= 0.3)
        #expect(card.swipeTranslation == 260 * edge)
        #expect(card.layer?.shadowOffset.width == 260 * edge)
        #expect(card.layer?.animation(forKey: "swipe.shadow")?.duration == flight)
    }

    @Test func aCardNudgedTowardItsEdgeSpringsBack() throws {
        let card = card()
        var holds: [Bool] = []
        card.onHold = { hold, on in if hold == .drag { holds.append(on) } }
        let closed = try closes(card) { try card.toss(by: CGVector(dx: -40, dy: 0), every: 0.1) }
        #expect(!closed && card.swipeTranslation == 0 && holds == [true, false])
        #expect(card.layer?.shadowOffset.width == 0)
        #expect(card.flyOff(over: 260) == nil)
    }

    @Test(arguments: [CGVector(dx: 40, dy: 0), CGVector(dx: -5, dy: 40)])
    func aDragAnyOtherWayTakesTheFile(by travel: CGVector) throws {
        let card = card()
        var asked = 0
        card.fileForDrag = { asked += 1; return nil }
        let closed = try closes(card) { try card.toss(by: travel, every: 0.008) }
        #expect(!closed && asked == 1 && card.swipeTranslation == 0)
    }

    @Test func aGrabbedCardTurnedBackBecomesItsFile() throws {
        let card = card()
        var asked = 0
        card.fileForDrag = { asked += 1; return nil }
        try card.mouse(.leftMouseDown, at: CGPoint(x: 100, y: 70), time: 1)
        try card.mouse(.leftMouseDragged, at: CGPoint(x: 80, y: 70), time: 1.05)
        #expect(card.swipeTranslation == -20 && asked == 0)
        try card.mouse(.leftMouseDragged, at: CGPoint(x: 115, y: 75), time: 1.2)
        #expect(card.swipeTranslation == 0 && asked == 1)
    }

    /// The first move can already be where only a file would go, above the card here.
    @Test func aCardGrabbedAndGoneInOneMoveBecomesItsFile() throws {
        let card = card()
        var asked = 0
        card.fileForDrag = { asked += 1; return nil }
        try card.mouse(.leftMouseDown, at: CGPoint(x: 200, y: 70), time: 1)
        try card.mouse(.leftMouseDragged, at: CGPoint(x: 100, y: 230), time: 1.05)
        #expect(card.swipeTranslation == 0 && asked == 1)
    }

    @Test(arguments: [true, false])
    func aFastDiagonalEscapeAlwaysHandsOutTheFile(edgeOnLeft: Bool) throws {
        let card = card(edgeOnLeft: edgeOnLeft)
        let edge: CGFloat = edgeOnLeft ? -1 : 1
        var holds: [Bool] = []
        var requests = 0
        card.onHold = { hold, on in if hold == .drag { holds.append(on) } }
        card.fileForDrag = { requests += 1; return nil }
        let closed = try closes(card) {
            try card.mouse(.leftMouseDown, at: CGPoint(x: 100, y: 70), time: 1)
            try card.mouse(.leftMouseDragged, at: CGPoint(x: 100 + edge * 20, y: 70), time: 1.01)
            #expect(card.swipeTranslation == edge * 20)
            try card.mouse(.leftMouseDragged, at: CGPoint(x: 100 + edge * 80, y: 220), time: 1.02)
            try card.mouse(.leftMouseDragged, at: CGPoint(x: 100 + edge * 85, y: 220), time: 1.03)
            try card.mouse(.leftMouseUp, at: CGPoint(x: 100 + edge * 85, y: 220), time: 1.04)
        }
        #expect(!closed && requests == 1 && holds == [true, false])
        #expect(card.swipeTranslation == 0 && card.layer?.shadowOffset.width == 0)
    }

    @Test(arguments: [true, false], [0.01, 1.0])
    func crossingOntoANeighborIsAFileDragAtAnySpeed(edgeOnLeft: Bool, interval: TimeInterval) {
        let display = CGRect(x: -1440, y: -150, width: 1440, height: 900)
        let edge: CGFloat = edgeOnLeft ? -1 : 1
        let start = CGPoint(x: edgeOnLeft ? display.minX + 54 : display.maxX - 54, y: -50)
        let across = CGPoint(x: start.x + edge * 60, y: start.y)
        var firstMove = CardGrab(anchor: .zero, start: start, display: display, edgeOnLeft: edgeOnLeft, at: 1)
        var laterMove = firstMove
        #expect(firstMove.move(to: across, at: 1 + interval, height: 140) == .file)
        let nearby = CGPoint(x: start.x + edge * 25, y: start.y)
        #expect(laterMove.move(to: nearby, at: 1 + interval, height: 140) == .toss(edge * 25))
        #expect(laterMove.move(to: across, at: 1 + 2 * interval, height: 140) == .file)
    }

    @Test func releaseRechecksPositionAndWhetherClosingIsSafe() throws {
        let card = card()
        var allowed = true
        card.allowsToss = { allowed }
        var requests = 0
        card.fileForDrag = { requests += 1; return nil }
        let closed = try closes(card) {
            try card.mouse(.leftMouseDown, at: CGPoint(x: 100, y: 70), time: 1)
            try card.mouse(.leftMouseDragged, at: CGPoint(x: 20, y: 70), time: 1.01)
            try card.mouse(.leftMouseUp, at: CGPoint(x: 105, y: 70), time: 1.02)
            #expect(card.swipeTranslation == 0)
            try card.mouse(.leftMouseDown, at: CGPoint(x: 100, y: 70), time: 2)
            try card.mouse(.leftMouseDragged, at: CGPoint(x: 20, y: 70), time: 2.01)
            allowed = false
            try card.mouse(.leftMouseUp, at: CGPoint(x: 20, y: 70), time: 2.02)
        }
        #expect(!closed && requests == 0 && card.swipeTranslation == 0)
    }

    @Test func aNewPressTakesOverFromASwipeAndIgnoresCompetingScrollEvents() throws {
        let card = card()
        let watchers = Watchers()
        let latch = CardSwipeLatch(watch: watchers.watch)
        card.swipeLatch = latch
        let closed = try closes(card) {
            latch.card(card, received: SwipeStep(phase: .began, time: 1))
            latch.card(card, received: SwipeStep(phase: .changed, travel: -90, time: 1.1))
            try card.mouse(.leftMouseDown, at: CGPoint(x: 100, y: 70), time: 1.2)
            #expect(!latch.isWatching && card.swipeTranslation == 0)
            try card.mouse(.leftMouseDragged, at: CGPoint(x: 90, y: 70), time: 1.3)
            latch.card(card, received: SwipeStep(phase: .began, time: 1.4))
            latch.card(card, received: SwipeStep(phase: .changed, travel: -90, time: 1.5))
            latch.card(card, received: SwipeStep(phase: .ended, time: 1.6))
            #expect(!latch.isWatching && card.swipeTranslation == -10)
            try card.mouse(.leftMouseUp, at: CGPoint(x: 90, y: 70), time: 1.7)
        }
        #expect(!closed && card.swipeTranslation == 0)
    }

    @Test(arguments: [true, false])
    func interruptionReleasesTheHoldAndDisarmsTheOldGesture(trash: Bool) throws {
        let card = card()
        var holds: [Bool] = []
        card.onHold = { hold, on in if hold == .drag { holds.append(on) } }
        var requests = 0
        card.fileForDrag = { requests += 1; return nil }
        let closed = try closes(card) {
            try card.mouse(.leftMouseDown, at: CGPoint(x: 100, y: 70), time: 1)
            try card.mouse(.leftMouseDragged, at: CGPoint(x: 20, y: 70), time: 1.01)
            if trash {
                card.isTrashing = true
                card.isTrashing = false
                #expect(card.swipeTranslation == 0)
            } else {
                card.beginDeparture()
            }
            try card.mouse(.leftMouseDragged, at: CGPoint(x: 115, y: 70), time: 1.02)
            try card.mouse(.leftMouseUp, at: CGPoint(x: 20, y: 70), time: 1.03)
        }
        #expect(!closed && requests == 0 && holds == [true, false])
    }

    @Test func aFollowUpLayoutKeepsThePreviousFlightVisibleUntilItEnds() async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let stack = CardStackView(frame: CGRect(x: 0, y: 0, width: 300, height: 450))
        let items = [card().item, card().item]
        var departing: CaptureCardView?
        stack.onCardCreated = { card, item in if item.id == items[0].id { departing = card } }
        stack.show(items, entering: nil)
        let tossed = try #require(departing)
        tossed.swipe(by: -80, moves: 10, every: 0.1)
        let start = ContinuousClock.now
        stack.show([items[1]], entering: nil)
        let duration = try #require(tossed.layer?.animation(forKey: "swipe")?.duration)
        stack.animatesLayout = false
        await withCheckedContinuation { continuation in
            stack.show([], entering: nil) { continuation.resume() }
        }
        #expect(start.duration(to: .now) >= .seconds(duration))
    }

    @Test func aRecoveryDragCanOnlyHandOutTheFileAndCannotReleaseTheDraft() async throws {
        let fixture = QuickAccessHistoryFixture()
        try await fixture { cards, make in
            let item = try make()
            cards.insertIntoStack(item)
            let card = CaptureCardView(item: item, size: .medium)
            card.frame = CGRect(x: 0, y: 0, width: 220, height: 140)
            cards.restoreCardPresentation(card, for: item)
            card.onCommand = { cards.perform($0, on: item, keyed: false) }
            var requests = 0
            card.fileForDrag = { requests += 1; return nil }
            var resolved = false
            cards.holdForRecovery(item.id) { resolved = true }
            try card.toss(by: CGVector(dx: -80, dy: 0), every: 0.008)
            #expect(requests == 1 && !resolved && card.closesAfterAction?() == false)
            #expect(cards.item(item.id) != nil && FileManager.default.fileExists(atPath: item.fileURL.path))
            cards.dismiss(item.id)
            #expect(resolved)
        }
    }

    @Test func withHistoryOffOnlyAValidatedSavedCopyMakesATossSafe() async throws {
        var preferences = QuickAccessPreferences()
        try await QuickAccessHistoryFixture()(configure: { actions in
            actions.keepsHistory = { false }
            actions.preferences = { preferences }
        }) { cards, make in
            let item = try make()
            cards.insertIntoStack(item)
            let card = CaptureCardView(item: item, size: .medium)
            cards.restoreCardPresentation(card, for: item)
            #expect(!card.allowsToss())
            let saved = item.fileURL.deletingLastPathComponent().appending(path: "saved.png")
            try FileManager.default.copyItem(at: item.fileURL, to: saved)
            cards.markSaved(item.id, at: saved)
            #expect(card.allowsToss())
            preferences.offset.width = 200
            #expect(!card.allowsToss())
            preferences.offset.width = 0
            try FileManager.default.removeItem(at: saved)
            #expect(!card.allowsToss())
        }
    }

    @Test func aGestureTheCardDidNotSeeBeginMovesAndClosesNothing() {
        let card = card()
        var moved: CGFloat = 0
        let closed = closes(card) {
            card.applySwipePhase(.changed, deltaX: -120, at: 1)
            moved = card.swipeTranslation
            card.applySwipePhase(.ended, deltaX: 0, at: 1.01)
        }
        #expect(!closed && moved == 0)
    }

    @Test func theRestOfASwipeGoesToTheCardItBeganOn() {
        let watchers = Watchers()
        let latch = CardSwipeLatch(watch: watchers.watch)
        let first = card(), second = card()
        var closed: [ObjectIdentifier] = []
        for card in [first, second] {
            card.swipeLatch = latch
            let id = ObjectIdentifier(card)
            card.onCommand = { if $0 == .close { closed.append(id) } }
        }
        latch.card(first, received: SwipeStep(phase: .began, time: 10))
        #expect(latch.owner === first && latch.isWatching && watchers.started == 1)
        latch.card(second, received: SwipeStep(phase: .changed, travel: -40, time: 10.2))
        latch.card(second, received: SwipeStep(phase: .changed, travel: -40, time: 10.4))
        #expect(first.swipeTranslation == -80 && second.swipeTranslation == 0)
        latch.card(second, received: SwipeStep(phase: .ended, time: 10.5))
        #expect(closed == [ObjectIdentifier(first)])
        #expect(latch.owner == nil && !latch.isWatching && watchers.stopped == 1)
    }

    @Test func aGestureWithoutABeginningClosesNoCard() {
        let watchers = Watchers()
        let latch = CardSwipeLatch(watch: watchers.watch)
        let card = card()
        card.swipeLatch = latch
        #expect(!closes(card) {
            latch.card(card, received: SwipeStep(phase: .changed, travel: -120, time: 1))
            latch.card(card, received: SwipeStep(phase: .ended, time: 1.01))
        })
        #expect(card.swipeTranslation == 0 && watchers.started == 0)
    }

    @Test func anEndOnlyTheWatchersSawSettlesTheCard() {
        let watchers = Watchers()
        let latch = CardSwipeLatch(watch: watchers.watch)
        let card = card()
        card.swipeLatch = latch
        var closed = 0
        card.onCommand = { if $0 == .close { closed += 1 } }
        latch.card(card, received: SwipeStep(phase: .began, time: 1))
        #expect(watchers.see(SwipeStep(phase: .changed, travel: -30, time: 1.3)) == true)
        #expect(card.swipeTranslation == -30)
        #expect(watchers.see(SwipeStep(phase: .ended, time: 1.4)) == true)
        #expect(closed == 0 && card.swipeTranslation == 0 && !latch.isWatching)

        latch.card(card, received: SwipeStep(phase: .began, time: 2))
        #expect(watchers.see(SwipeStep(phase: .changed, travel: -90, time: 2.3)) == true)
        #expect(watchers.see(SwipeStep(phase: .ended, time: 2.4)) == true)
        #expect(closed == 1 && !latch.isWatching && watchers.stopped == 2)
    }

    @Test func theWatchersLetEverythingButTheSwipeThrough() {
        let watchers = Watchers()
        let latch = CardSwipeLatch(watch: watchers.watch)
        let card = card()
        latch.card(card, received: SwipeStep(phase: .began, time: 1))
        #expect(watchers.see(SwipeStep(phase: [], travel: -20, time: 1.1)) == false)
        #expect(watchers.see(SwipeStep(phase: .mayBegin, time: 1.2)) == false)
        #expect(card.swipeTranslation == 0 && latch.isWatching)
        #expect(watchers.see(SwipeStep(phase: .cancelled, time: 1.3)) == true)
        #expect(!latch.isWatching)
    }

    @Test func fingersLandingAgainSpringBackASwipeWhoseEndWentUnseen() {
        let watchers = Watchers()
        let latch = CardSwipeLatch(watch: watchers.watch)
        let card = card()
        var closed = 0
        card.onCommand = { if $0 == .close { closed += 1 } }
        latch.card(card, received: SwipeStep(phase: .began, time: 1))
        _ = watchers.see(SwipeStep(phase: .changed, travel: -90, time: 1.1))
        #expect(card.swipeTranslation == -90)
        #expect(watchers.see(SwipeStep(phase: .began, time: 3)) == false)
        #expect(closed == 0 && card.swipeTranslation == 0 && latch.owner == nil && !latch.isWatching)
    }

    @Test func aCardLeavingOrTheStackGoingStopsTheWatching() {
        let watchers = Watchers()
        var latch: CardSwipeLatch? = CardSwipeLatch(watch: watchers.watch)
        let card = card()
        latch?.card(card, received: SwipeStep(phase: .began, time: 1))
        latch?.card(card, received: SwipeStep(phase: .changed, travel: -30, time: 1.1))
        latch?.release(card)
        #expect(latch?.isWatching == false && watchers.stopped == 1 && card.swipeTranslation == -30)

        latch?.card(card, received: SwipeStep(phase: .began, time: 2))
        latch?.card(card, received: SwipeStep(phase: .changed, travel: -30, time: 2.1))
        latch?.cancel()
        #expect(latch?.isWatching == false && watchers.stopped == 2 && card.swipeTranslation == 0)

        latch?.card(card, received: SwipeStep(phase: .began, time: 3))
        latch = nil
        #expect(watchers.stopped == 3)
    }

    @Test func aStacksCardsShareItsLatchAndOneLeavingLetsGo() {
        let stack = CardStackView()
        var made: [CaptureCardView] = []
        stack.onCardCreated = { card, _ in made.append(card) }
        let items = [card(), card()].map(\.item)
        stack.show(items, entering: nil)
        #expect(made.count == 2 && made.allSatisfy { $0.swipeLatch === stack.swipeLatch })
        let leaving = made.first { $0.item.id == items[0].id }!
        stack.swipeLatch.card(leaving, received: SwipeStep(phase: .began, time: 1))
        #expect(stack.swipeLatch.isWatching)
        stack.show([items[1]], entering: nil)
        #expect(!stack.swipeLatch.isWatching && stack.swipeLatch.owner == nil)
    }
}

private extension CaptureCardView {
    /// Swipes right by `distance` in `count` even moves `interval` apart, and lifts the fingers `pause` later.
    func swipe(by distance: CGFloat, moves count: Int, every interval: TimeInterval, pause: TimeInterval = 0.004) {
        let start: TimeInterval = 1000
        applySwipePhase(.began, deltaX: 0, at: start)
        for index in 1...count {
            applySwipePhase(.changed, deltaX: distance / CGFloat(count), at: start + interval * Double(index))
        }
        applySwipePhase(.ended, deltaX: 0, at: start + interval * Double(count) + pause)
    }

    func mouse(_ type: NSEvent.EventType, at point: CGPoint, time: TimeInterval) throws {
        let event = try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: time, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))
        switch type {
        case .leftMouseDown: mouseDown(with: event)
        case .leftMouseDragged: mouseDragged(with: event)
        default: mouseUp(with: event)
        }
    }

    /// Presses the card, drags it by `travel` in five even moves `interval` apart, and lets go.
    func toss(by travel: CGVector, every interval: TimeInterval) throws {
        let start = CGPoint(x: 110, y: 70)
        try mouse(.leftMouseDown, at: start, time: 1000)
        for index in 1...5 {
            let share = CGFloat(index) / 5
            try mouse(.leftMouseDragged, at: CGPoint(x: start.x + travel.dx * share, y: start.y + travel.dy * share), time: 1000 + interval * Double(index))
        }
        try mouse(.leftMouseUp, at: CGPoint(x: start.x + travel.dx, y: start.y + travel.dy), time: 1000 + interval * 5 + 0.004)
    }
}
