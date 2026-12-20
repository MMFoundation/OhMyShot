import CoreGraphics
import Foundation

nonisolated extension AnnotationDocument {
    /// Regions that must stay out of searchable text, in the upright export's top-left pixels.
    /// The document's marks and canvas already incorporate rotations, flips and editor resizes.
    /// Only crop, backdrop placement and the final export scale remain.
    public func visibleRedactions(imageSize: CGSize, exportSize: CGSize) throws -> [CGRect] {
        var masks = items.compactMap { item -> CGRect? in
            guard case .redaction(let mark) = item.shape else { return nil }
            return mark.rect.standardized.integral
        }
        guard !masks.isEmpty else { return [] }
        let canvas = canvas.standardized.integral
        guard imageSize.width > 0, imageSize.height > 0, exportSize.width > 0, exportSize.height > 0,
              imageSize.width >= canvas.width, imageSize.height >= canvas.height,
              backdrop != nil || imageSize == canvas.size else { throw CocoaError(.fileReadCorruptFile) }

        // A detached lens can repeat obscured text elsewhere on the page.
        let lensMasks = items.compactMap { item -> CGRect? in
            guard case .magnifier(let lens) = item.shape,
                  masks.contains(where: { $0.intersects(lens.sourceRect) }) else { return nil }
            return lens.lensRect.integral
        }
        masks.append(contentsOf: lensMasks)

        let origins: [CGPoint]
        if let backdrop, !backdrop.balanced {
            // The original image is never opened. Infer the possible card origins from the actual
            // flattened dimensions and the renderer's three edge cases (bare, opaque, solid edge).
            let edges = [
                EdgeAnalysis(opaque: false, edgeColor: nil, content: nil),
                EdgeAnalysis(opaque: true, edgeColor: nil, content: nil),
                EdgeAnalysis(opaque: true, edgeColor: .white, content: nil)
            ]
            origins = edges.compactMap { edge in
                guard let output = backdropLayout(edges: edge)?.output.integral, output.size == imageSize else { return nil }
                return output.origin
            }
            guard !origins.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        } else {
            // Balancing depends on hidden source edges. Conservatively exclude every possible placement
            // within the flattened bitmap, without looking through a redaction to recover those edges.
            origins = [canvas.origin, CGPoint(x: canvas.maxX - imageSize.width, y: canvas.maxY - imageSize.height)]
        }
        let scale = CGAffineTransform(scaleX: exportSize.width / imageSize.width, y: exportSize.height / imageSize.height)
        let page = CGRect(origin: .zero, size: exportSize)
        return masks.compactMap { mask in
            let region = origins.reduce(CGRect.null) { $0.union(mask.offsetBy(dx: -$1.x, dy: -$1.y)) }
            let scaled = region.applying(scale).integral.insetBy(dx: -1, dy: -1).intersection(page)
            return scaled.isEmpty ? nil : scaled
        }
    }
}
