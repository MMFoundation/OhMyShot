import AppKit
import OMSCore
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

    /// Compare the desk, its sheet and a plain backdrop in a small crop. Never save a picture or touch the clipboard.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_TEST_OWN_WINDOW"] == "1"))
    func liveMonitorIsVisibleInAManualScreenshotOnly() async throws {
        _ = NSApplication.shared
        try #require(CGPreflightScreenCaptureAccess())
        let layout = DisplayTopology.currentLayout()
        let display = try #require(layout.primary)
        let rect = CGRect(x: display.frame.minX + 36, y: display.frame.minY + 140, width: 220, height: 140)
        func fixture(_ color: NSColor) -> NSWindow {
            let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.backgroundColor = color
            window.level = .floating
            window.ignoresMouseEvents = true
            window.orderFrontRegardless()
            return window
        }
        let backdrop = fixture(.red), monitor = fixture(.green), child = fixture(.blue)
        monitor.identifier = WindowCatalog.privateMonitorID
        monitor.addChildWindow(child, ordered: .above)
        defer {
            monitor.removeChildWindow(child)
            child.orderOut(nil)
            monitor.orderOut(nil)
            backdrop.orderOut(nil)
        }
        try await Task.sleep(for: .milliseconds(180))
        let id = CGWindowID(monitor.windowNumber)
        let capturer = ScreenCapturer(content: ShareableContentCache())
        capturer.includedWindowIDs = { WindowCatalog.standardWindowIDs() }
        let overlay = OverlayController(layoutProvider: { layout }, capturer: capturer, spaceNotifications: NotificationCenter())
        overlay.purpose = .screenshot
        let crop = rect.insetBy(dx: 70, dy: 50)
        let ordinary = try await capturer.captureArea(crop, in: layout)
        let before = try #require(ordinary.color(atPixel: ordinary.image.width / 2, ordinary.image.height / 2))
        #expect(before.red > 0.8 && before.green < 0.2)
        #expect(overlay.manualScreenshotWindowIDs.isEmpty)
        overlay.options.includesLiveStudio = true
        let manual = try await capturer.captureArea(crop, in: layout, includedWindowIDs: overlay.manualScreenshotWindowIDs)
        let after = try #require(manual.color(atPixel: manual.image.width / 2, manual.image.height / 2))
        #expect(after.green > 0.8 && after.red < 0.2)
        #expect(after.blue < 0.2)
        child.identifier = WindowCatalog.cameraSetupID
        let setup = try await capturer.captureArea(crop, in: layout, includedWindowIDs: overlay.manualScreenshotWindowIDs)
        let camera = try #require(setup.color(atPixel: setup.image.width / 2, setup.image.height / 2))
        #expect(camera.blue > 0.8 && camera.green < 0.2)
        child.identifier = nil
        #expect(!capturer.resolvedIncludedWindowIDs([]).contains(id))
        let choices = try await capturer.availableWindows(in: layout, includingOwn: overlay.manualScreenshotWindowIDs)
        let target = try #require(choices.first(where: { $0.target.id == id })?.target)
        #expect(!choices.contains { $0.target.id == CGWindowID(child.windowNumber) })
        let isolated = try await capturer.captureWindow(target, shadow: false, layout: layout)
        let window = try #require(isolated.color(atPixel: isolated.image.width / 2, isolated.image.height / 2))
        #expect(window.green > 0.8 && window.blue < 0.2)
        let recordingChoices = try await capturer.availableWindows(in: layout)
        #expect(!recordingChoices.contains { $0.target.id == id })
        await #expect(throws: CaptureError.windowNotFound(id)) {
            _ = try await capturer.recordingSource(for: .window(target), on: display)
        }
        overlay.purpose = .record
        #expect(overlay.manualScreenshotWindowIDs.isEmpty)
        #expect(monitor.isVisible)
    }
}
