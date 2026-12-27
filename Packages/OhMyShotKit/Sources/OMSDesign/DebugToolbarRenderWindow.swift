#if DEBUG
import AppKit

/// An unshown toolbar window behind the desktop picture. The caller installs its content before ordering it front.
@MainActor
package func debugToolbarRenderWindow(size: CGSize, margin: CGFloat, dark: Bool) -> NSWindow {
    let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: size.width + margin * 2, height: size.height + margin * 2),
        styleMask: [.borderless], backing: .buffered, defer: false
    )
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
    if let screen = NSScreen.screens.first {
        window.setFrameOrigin(CGPoint(x: screen.frame.midX - window.frame.width / 2, y: screen.frame.midY - window.frame.height / 2))
    }
    return window
}
#endif
