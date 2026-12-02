import CoreGraphics
import Testing
@testable import OMSCore

struct WindowCaptureSceneTests {
    let frame = CGRect(x: -500, y: 120, width: 300, height: 240)

    private func row(_ id: CGWindowID, _ rect: CGRect, layer: Int = 0) -> [String: Any] {
        [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: Int32(78),
         kCGWindowLayer as String: layer, kCGWindowBounds as String: rect.dictionaryRepresentation,
         kCGWindowIsOnscreen as String: true]
    }

    @Test func onlyFrontWindowsAtNonnegativeLayersCanOccludeTheTarget() throws {
        let rows = [row(3, frame, layer: -1), row(4, frame.offsetBy(dx: 800, dy: 0)), row(5, frame), row(1, frame), row(2, frame)]
        let scene = try #require(WindowCaptureScene.scene(in: rows, windowID: 1, expectedPID: 78))
        #expect(scene.frame == frame)
        #expect(scene.windowsAbove == [4, 5])
        #expect(scene.intersectingWindowsAbove == [5])
    }

    @Test func missingOrReusedWindowIDsCannotMatch() {
        #expect(WindowCaptureScene.scene(in: [row(1, frame)], windowID: 1, expectedPID: 12) == nil)
        #expect(WindowCaptureScene.scene(in: [row(1, frame)], windowID: 2, expectedPID: nil) == nil)
    }

    @Test func aWindowWithoutTheOnscreenKeyIsNotVisible() throws {
        var target = row(1, frame)
        target.removeValue(forKey: kCGWindowIsOnscreen as String)
        let scene = try #require(WindowCaptureScene.scene(in: [row(3, frame), target], windowID: 1, expectedPID: nil))
        #expect(!scene.isOnScreen)
        #expect(scene.windowsAbove.isEmpty)
    }
}
