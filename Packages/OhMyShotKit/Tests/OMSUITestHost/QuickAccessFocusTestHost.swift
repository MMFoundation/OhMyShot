import AppKit

@MainActor
@main
enum QuickAccessFocusTestHost {
    static func main() {
        let application = NSApplication.shared
        guard application.setActivationPolicy(.regular) else {
            fatalError("Quick Access focus tests require a regular AppKit test host")
        }

        let delegate = TestHostDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}

@MainActor
private final class TestHostDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}
