import AppKit
import OMSCore
import OMSDesign
import QuartzCore

/// Floating, movable glass capsule for controlling an active Live Screen Translation session.
/// Never activates OhMyShot or steals keyboard focus from the browser/manga reader underneath.
public final class LiveTranslationToolbar {
    public enum ScopeChoice: String, Equatable, Sendable {
        case wholeScreen
        case area
        case window
    }

    public enum Status: Equatable, Sendable {
        case watching
        case translating
        case paused
        case needsDownload
        case noText
        case inTarget(String)
        case failed
    }

    public struct State: Equatable, Sendable {
        public var status: Status
        public var placement: LiveTranslationPlacement
        public var scope: ScopeChoice
        public var targetLanguageID: String
        public var targetLanguageTitle: String
        public var appearsInRecordings: Bool
        public var canCopy: Bool
        public var availableLanguages: [(id: String, name: String)]

        public init(
            status: Status = .watching,
            placement: LiveTranslationPlacement = .replace,
            scope: ScopeChoice = .wholeScreen,
            targetLanguageID: String = "",
            targetLanguageTitle: String = "",
            appearsInRecordings: Bool = true,
            canCopy: Bool = false,
            availableLanguages: [(id: String, name: String)] = []
        ) {
            self.status = status
            self.placement = placement
            self.scope = scope
            self.targetLanguageID = targetLanguageID
            self.targetLanguageTitle = targetLanguageTitle
            self.appearsInRecordings = appearsInRecordings
            self.canCopy = canCopy
            self.availableLanguages = availableLanguages
        }

        public static func == (lhs: State, rhs: State) -> Bool {
            lhs.status == rhs.status
                && lhs.placement == rhs.placement
                && lhs.scope == rhs.scope
                && lhs.targetLanguageID == rhs.targetLanguageID
                && lhs.targetLanguageTitle == rhs.targetLanguageTitle
                && lhs.appearsInRecordings == rhs.appearsInRecordings
                && lhs.canCopy == rhs.canCopy
                && lhs.availableLanguages.map(\.id) == rhs.availableLanguages.map(\.id)
        }
    }

    public struct Actions {
        public var onChangePlacement: (LiveTranslationPlacement) -> Void
        public var onSelectScope: (ScopeChoice) -> Void
        public var onChangeTargetLanguage: (String) -> Void
        public var onToggleAppearsInRecordings: () -> Void
        public var onTogglePause: () -> Void
        public var onRefreshNow: () -> Void
        public var onCopy: () -> Void
        public var onClose: () -> Void

        public init(
            onChangePlacement: @escaping (LiveTranslationPlacement) -> Void,
            onSelectScope: @escaping (ScopeChoice) -> Void,
            onChangeTargetLanguage: @escaping (String) -> Void,
            onToggleAppearsInRecordings: @escaping () -> Void,
            onTogglePause: @escaping () -> Void,
            onRefreshNow: @escaping () -> Void,
            onCopy: @escaping () -> Void = {},
            onClose: @escaping () -> Void
        ) {
            self.onChangePlacement = onChangePlacement
            self.onSelectScope = onSelectScope
            self.onChangeTargetLanguage = onChangeTargetLanguage
            self.onToggleAppearsInRecordings = onToggleAppearsInRecordings
            self.onTogglePause = onTogglePause
            self.onRefreshNow = onRefreshNow
            self.onCopy = onCopy
            self.onClose = onClose
        }
    }

    private let actions: Actions
    private var panel: ToolbarPanel?
    private var view: ToolbarContentView?
    private var lease: ActiveResources.Lease?
    private static let shadowRoom: CGFloat = 24

    public init(actions: Actions) {
        self.actions = actions
    }

    isolated deinit {
        hide()
    }

    public var isShowing: Bool { panel != nil }

    public func show(state: State, near area: CGRect, displays: [CGRect]) {
        if let existing = view, let panel {
            existing.apply(state)
            resizePanelIfNeeded(view: existing, panel: panel)
            if !panel.isVisible { panel.orderFrontRegardless() }
            return
        }
        let content = ToolbarContentView(actions: actions)
        content.apply(state)
        let size = content.fittingSize
        let capsuleFrame = Self.frame(for: size, near: area, displays: displays)
        let panel = ToolbarPanel(frame: capsuleFrame.insetBy(dx: -Self.shadowRoom, dy: -Self.shadowRoom))
        content.frame = CGRect(origin: .zero, size: panel.frame.size)
        panel.contentView = content
        panel.alphaValue = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0
        panel.orderFrontRegardless()
        if panel.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Theme.Motion.fade
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
        self.panel = panel
        self.view = content
        self.lease = ActiveResources.shared.acquire(.window)
    }

    public func update(_ state: State) {
        guard let view, let panel else { return }
        view.apply(state)
        resizePanelIfNeeded(view: view, panel: panel)
    }

    public func hide() {
        panel?.orderOut(nil)
        panel = nil
        view = nil
        lease = nil
    }

    private func resizePanelIfNeeded(view: ToolbarContentView, panel: ToolbarPanel) {
        let desiredWidth = view.fittingSize.width + Self.shadowRoom * 2
        guard abs(desiredWidth - panel.frame.width) > 1 else { return }
        var frame = panel.frame
        frame.origin.x -= (desiredWidth - frame.width) / 2
        frame.size.width = desiredWidth
        panel.setFrame(frame.integral, display: true)
        view.frame = CGRect(origin: .zero, size: panel.frame.size)
    }

    /// Places the capsule near the top center of the watched display/area (avoiding the Dock at bottom).
    static func frame(for size: CGSize, near area: CGRect, displays: [CGRect]) -> CGRect {
        let display = displays.first(where: { $0.contains(CGPoint(x: area.midX, y: area.midY)) })
            ?? displays.first(where: { $0.intersects(area) })
            ?? displays.first
            ?? area
        let topInset: CGFloat = 46
        let margin: CGFloat = 12
        let x = min(max(area.midX - size.width / 2, display.minX + margin), max(display.minX + margin, display.maxX - margin - size.width))
        let y = min(max(display.maxY - topInset - size.height, display.minY + margin), max(display.minY + margin, display.maxY - margin - size.height))
        return CGRect(x: x, y: y, width: size.width, height: size.height).integral
    }
}

private final class ToolbarPanel: NSPanel {
    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = RecordingWindowLevel.chrome
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        animationBehavior = .none
        isReleasedWhenClosed = false
        allowsToolTipsWhenApplicationIsInactive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class ToolbarContentView: NSView {
    private let actions: LiveTranslationToolbar.Actions
    private var state = LiveTranslationToolbar.State()
    private var container = NSView()
    private let backing = NSView()
    private let rim = CAShapeLayer()
    private let stack = NSStackView()
    private let statusDot = NSView()
    private let spinner = NSProgressIndicator()
    private let statusLabel = NSTextField(labelWithString: "")
    private let replaceButton: CapsuleTextButton
    private let besideButton: CapsuleTextButton
    private let scopeButton: CapsuleTextButton
    private let languageButton: CapsuleTextButton
    private let recordVisibilityButton = CardButton(style: .barIcon, title: String(localized: "Show in Recordings", bundle: .module), symbolName: "video")
    private let pauseButton = CardButton(style: .barIcon, title: String(localized: "Pause", bundle: .module), symbolName: "pause.fill")
    private let refreshButton = CardButton(style: .barIcon, title: String(localized: "Refresh Translation", bundle: .module), symbolName: "arrow.clockwise")
    private let copyButton = CardButton(style: .barIcon, title: String(localized: "Copy Translation", bundle: .module), symbolName: "doc.on.doc")
    private let closeButton = CardButton(style: .barIcon, title: String(localized: "Stop Live Translate", bundle: .module), symbolName: "xmark")
    private var displayOptions: (any NSObjectProtocol)?

    private static let height: CGFloat = 42

    init(actions: LiveTranslationToolbar.Actions) {
        self.actions = actions
        replaceButton = CapsuleTextButton(title: String(localized: "Replace", bundle: .module))
        besideButton = CapsuleTextButton(title: String(localized: "Beside", bundle: .module))
        scopeButton = CapsuleTextButton(title: String(localized: "Screen", bundle: .module), showsChevron: true)
        languageButton = CapsuleTextButton(title: String(localized: "Auto", bundle: .module), showsChevron: true)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = .black
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -3)

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 4
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        statusDot.heightAnchor.constraint(equalToConstant: 8).isActive = true

        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = Theme.Typeface.label(size: 12, weight: .semibold)
        statusLabel.textColor = .labelColor
        statusLabel.setAccessibilityElement(true)

        replaceButton.target = self
        replaceButton.action = #selector(replaceClicked)
        replaceButton.toolTip = String(localized: "Replace original text in place", bundle: .module)

        besideButton.target = self
        besideButton.action = #selector(besideClicked)
        besideButton.toolTip = String(localized: "Show translated callouts beside original text", bundle: .module)

        scopeButton.target = self
        scopeButton.action = #selector(scopeClicked(_:))
        scopeButton.toolTip = String(localized: "Choose what Live Translate watches", bundle: .module)

        languageButton.target = self
        languageButton.action = #selector(languageClicked(_:))
        languageButton.toolTip = String(localized: "Target translation language", bundle: .module)

        recordVisibilityButton.target = self
        recordVisibilityButton.action = #selector(recordVisibilityClicked)
        pauseButton.target = self
        pauseButton.action = #selector(pauseClicked)
        refreshButton.target = self
        refreshButton.action = #selector(refreshClicked)
        copyButton.target = self
        copyButton.action = #selector(copyClicked)
        closeButton.target = self
        closeButton.action = #selector(closeClicked)

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.detachesHiddenViews = true
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 6)

        stack.addArrangedSubview(statusDot)
        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(statusLabel)
        stack.addArrangedSubview(makeDivider())
        stack.addArrangedSubview(replaceButton)
        stack.addArrangedSubview(besideButton)
        stack.addArrangedSubview(makeDivider())
        stack.addArrangedSubview(scopeButton)
        stack.addArrangedSubview(languageButton)
        stack.addArrangedSubview(makeDivider())
        stack.addArrangedSubview(recordVisibilityButton)
        stack.addArrangedSubview(pauseButton)
        stack.addArrangedSubview(refreshButton)
        stack.addArrangedSubview(copyButton)
        stack.addArrangedSubview(closeButton)

        backing.wantsLayer = true
        backing.addSubview(stack)
        rim.fillColor = nil
        backing.layer?.addSublayer(rim)
        installContainer()
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(String(localized: "Live Translate controls", bundle: .module))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        if let displayOptions { NSWorkspace.shared.notificationCenter.removeObserver(displayOptions) }
    }

    override var fittingSize: NSSize {
        NSSize(width: ceil(stack.fittingSize.width), height: Self.height)
    }

    private var capsuleRect: CGRect {
        let size = fittingSize
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    override func layout() {
        super.layout()
        let capsule = capsuleRect
        let radius = capsule.height / 2
        container.frame = capsule
        GlassSurface.layout(container: container, cornerRadius: radius)
        backing.frame = container.bounds
        backing.layer?.cornerRadius = radius
        stack.frame = backing.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rim.frame = backing.bounds
        let inset = rim.lineWidth / 2
        rim.path = CGPath(roundedRect: backing.bounds.insetBy(dx: inset, dy: inset), cornerWidth: radius - inset, cornerHeight: radius - inset, transform: nil)
        CATransaction.commit()
        layer?.shadowPath = CGPath(roundedRect: capsule, cornerWidth: radius, cornerHeight: radius, transform: nil)
        applyAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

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
                self?.needsLayout = true
            }
        }
    }

    private func installContainer() {
        let wantsSolid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let isSolid = !GlassSurface.isGlass(container) && container.superview != nil
        guard container.superview == nil || wantsSolid != isSolid else { return }
        container.removeFromSuperview()
        backing.removeFromSuperview()
        container = GlassSurface.makeContainer(reduceTransparency: wantsSolid)
        GlassSurface.attach(backing: backing, to: container)
        addSubview(container, positioned: .below, relativeTo: nil)
        needsLayout = true
    }

    func apply(_ state: LiveTranslationToolbar.State) {
        self.state = state
        let busy = state.status == .translating
        statusDot.isHidden = busy
        spinner.isHidden = !busy
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        statusLabel.stringValue = switch state.status {
        case .watching: String(localized: "Live Translate", bundle: .module)
        case .translating: String(localized: "Translating…", bundle: .module)
        case .paused: String(localized: "Paused", bundle: .module)
        case .needsDownload: String(localized: "Language Pack Needed", bundle: .module)
        case .noText: String(localized: "No text found", bundle: .module)
        case .inTarget(let language): String(localized: "Already in \(language)", bundle: .module)
        case .failed: String(localized: "Couldn’t translate", bundle: .module)
        }
        copyButton.isEnabled = state.canCopy
        copyButton.alphaValue = state.canCopy ? 1 : 0.4

        replaceButton.isSelected = state.placement == .replace
        besideButton.isSelected = state.placement == .beside

        scopeButton.label = switch state.scope {
        case .wholeScreen: String(localized: "Screen", bundle: .module)
        case .area: String(localized: "Area", bundle: .module)
        case .window: String(localized: "Window", bundle: .module)
        }
        languageButton.label = state.targetLanguageTitle.isEmpty
            ? String(localized: "Auto", bundle: .module)
            : state.targetLanguageTitle

        recordVisibilityButton.isSelected = state.appearsInRecordings
        recordVisibilityButton.symbolName = state.appearsInRecordings ? "video.fill" : "video.slash"
        recordVisibilityButton.symbolTint = state.appearsInRecordings ? .controlAccentColor : nil
        recordVisibilityButton.title = state.appearsInRecordings
            ? String(localized: "Visible in recordings (click to hide from recordings)", bundle: .module)
            : String(localized: "Hidden from recordings (click to include in recordings)", bundle: .module)

        let paused = state.status == .paused
        pauseButton.isSelected = paused
        pauseButton.symbolName = paused ? "play.fill" : "pause.fill"
        pauseButton.title = paused
            ? String(localized: "Resume Live Translate", bundle: .module)
            : String(localized: "Pause Live Translate", bundle: .module)

        needsLayout = true
        applyAppearance()
    }

    private func applyAppearance() {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.isDark
            backing.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            rim.lineWidth = contrast ? 1 : 0.5
            rim.strokeColor = contrast
                ? (dark ? CGColor(gray: 1, alpha: 0.5) : CGColor(gray: 0, alpha: 0.35))
                : NSColor.separatorColor.cgColor
            statusDot.layer?.backgroundColor = switch state.status {
            case .watching, .noText, .inTarget, .translating: NSColor.systemGreen.cgColor
            case .paused, .needsDownload, .failed: NSColor.systemOrange.cgColor
            }
        }
    }

    private func makeDivider() -> NSView {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return box
    }

    @objc private func replaceClicked() { actions.onChangePlacement(.replace) }
    @objc private func besideClicked() { actions.onChangePlacement(.beside) }
    @objc private func recordVisibilityClicked() { actions.onToggleAppearsInRecordings() }
    @objc private func pauseClicked() { actions.onTogglePause() }
    @objc private func refreshClicked() { actions.onRefreshNow() }
    @objc private func copyClicked() { if state.canCopy { actions.onCopy() } }
    @objc private func closeClicked() { actions.onClose() }

    @objc private func scopeClicked(_ sender: NSView) {
        let menu = NSMenu()
        let items: [(LiveTranslationToolbar.ScopeChoice, String)] = [
            (.wholeScreen, String(localized: "Whole Screen", bundle: .module)),
            (.area, String(localized: "Select Area…", bundle: .module)),
            (.window, String(localized: "Select Window…", bundle: .module)),
        ]
        for (choice, title) in items {
            let item = NSMenuItem(title: title, action: #selector(scopeChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.rawValue
            item.state = state.scope == choice ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY - 4), in: sender)
    }

    @objc private func scopeChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let choice = LiveTranslationToolbar.ScopeChoice(rawValue: raw) else { return }
        actions.onSelectScope(choice)
    }

    @objc private func languageClicked(_ sender: NSView) {
        let menu = NSMenu()
        let auto = NSMenuItem(title: String(localized: "Automatic", bundle: .module), action: #selector(languageChosen(_:)), keyEquivalent: "")
        auto.target = self
        auto.representedObject = ""
        auto.state = state.targetLanguageID.isEmpty ? .on : .off
        menu.addItem(auto)
        if !state.availableLanguages.isEmpty {
            menu.addItem(.separator())
            for option in state.availableLanguages {
                let item = NSMenuItem(title: option.name, action: #selector(languageChosen(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = option.id
                item.state = state.targetLanguageID == option.id ? .on : .off
                menu.addItem(item)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY - 4), in: sender)
    }

    @objc private func languageChosen(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        actions.onChangeTargetLanguage(id)
    }
}

/// Compact pill button for text chips inside the floating Live Translate toolbar.
private final class CapsuleTextButton: NSControl {
    var label: String {
        didSet {
            guard label != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            needsDisplay = true
        }
    }
    private let showsChevron: Bool
    private var hovering = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    init(title: String, showsChevron: Bool = false) {
        self.label = title
        self.showsChevron = showsChevron
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(showsChevron ? .popUpButton : .button)
        setAccessibilityLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: NSSize {
        let font = Theme.Typeface.label(size: 12, weight: isSelected ? .semibold : .medium)
        let textWidth = ceil((label as NSString).size(withAttributes: [.font: font]).width)
        let chevronWidth: CGFloat = showsChevron ? 12 : 0
        return NSSize(width: textWidth + chevronWidth + 16, height: 28)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        NSApp.preventWindowOrdering()
        pressed = true
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let inside = bounds.contains(convert(next.locationInWindow, from: nil))
            if next.type == .leftMouseUp {
                pressed = false
                if inside { sendAction(action, to: target) }
                return
            }
            pressed = inside
        }
        pressed = false
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.isDark
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let hoverFill = Theme.ChipFill.hover(dark: dark, contrast: contrast)
        let selectedFill = Theme.ChipFill.selected(dark: dark, contrast: contrast)
        let fill: CGFloat = isSelected ? selectedFill : pressed ? hoverFill * 2 : hovering ? hoverFill : 0
        if fill > 0 {
            NSColor(white: dark ? 1 : 0, alpha: fill).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }
        let font = Theme.Typeface.label(size: 12, weight: isSelected ? .semibold : .medium)
        let color: NSColor = isSelected ? .controlAccentColor : .labelColor
        let attr = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: color])
        let size = attr.size()
        let chevronSpace: CGFloat = showsChevron ? 10 : 0
        let startX = ((bounds.width - (size.width + chevronSpace)) / 2).rounded()
        attr.draw(at: NSPoint(x: startX, y: ((bounds.height - size.height) / 2).rounded()))
        if showsChevron,
           let image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8.5, weight: .semibold).applying(.init(paletteColors: [NSColor.secondaryLabelColor]))) {
            let cSize = image.size
            image.draw(in: CGRect(
                x: startX + size.width + 3,
                y: ((bounds.height - cSize.height) / 2).rounded(),
                width: cSize.width,
                height: cSize.height
            ))
        }
    }
}
