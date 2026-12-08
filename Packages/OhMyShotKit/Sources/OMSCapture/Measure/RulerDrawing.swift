import AppKit
import OMSDesign
import QuartzCore

/// The ruler's marks on a layer, in a display's points (y up): the lines from the pointer, each an accent line over its
/// white outline (the halo) with caps across both ends and its length beside it, or a box, its edge over its outline with
/// a wash of the accent inside and its size under it. Measure draws what the pointer measures with one; each pinned
/// measurement is drawn with another, so both look alike. The readings stay 6 pt inside the display.
final class RulerDrawing {
    /// Each line's caps, across it at both ends, in points.
    static let capLength: CGFloat = 8

    private let linesHalo = CAShapeLayer()
    private let lines = CAShapeLayer()
    private let boxHalo = CAShapeLayer()
    private let boxEdge = CAShapeLayer()
    private let widthReading = ReadingCapsule()
    private let heightReading = ReadingCapsule()
    private let boxReading = ReadingCapsule()
    /// The display's size in points.
    private let size: CGSize

    /// Draws on `host`, over what it holds already, for a display `size` points large at `backingScale`.
    init(on host: CALayer, size: CGSize, backingScale: CGFloat) {
        self.size = size
        for shape in [linesHalo, boxHalo] {
            shape.strokeColor = .white
            shape.fillColor = nil
            shape.lineWidth = 3
            shape.lineCap = .square
        }
        for shape in [lines, boxEdge] {
            shape.fillColor = nil
            shape.lineWidth = 1
            shape.lineCap = .square
        }
        for reading in [widthReading, heightReading, boxReading] {
            reading.setScale(backingScale)
        }
        for sublayer in [boxHalo, boxEdge, linesHalo, lines, boxReading.layer, widthReading.layer, heightReading.layer] {
            host.addSublayer(sublayer)
        }
        hide()
    }

    /// Whether the lines show.
    var showsLines: Bool { !lines.isHidden }

    func applyAppearance(dark: Bool, contrast: Bool, accent: CGColor) {
        lines.strokeColor = accent
        boxEdge.strokeColor = accent
        // Increase Contrast doubles the accent edges, as it does the overlay's other lines.
        lines.lineWidth = contrast ? 2 : 1
        boxEdge.lineWidth = contrast ? 2 : 1
        linesHalo.lineWidth = contrast ? 4 : 3
        boxHalo.lineWidth = contrast ? 4 : 3
        // A white halo keeps the accent line on any background, the accent's own color included.
        let halo = CGColor(gray: 1, alpha: contrast ? 1 : 0.85)
        linesHalo.strokeColor = halo
        boxHalo.strokeColor = halo
        // A light wash of the accent, so the box reads as one shape over busy content.
        boxHalo.fillColor = accent.copy(alpha: 0.08)
        for reading in [widthReading, heightReading, boxReading] {
            reading.applyAppearance(dark: dark, contrast: contrast)
        }
    }

    /// Draws `marks`, or nothing; a box at `boxOpacity`, lighter while it is drawn out.
    func draw(_ marks: RulerMarks?, boxOpacity: Float = 1) {
        switch marks {
        case .lines(let across, let down):
            hideBox()
            drawLines(across: across, down: down)
        case .box(let rect, let reading):
            hideLines()
            drawBox(rect, reading: reading, opacity: boxOpacity)
        case nil:
            hide()
        }
    }

    func hide() {
        hideLines()
        hideBox()
    }

    private func hideLines() {
        for layer in [linesHalo, lines, widthReading.layer, heightReading.layer] { layer.isHidden = true }
    }

    private func hideBox() {
        for layer in [boxHalo, boxEdge, boxReading.layer] { layer.isHidden = true }
    }

    private func drawLines(across: RulerLine?, down: RulerLine?) {
        let path = Self.path(across: across, down: down)
        lines.path = path
        linesHalo.path = path
        for layer in [linesHalo, lines] { layer.isHidden = false }
        placeReadings(across: across, down: down)
    }

    /// Each length by its line: above the middle of the line across, right of the middle of the line down; on the other
    /// side where the display's edge is too close. A line left out leaves its length hidden.
    private func placeReadings(across: RulerLine?, down: RulerLine?) {
        var acrossFrame: CGRect?
        if let across {
            widthReading.text = across.reading
            let readingSize = widthReading.layer.bounds.size
            let y = Self.beside(across.at, length: readingSize.height, edge: size.height)
            let origin = clamped(CGPoint(x: (across.from + across.to) / 2 - readingSize.width / 2, y: y), size: readingSize)
            widthReading.layer.frame.origin = origin
            acrossFrame = CGRect(origin: origin, size: readingSize)
        }
        widthReading.layer.isHidden = across == nil
        if let down {
            heightReading.text = down.reading
            let readingSize = heightReading.layer.bounds.size
            let x = Self.beside(down.at, length: readingSize.width, edge: size.width)
            var origin = clamped(CGPoint(x: x, y: (down.to + down.from) / 2 - readingSize.height / 2), size: readingSize)
            // On something small both lines' middles are near the pointer: the length down steps below the line across
            // rather than overlap the length across.
            if let across, let acrossFrame, acrossFrame.insetBy(dx: -2, dy: -2).intersects(CGRect(origin: origin, size: readingSize)) {
                origin = clamped(CGPoint(x: origin.x, y: across.at - 8 - readingSize.height), size: readingSize)
            }
            heightReading.layer.frame.origin = origin
        }
        heightReading.layer.isHidden = down == nil
    }

    /// The lines, each with a cap across both ends.
    private static func path(across: RulerLine?, down: RulerLine?) -> CGPath {
        let path = CGMutablePath()
        let cap = capLength / 2
        if let across {
            path.addLines(between: [CGPoint(x: across.from, y: across.at), CGPoint(x: across.to, y: across.at)])
            path.addLines(between: [CGPoint(x: across.from, y: across.at - cap), CGPoint(x: across.from, y: across.at + cap)])
            path.addLines(between: [CGPoint(x: across.to, y: across.at - cap), CGPoint(x: across.to, y: across.at + cap)])
        }
        if let down {
            path.addLines(between: [CGPoint(x: down.at, y: down.from), CGPoint(x: down.at, y: down.to)])
            path.addLines(between: [CGPoint(x: down.at - cap, y: down.from), CGPoint(x: down.at + cap, y: down.from)])
            path.addLines(between: [CGPoint(x: down.at - cap, y: down.to), CGPoint(x: down.at + cap, y: down.to)])
        }
        return path
    }

    /// Where a reading `length` long goes beside a line at `at`: 8 pt past it, or 8 pt before it where past it would come
    /// within 6 pt of the display's far `edge`.
    private static func beside(_ at: CGFloat, length: CGFloat, edge: CGFloat) -> CGFloat {
        at + 8 + length > edge - 6 ? at - 8 - length : at + 8
    }

    private func drawBox(_ box: CGRect, reading: String, opacity: Float) {
        let path = CGPath(rect: box, transform: nil)
        boxHalo.path = path
        boxEdge.path = path
        for layer in [boxHalo, boxEdge] {
            layer.isHidden = false
            layer.opacity = opacity
        }
        boxReading.text = reading
        let readingSize = boxReading.layer.bounds.size
        var origin = CGPoint(x: box.midX - readingSize.width / 2, y: box.minY - 10 - readingSize.height)
        if origin.y < 6 { origin.y = box.maxY + 10 }
        boxReading.layer.frame.origin = clamped(origin, size: readingSize)
        boxReading.layer.isHidden = false
    }

    private func clamped(_ origin: CGPoint, size readingSize: CGSize) -> CGPoint {
        CGPoint(
            x: min(max(origin.x, 6), max(6, size.width - readingSize.width - 6)),
            y: min(max(origin.y, 6), max(6, size.height - readingSize.height - 6))
        )
    }
}

/// The measurements pinned on one display, each drawn once as the ruler drew it, in the display's points (y up): over the
/// frozen screen while Measure is open, and in the window over the live screen once it has closed. Nothing is drawn
/// again until what is pinned changes.
final class PinnedRulerLayer {
    let layer = CALayer()
    /// What is drawn, oldest first.
    private(set) var marks: [RulerMarks] = []
    private var drawings: [RulerDrawing] = []
    private var appearance: (dark: Bool, contrast: Bool, accent: CGColor)?
    private let backingScale: CGFloat

    init(size: CGSize, backingScale: CGFloat) {
        self.backingScale = backingScale
        layer.frame = CGRect(origin: .zero, size: size)
        layer.isHidden = true
    }

    /// Draws `marks` in place of what was drawn.
    func show(_ marks: [RulerMarks]) {
        guard marks != self.marks else { return }
        self.marks = marks
        withoutAnimation {
            layer.sublayers?.forEach { $0.removeFromSuperlayer() }
            drawings = marks.map { marks in
                let host = CALayer()
                host.frame = layer.bounds
                layer.addSublayer(host)
                let drawing = RulerDrawing(on: host, size: layer.bounds.size, backingScale: backingScale)
                if let appearance { drawing.applyAppearance(dark: appearance.dark, contrast: appearance.contrast, accent: appearance.accent) }
                drawing.draw(marks)
                return drawing
            }
            layer.isHidden = marks.isEmpty
        }
    }

    func applyAppearance(dark: Bool, contrast: Bool, accent: CGColor) {
        appearance = (dark, contrast, accent)
        withoutAnimation {
            for drawing in drawings { drawing.applyAppearance(dark: dark, contrast: contrast, accent: accent) }
        }
    }

    private func withoutAnimation(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}
