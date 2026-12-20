import CoreGraphics
import Foundation
import Testing
@testable import OMSCore

struct WindowCaptureSceneTests {
    let frame = CGRect(x: -500, y: 120, width: 300, height: 240)

    private func row(_ id: CGWindowID, _ rect: CGRect, layer: Int = 0, pid: pid_t = 78) -> NSMutableDictionary {
        [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid,
         kCGWindowLayer as String: layer, kCGWindowBounds as String: rect.dictionaryRepresentation,
         kCGWindowIsOnscreen as String: true]
    }

    @Test func readsOnlyTheRequestedWindowAndObservesEachFrameAgain() {
        var calls: [CGWindowID] = []
        for visible in [true, false, true] {
            let bounds = frame.offsetBy(dx: CGFloat(calls.count), dy: 0)
            let result = WindowCaptureScene.read(windowID: 19, expectedPID: 78, describe: { id in
                calls.append(id)
                let target = row(id, bounds)
                if !visible { target.removeObject(forKey: kCGWindowIsOnscreen as String) }
                return [target]
            }, list: { _ in Issue.record("Unexpected window enumeration"); return nil })
            #expect(result == WindowCaptureScene(frame: bounds, pid: 78, isOnScreen: visible))
        }
        #expect(calls == [19, 19, 19])
    }

    @Test func aReusedIdOrInvalidDescriptionCannotFallBackToAnOlderWindow() {
        for invalid in [row(1, frame, pid: 12), row(1, .zero), row(2, frame)] {
            let result = WindowCaptureScene.read(windowID: 1, expectedPID: 78, describe: { _ in [invalid] }) { _ in
                Issue.record("Invalid descriptions must be rejected")
                return [row(1, frame)]
            }
            #expect(result == nil)
        }
        let empty = WindowCaptureScene.read(windowID: kCGNullWindowID, expectedPID: nil, describe: { _ in
            Issue.record("A null window ID cannot be queried")
            return nil
        }, list: { _ in Issue.record("Unexpected enumeration"); return nil })
        #expect(empty == nil)
    }

    @Test func aVisibleTargetDoesNotEnumerateHiddenWindows() throws {
        var calls: [CGWindowListOption] = []
        let scene = WindowCaptureScene.read(windowID: 1, expectedPID: 78, describe: { _ in nil }) { option in
            calls.append(option)
            return [row(2, frame, pid: 55), row(1, frame)]
        }
        #expect(scene?.frame == frame && scene?.isOnScreen == true)
        #expect(calls == [.optionOnScreenOnly])
    }

    @Test func aMinimizedTargetIsFoundInAllWindowsAndOnlyADestroyedTargetIsMissing() {
        let hidden = row(1, frame)
        hidden.removeObject(forKey: kCGWindowIsOnscreen as String)
        for exists in [true, false] {
            var calls: [CGWindowListOption] = []
            let scene = WindowCaptureScene.read(windowID: 1, expectedPID: 78, describe: { _ in [] }) { option in
                calls.append(option)
                return exists && option == .optionAll ? [hidden] : []
            }
            #expect(calls == [.optionOnScreenOnly, .optionAll])
            #expect(scene == (exists ? WindowCaptureScene(frame: frame, pid: 78, isOnScreen: false) : nil))
        }
    }

    @Test func missingOrReusedWindowIDsCannotMatch() {
        #expect(WindowCaptureScene.scene(in: [row(1, frame)], windowID: 1, expectedPID: 12) == nil)
        #expect(WindowCaptureScene.scene(in: [row(1, frame)], windowID: 2, expectedPID: nil) == nil)
    }

    @Test func aWindowWithoutTheOnscreenKeyIsNotVisible() throws {
        let target = row(1, frame)
        target.removeObject(forKey: kCGWindowIsOnscreen as String)
        let scene = try #require(WindowCaptureScene.scene(in: [row(3, frame), target], windowID: 1, expectedPID: nil))
        #expect(!scene.isOnScreen)
    }
}
