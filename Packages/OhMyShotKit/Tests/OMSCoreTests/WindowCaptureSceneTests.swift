import CoreGraphics
import Testing
@testable import OMSCore

struct WindowCaptureSceneTests {
    let frame = CGRect(x: -500, y: 120, width: 300, height: 240)

    private func row(_ id: CGWindowID, _ rect: CGRect, layer: Int = 0, pid: pid_t = 78) -> [String: Any] {
        [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid,
         kCGWindowLayer as String: layer, kCGWindowBounds as String: rect.dictionaryRepresentation,
         kCGWindowIsOnscreen as String: true]
    }

    @Test func theFootprintIncludesOwnersBothInFrontAndBehindButNotWallpaper() throws {
        let rows = [row(3, frame, layer: -1, pid: 3), row(4, frame.offsetBy(dx: 800, dy: 0), pid: 4),
                    row(5, frame, pid: 55), row(1, frame), row(2, frame, pid: 22), row(6, frame, pid: 55)]
        let scene = try #require(WindowCaptureScene.scene(in: rows, windowID: 1, expectedPID: 78))
        #expect(scene.frame == frame)
        #expect(scene.intersectingPIDs == [22, 55])
    }

    @Test func anotherWindowOfTheTargetApplicationStillCounts() throws {
        let scene = try #require(WindowCaptureScene.scene(in: [row(1, frame), row(2, frame)], windowID: 1, expectedPID: 78))
        #expect(scene.intersectingPIDs == [78])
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
        #expect(scene.intersectingPIDs.isEmpty)
    }
}
