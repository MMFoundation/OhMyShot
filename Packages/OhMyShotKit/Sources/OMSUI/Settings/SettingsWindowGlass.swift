import AppKit
import SwiftUI

/// Settings › General › Appearance's Liquid Glass: the Settings window's background as glass that shows what is behind
/// the window, blurred, as the capture menu that opens from the menu bar does, instead of the window's opaque color.
/// Only the background changes: the sidebar, the panes' rows and controls, and the sheets and popovers they open stay as
/// they are.
enum SettingsWindowGlass {
    /// Whether this Mac draws Liquid Glass: macOS 26 and later. macOS 15 has none, and the app's glass is opaque there,
    /// so the choice isn't offered.
    static var isAvailable: Bool {
        if #available(macOS 26, *) { true } else { false }
    }

    /// Whether the window is glass now: chosen, on a Mac that draws it, and neither Reduce Transparency nor Increase
    /// Contrast asking for opaque backgrounds, which the window then keeps until they are turned off.
    static func isShown(chosen: Bool, reduceTransparency: Bool, increaseContrast: Bool, isAvailable: Bool = isAvailable) -> Bool {
        chosen && isAvailable && !reduceTransparency && !increaseContrast
    }
}

extension View {
    /// Liquid Glass behind everything the window shows, the title bar and the toolbar included, while `isShown`.
    func settingsWindowGlass(_ isShown: Bool) -> some View {
        background {
            if #available(macOS 26, *), isShown {
                SettingsGlassBackground().ignoresSafeArea()
            }
        }
    }
}

@available(macOS 26, *)
private struct SettingsGlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowGlassView { WindowGlassView() }
    func updateNSView(_ view: WindowGlassView, context: Context) {}
}

/// Glass that makes the window it joins see-through, so the glass shows what is behind the window rather than the
/// window's own color, and puts the window back as it was when it leaves. The window's color washes over the glass, as
/// the opaque backing does inside the All-In-One bar's glass, but only partly, so the panes' text reads on whatever is
/// behind.
@available(macOS 26, *)
final class WindowGlassView: NSGlassEffectView {
    /// How much of the window's color covers the glass: the panes' text reads at 7:1 or better over a busy background,
    /// in light and dark, and the colors behind the window still show through. Glass alone gave under 3:1, and a tint
    /// of the glass less still.
    static let washOpacity = 0.6

    /// The window made see-through, held weakly as the window holds this view, and how it was.
    private weak var clearedWindow: NSWindow?
    private var wasOpaque = true
    private var formerBackground = NSColor.windowBackgroundColor

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView = GlassWash()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        contentView?.frame = bounds
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard let clearedWindow, clearedWindow !== newWindow else { return }
        clearedWindow.isOpaque = wasOpaque
        clearedWindow.backgroundColor = formerBackground
        self.clearedWindow = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // SwiftUI first adds the glass as the window is still being made, while its content view controller is set:
        // made see-through then, the window puts its title bar under the content, where the glass hides the title and
        // the window's buttons. Once the window is made, it keeps its title bar on top.
        DispatchQueue.main.async { [weak self] in self?.clearWindow() }
    }

    private func clearWindow() {
        guard let window, clearedWindow == nil else { return }
        clearedWindow = window
        wasOpaque = window.isOpaque
        formerBackground = window.backgroundColor
        window.isOpaque = false
        window.backgroundColor = .clear
    }
}

/// The window's color over the glass, at `WindowGlassView.washOpacity`, light or dark as the window is.
@available(macOS 26, *)
private final class GlassWash: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(WindowGlassView.washOpacity).cgColor
    }
}
