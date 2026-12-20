import AppKit

@main
enum OhMyShotApp {
    static func main() {
        VisionWarmupWorker.runIfRequested()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
