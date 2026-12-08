import CoreGraphics

/// Which of a measurement to pin: all of it, or one of the ruler's lines alone.
enum RulerPart {
    case all
    /// The line across, with its length.
    case across
    /// The line down, with its length.
    case down
}

/// One of the ruler's lines, with caps across both ends and its length as read: across, along the row `at` from `from` to
/// `to` (left to right); down, along the column `at` from `from` to `to` (bottom to top). In its display's points.
struct RulerLine: Equatable {
    var at: CGFloat
    var from: CGFloat
    var to: CGFloat
    var reading: String
}

/// What the ruler draws for a measurement, in its display's points from the bottom left (y up): the lines from the
/// pointer, each with its length, or a box with its size. Measure draws what the pointer measures; a pinned measurement
/// keeps what was drawn as it was pinned, and draws it again over the live screen.
enum RulerMarks: Equatable {
    /// Either line may be left out, when the other was pinned alone.
    case lines(across: RulerLine?, down: RulerLine?)
    case box(CGRect, reading: String)

    /// `part` of these marks alone; nil for a line they don't have, as a box has none.
    func only(_ part: RulerPart) -> RulerMarks? {
        switch (self, part) {
        case (_, .all): self
        case (.lines(let across?, _), .across): .lines(across: across, down: nil)
        case (.lines(_, let down?), .down): .lines(across: nil, down: down)
        default: nil
        }
    }

    /// The reading that says what `part` measures: the box's size, or the length of the first of its lines.
    func reading(of part: RulerPart) -> String? {
        switch only(part) {
        case .box(_, let reading): reading
        case .lines(let across, let down): across?.reading ?? down?.reading
        case nil: nil
        }
    }

    /// These marks with `text` for a reading: the box's, or else the line across's, or with `onDown` the line down's.
    func saying(_ text: String, onDown: Bool) -> RulerMarks {
        switch self {
        case .box(let rect, _):
            return .box(rect, reading: text)
        case .lines(var across, var down):
            if onDown { down?.reading = text } else { across?.reading = text }
            return .lines(across: across, down: down)
        }
    }

    /// Where the lines lie, their caps included, or the box: in its display's points.
    var bounds: CGRect {
        switch self {
        case .box(let rect, _):
            return rect
        case .lines(let across, let down):
            let cap = RulerDrawing.capLength / 2
            var bounds = CGRect.null
            if let across { bounds = bounds.union(CGRect(x: across.from, y: across.at - cap, width: across.to - across.from, height: 2 * cap)) }
            if let down { bounds = bounds.union(CGRect(x: down.at - cap, y: down.from, width: 2 * cap, height: down.to - down.from)) }
            return bounds
        }
    }
}
