import AppKit
import OMSDesign

/// A nonactivating choice on the original overlay. Neither timeout nor Return can select live pixels.
final class FrozenAreaPrompt: NSVisualEffectView {
    enum Choice { case retry, live, cancel }
    var onChoice: ((Choice) -> Void)?
    private(set) var isWaiting = true
    private let message = NSTextField(wrappingLabelWithString: "")
    private let retry = NSButton(title: String(localized: "Try Again", bundle: .module), target: nil, action: nil)
    private let live = NSButton(title: String(localized: "Capture Live", bundle: .module), target: nil, action: nil)
    private let cancel = NSButton(title: String(localized: "Cancel", bundle: .module), target: nil, action: nil)
    private let actions = NSStackView()
    private let content = NSStackView()

    init() {
        super.init(frame: .zero)
        blendingMode = .withinWindow
        material = .popover
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        message.font = .systemFont(ofSize: 13, weight: .medium)
        message.alignment = .center
        message.maximumNumberOfLines = 0
        retry.keyEquivalent = "\r"
        cancel.keyEquivalent = "\u{1b}"
        actions.spacing = 8
        for button in [cancel, live, retry] {
            button.target = self
            button.action = #selector(pressed(_:))
            button.bezelStyle = .rounded
            actions.addArrangedSubview(button)
        }
        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 12
        content.addArrangedSubview(message)
        content.addArrangedSubview(actions)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { true }
    override func cancelOperation(_ sender: Any?) { onChoice?(.cancel) }

    func show(waiting: Bool) {
        guard let host = superview else { return }
        isWaiting = waiting
        retry.isHidden = waiting
        live.isHidden = waiting
        message.stringValue = waiting
            ? String(localized: "Waiting for the frozen screen…", bundle: .module)
            : String(localized: "Part of the screen couldn’t be frozen. Try again or capture the entire selection as it looks now.", bundle: .module)
        message.preferredMaxLayoutWidth = min(380, max(80, host.bounds.width - 64))
        actions.orientation = .horizontal
        if actions.fittingSize.width > host.bounds.width - 64 { actions.orientation = .vertical }
        let size = content.fittingSize
        content.frame = CGRect(origin: CGPoint(x: 18, y: 16), size: size)
        frame = CGRect(x: host.bounds.midX - size.width / 2 - 18, y: host.bounds.midY - size.height / 2 - 16,
                       width: size.width + 36, height: size.height + 32).integral
        window?.makeFirstResponder(self)
        if !waiting { VoiceOver.announce(message.stringValue, from: self) }
    }

    @objc private func pressed(_ sender: NSButton) {
        if sender === cancel { onChoice?(.cancel) }
        else if !isWaiting { onChoice?(sender === retry ? .retry : .live) }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onChoice?(.cancel)
        case 36, 76:
            if !isWaiting, !event.isARepeat { onChoice?(.retry) }
        default: super.keyDown(with: event)
        }
    }
}
