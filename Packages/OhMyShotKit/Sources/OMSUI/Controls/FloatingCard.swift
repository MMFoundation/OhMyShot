import AppKit
import OMSDesign

/// The text and color results share a flipped card and a fresh panel for each presentation.
enum FloatingCard {
    /// A short fade and rise, or nothing with Reduce Motion. The rise moves the card's layer, never the
    /// window: the card can change size mid-animation (switching line breaks), and a window frame
    /// animation would pull the new size back to the old one.
    static func appear(_ panel: NSPanel, layer: CALayer?) {
        panel.orderFrontRegardless()
        guard let rise = riseAnimation(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) else {
            panel.alphaValue = 1
            return
        }
        panel.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = rise.duration
            context.timingFunction = rise.timingFunction
            panel.animator().alphaValue = 1
        }
        layer?.add(rise, forKey: "rise")
    }

    static func riseAnimation(reduceMotion: Bool) -> CABasicAnimation? {
        guard !reduceMotion else { return nil }
        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = -6
        rise.toValue = 0
        rise.duration = Theme.Motion.slide
        rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return rise
    }

    /// The owner has detached this panel and can already be showing a new one by the time the fade ends.
    static func dismiss(_ panel: NSPanel, completion: @escaping () -> Void) {
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Theme.Motion.fade
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            panel.animator().alphaValue = 0
        }
        Task {
            if duration > 0 { try? await Task.sleep(for: .seconds(duration)) }
            panel.orderOut(nil)
            completion()
        }
    }

    static func installBackground(_ background: CALayer, in view: NSView) {
        view.wantsLayer = true
        view.layer?.masksToBounds = false
        background.cornerRadius = Theme.Radius.card
        background.cornerCurve = .continuous
        // The floating card's soft lift, as on Quick Access cards; the view is flipped, so a positive
        // offset falls downward.
        background.shadowColor = .black
        background.shadowOpacity = Theme.Shadow.opacity
        background.shadowRadius = Theme.Shadow.radius
        background.shadowOffset = CGSize(width: 0, height: Theme.Shadow.drop)
        view.layer?.addSublayer(background)
    }
}
