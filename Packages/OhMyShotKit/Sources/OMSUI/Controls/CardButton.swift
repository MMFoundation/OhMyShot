import AppKit
import OMSCore
import OMSDesign

/// Buttons for the app's floating panels, drawn by hand. AppKit draws its own controls dimmed in windows
/// that are not key, and the floating panels (Quick Access, the text result) never become key, so
/// standard buttons would always look disabled there.
final class CardButton: NSControl {
    enum Style {
        /// A white capsule with a symbol and a label, over a picture.
        case pill
        /// A small circle with a symbol, over a picture's corner: dark and see-through unless `isLight` and `isSolid` say.
        case round
        /// A tinted capsule with a symbol and a label, on a card.
        case chip
        /// A tinted circle with a symbol, on a card.
        case chipIcon
        /// A clear circle with a symbol, in a glass bar: filled only under the pointer or a press.
        case barIcon
    }

    var title: String {
        didSet {
            guard title != oldValue else { return }
            setAccessibilityLabel(title)
            HoverTag.shared.withdraw(from: self)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    /// What a capsule reads in place of `title`, when that is too long for one. `title` still names the button.
    var shortTitle: String? {
        didSet {
            guard shortTitle != oldValue else { return }
            needsDisplay = true
        }
    }

    var symbolName: String {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    /// What the button stands on, filled under it: over text, so the letters it covers don't show through.
    var backdrop: NSColor? {
        didSet { needsDisplay = true }
    }

    /// The symbol's ink, in place of the label color (a bar's Stop in red).
    var symbolTint: NSColor? {
        didSet { needsDisplay = true }
    }

    /// A bar's chip that is on: the bar's selected fill under an accent symbol, as the recording bar's chips that are
    /// on have (Resume while recording is paused).
    var isSelected = false {
        didSet { needsDisplay = true }
    }

    /// Which side of the button its hover tag stands on: below it, unless it stands in a column of buttons.
    var hoverTagEdge: NSRectEdge = .minY

    /// A pill's width: a little narrower on a small card, which has less room around it.
    var pillWidth: CGFloat = 112 {
        didSet {
            guard pillWidth != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    /// How large a pill or a round button and what is in it are, against the standard ones; a pill's own size is set apart.
    var scale: CGFloat = 1 {
        didSet {
            guard scale != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    /// A round button with a black symbol on white, rather than white on black.
    var isLight = false {
        didSet { if isLight != oldValue { lookChanged() } }
    }

    /// A round button that hides the picture under it.
    var isSolid = false {
        didSet { if isSolid != oldValue { lookChanged() } }
    }

    private func lookChanged() {
        updateLift()
        needsLayout = true
        needsDisplay = true
    }

    /// A round button's shade, from black to white, and how much of the picture it hides.
    static func roundFill(light: Bool, solid: Bool, hovering: Bool, pressed: Bool = false) -> (white: CGFloat, alpha: CGFloat) {
        if solid {
            return (light ? (pressed ? 0.78 : hovering ? 0.88 : 1) : (pressed ? 0.34 : hovering ? 0.22 : 0.08), 1)
        }
        return (light ? 1 : 0, (light ? 0.15 : 0) + (pressed ? 0.72 : hovering ? 0.62 : 0.5))
    }

    /// A pill's height: slightly shorter on a compact short card so the picture around it stays reachable.
    var pillHeight: CGFloat = 30 {
        didSet {
            guard pillHeight != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    var style: Style {
        didSet {
            guard style != oldValue else { return }
            HoverTag.shared.withdraw(from: self)
            updateLift()
            invalidateIntrinsicContentSize()
            needsLayout = true
            needsDisplay = true
        }
    }
    private var pressed = false {
        didSet { needsDisplay = true }
    }
    private var hovering = false {
        didSet { needsDisplay = true }
    }

    init(style: Style, title: String, symbolName: String) {
        self.style = style
        self.title = title
        self.symbolName = symbolName
        super.init(frame: .zero)
        setFrameSize(intrinsicContentSize)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        updateLift()
    }

    private var isLifted: Bool { style == .pill || (style == .round && (isLight || isSolid)) }

    /// A soft lift, so a capsule, or a white or solid circle, holds its edge on pictures of its own shade.
    private func updateLift() {
        if isLifted {
            wantsLayer = true
            layer?.shadowColor = .black
            layer?.shadowOpacity = style == .pill ? 0.18 : 0.35
            layer?.shadowRadius = 4
            layer?.shadowOffset = CGSize(width: 0, height: -1)
        } else {
            layer?.shadowOpacity = 0
            layer?.shadowPath = nil
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        if isLifted {
            layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: bounds.height / 2, cornerHeight: bounds.height / 2, transform: nil)
        }
    }

    override var intrinsicContentSize: NSSize {
        switch style {
        case .pill:
            NSSize(width: pillWidth, height: pillHeight)
        case .round, .chipIcon:
            NSSize(width: (24 * scale).rounded(), height: (24 * scale).rounded())
        case .barIcon:
            NSSize(width: 30, height: 30)
        case .chip:
            NSSize(width: ceil((symbol(ink: .labelColor)?.size.width ?? 0) + 5 + label(ink: .labelColor).size().width + 22), height: 26)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Keys

    /// Reached with Tab when Full Keyboard Access is on, as standard buttons are, in a panel that takes the
    /// keys (the color card opened from the keyboard); Space or Return presses it.
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49, 36, 76: sendAction(action, to: target)
        default: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let dark = effectiveAppearance.isDark
        let radius = bounds.height / 2
        if let backdrop {
            backdrop.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        let ink: NSColor
        switch style {
        case .pill:
            // Opaque, so text in the capture never shows through the label.
            NSColor(white: pressed ? Theme.ActionWhite.pressed : hovering ? Theme.ActionWhite.hover : Theme.ActionWhite.fill, alpha: 1).setFill()
            ink = NSColor(white: Theme.ActionWhite.ink, alpha: 1)
        case .round:
            let fill = Self.roundFill(light: isLight, solid: isSolid, hovering: hovering, pressed: pressed)
            NSColor(white: fill.white, alpha: fill.alpha).setFill()
            ink = isLight ? .black : .white
        case .chip, .chipIcon:
            let strength: CGFloat = pressed ? 2.6 : hovering ? 1.7 : 1
            NSColor(white: dark ? 1 : 0, alpha: (dark ? 0.1 : 0.06) * strength).setFill()
            ink = .labelColor
        case .barIcon:
            // The bar's own hover and pressed fills, or its selected fill (a press adds the hover fill to it), at the
            // chip fills' Increase Contrast steps as every bar's chips are.
            let hoverFill = Theme.ChipFill.hover(dark: dark, contrast: increaseContrast)
            let selectedFill = Theme.ChipFill.selected(dark: dark, contrast: increaseContrast)
            let fill = isSelected ? selectedFill + (pressed ? hoverFill : 0) : hoverFill * (pressed ? 2 : hovering ? 1 : 0)
            NSColor(white: dark ? 1 : 0, alpha: fill).setFill()
            ink = isSelected ? .controlAccentColor : .labelColor
        }
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        if increaseContrast {
            let edge: NSColor = switch style {
            case .pill: NSColor(white: 0, alpha: Theme.ActionWhite.contrastEdge)
            case .round: NSColor(white: isLight ? 0 : 1, alpha: 0.7)
            case .chip, .chipIcon: dark ? NSColor(white: 1, alpha: 0.5) : NSColor(white: 0, alpha: 0.35)
            case .barIcon: .clear
            }
            edge.setStroke()
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
            outline.lineWidth = 1
            outline.stroke()
        }

        drawContent(ink: ink)
    }

    private func drawContent(ink: NSColor) {
        let image = symbol(ink: symbolTint ?? ink)
        let symbolSize = image?.size ?? .zero
        switch style {
        case .round, .chipIcon, .barIcon:
            image?.draw(in: CGRect(x: bounds.midX - symbolSize.width / 2, y: bounds.midY - symbolSize.height / 2, width: symbolSize.width, height: symbolSize.height))
        case .pill, .chip:
            let spacing: CGFloat = style == .pill ? 6 * scale : 5
            // A capsule too narrow for its label sets it smaller, then cuts it short.
            let room = style == .pill ? max(0, bounds.width - 12 * scale - symbolSize.width - spacing) : .greatestFiniteMagnitude
            var text = label(ink: ink)
            if text.size().width > room { text = label(ink: ink, size: max(11, (13 * scale * room / text.size().width).rounded(.down))) }
            let textSize = CGSize(width: min(text.size().width, room), height: text.size().height)
            var x = bounds.midX - (symbolSize.width + spacing + textSize.width) / 2
            image?.draw(in: CGRect(x: x, y: bounds.midY - symbolSize.height / 2, width: symbolSize.width, height: symbolSize.height))
            x += symbolSize.width + spacing
            // A hair over the measured width, so a label that fits is never cut.
            text.draw(in: CGRect(x: x, y: bounds.midY - textSize.height / 2, width: ceil(textSize.width) + 1, height: ceil(textSize.height)))
        }
    }

    private func symbol(ink: NSColor) -> NSImage? {
        let size: CGFloat = switch style {
        case .pill: 12
        case .round: 10.5
        case .chip: 11
        case .chipIcon: 9.5
        case .barIcon: 14
        }
        let weight: NSFont.Weight = switch style {
        case .chip: .semibold
        case .barIcon: .medium
        default: .bold
        }
        return NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size * scale, weight: weight).applying(.init(paletteColors: [ink])))
    }

    private func label(ink: NSColor, size: CGFloat? = nil) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: style == .pill ? shortTitle ?? title : title, attributes: [
            .font: style == .pill
                ? Theme.Typeface.label(size: size ?? 13 * scale, weight: .semibold)
                : Theme.Typeface.label(size: 12, weight: .medium),
            .foregroundColor: ink,
            .paragraphStyle: paragraph,
        ])
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    /// A symbol alone names itself in a hover tag a moment after the pointer rests on it: the system's tooltip
    /// comes late, and not at all over a panel of an app that is not active, as these panels' app rarely is.
    private var showsHoverTag: Bool {
        style == .round || style == .chipIcon || style == .barIcon
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        if showsHoverTag { HoverTag.shared.schedule(title, for: self, edge: hoverTagEdge, gap: 8) }
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        HoverTag.shared.withdraw(from: self)
    }

    override func viewDidHide() {
        super.viewDidHide()
        hovering = false
        pressed = false
        HoverTag.shared.withdraw(from: self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        HoverTag.shared.withdraw(from: self)
    }

    override func mouseDown(with event: NSEvent) {
        HoverTag.shared.withdraw(from: self)
        trackButtonPress { pressed = $0 }
    }

    override func accessibilityPerformPress() -> Bool {
        sendAction(action, to: target)
    }
}

extension NSControl {
    /// Dragging out cancels the press unless the pointer returns before release.
    func trackButtonPress(_ setPressed: (Bool) -> Void) {
        NSApp.preventWindowOrdering()
        let clicked = Self.trackRelease(setPressed) {
            guard let event = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else { return nil }
            return (bounds.contains(convert(event.locationInWindow, from: nil)), event.type == .leftMouseUp)
        }
        if clicked { sendAction(action, to: target) }
    }

    static func trackRelease(_ setPressed: (Bool) -> Void, next: () -> (inside: Bool, released: Bool)?) -> Bool {
        setPressed(true)
        defer { setPressed(false) }
        while let event = next() {
            if event.released { return event.inside }
            setPressed(event.inside)
        }
        return false
    }
}
