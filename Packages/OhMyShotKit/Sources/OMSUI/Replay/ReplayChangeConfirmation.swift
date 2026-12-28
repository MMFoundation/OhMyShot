import AppKit
import SwiftUI

/// A sheet for Settings and a nonmodal panel for Record, after the picker
/// has closed. Recording and live output controls stay reachable in either case.
public final class ReplayChangeConfirmation: NSObject, NSWindowDelegate {
    private var window: NSPanel?
    private var answer: ((Bool) -> Void)?

    public func show(for change: ReplaySettingsChange, completion: @escaping (Bool) -> Void) {
        guard window == nil else { return completion(false) }
        answer = completion
        let view = ReplayChangeView(change: change) { [weak self] in self?.finish($0) }
        let panel = NSPanel(contentViewController: NSHostingController(rootView: view))
        panel.styleMask = [.titled, .closable, .nonactivatingPanel]
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.hidesOnDeactivate = false
        panel.sharingType = .none
        panel.title = String(localized: "Unsaved Replay", bundle: .module)
        panel.delegate = self
        window = panel
        if case .microphone = change {
            // There is no parent window after the recording picker goes away.
            panel.level = .floating
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.center()
            panel.makeKeyAndOrderFront(nil)
        } else if let parent = NSApp.keyWindow, parent.attachedSheet == nil {
            parent.beginSheet(panel) { [weak self] _ in self?.cancel() }
        } else {
            // Don't silently apply an edit when its original presenter has gone away.
            cancel()
        }
    }

    public func cancel() { finish(false) }

    public func windowWillClose(_ notification: Notification) { cancel() }

    private func finish(_ approved: Bool) {
        guard let panel = window else { return }
        window = nil
        panel.delegate = nil
        if let parent = panel.sheetParent { parent.endSheet(panel) }
        panel.orderOut(nil)
        let resolved = answer
        answer = nil
        resolved?(approved)
    }
}

private struct ReplayChangeView: View {
    let change: ReplaySettingsChange
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Discard unsaved replay?", bundle: .module).font(.headline)
            explanation.fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button { answer(false) } label: { Text("Cancel", bundle: .module) }
                    .keyboardShortcut(.defaultAction)
                Button(role: .destructive) { answer(true) } label: {
                    Text("Discard and Continue", bundle: .module)
                }
            }
        }
        .padding(20)
        .frame(width: 384)
        .onExitCommand { answer(false) }
    }

    private var explanation: Text {
        switch change {
        case .target:
            Text("Unsaved replay from a display you stop buffering will be lost. Cancel and save a clip first to keep it.", bundle: .module)
        case .duration:
            Text("A shorter buffer will discard older footage. Cancel and save a clip first to keep it.", bundle: .module)
        case .microphone:
            Text("Recording with this microphone will restart Instant Replay. Cancel and save a clip first to keep the current footage.", bundle: .module)
        default:
            Text("This change will clear the replay buffer. Cancel and save a clip first to keep the current footage.", bundle: .module)
        }
    }
}
