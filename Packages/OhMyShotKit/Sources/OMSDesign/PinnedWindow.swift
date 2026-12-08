import AppKit

/// How a window kept on screen for reference sits among the others: a pin, or a measurement pinned from Measure.
/// Borderless and clear, at the floating level (above every app's normal windows, under the menu bar, the Dock, and
/// menus), on every Space and over full-screen apps, left out of the window cycle, there while the app is not in front,
/// and with no window animation.
public enum PinnedWindow {
    public static let level = NSWindow.Level.floating
    public static let collectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

    /// Sets `panel` up as one. One that covers a whole display also stays put as the screen does while Mission Control
    /// spreads the windows out, as the guides' canvas does. Its shadow, and whether it takes clicks, are its own.
    @MainActor
    public static func configure(_ panel: NSPanel, coversDisplay: Bool = false) {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = level
        panel.collectionBehavior = coversDisplay ? collectionBehavior.union(.stationary) : collectionBehavior
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
    }
}
