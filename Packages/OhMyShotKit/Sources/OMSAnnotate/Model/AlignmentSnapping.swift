import CoreGraphics
import Foundation

/// Smart alignment while a single mark is moved: its edges and middle snap to the other marks' edges and
/// middles, and to the canvas's middle, once they come close, with a guide along each line it snapped to.
nonisolated enum AlignmentSnapping {
    /// A line a moving mark snapped to, reaching across both it and what it lines up with, in the
    /// document's pixels.
    struct Guide: Equatable {
        var start: CGPoint
        var end: CGPoint
    }

    /// Snaps `original`, moved by `rawDelta`, against the other marks of `document` and the canvas's middle
    /// within `threshold` pixels: the delta it moves by, and the guides to show. An axis Shift holds still
    /// does not snap.
    static func snap(
        _ original: Annotation, translatedBy rawDelta: CGSize, in document: AnnotationDocument, threshold: CGFloat,
        axisLockedX: Bool, axisLockedY: Bool
    ) -> (delta: CGSize, guides: [Guide]) {
        let scale = document.scale
        let movedBounds = original.translated(by: rawDelta).bounds(scale: scale)
        guard !movedBounds.isNull, movedBounds.width > 0 || movedBounds.height > 0 else {
            return (rawDelta, [])
        }
        let canvas = document.canvas.standardized

        typealias Target = (position: CGFloat, low: CGFloat, high: CGFloat)
        var xTargets: [Target] = [(canvas.midX, canvas.minY, canvas.maxY)]
        var yTargets: [Target] = [(canvas.midY, canvas.minX, canvas.maxX)]
        for item in document.items where item.id != original.id {
            let b = item.bounds(scale: scale)
            guard !b.isNull else { continue }
            xTargets.append((b.minX, b.minY, b.maxY))
            xTargets.append((b.midX, b.minY, b.maxY))
            xTargets.append((b.maxX, b.minY, b.maxY))
            yTargets.append((b.minY, b.minX, b.maxX))
            yTargets.append((b.midY, b.minX, b.maxX))
            yTargets.append((b.maxY, b.minX, b.maxX))
        }

        func nearest(_ edges: [CGFloat], to targets: [Target]) -> (offset: CGFloat, target: Target)? {
            var best: (offset: CGFloat, target: Target)?
            for edge in edges {
                for target in targets {
                    let diff = target.position - edge
                    guard abs(diff) <= threshold, abs(diff) < abs(best?.offset ?? .infinity) else { continue }
                    best = (diff, target)
                }
            }
            return best
        }

        let x = axisLockedX ? nil : nearest([movedBounds.minX, movedBounds.midX, movedBounds.maxX], to: xTargets)
        let y = axisLockedY ? nil : nearest([movedBounds.minY, movedBounds.midY, movedBounds.maxY], to: yTargets)
        let dx = x?.offset ?? 0, dy = y?.offset ?? 0
        let delta = CGSize(width: rawDelta.width + dx, height: rawDelta.height + dy)
        let snapped = movedBounds.offsetBy(dx: dx, dy: dy)
        var guides: [Guide] = []
        if let target = x?.target {
            guides.append(Guide(
                start: CGPoint(x: target.position, y: min(snapped.minY, target.low)),
                end: CGPoint(x: target.position, y: max(snapped.maxY, target.high))
            ))
        }
        if let target = y?.target {
            guides.append(Guide(
                start: CGPoint(x: min(snapped.minX, target.low), y: target.position),
                end: CGPoint(x: max(snapped.maxX, target.high), y: target.position)
            ))
        }

        return (delta, guides)
    }
}
