import AppKit
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
struct LiveTranslationScopeTests {
    @Test func previewsAreBoundedWithoutUpscalingOrChangingNativeCaptures() {
        let sixK = CGSize(width: 6016, height: 3384)
        #expect(ScreenCapturer.pixelSize(sixK, limitedTo: 640) == CGSize(width: 640, height: 360))
        #expect(ScreenCapturer.pixelSize(sixK, limitedTo: nil) == sixK)
        let strip = CGSize(width: 480, height: 72)
        #expect(ScreenCapturer.pixelSize(strip, limitedTo: 640) == strip)
    }

    #if DEBUG
    @Test func wholeDisplayRequiresAnExplicitUnmodifiedKeyInTheLivePicker() throws {
        let display = OverlayPanelTestFixtures.displays()[1]
        let controller = OverlayController(layoutProvider: { DisplayLayout(displays: [display]) },
                                           capturer: ScreenCapturer(content: ShareableContentCache()))
        controller.presentsPanels = false
        controller.injectedFrames = try OverlayPanelTestFixtures.frameDictionary(for: [display])
        controller.freezesScreen = false
        var result: OverlayController.Outcome?
        defer { controller.cancel() }
        controller.begin(purpose: .text, options: .init(selectsLiveTranslation: true)) { result = $0 }
        let view = try #require(controller.overlayView(for: display.id))
        #expect(view.keyHelp.contains(OverlayView.liveTranslationHelp))
        func key(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                         context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        }
        view.keyDown(with: try key(.command))
        #expect(result == nil)
        view.keyDown(with: try key([]))
        guard case .region(let rect, let chosen, _, _) = result else {
            Issue.record("F did not choose the display")
            return
        }
        #expect(rect == display.frame && chosen.id == display.id)
    }
    #endif
}
