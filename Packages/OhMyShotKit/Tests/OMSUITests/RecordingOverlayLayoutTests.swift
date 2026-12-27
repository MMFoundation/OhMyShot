import AppKit
import OMSCore
import QuartzCore
import Testing
@testable import OMSUI

struct RecordingOverlayLayoutTests {
    @Test func resizingADraggedBubbleKeepsItOnItsDisplay() throws {
        for origin in [CGPoint.zero, CGPoint(x: -1280, y: 320), CGPoint(x: 1900, y: -750)] {
            let display = CGRect(origin: origin, size: CGSize(width: 1280, height: 800))
            for dx in [-2000, 2000] {
                for dy in [-2000, 2000] {
                    var placement = CameraBubble.Placement()
                    placement.update(area: display, side: 120)
                    let delta = CGVector(dx: dx, dy: dy)
                    let dragged = placement.drag(by: delta, in: display)
                    let small = try #require(dragged)
                    #expect(small.minX == (dx < 0 ? display.minX : display.maxX - 120))
                    #expect(small.minY == (dy < 0 ? display.minY : display.maxY - 120))
                    placement.update(area: display, side: 260, in: display)
                    let large = try #require(placement.bubble)
                    #expect(large.size == CGSize(width: 260, height: 260))
                    #expect(large.minX == (dx < 0 ? display.minX : display.maxX - 260))
                    #expect(large.minY == (dy < 0 ? display.minY : display.maxY - 260))
                    #expect(placement.snappedCorner == nil)
                    #expect(placement.wasMoved)
                }
            }
        }
    }

    @Test func aCustomBubbleCanStillExtendBeyondARecordingRegion() throws {
        let display = CGRect(x: -1280, y: 0, width: 1280, height: 800)
        let area = display.insetBy(dx: 100, dy: 100)
        var placement = CameraBubble.Placement()
        placement.update(area: area, side: 120)
        let dragged = placement.drag(by: CGVector(dx: -90, dy: -90), in: display)
        let small = try #require(dragged)
        placement.update(area: area, side: 260, in: display)
        let large = try #require(placement.bubble)
        #expect(large.origin == small.origin)
        #expect(display.contains(large))
        #expect(!area.contains(large))
    }

    @Test func narrowCaptionScalesWithTheRecordedAreaAndDestinationDisplay() throws {
        let keys = KeystrokeDisplay(mode: .all)
        keys.label.string = "a long caption that needs truncation"
        for width in [CGFloat(16), 36, 60, 64, 80, 600] {
            for height in [CGFloat(16), 36, 44, 64, 80, 400] {
                let area = CGRect(x: -1024, y: 80, width: width, height: height)
                let panel = KeystrokeDisplay.panelFrame(in: area)
                if width < 60 || height < 44 {
                    #expect(panel == nil)
                    continue
                }
                let frame = try #require(panel)
                #expect(area.contains(frame))
                for scale in [CGFloat(2), 1] {
                    keys.layout(in: frame.size, backingScale: scale)
                    #expect(keys.label.contentsScale == scale)
                    #expect(keys.label.fontSize >= 13)
                    #expect(keys.label.frame.size.width > 0)
                    #expect(keys.capsule.frame.size.width > 0)
                    #expect(keys.capsule.bounds.contains(keys.label.frame))
                    #expect(CGRect(origin: .zero, size: frame.size).contains(keys.capsule.frame))
                }
            }
        }
        #expect(keys.label.fontSize == 26)
        #expect(keys.capsule.frame.height == 52)
        #expect(keys.capsule.frame.minY == 18)
        #expect(keys.windowID == nil)
    }

    @Test func aGlobalPressUsesItsOriginalPointOnASecondaryDisplay() throws {
        let highlights = ClickHighlights()
        let canvas = CALayer()
        let area = CGRect(x: -1600, y: 200, width: 800, height: 600)
        highlights.setCanvas(canvas, over: area)
        highlights.resume() // No window or global event monitor.
        CATransaction.begin()
        defer {
            highlights.pause()
            CATransaction.commit()
        }
        func press(x: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: CGPoint(x: x, y: area.maxY - 1), modifierFlags: [],
                timestamp: CACurrentMediaTime(), windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ))
        }
        highlights.handlePress(try press(x: area.minX + 1))
        let ring = try #require(canvas.sublayers?.first)
        #expect(ring.position == CGPoint(x: 1, y: area.height - 1))
        highlights.handlePress(try press(x: area.minX - 1))
        #expect(canvas.sublayers?.count == 1)
        #expect(highlights.windowID == nil)
    }
}
