import AppKit
import OMSCore
import OMSDesign

/// The toolbar of in-place annotation: a small glass capsule beside the selection, in the manner of the
/// All-In-One bar, holding the drawing tools, Undo and Redo, and what to do with the marked selection.
///
/// Glass because it is small, with an opaque window-colored backing inside so the frozen screen never
/// shows through its symbols; a solid capsule with Reduce Transparency.
final class InPlaceToolbar: AnnotationToolbar {
    enum Action: CaseIterable {
        case undo
        case redo
        case background
        case moveControls
        case openInEditor
        case save
        case pin
        case upload
        case cancel
        case copy
    }

    var onTool: ((AnnotationTool) -> Void)?
    var onLockTool: ((AnnotationTool, AnnotationCanvasView.ToolLockTrigger) -> Void)?
    var onAction: ((Action) -> Void)?

    /// The rail's tools that in-place annotation offers, grouped and ordered as the editor's rail has them:
    /// pointing, drawing, words and numbers, hiding and showing. The picture's own group drops out.
    static let toolGroups: [[AnnotationTool]] = ToolRail.groups.map { $0.filter(\.isOfferedInPlace) }.filter { !$0.isEmpty }

    static let height: CGFloat = 42
    static let backgroundKey = EditorKey("b", modifiers: [.command, .shift])
    /// Only drawing and editing tools scroll. The destination group and both finish buttons are fixed.
    let toolsViewport = NSScrollView()
    private let tools = NSStackView()
    private let strip = NSStackView()
    private lazy var earlier = scrollButton(forward: false)
    private lazy var later = scrollButton(forward: true)
    private lazy var toolsWidth = strip.widthAnchor.constraint(equalToConstant: 1)
    private lazy var toolsHeight = toolsViewport.heightAnchor.constraint(equalToConstant: Self.chip)
    private var pendingToolReveal = true
    private var lastFit: (width: CGFloat, natural: CGSize, scale: CGFloat)?
    private(set) var movesToTop = true
    private var actionChips: [Action: RailChip] = [:]
    private let backgroundName: String?
    var appliesBackground = true {
        didSet { applyAppearance() }
    }
    var offersBackground: Bool {
        get { actionChips[.background]?.isHidden == false }
        set {
            guard let chip = actionChips[.background], chip.isHidden == newValue else { return }
            chip.isHidden = !newValue
            lastFit = nil
            showKeys()
        }
    }

    var hasSelectChip: Bool { toolChips[.select] != nil }
    /// The actions on the bar, in their order, for tests.
    var shownActions: [Action] {
        (tools.arrangedSubviews + stack.arrangedSubviews).compactMap { view in
            actionChips.first { $0.value === view && !$0.value.isHidden }?.key
        }
    }
    var selectedTool: AnnotationTool? { selected }

    var canUndo = false {
        didSet { if canUndo != oldValue { applyAppearance() } }
    }
    var canRedo = false {
        didSet { if canRedo != oldValue { applyAppearance() } }
    }

    /// - Parameters:
    ///   - offersPin: whether Pin stands after Save.
    ///   - offersUpload: whether Upload stands after it, which it does only while a destination is set up.
    init(offersPin: Bool = false, offersUpload: Bool = false, backgroundName: String? = nil) {
        self.backgroundName = backgroundName
        super.init(orientation: .horizontal, selected: .select, label: String(localized: "Mark Up", bundle: .module))
        stack.alignment = .centerY
        tools.orientation = .horizontal
        tools.alignment = .centerY
        tools.spacing = stack.spacing
        for group in Self.toolGroups {
            if !tools.arrangedSubviews.isEmpty { tools.addCapsuleDivider() }
            for tool in group { tools.addArrangedSubview(makeToolChip(tool)) }
        }
        tools.addCapsuleDivider()
        for action in [Action.undo, .redo] { tools.addArrangedSubview(makeActionChip(action)) }
        if backgroundName != nil { tools.addArrangedSubview(makeActionChip(.background)) }
        tools.frame.size = tools.fittingSize
        toolsViewport.drawsBackground = false
        toolsViewport.borderType = .noBorder
        toolsViewport.translatesAutoresizingMaskIntoConstraints = false
        toolsViewport.documentView = tools
        strip.orientation = .horizontal
        strip.alignment = .centerY
        strip.spacing = 0
        strip.addArrangedSubview(earlier)
        strip.addArrangedSubview(toolsViewport)
        strip.addArrangedSubview(later)
        earlier.isHidden = true
        later.isHidden = true
        toolsViewport.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateScrollButtons), name: NSView.boundsDidChangeNotification,
                                               object: toolsViewport.contentView)
        toolsWidth.constant = tools.frame.width
        NSLayoutConstraint.activate([toolsWidth, toolsHeight])
        stack.addArrangedSubview(strip)
        stack.addCapsuleDivider()
        var finishing: [Action] = [.moveControls, .openInEditor, .save]
        if offersPin { finishing.append(.pin) }
        if offersUpload { finishing.append(.upload) }
        for action in finishing { stack.addArrangedSubview(makeActionChip(action)) }
        stack.addCapsuleDivider()
        for action in [Action.cancel, .copy] { stack.addArrangedSubview(makeActionChip(action)) }
        updateSurface()
    }

    override var fittingSize: NSSize {
        CGSize(width: stack.fittingSize.width, height: Self.height + toolsHeight.constant - Self.chip)
    }

    /// Reserve the actual localized button widths before sizing the scrollable part.
    func fit(within width: CGFloat) {
        let natural = tools.fittingSize
        let scale = window?.backingScaleFactor ?? 0
        guard lastFit?.width != width || lastFit?.natural != natural || lastFit?.scale != scale else { return }
        lastFit = (width, natural, scale)
        let fixed = stack.fittingSize.width - toolsWidth.constant
        let available = max(Self.chip, floor(width - fixed))
        let scrolls = natural.width > available
        let arrows = scrolls && available >= 2 * CapsuleChip.side + Self.chip
        if earlier.isHidden == arrows {
            earlier.isHidden = !arrows
            later.isHidden = !arrows
        }
        let style: NSScroller.Style = arrows ? .overlay : .legacy
        if toolsViewport.scrollerStyle != style { toolsViewport.scrollerStyle = style }
        if tools.frame.size != natural { tools.frame.size = natural }
        var stripWidth = min(natural.width, available)
        if arrows {
            // End the initial page at a button boundary, never in the middle of a glyph.
            tools.layoutSubtreeIfNeeded()
            let limit = available - 2 * CapsuleChip.side
            if let last = tools.arrangedSubviews.last(where: { $0 is RailChip && !$0.isHidden && $0.frame.maxX <= limit }) {
                stripWidth = max(Self.chip, last.frame.maxX) + 2 * CapsuleChip.side
            }
        }
        toolsWidth.constant = stripWidth
        toolsHeight.constant = Self.chip + (scrolls && !arrows ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0)
        if toolsViewport.hasHorizontalScroller != scrolls { toolsViewport.hasHorizontalScroller = scrolls }
        updateScrollButtons()
    }

    /// A mouse without horizontal scrolling can still reach every tool. Move a page at a
    /// time with one tool of overlap so the chip clipped at the edge is always revealed.
    private func scrollButton(forward: Bool) -> CapsuleChip {
        let label = forward ? String(localized: "Next Tools", bundle: .module) : String(localized: "Previous Tools", bundle: .module)
        let image = NSImage(systemSymbolName: forward ? "chevron.right" : "chevron.left", accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold)) ?? NSImage()
        let chip = CapsuleChip(image: image) { [weak self] in
            guard let self else { return }
            let visible = toolsViewport.documentVisibleRect
            let distance = max(Self.chip, visible.width - Self.chip)
            let x = visible.minX + (forward ? distance : -distance)
            let clip = toolsViewport.contentView
            clip.scroll(to: CGPoint(x: max(0, min(x, tools.frame.width - visible.width)), y: 0))
            toolsViewport.reflectScrolledClipView(clip)
            updateScrollButtons()
        }
        chip.setAccessibilityLabel(label)
        chip.toolTip = label
        return chip
    }

    @objc private func updateScrollButtons() {
        guard !earlier.isHidden else { return }
        let visible = toolsViewport.documentVisibleRect
        let hasEarlier = visible.minX > 0
        let hasLater = visible.maxX < tools.frame.width
        if earlier.isEnabled != hasEarlier { earlier.isEnabled = hasEarlier }
        if later.isEnabled != hasLater { later.isEnabled = hasLater }
    }

    override func layout() {
        super.layout()
        if pendingToolReveal { revealSelectedTool() }
        updateScrollButtons()
    }

    func setMoveTarget(top: Bool) {
        guard let chip = actionChips[.moveControls], top != movesToTop || chip.toolTip == moveTitle else { return }
        movesToTop = top
        let title = moveTitle
        chip.setAccessibilityLabel(title)
        chip.toolTip = title + "\n" + String(localized: "Press ⌥Tab on the canvas to open the tools menu.", bundle: .module)
    }

    private var moveTitle: String {
        movesToTop ? String(localized: "Move Controls to Top", bundle: .module)
                   : String(localized: "Move Controls to Bottom", bundle: .module)
    }

    /// Marks the tool in hand; nil defaults to `.select` (the selection itself or its marks are adjusted then).
    func select(_ tool: AnnotationTool?, locked: Bool = false) {
        selectTool(tool ?? .select, locked: locked) { [weak self] in self?.onLockTool?($0, .accessibility) }
        pendingToolReveal = true
        revealSelectedTool()
    }

    private func revealSelectedTool() {
        // During setup the clip view can be zero-width. Scrolling then drops the entire
        // first group off the left side even when there is room for the selected tool.
        guard window != nil, toolsViewport.contentSize.width >= Self.chip, let chip = toolChips[selected] else { return }
        pendingToolReveal = false
        chip.scrollToVisible(chip.bounds)
    }

    override func styleChips(highlight: CGColor, hover: CGColor, contrast: Bool) {
        super.styleChips(highlight: highlight, hover: hover, contrast: contrast)
        for (action, chip) in actionChips {
            let enabled = switch action {
            case .undo: canUndo
            case .redo: canRedo
            default: true
            }
            chip.isEnabled = enabled
            if action == .background {
                chip.state = appliesBackground ? .on : .off
                chip.contentTintColor = appliesBackground ? .controlAccentColor : .labelColor
                chip.layer?.backgroundColor = appliesBackground ? highlight : chip.isHovered ? hover : .clear
                continue
            }
            chip.contentTintColor = !enabled ? .tertiaryLabelColor : .labelColor
            chip.layer?.backgroundColor = enabled && chip.isHovered ? hover : action == .copy ? highlight : .clear
        }
    }

    private func makeToolChip(_ tool: AnnotationTool) -> RailChip {
        let name = tool.name
        let chip = makeChip(
            symbol: tool.symbol, name: name, help: tool.help(key: shortcuts.key(for: tool.shortcut), keepsToolsInHand: toolPreferences.keepsToolsInHand)
        )
        chip.setButtonType(.onOff)
        if tool.isPutDownAfterMark {
            chip.onDoubleClick = { [weak self] in self?.onLockTool?(tool, .doubleClick) }
        }
        toolChips[tool] = chip
        return chip
    }

    private func makeActionChip(_ action: Action) -> RailChip {
        let (symbol, name, help): (String, String, String) = switch action {
        case .undo: ("arrow.uturn.backward", String(localized: "Undo", bundle: .module), String(localized: "Undo (⌘Z)", bundle: .module))
        case .redo: ("arrow.uturn.forward", String(localized: "Redo", bundle: .module), String(localized: "Redo (⇧⌘Z)", bundle: .module))
        case .moveControls: ("arrow.up.and.down", moveTitle, moveTitle)
        case .background: (
            "square.on.square", String(localized: "Screenshot background", bundle: .module),
            String(localized: "Apply “\(backgroundName ?? "")” to this screenshot (⇧⌘B)", bundle: .module)
        )
        case .openInEditor: ("arrow.up.forward.square", String(localized: "Open in Editor", bundle: .module), String(localized: "Open in the editor, to zoom, crop, or set a background (⌘E)", bundle: .module))
        case .save: ("square.and.arrow.down", String(localized: "Save", bundle: .module), Self.saveHelp(key: shortcuts.key(for: .save)))
        case .pin: ("pin", String(localized: "Pin to Screen", bundle: .module), String(localized: "Pin over the selection (⇧⌘P)", bundle: .module))
        case .upload: ("icloud.and.arrow.up", String(localized: "Upload", bundle: .module), String(localized: "Upload to the default destination (⇧⌘U)", bundle: .module))
        case .cancel: ("xmark", String(localized: "Cancel", bundle: .module), String(localized: "Cancel (Esc)", bundle: .module))
        case .copy: ("doc.on.doc", String(localized: "Copy", bundle: .module), String(localized: "Copy and finish (Return)", bundle: .module))
        }
        let chip = makeChip(symbol: symbol, name: name, help: help, labeled: action == .cancel || action == .copy)
        chip.setButtonType(action == .background ? .onOff : .momentaryChange)
        actionChips[action] = chip
        return chip
    }

    /// Save's tag, with the key that saves now.
    static func saveHelp(key: EditorKey?) -> String {
        key.map { String(localized: "Save to the export folder (\($0.displayString))", bundle: .module) }
            ?? String(localized: "Save to the export folder", bundle: .module)
    }

    override func displayedKey(for action: EditorShortcut) -> EditorKey? {
        guard let key = super.displayedKey(for: action) else { return nil }
        return offersBackground && key == Self.backgroundKey ? nil : key
    }

    /// Names in the chips' tags the keys that pick the tools and save now.
    override func showKeys() {
        super.showKeys()
        actionChips[.save]?.toolTip = Self.saveHelp(key: displayedKey(for: .save))
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        func add(_ chip: RailChip, key: EditorKey? = nil) {
            let item = menu.addItem(withTitle: chip.accessibilityLabel() ?? "", action: #selector(chooseFromMenu(_:)),
                                    keyEquivalent: key?.character ?? "")
            item.keyEquivalentModifierMask = key?.modifiers ?? []
            item.target = self
            item.representedObject = chip
            item.image = chip.image
            item.state = chip.state
        }
        if let move = actionChips[.moveControls] { add(move); menu.addItem(.separator()) }
        addLockAction(to: menu)
        for tool in Self.toolGroups.joined() {
            if let chip = toolChips[tool] { add(chip, key: displayedKey(for: tool.shortcut)) }
        }
        menu.addItem(.separator())
        for action in shownActions where action != .moveControls {
            guard let chip = actionChips[action], chip.isEnabled else { continue }
            let key: EditorKey? = switch action {
            case .undo: EditorKey("z", modifiers: .command)
            case .redo: EditorKey("z", modifiers: [.shift, .command])
            case .background: Self.backgroundKey
            case .openInEditor: EditorKey("e", modifiers: .command)
            case .save: displayedKey(for: .save)
            case .pin: EditorKey("p", modifiers: [.shift, .command])
            case .upload: EditorKey("u", modifiers: [.shift, .command])
            case .copy: displayedKey(for: .copy)
            case .cancel, .moveControls: nil
            }
            add(chip, key: key)
        }
        return menu
    }

    @objc private func chooseFromMenu(_ sender: NSMenuItem) {
        (sender.representedObject as? RailChip)?.performClick(nil)
    }

    private func makeChip(symbol: String, name: String, help: String, labeled: Bool = false) -> RailChip {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        let chip = RailChip(image: image ?? NSImage(), target: self, action: #selector(clicked(_:)))
        chip.onHover = { [weak self] _ in self?.applyAppearance() }
        chip.configure(side: Self.chip, name: name, help: help, labeled: labeled)
        return chip
    }

    @objc private func clicked(_ sender: NSButton) {
        if let tool = toolChips.first(where: { $0.value === sender })?.key {
            // The chip toggles itself; the session decides what is in hand.
            applyAppearance()
            onTool?(tool)
        } else if let action = actionChips.first(where: { $0.value === sender })?.key {
            onAction?(action)
        }
    }

    #if DEBUG
    /// Presses a chip as a click would, for scripted checks.
    func press(_ action: Action) {
        onAction?(action)
    }
    #endif
}
