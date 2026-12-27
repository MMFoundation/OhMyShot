import AppKit
import QuartzCore
import SwiftUI

/// Creates and updates small Liquid Glass capsule containers on macOS 26+, falling back cleanly to a solid capsule
/// surface on macOS 15 or when Reduce Transparency is enabled.
@MainActor
public enum GlassSurface {
    public static func makeContainer(
        reduceTransparency: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    ) -> NSView {
        makeContainer(reduceTransparency: reduceTransparency, reusing: nil)
    }

    fileprivate static func makeContainer(reduceTransparency: Bool, reusing current: NSView?) -> NSView {
        if !reduceTransparency, #available(macOS 26, *) {
            return current as? NSGlassEffectView ?? NSGlassEffectView()
        }
        if let current, !isGlass(current) { return current }
        let solid = NSView()
        solid.wantsLayer = true
        return solid
    }

    public static func isGlass(_ view: NSView) -> Bool {
        if #available(macOS 26, *) {
            return view is NSGlassEffectView
        }
        return false
    }

    public static func install(content: NSView, backing: NSView, in container: NSView) {
        if #available(macOS 26, *), let glass = container as? NSGlassEffectView {
            backing.wantsLayer = true
            backing.addSubview(content)
            glass.contentView = backing
        } else {
            container.addSubview(content)
        }
    }

    public static func attach(backing: NSView, to container: NSView) {
        if #available(macOS 26, *), let glass = container as? NSGlassEffectView {
            glass.contentView = backing
        } else {
            container.addSubview(backing)
        }
    }

    public static func layout(container: NSView, backing: NSView? = nil, cornerRadius: CGFloat) {
        if #available(macOS 26, *), let glass = container as? NSGlassEffectView {
            glass.cornerRadius = cornerRadius
            if let backing {
                backing.frame = glass.bounds
                backing.layer?.cornerRadius = cornerRadius
            }
        } else {
            container.layer?.cornerRadius = cornerRadius
        }
    }

    private static func surface(of container: NSView, backing: NSView) -> NSView {
        isGlass(container) ? backing : container
    }

    public static func contentBounds(of container: NSView, backing: NSView) -> CGRect {
        surface(of: container, backing: backing).bounds
    }

    public static func setBackgroundColor(_ color: CGColor, container: NSView, backing: NSView) {
        surface(of: container, backing: backing).layer?.backgroundColor = color
    }
}

package extension NSView {
    /// Keep the controls and their state when the floating toolbar changes material.
    func installToolbarCapsule(
        container: inout NSView, backing: NSView,
        reduceTransparency: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    ) {
        let next = GlassSurface.makeContainer(reduceTransparency: reduceTransparency, reusing: container.superview === self ? container : nil)
        guard next !== container else { return }
        container.removeFromSuperview()
        backing.removeFromSuperview()
        container = next
        GlassSurface.attach(backing: backing, to: container)
        addSubview(container, positioned: .below, relativeTo: nil)
        needsLayout = true
    }

    /// Center the toolbar at its fitting size inside the room for its shadow.
    func layoutToolbarCapsule(container: NSView, backing: NSView, stack: NSStackView, rim: CAShapeLayer) {
        let size = fittingSize
        let capsule = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        let radius = capsule.height / 2
        container.frame = capsule
        GlassSurface.layout(container: container, cornerRadius: radius)
        backing.frame = container.bounds
        backing.layer?.cornerRadius = radius
        stack.frame = backing.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rim.frame = backing.bounds
        let inset = rim.lineWidth / 2
        rim.path = CGPath(roundedRect: backing.bounds.insetBy(dx: inset, dy: inset), cornerWidth: radius - inset, cornerHeight: radius - inset, transform: nil)
        CATransaction.commit()
        layer?.shadowPath = CGPath(roundedRect: capsule, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
}

public extension View {
    /// Uses `.glassProminent` on macOS 26+ and `.borderedProminent` on macOS 15.
    @ViewBuilder
    func prominentGlassButtonStyle() -> some View {
        if #available(macOS 26, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
    }

    /// Uses `.glass` on macOS 26+ and `.bordered` on macOS 15.
    @ViewBuilder
    func subtleGlassButtonStyle() -> some View {
        if #available(macOS 26, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }
}
