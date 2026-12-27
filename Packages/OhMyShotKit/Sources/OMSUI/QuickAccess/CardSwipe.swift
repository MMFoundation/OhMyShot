import AppKit

/// One step of a trackpad swipe, as a card reads it.
struct SwipeStep {
    /// Which part of the gesture this is: empty for the momentum after the fingers lift, and for a mouse wheel.
    var phase: NSEvent.Phase
    /// How far the fingers moved right, in points.
    var travel: CGFloat
    /// When, on the clock `NSEvent.timestamp` keeps.
    var time: TimeInterval

    init(phase: NSEvent.Phase, travel: CGFloat = 0, time: TimeInterval = 0) {
        self.phase = phase
        self.travel = travel
        self.time = time
    }

    init(_ event: NSEvent) {
        self.init(
            phase: event.phase,
            travel: CaptureCardView.fingerTravel(event.scrollingDeltaX, invertedFromDevice: event.isDirectionInvertedFromDevice),
            time: event.timestamp
        )
    }
}

/// A swipe on a card, from the fingers landing to their lifting, and whether it closes the card.
///
/// Only a swipe toward the card's own edge of the screen closes it: one that has taken the card far enough, however
/// slowly, or a flick still going fast that way as the fingers lift. Anything else springs back.
struct CardSwipe {
    /// How far toward its edge a swipe has to take a card to close it however slowly, as a share of the card's width.
    static let closingShare: CGFloat = 0.3
    /// How fast toward the edge, in points a second, a swipe has to be going as the fingers lift to close the card
    /// short of that.
    static let closingSpeed: CGFloat = 600
    /// How far toward its edge a flick has to take a card, as a share of its width, so a twitch closes nothing.
    static let flickShare: CGFloat = 0.1
    /// How long before the fingers lift the speed is measured over.
    static let speedWindow: TimeInterval = 0.08

    /// When the fingers landed.
    let began: TimeInterval
    /// How far the fingers have moved right since.
    private(set) var distance: CGFloat = 0
    /// The moves within `speedWindow` of the latest one.
    private var recentMoves: [(time: TimeInterval, travel: CGFloat)] = []

    init(began: TimeInterval) {
        self.began = began
    }

    mutating func move(by travel: CGFloat, at time: TimeInterval) {
        distance += travel
        recentMoves.removeAll { $0.time <= time - Self.speedWindow }
        recentMoves.append((time, travel))
    }

    /// How fast the fingers were moving right, in points a second, over the moments up to `time`.
    func speed(at time: TimeInterval) -> CGFloat {
        let span = min(Self.speedWindow, time - began)
        guard span > 0 else { return 0 }
        return recentMoves.filter { $0.time > time - span }.reduce(0) { $0 + $1.travel } / span
    }

    /// Whether lifting the fingers at `time` closes a card `width` wide whose edge is on the left, or on the right.
    func closes(width: CGFloat, edgeOnLeft: Bool, liftedAt time: TimeInterval) -> Bool {
        let towardEdge: CGFloat = edgeOnLeft ? -1 : 1
        let travel = distance * towardEdge
        guard travel > 0 else { return false }
        if travel >= width * Self.closingShare { return true }
        return travel >= width * Self.flickShare && speed(at: time) * towardEdge >= Self.closingSpeed
    }
}

/// A press on the picture may turn into a click, a toss or a file drag. Measure in screen coordinates:
/// the stack can move under a stationary pointer when another capture arrives.
struct CardGrab {
    enum Movement: Equatable {
        case waiting
        case toss(CGFloat)
        case file
    }

    let anchor: CGPoint
    private let start: CGPoint
    private let display: CGRect?
    private let edge: CGFloat
    private(set) var swipe: CardSwipe
    private(set) var isDragging = false

    init(anchor: CGPoint, start: CGPoint, display: CGRect?, edgeOnLeft: Bool, at time: TimeInterval) {
        self.anchor = anchor
        self.start = start
        self.display = display
        edge = edgeOnLeft ? -1 : 1
        swipe = CardSwipe(began: time)
    }

    mutating func move(to point: CGPoint, at time: TimeInterval, height: CGFloat) -> Movement {
        let dx = point.x - start.x
        let dy = abs(point.y - start.y)
        let outward = dx * edge
        if !isDragging {
            guard hypot(dx, dy) > 3 else { return .waiting }
            guard outward >= dy else { return .file }
        }
        // A neighboring display can hold a drop target, even when reached in one fast move.
        if let display, !display.contains(point) { return .file }
        if outward < -8 { return .file }
        if dy > height || dy > max(12, outward) { return .file }
        isDragging = true
        swipe.move(by: dx - swipe.distance, at: time)
        return .toss(max(outward, 0) * edge)
    }
}

/// Keeps each trackpad swipe on the card it began on.
///
/// AppKit gives each scroll event to whatever is under the pointer just then, so the rest of a swipe can land on the
/// card next to the one it began on, or on another app's window, and the card that moved never hears the fingers
/// lift. While a swipe is going on, this watches the scroll events in this app, which it keeps from every view, and
/// in other apps, which it can only see, and gives the swipe's moves and its end to the card it began on.
final class CardSwipeLatch {
    /// Starts watching scroll events and returns what stops it. Each event goes to the handler, which says whether it
    /// was the swipe's; one in this app that was goes no further.
    typealias Watch = @MainActor (_ handler: @escaping (SwipeStep) -> Bool) -> () -> Void

    /// The card the swipe going on began on.
    private(set) weak var owner: CaptureCardView?
    private let watch: Watch
    private var stopWatching: (() -> Void)?

    /// Whether scroll events are being watched, which they are only while a swipe is going on.
    var isWatching: Bool { stopWatching != nil }

    init(watch: @escaping Watch = CardSwipeLatch.watchScrollEvents) {
        self.watch = watch
    }

    isolated deinit {
        stop()
    }

    /// `card` got `step` the usual way, as what was under the pointer.
    func card(_ card: CaptureCardView, received step: SwipeStep) {
        guard step.phase == .began else {
            follow(step)
            return
        }
        cancel()
        guard card.acceptsSwipe else { return }
        owner = card
        card.applySwipePhase(.began, deltaX: step.travel, at: step.time)
        stopWatching = watch { [weak self] step in self?.watched(step) ?? false }
    }

    /// Springs back the card a swipe is still going on, and stops watching.
    func cancel() {
        let owner = owner
        self.owner = nil
        stop()
        owner?.applySwipePhase(.cancelled, deltaX: 0)
    }

    /// Lets go of `card`, which is leaving the stack, without moving it.
    func release(_ card: CaptureCardView) {
        guard owner === card else { return }
        owner = nil
        stop()
    }

    /// A step seen while watching: in this app before any view has it, or in another app.
    private func watched(_ step: SwipeStep) -> Bool {
        guard step.phase != .began else {
            // The fingers landed again without the last swipe being seen to end.
            cancel()
            return false
        }
        return follow(step)
    }

    /// Gives `step` to the card the swipe began on, and says whether there was one to give it to.
    @discardableResult
    private func follow(_ step: SwipeStep) -> Bool {
        switch step.phase {
        case .changed, .ended, .cancelled: break
        default: return false
        }
        guard let owner else {
            stop()
            return false
        }
        if step.phase != .changed {
            self.owner = nil
            stop()
        }
        owner.applySwipePhase(step.phase, deltaX: step.travel, at: step.time)
        return true
    }

    private func stop() {
        stopWatching?()
        stopWatching = nil
    }

    /// Watches this app's scroll events, which the handler can keep from every view, and other apps', which it can only see.
    static func watchScrollEvents(_ handler: @escaping (SwipeStep) -> Bool) -> () -> Void {
        let local = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            handler(SwipeStep(event)) ? nil : event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { event in
            _ = handler(SwipeStep(event))
        }
        return {
            if let local { NSEvent.removeMonitor(local) }
            if let global { NSEvent.removeMonitor(global) }
        }
    }
}
