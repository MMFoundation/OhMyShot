import AppKit
import OMSCore
import OMSDesign
import QuartzCore

/// The toolbar's panel: borderless and clear, over the canvases, on every Space and over full-screen apps, and never
/// key, so the canvas under the pointer keeps the keyboard. It can be dragged aside by its background.
@MainActor
class ScreenCanvasToolbarPanel: NSPanel, ScreenCanvasToolbarFrameSource {
    let note = ScreenCanvasToolbarNote()

    init(bar: ScreenCanvasToolbarView) {
        let size = bar.fittingSize
        let room = ScreenCanvasToolbarView.shadowRoom
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: size.width + room * 2, height: size.height + room * 2),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        // The capsule casts its own shadow, in the room around it: a window's shadow would be drawn around the room.
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        animationBehavior = .none
        bar.frame = CGRect(origin: .zero, size: frame.size)
        contentView = bar
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The capsule on screen, without the room around it for its shadow.
    var capsuleFrame: CGRect {
        frame.insetBy(dx: ScreenCanvasToolbarView.shadowRoom, dy: ScreenCanvasToolbarView.shadowRoom)
    }

    func avoidOverlap(with otherCapsuleFrame: ScreenCanvasToolbarFrame) {
        let currentCapsuleFrame = ScreenCanvasToolbarFrame(from: self)
        let target = ScreenCanvasToolbarPlacement.avoidingOverlap(
            frame: currentCapsuleFrame, occupied: otherCapsuleFrame
        )
        guard target.rect.origin != currentCapsuleFrame.rect.origin else { return }
        setFrameOrigin(CGPoint(
            x: frame.minX + target.rect.minX - currentCapsuleFrame.rect.minX,
            y: frame.minY + target.rect.minY - currentCapsuleFrame.rect.minY
        ))
    }

    /// At the top of `screen`, centered, the capsule 12 pt under the menu bar.
    func place(on screen: NSScreen) {
        let area = screen.visibleFrame
        let room = ScreenCanvasToolbarView.shadowRoom
        setFrameOrigin(CGPoint(x: (area.midX - frame.width / 2).rounded(), y: (area.maxY - 12 + room - frame.height).rounded()))
    }

    /// Placed on `screen` and faded in; at once under Reduce Motion.
    func show(on screen: NSScreen) {
        place(on: screen)
        let fades = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        alphaValue = fades ? 0 : 1
        orderFrontRegardless()
        guard fades else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Theme.Motion.fade
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    func showNote(_ text: String?, for bar: ScreenCanvasToolbarView) {
        if let text {
            note.show(text, beside: self) { [weak self] in self?.capsuleFrame ?? .zero }
        } else {
            note.hide()
        }
        bar.hoverTagGap = note.hoverTagGap
    }

    override func orderOut(_ sender: Any?) {
        note.hide()
        super.orderOut(sender)
    }

    func resize(toFit bar: ScreenCanvasToolbarView) {
        let room = ScreenCanvasToolbarView.shadowRoom
        let target = CGSize(width: bar.fittingSize.width + room * 2, height: bar.fittingSize.height + room * 2)
        guard frame.size != target else { return }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        setFrame(CGRect(
            x: (center.x - target.width / 2).rounded(),
            y: (center.y - target.height / 2).rounded(),
            width: target.width,
            height: target.height
        ), display: true)
        bar.frame = CGRect(origin: .zero, size: frame.size)
        bar.needsLayout = true
    }
}

/// Glass capsule shared by the two screen canvases. Subclasses install their controls before the first measurement.
@MainActor
class ScreenCanvasToolbarView: NSView {
    /// Room around the capsule for its shadow.
    static let shadowRoom: CGFloat = 24
    private static let height: CGFloat = 42
    private static let inset: CGFloat = 6
    private static let chip: CGFloat = 30
    private static let inkChip: CGFloat = 24

    private var container = NSView()
    private let backing = NSView()
    /// The capsule's hairline, drawn inside the backing as the recording bar's is.
    private let rim = CAShapeLayer()
    let stack = NSStackView()
    private var displayOptions: (any NSObjectProtocol)?

    private(set) var inkChips: [RailChip] = []

    var hoverTagGap: CGFloat = 12 {
        didSet {
            guard hoverTagGap != oldValue else { return }
            for case let chip as RailChip in stack.arrangedSubviews { chip.hoverTagGap = hoverTagGap }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = .black
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -3)

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 2
        stack.detachesHiddenViews = true
        stack.edgeInsets = NSEdgeInsets(top: Self.inset, left: Self.inset, bottom: Self.inset, right: Self.inset)
    }

    func finishSetup(label: String) {
        // The stack's own size from the start: laid out at 0 × 0 before its first layout, it could not hold its
        // chips, and AppKit would log a broken constraint for each.
        stack.frame.size = CGSize(width: stack.fittingSize.width, height: Self.height)

        backing.wantsLayer = true
        backing.addSubview(stack)
        rim.fillColor = nil
        backing.layer?.addSublayer(rim)
        installContainer()
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(label)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        if let displayOptions { NSWorkspace.shared.notificationCenter.removeObserver(displayOptions) }
    }

    override var fittingSize: NSSize {
        NSSize(width: stack.fittingSize.width, height: Self.height)
    }

    override func layout() {
        super.layout()
        layoutToolbarCapsule(container: container, backing: backing, stack: stack, rim: rim)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rim.contentsScale = window?.backingScaleFactor ?? 2
    }

    /// Glass, or a solid capsule with Reduce Transparency; swapped when the setting changes while drawing.
    private func installContainer() {
        installToolbarCapsule(container: &container, backing: backing)
    }

    /// Reduce Transparency and Increase Contrast switched while drawing take effect at once.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let displayOptions { NSWorkspace.shared.notificationCenter.removeObserver(displayOptions) }
        displayOptions = nil
        guard window != nil else { return }
        displayOptions = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.installContainer()
                self?.refresh()
            }
        }
    }

    struct Palette {
        let on: CGColor
        let hover: CGColor
        let accent: CGColor
        let contrast: Bool
    }

    final func refresh() {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let dark = effectiveAppearance.isDark
        var accent = NSColor.controlAccentColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            backing.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            rim.lineWidth = contrast ? 1 : 0.5
            rim.strokeColor = contrast
                ? (dark ? CGColor(gray: 1, alpha: 0.5) : CGColor(gray: 0, alpha: 0.35))
                : NSColor.separatorColor.cgColor
            accent = NSColor.controlAccentColor.cgColor
        }
        refreshChips(fills: Palette(
            on: Theme.ChipFill.selectedColor(dark: dark, contrast: contrast),
            hover: Theme.ChipFill.hoverColor(dark: dark, contrast: contrast),
            accent: accent, contrast: contrast
        ))
    }

    func refreshChips(fills: Palette) {}

    /// A chip that is on takes the selected fill under an accent symbol; one that is off, the hover fill under the
    /// pointer; one that cannot act now, the tertiary ink and no fill.
    func paint(_ chip: RailChip?, fills: Palette, on: Bool = false, enabled: Bool = true) {
        guard let chip else { return }
        chip.isEnabled = enabled
        chip.state = on ? .on : .off
        chip.contentTintColor = !enabled ? .tertiaryLabelColor : on ? .controlAccentColor : .labelColor
        chip.layer?.backgroundColor = on ? fills.on : enabled && chip.isHovered ? fills.hover : .clear
    }

    func paintClickThrough(_ chip: RailChip?, fills: Palette, on: Bool, resumeHelp: String) {
        guard let chip else { return }
        paint(chip, fills: fills, on: on)
        chip.layer?.borderWidth = on ? (fills.contrast ? 2 : 1.5) : 0
        chip.layer?.borderColor = on ? fills.accent : nil
        chip.toolTip = on ? resumeHelp : ScreenCanvasToolbarNote.clickThroughHelp
        chip.setAccessibilityValue(on ? String(localized: "On", bundle: .module) : String(localized: "Off", bundle: .module))
    }

    func makeChip(image: NSImage, name: String, help: String, action: Selector, side: CGFloat = ScreenCanvasToolbarView.chip) -> RailChip {
        let chip = RailChip(image: image, target: self, action: action)
        chip.answersInInactiveWindow = true
        chip.onHover = { [weak self] _ in self?.refresh() }
        chip.configure(side: side, name: name, help: help)
        return chip
    }

    func makeChip(symbol: String, name: String, help: String, action: Selector) -> RailChip {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        return makeChip(image: image ?? NSImage(), name: name, help: help, action: action)
    }

    func addInks(_ colors: [RGBA], action: Selector) {
        for color in colors {
            let name = StyleCapsule.colorName(color)
            let chip = makeChip(
                image: StyleCapsule.dot(color, selected: false), name: name, help: name, action: action, side: Self.inkChip
            )
            inkChips.append(chip)
            stack.addArrangedSubview(chip)
        }
    }

    func paintInks(_ colors: [RGBA], selected: RGBA) {
        for (ink, chip) in zip(colors, inkChips) {
            let chosen = ink == selected
            chip.image = StyleCapsule.dot(ink, selected: chosen)
            chip.setAccessibilityValue(chosen ? String(localized: "Selected", bundle: .module) : nil)
        }
    }

    func makeLineWidthChip(name: String, diameter: CGFloat, action: Selector) -> RailChip {
        let chip = makeChip(
            image: StyleCapsule.sizeDot(diameter: diameter), name: String(localized: "Line Width", bundle: .module),
            help: "\(name) ([ / ])", action: action
        )
        chip.setButtonType(.momentaryChange)
        return chip
    }

    func makeLineWidthMenu(choices: [(name: String, rawValue: String)], selected: String, action: Selector) -> NSMenu {
        let menu = NSMenu()
        for width in choices {
            let item = NSMenuItem(title: width.name, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = width.rawValue
            item.state = width.rawValue == selected ? .on : .off
            menu.addItem(item)
        }
        return menu
    }
}
