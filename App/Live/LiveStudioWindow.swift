import AppKit
import OMSCapture
import SwiftUI

/// An independent live desk. The existing recording command and the post-production Studio are unchanged.
@MainActor
final class LiveStudioWindow: NSWindowController, NSWindowDelegate {
    let model: LiveStudioModel
    private let didClose: () -> Void
    private var completing = false
    private var forced = false
    private var confirmation: NSAlert?
    private var closeReplies: [(Bool) -> Void] = []

    init(model: LiveStudioModel = LiveStudioModel(), didClose: @escaping () -> Void) {
        self.model = model
        self.didClose = didClose
        let view = NSHostingController(rootView: LiveStudioView(model: model))
        let window = NSWindow(contentViewController: view)
        window.identifier = WindowCatalog.privateMonitorID
        window.title = String(localized: "Live Production")
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.setContentSize(NSSize(width: 1120, height: 760))
        window.center()
        super.init(window: window)
        window.delegate = self
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.screensDidSleepNotification] {
            center.addObserver(self, selector: #selector(stopForPrivacy), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(stopForPrivacy),
                                                            name: .init("com.apple.screenIsLocked"), object: nil)
        model.updateEngine()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidMiniaturize(_ notification: Notification) {
        model.setMonitorVisible(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        model.setMonitorVisible(true)
    }

    @objc private func stopForPrivacy() {
        forced = true
        window?.orderOut(nil)
        model.stopForPrivacy()
        if let confirmation, let parent = confirmation.window.sheetParent {
            parent.endSheet(confirmation.window, returnCode: .alertFirstButtonReturn)
        } else {
            requestClose(confirm: false)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        requestClose(confirm: true)
        return false
    }

    func requestClose(confirm: Bool, completion: ((Bool) -> Void)? = nil) {
        if let completion { closeReplies.append(completion) }
        guard !completing else { return }
        if confirm && model.locked && !forced, let window {
            guard window.attachedSheet == nil else { reply(false); return }
            completing = true
            let alert = NSAlert()
            alert.messageText = String(localized: "Stop live output and close?")
            alert.informativeText = String(localized: "This stops the stream and virtual camera and finishes the local recording.")
            alert.addButton(withTitle: String(localized: "Stop and Close"))
            alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
            confirmation = alert
            alert.beginSheetModal(for: window) { [self] answer in
                confirmation = nil
                completing = false
                if forced || answer == .alertFirstButtonReturn { requestClose(confirm: false) }
                else { reply(false) }
            }
            return
        }
        completing = true
        // The confirmed Stop and Close action owns the cutoff, even if finishing the movie has to wait.
        model.stopForPrivacy()
        Task { [self] in
            let finished = await model.shutdown()
            if !finished && !forced {
                let alert = NSAlert()
                alert.messageText = String(localized: "Couldn’t finish the recording. Check the file before closing this window.")
                alert.addButton(withTitle: String(localized: "Close"))
                if let folder = model.failedMovieFolder {
                    alert.addButton(withTitle: String(localized: "Show in Finder"))
                    if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(folder) }
                } else {
                    alert.runModal()
                }
            }
            window?.close()
            reply(finished)
        }
    }

    func windowWillClose(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        if model.shutdownTask == nil {
            model.stopForPrivacy()
            Task { [model] in _ = await model.shutdown() }
        }
        didClose()
    }

    private func reply(_ success: Bool) {
        let callbacks = closeReplies
        closeReplies = []
        Task { for callback in callbacks { callback(success) } }
    }
}

extension CompositionRoot {
    func presentLiveStudio() {
        if let liveStudio { liveStudio.present(); return }
        let controller = LiveStudioWindow { [weak self] in self?.liveStudio = nil }
        liveStudio = controller
        controller.present()
    }
}
