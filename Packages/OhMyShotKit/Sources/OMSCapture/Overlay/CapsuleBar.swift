import AppKit
import OMSCore
import OMSDesign

/// A small capsule of chips over the screen, built as the All-In-One and recording bars are: glass because it
/// is small, an opaque window-colored backing inside so the screen never shows through its symbols, a solid
/// capsule with Reduce Transparency, chips concentric with the capsule that fill under the pointer, and a
/// hairline that Increase Contrast firms up.
class CapsuleBar: NSView {
    static let inset: CGFloat = 6
    static let chip: CGFloat = 30

    private let container: NSView
    private let backing = NSView()
    private let stack = NSStackView()
    private var chips: [BarButton] = []
    private var hovered: BarButton?
    /// Chips shown as on: the selected fill.
    private var on: Set<ObjectIdentifier> = []

    init() {
        container = GlassSurface.makeContainer()
        super.init(frame: .zero)
        CapsuleBar.installShell(on: self, container: container)
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: Self.inset, left: Self.inset, bottom: Self.inset, right: Self.inset)
        // Room for the chips a subclass adds before the bar is first placed (`rearrange`); layout fits it.
        stack.makeRoom()
        GlassSurface.install(content: stack, backing: backing, in: container)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        stack.fittingSize
    }

    /// The bar's row as it stands, chips, dividers, and other controls, for tests.
    var arrangedViews: [NSView] { stack.arrangedSubviews }

    override func layout() {
        super.layout()
        CapsuleBar.layoutShell(on: self, container: container, backing: backing, stack: stack)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    /// A chip: a symbol, a title, or both (symbol leading), that calls `action` on `target`.
    func addChip(symbol: String?, title: String?, help: String, target: AnyObject?, action: Selector) -> BarButton {
        let image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: title == nil ? help : nil) }?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        let button = BarButton(title: "", image: image ?? NSImage(), target: target, action: action)
        button.configureChip { [weak self] button, inside in
            guard let self else { return }
            if inside { hovered = button } else if hovered === button { hovered = nil }
            applyAppearance()
        }
        if let title {
            button.imagePosition = symbol == nil ? .noImage : .imageLeading
            button.imageHugsTitle = true
            // The All-In-One bar's padding, so the highlight does not end at the title's last letter.
            button.horizontalPadding = 11
            setTitle(title, of: button)
        } else {
            button.imagePosition = .imageOnly
            button.widthAnchor.constraint(equalToConstant: Self.chip).isActive = true
        }
        button.toolTip = help
        button.setAccessibilityHelp(help)
        addView(button)
        chips.append(button)
        applyAppearance()
        return button
    }

    /// A chip's title in the bar's type; `emphasized` for the one that goes ahead.
    func setTitle(_ title: String, of button: BarButton, emphasized: Bool = false) {
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: Theme.Typeface.label(size: 12, weight: emphasized ? .semibold : .medium),
            .foregroundColor: NSColor.labelColor,
        ])
        button.setAccessibilityLabel(title)
    }

    /// Any other control in the bar's row (All-In-One's size fields), 2 pt from what comes before it.
    func addView(_ view: NSView) {
        if let last = stack.arrangedSubviews.last, !(last is NSBox) { stack.setCustomSpacing(2, after: last) }
        stack.addArrangedSubview(view)
    }

    /// The room after `view`, in place of the 2 pt between chips.
    func setSpacing(_ spacing: CGFloat, after view: NSView) {
        stack.setCustomSpacing(spacing, after: view)
    }

    func addDivider() {
        Self.addDivider(to: stack)
    }

    static func addDivider(to stack: NSStackView) {
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 18).isActive = true
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(6, after: last) }
        stack.addArrangedSubview(divider)
        stack.setCustomSpacing(6, after: divider)
    }

    /// Shows `button` as on or off, as a choice in hand is: the selected fill and an accent symbol.
    func setOn(_ isOn: Bool, _ button: BarButton) {
        if isOn { on.insert(ObjectIdentifier(button)) } else { on.remove(ObjectIdentifier(button)) }
        button.state = isOn ? .on : .off
        button.contentTintColor = isOn ? .controlAccentColor : .labelColor
        applyAppearance()
    }

    /// Layer colors are fixed values, resolved for this view's appearance and again when it changes;
    /// Increase Contrast doubles the chip fills and firms up the hairline.
    private func applyAppearance() {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let (selected, hover) = CapsuleBar.paintShell(on: self, container: container, backing: backing, contrast: contrast)
            var fillsAll = false
            #if DEBUG
            fillsAll = debugFillsAll
            #endif
            for chip in chips {
                chip.layer?.backgroundColor = on.contains(ObjectIdentifier(chip)) ? selected
                    : (chip === hovered || fillsAll) && chip.isEnabled ? hover : .clear
            }
        }
    }

    // MARK: Capsule shared with the capture mode and recording bars

    static func installShell(on bar: NSView, container: NSView) {
        bar.wantsLayer = true
        bar.layer?.masksToBounds = false
        bar.layer?.borderWidth = 0.5
        bar.layer?.shadowColor = .black
        bar.layer?.shadowOpacity = 0.16
        bar.layer?.shadowRadius = 10
        bar.layer?.shadowOffset = CGSize(width: 0, height: -3)
        bar.addSubview(container)
    }

    static func layoutShell(on bar: NSView, container: NSView, backing: NSView, stack: NSStackView) {
        let radius = bar.bounds.height / 2
        container.frame = bar.bounds
        GlassSurface.layout(container: container, backing: backing, cornerRadius: radius)
        stack.place(in: GlassSurface.contentBounds(of: container, backing: backing))
        bar.layer?.cornerRadius = radius
        bar.layer?.shadowPath = CGPath(roundedRect: bar.bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// The hairline keeps the capsule's edge on white pages, where the glass alone fades out. Increase Contrast
    /// firms it up and doubles the chip fills. Resolve the colors in the bar's drawing appearance.
    static func paintShell(on bar: NSView, container: NSView, backing: NSView, contrast: Bool) -> (selected: CGColor, hover: CGColor) {
        GlassSurface.setBackgroundColor(NSColor.windowBackgroundColor.cgColor, container: container, backing: backing)
        let dark = bar.effectiveAppearance.isDark
        bar.layer?.borderWidth = contrast ? 1 : 0.5
        bar.layer?.borderColor = contrast
            ? (dark ? CGColor(gray: 1, alpha: 0.5) : CGColor(gray: 0, alpha: 0.35))
            : NSColor.separatorColor.cgColor
        return chipFills(dark: dark, increasedContrast: contrast)
    }

    /// The fill of a chip that is on, and of one under the pointer: the design's chip fills, which every capsule bar's
    /// chips take, and All-In-One's size fields as its chips do.
    static func chipFills(dark: Bool, increasedContrast: Bool) -> (selected: CGColor, hover: CGColor) {
        (Theme.ChipFill.selectedColor(dark: dark, contrast: increasedContrast), Theme.ChipFill.hoverColor(dark: dark, contrast: increasedContrast))
    }

    #if DEBUG
    /// Every chip in the hover fill, for renders that check how the symbols sit in their fills.
    var debugFillsAll = false {
        didSet { applyAppearance() }
    }
    #endif
}
