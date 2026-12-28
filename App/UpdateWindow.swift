import AppKit
import Foundation

/// A single modeless window for the offer, the transfer, and the restart decision.
/// The automatic presentation never makes the app active or takes the key window.
@MainActor
final class UpdateWindow: NSObject, NSWindowDelegate {
    enum Action {
        case download, later, skip, relaunch, onQuit, cancel
    }

    struct Button {
        let action: Action
        let title: String
        var isEnabled = true
    }

    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 504, height: 180),
        styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false
    )
    private let heading = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let actions = NSStackView()
    private let content = NSStackView()
    private let disclosure = NSButton(title: "", target: nil, action: nil)
    private let notes = NSScrollView()
    private var buttons: [Button] = []
    private var onAction: ((Action) -> Void)?
    private var closeAction: Action?
    private var notesText = ""

    var isVisible: Bool { window.isVisible || window.isMiniaturized }

    override init() {
        super.init()
        window.identifier = NSUserInterfaceItemIdentifier("OhMyShot.softwareUpdate")
        window.title = String(localized: "Software Update")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.isRestorable = false
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        detail.textColor = .secondaryLabelColor
        for label in [heading, detail] {
            label.maximumNumberOfLines = 0
            label.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        disclosure.target = self
        disclosure.action = #selector(toggleNotes)
        disclosure.title = String(localized: "Release Notes")
        disclosure.imagePosition = .imageLeading
        disclosure.bezelStyle = .inline
        disclosure.isBordered = false
        disclosure.contentTintColor = .controlAccentColor
        disclosure.font = .systemFont(ofSize: 12, weight: .medium)
        let labels = NSStackView(views: [heading, detail, disclosure])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 5
        let header = NSStackView(views: [icon, labels])
        header.alignment = .top
        header.spacing = 14
        actions.alignment = .centerY
        actions.spacing = 10
        progress.style = .bar
        progress.controlSize = .small
        progress.minValue = 0
        progress.maxValue = 1
        notes.hasVerticalScroller = true
        notes.borderType = .bezelBorder
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 15
        content.detachesHiddenViews = true
        for view in [header, progress, notes, actions] { content.addArrangedSubview(view) }
        content.translatesAutoresizingMaskIntoConstraints = false
        guard let root = window.contentView else { return }
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            content.widthAnchor.constraint(greaterThanOrEqualToConstant: 446),
            icon.widthAnchor.constraint(equalToConstant: 58),
            icon.heightAnchor.constraint(equalToConstant: 58),
            labels.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -72),
            heading.widthAnchor.constraint(equalTo: labels.widthAnchor),
            detail.widthAnchor.constraint(equalTo: labels.widthAnchor),
            actions.widthAnchor.constraint(equalTo: content.widthAnchor),
            progress.widthAnchor.constraint(equalTo: content.widthAnchor),
            notes.widthAnchor.constraint(equalTo: content.widthAnchor),
            notes.heightAnchor.constraint(equalToConstant: 204),
        ])
    }

    func show(title: String, detail text: String, notes markdown: String? = nil, progress showsProgress: Bool = false,
              buttons: [Button], close: Action?, focus: Bool, onAction: @escaping (Action) -> Void) {
        self.onAction = onAction
        self.closeAction = close
        self.buttons = buttons
        heading.stringValue = title
        detail.stringValue = text
        notesText = markdown?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        notes.documentView = nil
        notes.isHidden = true
        disclosure.isHidden = notesText.isEmpty
        updateDisclosure()
        progress.isHidden = !showsProgress
        if showsProgress { setProgress(nil) } else { progress.stopAnimation(nil) }
        window.standardWindowButton(.closeButton)?.isEnabled = close != nil
        for view in actions.views { actions.removeView(view) }
        let spacer = NSView()
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 14).isActive = true
        if buttons.first?.action != .skip { actions.addArrangedSubview(spacer) }
        for (index, item) in buttons.enumerated() {
            let button = NSButton(title: item.title, target: self, action: #selector(click))
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.tag = index
            button.isEnabled = item.isEnabled
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            if item.action == close { button.keyEquivalent = "\u{1b}" }
            if item.action == .download || item.action == .relaunch { button.keyEquivalent = "\r" }
            actions.addArrangedSubview(button)
            if item.action == .skip { actions.addArrangedSubview(spacer) }
        }
        actions.isHidden = buttons.isEmpty
        resize()
        if !isVisible {
            window.center()
            window.orderFront(nil)
        }
        if focus { bringForward() }
    }

    func bringForward() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func setProgress(_ fraction: Double?, detail text: String? = nil) {
        if let text { detail.stringValue = text }
        if let fraction {
            if progress.isIndeterminate {
                progress.stopAnimation(nil)
                progress.isIndeterminate = false
            }
            progress.doubleValue = max(0, min(fraction, 1))
        } else {
            progress.isIndeterminate = true
            progress.startAnimation(nil)
        }
    }

    func dismiss() {
        closeAction = nil
        onAction = nil
        progress.stopAnimation(nil)
        notesText = ""
        notes.documentView = nil
        if isVisible { window.close() }
    }

    private func resize() {
        let top = window.frame.maxY
        window.contentView?.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        window.setContentSize(NSSize(width: ceil(size.width) + 44, height: ceil(size.height) + 34))
        if isVisible { window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top)) }
    }

    private func updateDisclosure() {
        disclosure.image = NSImage(systemSymbolName: notes.isHidden ? "chevron.right" : "chevron.down", accessibilityDescription: nil)
        disclosure.setAccessibilityExpanded(!notes.isHidden)
    }

    @objc private func toggleNotes() {
        if notes.isHidden && notes.documentView == nil {
            // Plain text derived from the signed feed. Do not load remote resources or execute links.
            let lines = notesText.components(separatedBy: .newlines)
                .prefix { !$0.hasPrefix("[") || !$0.contains("]: ") }
                .map { line in
                    let content = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                    return content.hasPrefix("- ") ? "• " + content.dropFirst(2) : content
                }
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let body = NSTextView(frame: NSRect(x: 0, y: 0, width: content.bounds.width - 20, height: 204))
            body.isEditable = false
            body.isVerticallyResizable = true
            body.autoresizingMask = [.width]
            body.textContainerInset = NSSize(width: 8, height: 8)
            body.textContainer?.widthTracksTextView = true
            let inline = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            body.string = inline.map { String($0.characters) } ?? text
            body.font = .systemFont(ofSize: 13)
            body.textColor = .labelColor
            notes.documentView = body
        }
        notes.isHidden.toggle()
        updateDisclosure()
        resize()
    }

    @objc private func click(_ button: NSButton) {
        guard button.isEnabled, button.window === window, buttons.indices.contains(button.tag) else { return }
        respond(buttons[button.tag].action)
    }

    private func respond(_ action: Action) {
        let callback = onAction
        onAction = nil
        callback?(action)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let closeAction { respond(closeAction) }
        return false
    }
}
