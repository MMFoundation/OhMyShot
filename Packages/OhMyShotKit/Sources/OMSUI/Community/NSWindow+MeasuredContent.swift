import AppKit
import SwiftUI

extension NSWindow {
    /// Makes `content` the window's content, the window as large as it asks for below the title bar it runs under
    /// (`.fullSizeContentView`), measured once, here. SwiftUI then sets nothing of the window's size (`sizingOptions`):
    /// when it did, AppKit resized the window to SwiftUI's size as it laid the window out, the resize moved the title
    /// bar's safe area that size counts in, and SwiftUI asked for another layout. On macOS 26.3 that went on until
    /// AppKit gave up and stopped the app.
    func setContent<Content: View>(measuredOnce content: NSHostingController<Content>) {
        content.sizingOptions = []
        contentViewController = content
        let size = content.sizeThatFits(in: CGSize(width: CGFloat.infinity, height: .infinity))
        let titled = styleMask.subtracting(.fullSizeContentView)
        setContentSize(NSWindow.frameRect(forContentRect: CGRect(origin: .zero, size: size), styleMask: titled).size)
    }
}
