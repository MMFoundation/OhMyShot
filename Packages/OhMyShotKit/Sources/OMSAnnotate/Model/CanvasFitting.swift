import CoreGraphics
import Foundation

nonisolated extension AnnotationDocument {
    /// Extra room on an edge a mark crosses, in points.
    public static let canvasMargin: CGFloat = 20
    /// The most a side grows, in points, so a mark flung far off does not make a picture of nothing.
    static let canvasGrowthLimit: CGFloat = 6000

    /// The canvas as it was set: the whole capture or its crop, before any growing to hold marks.
    public var setCanvas: CGRect {
        (canvasBeforeGrowing ?? canvas).standardized
    }

    /// Fits combined images edge to edge, then extends only the sides other marks cross, adding
    /// `canvasMargin` up to `canvasGrowthLimit`. The canvas shrinks back when marks move back in.
    ///
    /// It holds the marks in `touched` (those just drawn, moved, or changed) and those the canvas holds
    /// whole already. A mark a crop cut through, which nothing has touched since, stays cut. Spots, which
    /// light part of the capture, take no canvas.
    public func fittingCanvas(holding touched: Set<Annotation.ID> = []) -> AnnotationDocument {
        let base = setCanvas.integral
        let current = canvas.standardized
        var images = CGRect.null
        var marks = CGRect.null
        for item in items {
            if case .spotlight = item.shape { continue }
            var bounds = item.bounds(scale: scale).standardized
            if let tip = item.tip(scale: scale) { bounds = bounds.union(CGRect(origin: tip, size: .zero)) }
            guard !bounds.isNull, !bounds.isInfinite, bounds.width > 0 || bounds.height > 0 else { continue }
            guard touched.contains(item.id) || current.contains(bounds) else { continue }
            if case .image = item.shape {
                images = images.union(bounds)
            } else {
                marks = marks.union(bounds)
            }
        }
        var fitted = base.union(images)
        if !marks.isNull, !fitted.contains(marks) {
            let reach = fitted.union(marks)
            let margin = Self.canvasMargin * scale
            let limit = Self.canvasGrowthLimit * scale
            let left = reach.minX < fitted.minX ? min(fitted.minX - reach.minX + margin, limit) : 0
            let top = reach.minY < fitted.minY ? min(fitted.minY - reach.minY + margin, limit) : 0
            let right = reach.maxX > fitted.maxX ? min(reach.maxX - fitted.maxX + margin, limit) : 0
            let bottom = reach.maxY > fitted.maxY ? min(reach.maxY - fitted.maxY + margin, limit) : 0
            fitted = CGRect(
                x: fitted.minX - left, y: fitted.minY - top,
                width: fitted.width + left + right, height: fitted.height + top + bottom
            )
        }
        fitted = fitted.integral
        var result = self
        result.canvas = fitted
        result.canvasBeforeGrowing = fitted == base ? nil : base
        return result
    }
}
