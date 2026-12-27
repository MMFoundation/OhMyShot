import AppKit

/// Each floating view observes display preferences only while attached to a window.
final class DisplayOptionsObserver {
    private let center: NotificationCenter
    private var token: NSObjectProtocol?

    init(center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.center = center
    }

    func update(attached: Bool, onChange: @escaping @MainActor () -> Void) {
        if let token { center.removeObserver(token) }
        token = nil
        guard attached else { return }
        token = center.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { onChange() } }
    }

    isolated deinit {
        if let token { center.removeObserver(token) }
    }
}
