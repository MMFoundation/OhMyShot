import AppKit
import QuartzCore
import Testing
@testable import OMSDesign

/// The capture overlay's shortcut panel: a key's cap and a few words a row.
@MainActor
struct ShortcutPanelTests {
    private static func rows(_ count: Int) -> [ShortcutPanel.Row] {
        (0..<count).map { ShortcutPanel.Row(key: "\($0)", label: "Row \($0)") }
    }

    /// The keys change as what is being chosen does: new rows land at once, never slide or cross-fade in, and only a
    /// fade of the whole panel, asked for, animates.
    @Test func changingTheKeysAnimatesNothing() {
        let panel = ShortcutPanel()
        panel.show(Self.rows(3))
        let rows = panel.layer.sublayers ?? []
        let parts = [panel.layer] + rows + rows.flatMap { $0.sublayers ?? [] }
        #expect(parts.count == 1 + 3 * 3)
        for part in parts {
            for key in ["bounds", "position", "contents", "string", "hidden", "opacity", "backgroundColor", "foregroundColor"] {
                #expect(part.actions?[key] is NSNull, "\(part) \(key)")
            }
        }
        panel.show(Self.rows(5))
        #expect(parts.allSatisfy { $0.animationKeys() == nil })
        #expect(panel.rows == Self.rows(5))
    }

    /// Up to ten rows stand in one column; more run on in balanced columns side by side, so the panel stays short.
    @Test func aLongListRunsOnInAnotherColumn() {
        let ten = ShortcutPanel()
        ten.show(Self.rows(10))
        let twelve = ShortcutPanel()
        twelve.show(Self.rows(12))
        #expect(twelve.layer.bounds.height < ten.layer.bounds.height)
        #expect(twelve.layer.bounds.width > ten.layer.bounds.width)
        let lines = Set((twelve.layer.sublayers ?? []).filter { $0 is CATextLayer }.map(\.frame.minY))
        #expect(lines.count == 6)
        let none = ShortcutPanel()
        none.show([])
        #expect(none.layer.bounds == .zero)
    }

    /// Faded out, it stays where it stood; faded in, it comes back from clear, at once when not animated or with Reduce
    /// Motion.
    @Test func itFadesAsAWhole() {
        let panel = ShortcutPanel()
        panel.show(Self.rows(2))
        panel.layer.isHidden = false
        panel.fadeOut(animated: false)
        #expect(panel.layer.opacity == 0 && panel.layer.animation(forKey: "fade") == nil && !panel.isShown)
        panel.fadeIn(animated: true)
        #expect(panel.layer.opacity == 1 && panel.isShown)
        #expect((panel.layer.animation(forKey: "fade") != nil) == !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        panel.fadeIn(animated: false)
        #expect(panel.layer.animation(forKey: "fade") == nil)
    }

    /// Reduce Transparency makes the card opaque; Increase Contrast gives it, and each key's cap, the firmer hairline.
    @Test func itFollowsTheAccessibilityDisplaySettings() {
        let panel = ShortcutPanel()
        panel.show(Self.rows(1))
        let cap = panel.layer.sublayers?.first { !($0 is CATextLayer) }
        panel.applyAppearance(dark: true, contrast: false, opaque: false)
        #expect((panel.layer.backgroundColor?.alpha ?? 1) < 1)
        #expect(panel.layer.borderWidth == 0.5 && cap?.borderWidth == 0.5)
        panel.applyAppearance(dark: true, contrast: true, opaque: true)
        #expect(panel.layer.backgroundColor?.alpha == 1)
        #expect(panel.layer.borderWidth == 1 && cap?.borderWidth == 1)
    }
}
