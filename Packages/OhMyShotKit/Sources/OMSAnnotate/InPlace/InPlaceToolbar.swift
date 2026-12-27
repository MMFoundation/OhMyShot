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
    private var actionChips: [Action: RailChip] = [:]
    private let backgroundName: String?
    var appliesBackground = true {
        didSet { applyAppearance() }
    }
    var offersBackground: Bool {
        get { actionChips[.background]?.isHidden == false }
        set { actionChips[.background]?.isHidden = !newValue }
    }

    var hasSelectChip: Bool { toolChips[.select] != nil }
    /// The actions on the bar, in their order, for tests.
    var shownActions: [Action] {
        stack.arrangedSubviews.compactMap { view in actionChips.first { $0.value === view }?.key }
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
        for group in Self.toolGroups {
            if !stack.arrangedSubviews.isEmpty { stack.addCapsuleDivider() }
            for tool in group { stack.addArrangedSubview(makeToolChip(tool)) }
        }
        stack.addCapsuleDivider()
        for action in [Action.undo, .redo] { stack.addArrangedSubview(makeActionChip(action)) }
        stack.addCapsuleDivider()
        if backgroundName != nil { stack.addArrangedSubview(makeActionChip(.background)) }
        var finishing: [Action] = [.openInEditor, .save]
        if offersPin { finishing.append(.pin) }
        if offersUpload { finishing.append(.upload) }
        for action in finishing + [.cancel, .copy] { stack.addArrangedSubview(makeActionChip(action)) }
        updateSurface()
    }

    override var fittingSize: NSSize {
        CGSize(width: stack.fittingSize.width, height: Self.height)
    }

    /// Marks the tool in hand; nil defaults to `.select` (the selection itself or its marks are adjusted then).
    func select(_ tool: AnnotationTool?, locked: Bool = false) {
        selectTool(tool ?? .select, locked: locked) { [weak self] in self?.onLockTool?($0, .accessibility) }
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
            // Copy is what finishing means here: its check carries the accent.
            chip.contentTintColor = !enabled ? .tertiaryLabelColor : action == .copy ? .controlAccentColor : .labelColor
            chip.layer?.backgroundColor = enabled && chip.isHovered ? hover : .clear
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
        case .background: (
            "square.on.square", String(localized: "Screenshot background", bundle: .module),
            String(localized: "Apply “\(backgroundName ?? "")” to this screenshot (⇧⌘B)", bundle: .module)
        )
        case .openInEditor: ("arrow.up.forward.square", String(localized: "Open in Editor", bundle: .module), String(localized: "Open in the editor, to zoom, crop, or set a background (⌘E)", bundle: .module))
        case .save: ("square.and.arrow.down", String(localized: "Save", bundle: .module), Self.saveHelp(key: shortcuts.key(for: .save)))
        case .pin: ("pin", String(localized: "Pin to Screen", bundle: .module), String(localized: "Pin over the selection (⇧⌘P)", bundle: .module))
        case .upload: ("icloud.and.arrow.up", String(localized: "Upload", bundle: .module), String(localized: "Upload to the default destination (⇧⌘U)", bundle: .module))
        case .cancel: ("xmark", String(localized: "Cancel", bundle: .module), String(localized: "Cancel (Esc)", bundle: .module))
        case .copy: ("checkmark", String(localized: "Copy", bundle: .module), String(localized: "Copy and finish (Return)", bundle: .module))
        }
        let chip = makeChip(symbol: symbol, name: name, help: help)
        chip.setButtonType(action == .background ? .onOff : .momentaryChange)
        actionChips[action] = chip
        return chip
    }

    /// Save's tag, with the key that saves now.
    static func saveHelp(key: EditorKey?) -> String {
        key.map { String(localized: "Save to the export folder (\($0.displayString))", bundle: .module) }
            ?? String(localized: "Save to the export folder", bundle: .module)
    }

    /// Names in the chips' tags the keys that pick the tools and save now.
    override func showKeys() {
        super.showKeys()
        actionChips[.save]?.toolTip = Self.saveHelp(key: shortcuts.key(for: .save))
    }

    private func makeChip(symbol: String, name: String, help: String) -> RailChip {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        let chip = RailChip(image: image ?? NSImage(), target: self, action: #selector(clicked(_:)))
        chip.onHover = { [weak self] _ in self?.applyAppearance() }
        chip.configure(side: Self.chip, name: name, help: help)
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
