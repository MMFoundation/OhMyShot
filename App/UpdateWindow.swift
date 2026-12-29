import AppKit
import Foundation
import OMSUI
import SwiftUI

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
        var systemImage: String?
    }

    static func offerButtons(downloaded: Bool) -> [Button] {
        [
            .init(action: .skip, title: String(localized: "Skip This Version")),
            .init(action: .later, title: String(localized: "Remind Me Tomorrow")),
            .init(action: .download, title: downloaded ? String(localized: "Prepare Update") : String(localized: "Download Update"),
                  systemImage: downloaded ? "shippingbox" : "arrow.down.circle"),
        ]
    }

    static func restartButtons(ready: Bool) -> [Button] {
        [
            .init(action: .onQuit, title: String(localized: "Install on Quit")),
            .init(action: .relaunch, title: String(localized: "Install and Relaunch"), isEnabled: ready, systemImage: "arrow.clockwise"),
        ]
    }

    private static let maxNotesHeight: CGFloat = 264
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 540, height: 180),
        styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false
    )
    private let heading = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let progress = NSHostingView(rootView: UpdateProgress())
    private let actions = NSStackView()
    private let content = NSStackView()
    private let disclosure = NSButton(title: "", target: nil, action: nil)
    private let notes = NSScrollView()
    private lazy var notesHeight = notes.heightAnchor.constraint(equalToConstant: Self.maxNotesHeight)
    private lazy var preferredWidth = content.widthAnchor.constraint(equalToConstant: 492)
    private var preview: NSHostingController<ReleaseNotesPreview>?
    private var buttons: [Button] = []
    private var onAction: ((Action) -> Void)?
    private var closeAction: Action?
    private var notesText = ""

    var isVisible: Bool { window.isVisible || window.isMiniaturized }

    override init() {
        super.init()
        window.identifier = NSUserInterfaceItemIdentifier("OhMyShot.softwareUpdate")
        window.title = String(localized: "Software Update")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.isRestorable = false
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityLabel("OhMyShot")
        heading.font = .systemFont(ofSize: 19, weight: .bold)
        detail.textColor = .secondaryLabelColor
        // Reserve width for the actions. A long translation wraps inside the header.
        preferredWidth.priority = .defaultHigh
        for label in [heading, detail] {
            label.maximumNumberOfLines = 0
            label.lineBreakStrategy = .pushOut
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        disclosure.target = self
        disclosure.action = #selector(toggleNotes)
        disclosure.title = String(localized: "Release Notes")
        disclosure.imagePosition = .imageLeading
        disclosure.bezelStyle = .inline
        disclosure.isBordered = false
        disclosure.contentTintColor = .controlAccentColor
        disclosure.font = .systemFont(ofSize: 13, weight: .medium)
        let labels = NSStackView(views: [heading, detail, disclosure, progress])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 6
        labels.setHuggingPriority(.required, for: .vertical)
        labels.detachesHiddenViews = true
        let header = NSStackView(views: [icon, labels])
        header.alignment = .centerY
        header.spacing = 16
        actions.alignment = .centerY
        actions.spacing = 10
        notes.hasVerticalScroller = true
        notes.drawsBackground = false
        notes.wantsLayer = true
        notes.layer?.cornerRadius = 12
        notes.layer?.cornerCurve = .continuous
        notes.layer?.masksToBounds = true
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 20
        content.detachesHiddenViews = true
        for view in [header, notes, actions] { content.addArrangedSubview(view) }
        content.translatesAutoresizingMaskIntoConstraints = false
        guard let root = window.contentView else { return }
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            preferredWidth,
            icon.widthAnchor.constraint(equalToConstant: 76),
            icon.heightAnchor.constraint(equalToConstant: 76),
            labels.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -92),
            heading.widthAnchor.constraint(equalTo: labels.widthAnchor),
            detail.widthAnchor.constraint(equalTo: labels.widthAnchor),
            actions.widthAnchor.constraint(equalTo: content.widthAnchor),
            progress.widthAnchor.constraint(equalTo: labels.widthAnchor),
            notes.widthAnchor.constraint(equalTo: content.widthAnchor),
            notesHeight,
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
        preview = nil
        notes.isHidden = true
        disclosure.isHidden = notesText.isEmpty
        updateDisclosure()
        progress.isHidden = !showsProgress
        detail.font = showsProgress ? .monospacedDigitSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 13)
        if showsProgress { setProgress(nil) }
        window.standardWindowButton(.closeButton)?.isEnabled = close != nil
        for view in actions.views { actions.removeView(view) }
        let spacer = NSView()
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 14).isActive = true
        if buttons.first?.action != .skip { actions.addArrangedSubview(spacer) }
        for (index, item) in buttons.enumerated() {
            let button = NSButton(title: item.title, target: self, action: #selector(click))
            if item.action == .skip {
                button.isBordered = false
                button.bezelStyle = .inline
                button.contentTintColor = .secondaryLabelColor
                button.font = .systemFont(ofSize: 13, weight: .medium)
            } else {
                button.bezelStyle = .rounded
                button.controlSize = .large
            }
            if let symbol = item.systemImage {
                button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                button.imagePosition = .imageLeading
            }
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
        progress.rootView = UpdateProgress(title: heading.stringValue, fraction: fraction.map { max(0, min($0, 1)) })
    }

    func dismiss() {
        closeAction = nil
        onAction = nil
        progress.isHidden = true
        notesText = ""
        notes.documentView = nil
        preview = nil
        if isVisible { window.close() }
    }

    private func resize() {
        let top = window.frame.maxY
        let screen = window.screen?.visibleFrame
        window.contentView?.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        // Longer localized actions may widen the offer. Retain that width through download and restart.
        preferredWidth.constant = max(preferredWidth.constant, ceil(size.width))
        window.setContentSize(NSSize(width: preferredWidth.constant + 48, height: ceil(size.height) + 32))
        if isVisible {
            // Growing near the bottom of a display must not put the actions below the Dock.
            let y = screen.map { min($0.maxY, max(top, $0.minY + window.frame.height)) } ?? top
            window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: y))
        }
    }

    private func updateDisclosure() {
        disclosure.image = NSImage(systemSymbolName: notes.isHidden ? "chevron.right" : "chevron.down", accessibilityDescription: nil)
        disclosure.setAccessibilityExpanded(!notes.isHidden)
    }

    @objc private func toggleNotes() {
        if notes.isHidden && notes.documentView == nil {
            // Size short notes to their text and let the rest scroll independently of the actions.
            let host = NSHostingController(rootView: ReleaseNotesPreview(markdown: notesText))
            host.sizingOptions = []
            let width = NSScrollView.contentSize(
                forFrameSize: NSSize(width: content.bounds.width, height: Self.maxNotesHeight),
                horizontalScrollerClass: nil, verticalScrollerClass: NSScroller.self,
                borderType: .noBorder, controlSize: .regular, scrollerStyle: notes.scrollerStyle
            ).width
            let size = host.sizeThatFits(in: NSSize(width: width, height: .infinity))
            host.view.frame = NSRect(x: 0, y: 0, width: width, height: ceil(size.height))
            notesHeight.constant = min(Self.maxNotesHeight, ceil(size.height))
            preview = host
            notes.documentView = host.view
        }
        notes.isHidden.toggle()
        updateDisclosure()
        resize()
        if !notes.isHidden, let body = notes.documentView, body.frame.height > notesHeight.constant,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            notes.flashScrollers()
        }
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

private struct UpdateProgress: View {
    var title = ""
    var fraction: Double?

    var body: some View {
        // Use a fresh determinate bar when the length arrives. An off-key indeterminate
        // AppKit indicator can otherwise keep drawing its initial position.
        Group {
            if let fraction { ProgressView(value: fraction) }
            else { ProgressView() }
        }
        .progressViewStyle(.linear)
        .accessibilityLabel(Text(verbatim: title))
    }
}
