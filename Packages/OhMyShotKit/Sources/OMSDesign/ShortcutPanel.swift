import AppKit
import QuartzCore

/// The capture overlay's shortcut panel: the keys that work right then, a row each, the key's cap on the left and what it
/// does in a few words on the right. It is the reading capsule's kin, on its card material with its hairline and shadow,
/// the caps in the fill of a chip that is on, so it reads over any screen. Past `rowsPerColumn` rows the list runs on in
/// another column, so it stays short beside the display's edge.
///
/// Rows land at once, as readings do, and nothing in it animates on its own; whoever places it fades it in and out as a
/// whole (`fadeIn`, `fadeOut`), at once with Reduce Motion.
@MainActor
public final class ShortcutPanel {
    /// One row: what the key's cap shows ("B", "⇧", "Tab") and what the key does, in a few words.
    public struct Row: Equatable, Sendable {
        public let key: String
        public let label: String

        public init(key: String, label: String) {
            self.key = key
            self.label = label
        }
    }

    public let layer = CALayer()
    /// What the panel lists, in order.
    public private(set) var rows: [Row] = []

    /// Rows in a column before the list runs on in another.
    public static let rowsPerColumn = 10
    static let padding = CGSize(width: 10, height: 9)
    static let rowHeight: CGFloat = 22
    static let rowSpacing: CGFloat = 3
    static let capHeight: CGFloat = 20
    static let capPadding: CGFloat = 6
    static let gap: CGFloat = 8
    static let columnGap: CGFloat = 18
    /// How wide a few words may run before they are cut short with an ellipsis.
    static let longestLabel: CGFloat = 220

    private var rowLayers: [(cap: CALayer, key: CATextLayer, label: CATextLayer)] = []
    private let keyFont = Theme.Typeface.reading(size: 11, weight: .semibold)
    private let labelFont = Theme.Typeface.label(size: 12, weight: .medium)
    private var scale: CGFloat = 2
    private var ink = CGColor(gray: 0, alpha: 0.85)
    private var capFill = CGColor(gray: 0, alpha: 0.08)
    private var capEdge = CGColor(gray: 0, alpha: 0.08)
    private var capEdgeWidth: CGFloat = 0.5
    /// Nothing moves, resizes, or changes color on its own: the panel is placed as a whole, and only faded explicitly.
    private static let still: [String: any CAAction] = [
        "bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "cornerRadius": NSNull(), "shadowPath": NSNull(),
        "contents": NSNull(), "string": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull(), "borderColor": NSNull(),
        "borderWidth": NSNull(), "foregroundColor": NSNull(), "opacity": NSNull(), "sublayers": NSNull(),
    ]

    public init() {
        layer.actions = Self.still
        layer.cornerRadius = Theme.Radius.card
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: -2)
        layer.isHidden = true
        applyAppearance(dark: false, contrast: false, opaque: false)
    }

    public func setScale(_ scale: CGFloat) {
        self.scale = scale
        layer.contentsScale = scale
        for row in rowLayers {
            row.cap.contentsScale = scale
            row.key.contentsScale = scale
            row.label.contentsScale = scale
        }
    }

    /// Lists `rows`, laid out at once; the same rows again change nothing.
    public func show(_ rows: [Row]) {
        guard rows != self.rows else { return }
        self.rows = rows
        relayout()
    }

    /// The card's materials, and the caps', for the appearance: under Increase Contrast the 1 pt contrast hairline and
    /// the stronger chip fill, and under Reduce Transparency an opaque card.
    public func applyAppearance(dark: Bool, contrast: Bool, opaque: Bool) {
        let fill = Theme.Material.cardFill(dark: dark)
        layer.backgroundColor = opaque ? fill.copy(alpha: 1) : fill
        layer.borderWidth = Theme.Material.edgeWidth(contrast: contrast)
        layer.borderColor = Theme.Material.edge(dark: dark, contrast: contrast)
        ink = dark ? CGColor(gray: 1, alpha: contrast ? 1 : 0.92) : CGColor(gray: 0, alpha: contrast ? 1 : 0.85)
        capFill = Theme.ChipFill.selectedColor(dark: dark, contrast: contrast)
        capEdge = Theme.Material.edge(dark: dark, contrast: contrast)
        capEdgeWidth = Theme.Material.edgeWidth(contrast: contrast)
        for row in rowLayers { paint(row) }
    }

    /// Shows the panel where it now stands, fading in from clear over `Theme.Motion.fade`, as in a corner it has just
    /// moved to; at once with Reduce Motion, or when not `animated`.
    public func fadeIn(animated: Bool) {
        fade(from: 0, to: 1, animated: animated)
    }

    /// Takes the panel away where it stands, fading out from as it shows; it stays in place, ready to come back.
    public func fadeOut(animated: Bool) {
        fade(from: layer.presentation()?.opacity ?? layer.opacity, to: 0, animated: animated)
    }

    /// Whether the panel shows, or is fading in: not faded out.
    public var isShown: Bool { !layer.isHidden && layer.opacity > 0 }

    private func fade(from: Float, to opacity: Float, animated: Bool) {
        layer.removeAnimation(forKey: "fade")
        layer.opacity = opacity
        guard animated, from != opacity, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = opacity
        fade.duration = Theme.Motion.fade
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "fade")
    }

    /// Balanced columns of at most `rowsPerColumn` rows; in each, the caps as wide as its widest and centered, the
    /// words lined up after them.
    private func relayout() {
        while rowLayers.count < rows.count { rowLayers.append(makeRow()) }
        for (index, row) in rowLayers.enumerated() {
            let shown = index < rows.count
            row.cap.isHidden = !shown
            row.label.isHidden = !shown
        }
        guard !rows.isEmpty else {
            layer.bounds = .zero
            layer.shadowPath = nil
            return
        }
        let columns = (rows.count + Self.rowsPerColumn - 1) / Self.rowsPerColumn
        let perColumn = (rows.count + columns - 1) / columns
        let lineHeight = ceil(labelFont.ascender - labelFont.descender)
        let keyLineHeight = ceil(keyFont.ascender - keyFont.descender)
        let height = 2 * Self.padding.height + CGFloat(perColumn) * Self.rowHeight + CGFloat(perColumn - 1) * Self.rowSpacing
        var x = Self.padding.width
        for start in stride(from: 0, to: rows.count, by: perColumn) {
            let indices = start..<min(start + perColumn, rows.count)
            let keyWidths = indices.map { ceil(width(of: rows[$0].key, in: keyFont)) }
            let capWidths = keyWidths.map { max(Self.capHeight + 2, $0 + 2 * Self.capPadding) }
            let labelWidths = indices.map { min(ceil(width(of: rows[$0].label, in: labelFont)), Self.longestLabel) }
            let capColumn = capWidths.max() ?? 0
            let labelColumn = labelWidths.max() ?? 0
            for (offset, index) in indices.enumerated() {
                let row = rowLayers[index]
                let top = height - Self.padding.height - CGFloat(offset) * (Self.rowHeight + Self.rowSpacing)
                let middle = top - Self.rowHeight / 2
                row.key.string = rows[index].key
                row.label.string = rows[index].label
                row.cap.frame = CGRect(
                    x: x + (capColumn - capWidths[offset]) / 2, y: middle - Self.capHeight / 2, width: capWidths[offset], height: Self.capHeight
                )
                row.key.frame = CGRect(x: 0, y: (Self.capHeight - keyLineHeight) / 2 - 0.5, width: capWidths[offset], height: keyLineHeight)
                row.label.frame = CGRect(
                    x: x + capColumn + Self.gap, y: middle - lineHeight / 2 - 0.5, width: labelWidths[offset] + 2, height: lineHeight
                )
            }
            x += capColumn + Self.gap + labelColumn + Self.columnGap
        }
        let width = x - Self.columnGap + Self.padding.width
        layer.bounds = CGRect(x: 0, y: 0, width: ceil(width), height: ceil(height))
        layer.shadowPath = CGPath(
            roundedRect: layer.bounds, cornerWidth: Theme.Radius.card, cornerHeight: Theme.Radius.card, transform: nil
        )
    }

    private func width(of text: String, in font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    private func makeRow() -> (cap: CALayer, key: CATextLayer, label: CATextLayer) {
        let cap = CALayer()
        cap.cornerRadius = 5
        let key = CATextLayer()
        key.font = keyFont
        key.fontSize = keyFont.pointSize
        key.alignmentMode = .center
        cap.addSublayer(key)
        let label = CATextLayer()
        label.font = labelFont
        label.fontSize = labelFont.pointSize
        label.alignmentMode = .left
        label.truncationMode = .end
        for part in [cap, key, label] as [CALayer] {
            part.actions = Self.still
            part.contentsScale = scale
        }
        layer.addSublayer(cap)
        layer.addSublayer(label)
        let row = (cap: cap, key: key, label: label)
        paint(row)
        return row
    }

    private func paint(_ row: (cap: CALayer, key: CATextLayer, label: CATextLayer)) {
        row.cap.backgroundColor = capFill
        row.cap.borderColor = capEdge
        row.cap.borderWidth = capEdgeWidth
        row.key.foregroundColor = ink
        row.label.foregroundColor = ink
    }
}
