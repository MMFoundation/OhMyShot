import AppKit
import OMSCore
import OMSDesign

/// The vertical editor rail and the horizontal in-place toolbar share the same tool chips and surface.
class AnnotationToolbar: NSView {
    static let chip: CGFloat = 30
    let stack = NSStackView()
    var toolChips: [AnnotationTool: RailChip] = [:]
    private(set) var selected: AnnotationTool
    private(set) var isLocked = false
    private var changeLock: ((AnnotationTool) -> Void)?
    var shortcuts: EditorShortcuts = .shared {
        didSet { showKeys() }
    }
    var toolPreferences: EditorToolPreferences = .shared {
        didSet { showKeys() }
    }

    private var container = NSView()
    private let backing = NSView()
    private var displayOptions: NSObjectProtocol?
    private var keyObservers: [NSObjectProtocol] = []

    init(orientation: NSUserInterfaceLayoutOrientation, selected: AnnotationTool, label: String) {
        self.selected = selected
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = .black
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        stack.orientation = orientation
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(label)
        setAccessibilityHelp(String(localized: "Press ⌥Tab on the canvas to open the tools menu.", bundle: .module))
        keyObservers = [EditorShortcuts.didChange, EditorToolPreferences.didChange].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.showKeys() }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        if let displayOptions { NSWorkspace.shared.notificationCenter.removeObserver(displayOptions) }
        for token in keyObservers { NotificationCenter.default.removeObserver(token) }
    }

    /// Install after sizing the stack. Keep the same chips and their state when the surface changes.
    final func updateSurface(reduceTransparency: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency) {
        let wantsGlass = if #available(macOS 26, *) { !reduceTransparency } else { false }
        if container.superview == nil || wantsGlass != GlassSurface.isGlass(container) {
            container.removeFromSuperview()
            stack.removeFromSuperview()
            backing.removeFromSuperview()
            container = GlassSurface.makeContainer(reduceTransparency: reduceTransparency)
            GlassSurface.install(content: stack, backing: backing, in: container)
            addSubview(container, positioned: .below, relativeTo: nil)
            needsLayout = true
        }
        applyAppearance()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let displayOptions { NSWorkspace.shared.notificationCenter.removeObserver(displayOptions) }
        displayOptions = nil
        guard window != nil else { return }
        updateSurface()
        displayOptions = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateSurface() }
        }
    }

    override func layout() {
        super.layout()
        let radius = (stack.orientation == .vertical ? bounds.width : bounds.height) / 2
        container.frame = bounds
        GlassSurface.layout(container: container, backing: backing, cornerRadius: radius)
        stack.frame = GlassSurface.contentBounds(of: container, backing: backing)
        layer?.cornerRadius = radius
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    final func selectTool(_ tool: AnnotationTool, locked: Bool, onLock: @escaping (AnnotationTool) -> Void) {
        selected = tool
        isLocked = locked && tool.isPutDownAfterMark
        changeLock = onLock
        for (candidate, chip) in toolChips {
            chip.updateLockAction(for: candidate, locked: candidate == tool && isLocked, onLock: onLock)
        }
        showKeys()
        applyAppearance()
    }

    func displayedKey(for action: EditorShortcut) -> EditorKey? { shortcuts.key(for: action) }

    func showKeys() {
        for (tool, chip) in toolChips {
            let active = selected == tool && changeLock != nil
            chip.toolTip = tool.help(key: displayedKey(for: tool.shortcut), keepsToolsInHand: !active && toolPreferences.keepsToolsInHand,
                                     locked: active && isLocked)
        }
    }

    /// A keyboard route to the active tool's action, shared with the contextual menu.
    func addLockAction(to menu: NSMenu) {
        guard selected.isPutDownAfterMark else { return }
        let title = isLocked ? String(localized: "Unlock Tool", bundle: .module) : String(localized: "Lock Tool", bundle: .module)
        let item = menu.addItem(withTitle: title, action: #selector(toggleCurrentLock), keyEquivalent: "")
        item.image = NSImage(systemSymbolName: isLocked ? "lock.open" : "lock", accessibilityDescription: nil)
        item.target = self
        menu.addItem(.separator())
    }

    @objc private func toggleCurrentLock() {
        guard selected.isPutDownAfterMark else { return }
        changeLock?(selected)
    }

    func showToolsMenu(for event: NSEvent) {
        guard let menu = menu(for: event), let window else { return }
        let level = window.level
        if level >= .popUpMenu { window.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1) }
        defer { window.level = level }
        let anchor = stack.orientation == .vertical ? CGPoint(x: bounds.maxX + 4, y: bounds.maxY) : CGPoint(x: bounds.minX, y: bounds.minY)
        menu.popUp(positioning: nil, at: anchor, in: self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    final func applyAppearance() {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveAppearance.performAsCurrentDrawingAppearance {
            GlassSurface.setBackgroundColor(NSColor.windowBackgroundColor.cgColor, container: container, backing: backing)
            let dark = effectiveAppearance.isDark
            layer?.borderWidth = contrast ? 1 : 0.5
            layer?.borderColor = contrast ? (dark ? CGColor(gray: 1, alpha: 0.5) : CGColor(gray: 0, alpha: 0.35)) : NSColor.separatorColor.cgColor
            styleChips(
                highlight: Theme.ChipFill.selectedColor(dark: dark, contrast: contrast),
                hover: Theme.ChipFill.hoverColor(dark: dark, contrast: contrast), contrast: contrast
            )
        }
    }

    func styleChips(highlight: CGColor, hover: CGColor, contrast: Bool) {
        for (tool, chip) in toolChips {
            let isSelected = tool == selected
            let locked = isSelected && isLocked
            chip.state = isSelected ? .on : .off
            chip.contentTintColor = isSelected ? .controlAccentColor : .labelColor
            chip.layer?.backgroundColor = isSelected ? highlight : chip.isHovered ? hover : .clear
            chip.layer?.borderWidth = locked ? (contrast ? 2 : 1.5) : 0
            chip.layer?.borderColor = locked ? NSColor.controlAccentColor.cgColor : nil
        }
    }
}
