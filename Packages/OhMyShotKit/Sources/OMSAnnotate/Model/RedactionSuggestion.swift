import CoreGraphics

/// Text that reading found better covered, offered while the redaction tool is in hand: where it is, in
/// capture pixels with a top-left origin, and what kind it is ("Email"), as its tooltip says.
nonisolated public struct RedactionSuggestion: Sendable, Equatable {
    public var rect: CGRect
    public var label: String

    public init(rect: CGRect, label: String) {
        self.rect = rect
        self.label = label
    }

    /// The redaction that covers it: a little larger than the text, so its anti-aliased edges go too.
    var coveringRect: CGRect {
        let pad = max(2, rect.height * 0.12)
        return rect.insetBy(dx: -pad, dy: -pad).integral
    }

    /// The part of the covering rectangle within `canvas`: what a crop keeps of it.
    func coveringRect(within canvas: CGRect) -> CGRect {
        coveringRect.intersection(canvas.standardized)
    }

    /// Compare the visible text, without the click target's padding, to the actual mask geometry.
    /// Rounding the masks out here would silently forgive a gap after a fractional move or resize.
    func needsCover(in canvas: CGRect, masks: [CGRect]) -> Bool {
        let text = rect.standardized.intersection(canvas)
        guard !text.isEmpty else { return false }
        var pieces = [CGRect]()
        for mask in masks where mask.intersects(text) {
            if mask.contains(text) { return false }
            let part = mask.intersection(text)
            if !part.isEmpty { pieces.append(part) }
        }
        guard pieces.count > 1 else { return true }

        // Within each band between horizontal edges the same masks apply. Check their union
        // from left to right. A hole in even one band leaves this suggestion actionable.
        pieces.sort { $0.minX < $1.minX }
        let edges = ([text.minY, text.maxY] + pieces.flatMap { [$0.minY, $0.maxY] }).sorted()
        for (top, bottom) in zip(edges, edges.dropFirst()) where top < bottom {
            var reach = text.minX
            for piece in pieces where piece.minY <= top && piece.maxY >= bottom {
                if piece.minX > reach { return true }
                reach = max(reach, piece.maxX)
                if reach >= text.maxX { break }
            }
            if reach < text.maxX { return true }
        }
        return false
    }
}
