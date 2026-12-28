import AppKit
import OMSCore
import OMSDesign

/// The tool rail: a slim glass capsule of tool chips standing at the canvas's left edge. The tool in
/// hand is marked as the All-In-One bar marks its mode: a light highlight and the symbol in the accent.
///
/// Glass because the rail is small; inside it an opaque window-colored backing, so the capture never
/// shows through. With Reduce Transparency it is a solid capsule.
final class ToolRail: AnnotationToolbar {
    var onSelect: ((AnnotationTool) -> Void)?
    var onLock: ((AnnotationTool, AnnotationCanvasView.ToolLockTrigger) -> Void)?
    /// The colors 1 to 9 choose now, for the menu to list beside their keys.
    var keyedColors: (() -> [RGBA])?
    /// The canvas the menu's mark and style items go to, which is no responder of the rail's own when a chip has the keys.
    weak var markTarget: AnyObject?

    static let width: CGFloat = 42
    /// Tools in groups, separated by hairlines: pointing, drawing, words and numbers, hiding and
    /// showing, the picture itself.
    static let groups: [[AnnotationTool]] = [
        [.select],
        [.arrow, .line, .rectangle, .ellipse, .pen, .highlighter, .highlightBox],
        [.text, .counter],
        [.redact, .spotlight, .magnifier],
        [.crop, .background],
    ]

    init() {
        super.init(orientation: .vertical, selected: .arrow, label: String(localized: "Tools", bundle: .module))
        for (index, group) in Self.groups.enumerated() {
            if index > 0 {
                let divider = NSBox()
                divider.boxType = .separator
                divider.translatesAutoresizingMaskIntoConstraints = false
                divider.widthAnchor.constraint(equalToConstant: 18).isActive = true
                stack.addArrangedSubview(divider)
                if let last = stack.arrangedSubviews.dropLast().last {
                    stack.setCustomSpacing(6, after: last)
                }
                stack.setCustomSpacing(6, after: divider)
            }
            for tool in group {
                stack.addArrangedSubview(makeChip(tool))
            }
        }
        // The rail's own size from the start: laid out at 0 × 0 before its first layout, the stack could not
        // hold its 30 pt chips and AppKit logged a broken constraint for each.
        stack.frame.size = CGSize(width: Self.width, height: stack.fittingSize.height)
        updateSurface()
    }

    override var fittingSize: NSSize {
        CGSize(width: Self.width, height: stack.fittingSize.height)
    }

    func select(_ tool: AnnotationTool, locked: Bool = false) {
        selectTool(tool, locked: locked) { [weak self] in self?.onLock?($0, .accessibility) }
    }

    private func makeChip(_ tool: AnnotationTool) -> NSButton {
        let name = tool.name
        let image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: name)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        let chip = RailChip(image: image ?? NSImage(), target: self, action: #selector(clicked(_:)))
        chip.onHover = { [weak self] _ in self?.applyAppearance() }
        if tool.isPutDownAfterMark {
            chip.onDoubleClick = { [weak self] in self?.onLock?(tool, .doubleClick) }
        }
        chip.setButtonType(.onOff)
        let help = tool.help(key: shortcuts.key(for: tool.shortcut), keepsToolsInHand: toolPreferences.keepsToolsInHand)
        chip.configure(side: Self.chip, name: name, help: help)
        // The rail stands at the canvas's left edge: each tag stands to its right, over the canvas.
        chip.hoverTagEdge = .maxX
        toolChips[tool] = chip
        return chip
    }

    /// Every tool with its key, which the rail's chips show only in their hover tags: there is no menu bar to list them.
    /// After them, the keys for marks and their style, sent to the canvas, which says when each applies.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        addLockAction(to: menu)
        for (index, group) in Self.groups.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for tool in group {
                let key = shortcuts.key(for: tool.shortcut)
                let item = NSMenuItem(title: tool.name, action: #selector(chosenFromMenu(_:)), keyEquivalent: key?.character ?? "")
                item.keyEquivalentModifierMask = key?.modifiers ?? []
                item.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: nil)
                item.state = tool == selected ? .on : .off
                item.representedObject = tool.rawValue
                item.target = self
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        func key(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = []) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = markTarget
            return item
        }
        menu.addItem(key(String(localized: "Select Next Mark", bundle: .module), #selector(AnnotationCanvasView.selectNextMark(_:)), "\t"))
        menu.addItem(key(String(localized: "Select Previous Mark", bundle: .module), #selector(AnnotationCanvasView.selectPreviousMark(_:)), "\t", .shift))
        let colors = keyedColors?() ?? []
        if !colors.isEmpty {
            let submenu = NSMenu()
            for (index, color) in colors.enumerated() {
                let item = key(StyleCapsule.colorName(color), #selector(AnnotationCanvasView.chooseKeyedColor(_:)), String(index + 1))
                item.tag = index
                submenu.addItem(item)
            }
            let item = NSMenuItem(title: String(localized: "Color", bundle: .module), action: nil, keyEquivalent: "")
            item.submenu = submenu
            menu.addItem(item)
        }
        let smaller = shortcuts.key(for: .smaller), larger = shortcuts.key(for: .larger)
        menu.addItem(key(String(localized: "Smaller", bundle: .module), #selector(AnnotationCanvasView.makeSmaller(_:)), smaller?.character ?? "", smaller?.modifiers ?? []))
        menu.addItem(key(String(localized: "Larger", bundle: .module), #selector(AnnotationCanvasView.makeLarger(_:)), larger?.character ?? "", larger?.modifiers ?? []))
        return menu
    }

    @objc private func chosenFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let tool = AnnotationTool(rawValue: raw) else { return }
        select(tool)
        onSelect?(tool)
    }

    @objc private func clicked(_ sender: NSButton) {
        guard let tool = toolChips.first(where: { $0.value === sender })?.key else { return }
        // The chip toggles itself; the session decides what is selected.
        select(selected, locked: isLocked)
        onSelect?(tool)
    }
}

/// A borderless chip that knows when the pointer is over it, for its hover highlight, and names itself in a hover tag.
final class RailChip: HoverTagButton {
    var onHover: ((Bool) -> Void)?
    /// Fired on a double-click without firing a second single-click action (for locking single-shot tools).
    var onDoubleClick: (() -> Void)?
    private(set) var isHovered = false
    /// Whether the chip answers the pointer in a window that is not key, its hover and its first click, for a toolbar
    /// that never takes the keyboard.
    var answersInInactiveWindow = false

    func configure(side: CGFloat, name: String, help: String, labeled: Bool = false) {
        isBordered = false
        var width = side
        if labeled {
            let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            self.font = font
            title = name
            imagePosition = .imageLeading
            imageHugsTitle = true
            tagsTitle = true
            width = ceil((name as NSString).size(withAttributes: [.font: font]).width + (image?.size.width ?? 0)) + 26
        } else {
            imagePosition = .imageOnly
        }
        contentTintColor = .labelColor
        wantsLayer = true
        layer?.cornerRadius = side / 2
        toolTip = help
        setAccessibilityLabel(name)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true
    }

    func updateLockAction(for tool: AnnotationTool, locked: Bool, onLock: @escaping (AnnotationTool) -> Void) {
        guard tool.isPutDownAfterMark else { return }
        setAccessibilityValue(locked ? String(localized: "Locked", bundle: .module) : nil)
        let name = locked ? String(localized: "Unlock Tool", bundle: .module) : String(localized: "Lock Tool", bundle: .module)
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: name) {
            onLock(tool)
            return true
        }])
    }

    /// No padding around the frame, as a button otherwise keeps for its bezel: the layer's fill covers
    /// the frame, and it must be the square the constraints give, for a round chip.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override class var cellClass: AnyClass? {
        get { CenteredImageCell.self }
        set {}
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        let active: NSTrackingArea.Options = answersInInactiveWindow ? .activeAlways : .activeInKeyWindow
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, active, .inVisibleRect], owner: self))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        answersInInactiveWindow || super.acceptsFirstMouse(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let onDoubleClick {
            HoverTag.shared.withdraw(from: self)
            onDoubleClick()
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        onHover?(false)
    }
}
