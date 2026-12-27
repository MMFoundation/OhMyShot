import AppKit
import Testing
@testable import OMSCapture

@MainActor
struct PrivateMonitorTests {
    @Test func privatePreviewAndItsChildWindowsStayOutOfTheCaptureAllowlist() {
        _ = NSApplication.shared
        func makeWindow() -> NSWindow {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            return window
        }
        let monitor = makeWindow(), child = makeWindow(), regular = makeWindow()
        defer {
            monitor.removeChildWindow(child)
            child.close()
            monitor.close()
            regular.close()
        }
        monitor.identifier = WindowCatalog.privateMonitorID
        monitor.addChildWindow(child, ordered: .above)
        #expect(WindowCatalog.belongsToPrivateMonitor(monitor))
        #expect(WindowCatalog.belongsToPrivateMonitor(child))
        #expect(!WindowCatalog.belongsToPrivateMonitor(regular))
    }
}
