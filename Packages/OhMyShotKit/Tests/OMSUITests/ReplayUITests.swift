import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSUI

@MainActor
struct ReplayUITests {
    @Test func statusHUDOriginsRespectAllCorners() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 90, height: 28)

        #expect(ReplayStatusHUD.origin(for: size, in: visible, position: .topRight) == CGPoint(x: 1440 - 16 - 90, y: 900 - 16 - 28))
        #expect(ReplayStatusHUD.origin(for: size, in: visible, position: .topLeft) == CGPoint(x: 16, y: 900 - 16 - 28))
        #expect(ReplayStatusHUD.origin(for: size, in: visible, position: .bottomLeft) == CGPoint(x: 16, y: 16))
        #expect(ReplayStatusHUD.origin(for: size, in: visible, position: .bottomRight) == CGPoint(x: 1440 - 16 - 90, y: 16))
    }

    @Test func saveToastClearsStatusHUDAndFallsBackToTopRightWhenHUDOff() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 392, height: 68)

        let topRightNoHUD = ReplaySaveToast.origin(for: size, in: visible, position: .topRight, hudVisibleInSameCorner: false)
        let topRightWithHUD = ReplaySaveToast.origin(for: size, in: visible, position: .topRight, hudVisibleInSameCorner: true)
        #expect(topRightWithHUD.x == topRightNoHUD.x)
        #expect(topRightWithHUD.y == topRightNoHUD.y - ReplayStatusHUD.toastClearance)

        let bottomLeftNoHUD = ReplaySaveToast.origin(for: size, in: visible, position: .bottomLeft, hudVisibleInSameCorner: false)
        let bottomLeftWithHUD = ReplaySaveToast.origin(for: size, in: visible, position: .bottomLeft, hudVisibleInSameCorner: true)
        #expect(bottomLeftWithHUD.y == bottomLeftNoHUD.y + ReplayStatusHUD.toastClearance)

        let whenOff = ReplaySaveToast.origin(for: size, in: visible, position: .off, hudVisibleInSameCorner: false)
        #expect(whenOff == topRightNoHUD)
    }

    @Test func overlayModelFormatsTelemetryAndQuickSlices() {
        let model = ReplayOverlayModel()
        model.isRunning = true
        model.duration = .minutes2
        model.bufferedSeconds = 45

        #expect(model.bufferProgress == 45.0 / 120.0)
        #expect(model.formattedBuffered == "0:45")
        #expect(model.formattedMaxDuration == "2:00")
        #expect(ReplayDuration.minutes2.quickSliceOptions == [.seconds15, .seconds30, .minute1, .minutes2])
        #expect(ReplayDuration.formatCompact(seconds: 75) == "1m 15s")
        #expect(ReplayDuration.formatCompact(seconds: 120) == "2m")
    }

    @Test func statusItemControllerShowsDynamicReplayDurationAccessibility() throws {
        _ = NSApplication.shared
        let controller = StatusItemController(captureEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {})
        defer { controller.setVisible(false) }
        controller.setVisible(true)
        let button = try #require(controller.statusBarButton)
        let appName = AppIdentity.displayName

        for duration in ["30s", "2m"] {
            controller.setReplayActive(true, durationLabel: duration)
            #expect(button.accessibilityLabel() == String(localized: "\(appName), Instant Replay on (\(duration))", bundle: .module))
        }

        controller.setReplayActive(false)
        #expect(button.accessibilityLabel() == appName)
    }
}
