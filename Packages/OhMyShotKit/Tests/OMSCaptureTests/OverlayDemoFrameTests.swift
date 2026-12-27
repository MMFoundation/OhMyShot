#if DEBUG
import Foundation
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
struct OverlayDemoFrameTests {
    @Test func demoRequiresEveryDisplayAndNeverFallsBackToTheCapturer() async throws {
        let displays = OverlayPanelTestFixtures.displays()
        let layout = DisplayLayout(displays: Array(displays.prefix(2)))
        let overlay = OverlayController(
            layoutProvider: { layout }, capturer: ScreenCapturer(content: ShareableContentCache()),
            spaceNotifications: NotificationCenter()
        )
        overlay.presentsPanels = false
        let frames = try OverlayPanelTestFixtures.frameDictionary(for: layout.displays)
        var attempts = 0
        overlay.injectedDisplayCapture = { _ in
            attempts += 1
            throw CaptureError.emptyResult
        }
        var incomplete = frames
        incomplete[displays[1].id] = nil
        #expect(!overlay.injectDemoFrames(incomplete))
        #expect(overlay.injectedFrames == nil)
        #expect(overlay.injectDemoFrames(frames))
        #expect(!overlay.injectDemoFrames(frames))
        let first = try await overlay.captureOverlayDisplay(displays[0], showsCursor: false, includingOwnWindowID: nil)
        #expect(first.displayID == displays[0].id)
        // A newly attached display is outside the script's original layout.
        await #expect(throws: CancellationError.self) {
            _ = try await overlay.captureOverlayDisplay(displays[2], showsCursor: false, includingOwnWindowID: nil)
        }
        #expect(attempts == 0)
        overlay.discardUnstartedDemo()
        #expect(overlay.injectedFrames == nil)
        await #expect(throws: CaptureError.emptyResult) {
            _ = try await overlay.captureOverlayDisplay(displays[0], showsCursor: false, includingOwnWindowID: nil)
        }
        #expect(attempts == 1)
    }
}
#endif
