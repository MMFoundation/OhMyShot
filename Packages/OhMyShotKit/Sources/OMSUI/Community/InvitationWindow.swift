import AppKit
import OMSCore

final class InvitationWindow: NSWindow {
    static func make() -> InvitationWindow {
        let window = InvitationWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // Hidden on screen, read by VoiceOver, which would otherwise say the window has no title.
        window.title = AppIdentity.displayName
        window.isReleasedWhenClosed = false
        // Keep the invitation above ordinary windows, on the Space the person is using when it opens.
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        return window
    }

    /// The buttons take no focus, so the window itself handles Escape.
    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

extension NSWindowController {
    func showInvitation(_ acquireLease: () -> Void) {
        acquireLease()
        window?.center()
        showWindow(nil)
        AppActivation.bringForward(window)
    }

    #if DEBUG
    /// Scripted captures keep the invitation behind the desktop picture without activating the app.
    func showInvitationBehindWallpaper(_ acquireLease: () -> Void) {
        guard let window else { return }
        acquireLease()
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.center()
        window.orderFront(nil)
    }
    #endif
}
