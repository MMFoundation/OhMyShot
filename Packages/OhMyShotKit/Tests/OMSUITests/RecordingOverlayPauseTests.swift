import AppKit
import OMSCore
import QuartzCore
import Testing
@testable import OMSUI

struct RecordingOverlayPauseTests {
    @Test func aPausedKeyCannotJoinTheNextCaption() {
        let keys = KeystrokeDisplay(mode: .all)
        func key(_ text: String) -> Keystroke {
            Keystroke(keyCode: 0, modifiers: [], characters: text, keyCharacters: text)
        }
        #expect(keys.updateCaption(for: key("a")))
        #expect(keys.updateCaption(for: key("b")))
        #expect(keys.label.string as? String == "ab")
        keys.capsule.opacity = 1
        keys.capsule.add(CABasicAnimation(keyPath: "opacity"), forKey: "fade")
        keys.label.add(CABasicAnimation(keyPath: "contents"), forKey: "text")
        keys.pause()
        #expect(!keys.updateCaption(for: key("c")))
        keys.resume()
        #expect(keys.label.string == nil)
        #expect(keys.capsule.opacity == 0)
        #expect(keys.capsule.animation(forKey: "fade") == nil)
        #expect(keys.label.animation(forKey: "text") == nil)
        #expect(keys.updateCaption(for: key("d")))
        #expect(keys.label.string as? String == "d")
        #expect(keys.windowID == nil)
    }

    @Test func pauseClearsAnimatingRingsAndRejectsDelayedPresses() throws {
        let rings = ClickHighlights()
        let canvas = CALayer()
        let point = CGPoint(x: 25, y: 25)
        rings.setCanvas(canvas, over: CGRect(x: 0, y: 0, width: 50, height: 50))
        // With no panel this exercises drawing on a standalone layer without installing a monitor.
        rings.resume()
        let before = try #require(rings.addRing(at: point, secondary: false))
        before.add(CABasicAnimation(keyPath: "opacity"), forKey: "ring")
        #expect(before.superlayer === canvas)
        rings.pause()
        #expect(before.superlayer == nil)
        #expect(before.animation(forKey: "ring") == nil)
        #expect(rings.addRing(at: point, secondary: false) == nil)
        let oldPress = CACurrentMediaTime().nextDown
        rings.resume()
        #expect(rings.addRing(at: point, secondary: true, timestamp: oldPress) == nil)
        #expect(canvas.sublayers?.isEmpty != false)
        #expect(rings.addRing(at: point, secondary: true)?.superlayer === canvas)
        #expect(rings.windowID == nil)
    }
}
