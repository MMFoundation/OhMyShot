import AppKit
import QuartzCore
import Testing
@testable import OMSDesign

@MainActor
struct ToolbarCapsuleTests {
    private final class Toolbar: NSView {
        override var fittingSize: NSSize { NSSize(width: 220, height: 42) }
    }

    @Test func refreshReusesTheSupportedMaterialAndPreservesControls() {
        let host = Toolbar(frame: CGRect(x: 0, y: 0, width: 268, height: 90))
        host.wantsLayer = true
        host.addSubview(NSView())
        let backing = NSView()
        backing.wantsLayer = true
        let stack = NSStackView()
        backing.addSubview(stack)
        let rim = CAShapeLayer()
        backing.layer?.addSublayer(rim)
        var container = NSView()
        host.installToolbarCapsule(container: &container, backing: backing, reduceTransparency: true)
        #expect(!GlassSurface.isGlass(container))
        for solid in [true, false, false, true] {
            let previous = container
            let expectsGlass = if #available(macOS 26, *) { !solid } else { false }
            let sameMaterial = GlassSurface.isGlass(previous) == expectsGlass
            host.installToolbarCapsule(container: &container, backing: backing, reduceTransparency: solid)
            #expect((container === previous) == sameMaterial)
            #expect(GlassSurface.isGlass(container) == expectsGlass)
            #expect(host.subviews.first === container)
            #expect(backing.isDescendant(of: container))
            #expect(stack.superview === backing)
            rim.lineWidth = solid ? 1 : 0.5
            host.layoutToolbarCapsule(container: container, backing: backing, stack: stack, rim: rim)
            #expect(container.frame == CGRect(x: 24, y: 24, width: 220, height: 42))
            #expect(host.layer?.shadowPath?.boundingBoxOfPath == container.frame)
            #expect(backing.frame == container.bounds)
            #expect(stack.frame == backing.bounds)
            let inset = rim.lineWidth / 2
            #expect(rim.path?.boundingBoxOfPath == backing.bounds.insetBy(dx: inset, dy: inset))
        }
    }
}
