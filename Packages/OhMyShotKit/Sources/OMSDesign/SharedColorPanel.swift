import AppKit

/// AppKit has one Colors panel for all windows. Its target is unretained and assigning
/// an initial color can send the previous action, so all editors transfer ownership here.
@MainActor
public final class SharedColorPanel: NSObject {
    private static var current: SharedColorPanel?
    private weak var owner: AnyObject?
    private let apply: (NSColor) -> Void
    private let onDismiss: (() -> Void)?
    private let originalLevel: NSWindow.Level
    private let originalHidesOnDeactivate: Bool

    private init(
        owner: AnyObject, panel: NSColorPanel, onDismiss: (() -> Void)?, apply: @escaping (NSColor) -> Void
    ) {
        self.owner = owner
        self.apply = apply
        self.onDismiss = onDismiss
        originalLevel = panel.level
        originalHidesOnDeactivate = panel.hidesOnDeactivate
    }

    public static func present(
        for owner: AnyObject, color: NSColor, above host: NSWindow? = nil,
        onDismiss: (() -> Void)? = nil, apply: @escaping (NSColor) -> Void
    ) {
        let panel = NSColorPanel.shared
        attach(to: panel, for: owner, color: color, above: host?.level, onDismiss: onDismiss, apply: apply)
        if let host, host.level > .floating {
            panel.orderFrontRegardless()
        } else {
            panel.orderFront(nil)
        }
    }

    static func attach(
        to panel: NSColorPanel, for owner: AnyObject, color: NSColor, above level: NSWindow.Level? = nil,
        onDismiss: (() -> Void)? = nil, apply: @escaping (NSColor) -> Void
    ) {
        current?.detach(from: panel)
        panel.setAction(nil)
        panel.setTarget(nil)
        let session = SharedColorPanel(owner: owner, panel: panel, onDismiss: onDismiss, apply: apply)
        current = session
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.color = color
        if let level, level > .floating {
            panel.level = NSWindow.Level(rawValue: level.rawValue + 1)
            panel.hidesOnDeactivate = false
        }
        panel.setTarget(session)
        panel.setAction(#selector(changed(_:)))
        NotificationCenter.default.addObserver(
            session, selector: #selector(willClose(_:)), name: NSWindow.willCloseNotification, object: panel
        )
    }

    public static func dismiss(for owner: AnyObject) {
        guard let session = current, session.owner === owner else { return }
        let panel = NSColorPanel.shared
        panel.orderOut(nil)
        session.detach(from: panel)
    }

    @objc private func changed(_ panel: NSColorPanel) {
        guard Self.current === self else { return }
        guard owner != nil else { return detach(from: panel) }
        apply(panel.color)
    }

    @objc private func willClose(_ notification: Notification) {
        if let panel = notification.object as? NSColorPanel { detach(from: panel) }
    }

    private func detach(from panel: NSColorPanel) {
        guard Self.current === self else { return }
        Self.current = nil
        NotificationCenter.default.removeObserver(self)
        panel.setAction(nil)
        panel.setTarget(nil)
        panel.level = originalLevel
        panel.hidesOnDeactivate = originalHidesOnDeactivate
        onDismiss?()
    }
}
