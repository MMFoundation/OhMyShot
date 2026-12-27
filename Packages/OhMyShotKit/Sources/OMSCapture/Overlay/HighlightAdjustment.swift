import CoreGraphics
import OMSCore

/// What was highlighted when an adjustment key went down, and the size pulled out of it.
struct HighlightAdjustment {
    enum Sides { case all, pair, one }

    /// The way the pointer set off, which stays the way until the keys change: the axis, and the side it takes hold of.
    private struct Pull {
        let isHorizontal: Bool
        /// The right or the top side, whose way out is up the axis.
        let isUpper: Bool
    }

    /// How far the pointer goes before it has set off in a direction, in points.
    static let slop: CGFloat = 3
    /// The least a side is brought in to, as small as the parts of a window go.
    private let smallest: CGFloat

    let window: OverlayController.HoveredWindow
    private(set) var rect: CGRect
    /// The pointer has set off with a key or the hand holding it, so the highlight stays once that is let go.
    private(set) var isKept = false
    /// The keys held since the last were let go have changed the size.
    var changed = false
    private var start: CGPoint
    private var startRect: CGRect
    private var pull: Pull?

    init(window: OverlayController.HoveredWindow, rect: CGRect, at point: CGPoint, minimum: CGFloat) {
        self.window = window
        smallest = max(minimum, 8)
        // The highlight shows only this display's part of a window that spans displays.
        self.rect = rect.intersection(window.display.frame)
        start = point
        startRect = self.rect
    }

    /// The keys held changed with the pointer at `point`: the next move sets off anew, from the size there is.
    mutating func grip(at point: CGPoint) {
        start = point
        startRect = rect
        pull = nil
    }

    /// Moves `sides` with the pointer, one point for one: out the way it set off, and in as it comes back, past
    /// where it began too.
    mutating func drag(to point: CGPoint, moving sides: Sides) {
        let moved = CGVector(dx: point.x - start.x, dy: point.y - start.y)
        if pull == nil, hypot(moved.dx, moved.dy) > Self.slop { pull = setOff(moved) }
        guard let pull else { return }
        let along = (pull.isHorizontal ? moved.dx : moved.dy) * (pull.isUpper ? 1 : -1)
        let out = max(along.rounded(), min(0, -shrinkLimit(for: sides, horizontal: pull.isHorizontal)))
        update(resized(by: out, moving: sides, pull: pull).intersection(window.display.frame))
    }

    private func shrinkLimit(for sides: Sides, horizontal: Bool) -> CGFloat {
        let size = horizontal ? startRect.width : startRect.height
        return switch sides {
        case .all: (min(startRect.width, startRect.height) - smallest) / 2
        case .pair: (size - smallest) / 2
        case .one: size - smallest
        }
    }

    private func resized(by out: CGFloat, moving sides: Sides, pull: Pull) -> CGRect {
        var next = startRect
        switch sides {
        case .all: next = next.insetBy(dx: -out, dy: -out)
        case .pair: next = next.insetBy(dx: pull.isHorizontal ? -out : 0, dy: pull.isHorizontal ? 0 : -out)
        case .one where pull.isHorizontal:
            next.size.width += out
            if !pull.isUpper { next.origin.x -= out }
        case .one:
            next.size.height += out
            if !pull.isUpper { next.origin.y -= out }
        }
        return next
    }

    /// Carries the whole of it with the pointer, no further than the display's edges. What is highlighted still is
    /// picked up once the pointer has set off, so a tap of Space moves nothing.
    mutating func carry(to point: CGPoint) -> Bool {
        guard point != start || rect != startRect else { return false }
        guard isKept || hypot(point.x - start.x, point.y - start.y) > Self.slop else { return false }
        let bounds = window.display.frame
        let next = CGRect(
            x: min(max(startRect.minX + (point.x - start.x).rounded(), bounds.minX), bounds.maxX - startRect.width),
            y: min(max(startRect.minY + (point.y - start.y).rounded(), bounds.minY), bounds.maxY - startRect.height),
            width: startRect.width, height: startRect.height
        )
        update(next)
        return true
    }

    private mutating func update(_ next: CGRect) {
        if next != rect {
            changed = true
            isKept = true
        }
        rect = next
    }

    /// Beyond a side, the pointer takes hold of that one, to bring it in or out; anywhere else, of the one it goes toward.
    private func setOff(_ moved: CGVector) -> Pull {
        let isHorizontal = abs(moved.dx) >= abs(moved.dy)
        let at = isHorizontal ? start.x : start.y
        let low = isHorizontal ? startRect.minX : startRect.minY, high = isHorizontal ? startRect.maxX : startRect.maxY
        return Pull(isHorizontal: isHorizontal, isUpper: at >= high || (at > low && (isHorizontal ? moved.dx : moved.dy) > 0))
    }
}
