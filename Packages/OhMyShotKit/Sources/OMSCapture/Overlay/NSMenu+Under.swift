import AppKit

extension NSMenu {
    /// Opens the menu under `button`, over the overlay: menus float at the pop-up menu level, under the overlay's
    /// panel, which steps just below them while the menu is open.
    func popUp(under button: NSButton) {
        popUp(at: CGPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 6 : -6), in: button)
    }

    /// Opens the menu at `point` in `view`, over the overlay, as `popUp(under:)` does: Measure's menu, where the
    /// pointer was right-clicked.
    func popUp(at point: CGPoint, in view: NSView) {
        let window = view.window
        let level = window?.level
        if let window, window.level >= .popUpMenu {
            window.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        }
        popUp(positioning: nil, at: point, in: view)
        if let window, let level { window.level = level }
    }
}
