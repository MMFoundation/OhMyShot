import AppKit
import CoreGraphics
import OMSCore
import OMSDesign
import QuartzCore

/// Transparent, click-through floating overlay that renders Live Translate output over the live desktop.
///
/// The window lets every mouse and keyboard event pass straight through so the user can scroll web pages,
/// flip manga chapters, or play games unhindered. Because it uses standard window sharing, external streaming
/// tools (OBS, Discord) can see the translations, while OhMyShot's own screen captures exclude it unless
/// `windowID` is explicitly included (when "Show live translations in recordings" is turned on).
public final class LiveTranslationOverlay {
    private var panel: OverlayPanel?
    private var imageLayer: CALayer?
    private var lease: ActiveResources.Lease?

    public init() {}

    isolated deinit {
        hide()
    }

    public var isShowing: Bool { panel != nil }

    /// The overlay panel's `CGWindowID` while visible, for optional inclusion in screen recordings.
    public var windowID: CGWindowID? {
        guard let panel, panel.windowNumber > 0 else { return nil }
        return CGWindowID(panel.windowNumber)
    }

    /// Shows or updates the transparent translation bitmap `image` (`scale` pixels per point) over `frame` (AppKit global points).
    public func show(_ image: CGImage, scale: CGFloat, over frame: CGRect, coversDisplay: Bool) {
        let targetPanel = ensurePanel(frame: frame, coversDisplay: coversDisplay)
        if targetPanel.frame != frame {
            targetPanel.setFrame(frame, display: false)
        }
        guard let layer = imageLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = CGRect(origin: .zero, size: frame.size)
        layer.contentsScale = max(scale, 1)
        layer.contents = image
        CATransaction.commit()
        if !targetPanel.isVisible {
            targetPanel.orderFrontRegardless()
        }
    }

    public func move(to frame: CGRect) {
        panel?.setFrameOrigin(frame.origin)
    }

    /// Clears the rendered overlay content while keeping the panel ready for the next translated frame.
    public func clear() {
        guard let layer = imageLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = nil
        CATransaction.commit()
    }

    /// Hides and tears down the overlay panel immediately.
    public func hide() {
        panel?.orderOut(nil)
        panel = nil
        imageLayer = nil
        lease = nil
    }

    private func ensurePanel(frame: CGRect, coversDisplay: Bool) -> OverlayPanel {
        if let panel {
            PinnedWindow.configure(panel, coversDisplay: coversDisplay)
            panel.ignoresMouseEvents = true
            return panel
        }
        let panel = OverlayPanel(frame: frame, coversDisplay: coversDisplay)
        let content = NSView(frame: CGRect(origin: .zero, size: frame.size))
        content.wantsLayer = true
        content.autoresizingMask = [.width, .height]
        let layer = CALayer()
        layer.frame = content.bounds
        layer.contentsGravity = .resize
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        content.layer?.addSublayer(layer)
        panel.contentView = content
        self.panel = panel
        self.imageLayer = layer
        self.lease = ActiveResources.shared.acquire(.window)
        return panel
    }
}

private final class OverlayPanel: NSPanel {
    init(frame: CGRect, coversDisplay: Bool) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        PinnedWindow.configure(self, coversDisplay: coversDisplay)
        hasShadow = false
        ignoresMouseEvents = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
