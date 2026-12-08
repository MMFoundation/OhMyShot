import AppKit

/// Watches for a click in another app while something of this app's is open, such as the launcher: a transient popover
/// closes by itself on a click in this app, but this app is seldom the active one then, and a click in another app
/// never reaches it.
final class OutsideClickWatch {
    /// Starts watching for clicks in other apps, each of which calls the handler, and returns what stops it.
    typealias Watch = @MainActor (_ onClick: @escaping () -> Void) -> () -> Void

    private let watch: Watch
    private var stopWatching: (() -> Void)?

    /// Whether clicks are being watched.
    var isWatching: Bool { stopWatching != nil }

    init(watch: @escaping Watch = OutsideClickWatch.watchOtherApps) {
        self.watch = watch
    }

    isolated deinit {
        stop()
    }

    /// Watches for a click in another app, which calls `onClick`: one watch at a time, so starting again replaces it.
    func start(_ onClick: @escaping () -> Void) {
        stop()
        stopWatching = watch(onClick)
    }

    func stop() {
        stopWatching?()
        stopWatching = nil
    }

    /// Watches with a global monitor, which never sees this app's own clicks, such as one on its menu bar icon.
    static func watchOtherApps(_ onClick: @escaping () -> Void) -> () -> Void {
        let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { _ in onClick() }
        return {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
