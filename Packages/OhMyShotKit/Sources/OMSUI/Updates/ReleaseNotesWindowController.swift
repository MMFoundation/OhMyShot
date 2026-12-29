import AppKit
import Foundation
import OMSCore
import SwiftUI

public final class ReleaseNotesWindowController: NSWindowController, NSWindowDelegate {
    public var onClose: (() -> Void)?

    private var windowLease: ActiveResources.Lease?

    public convenience init(version: String, markdown: String, banner: NSImage? = nil) {
        self.init(release: .init(version: version, markdown: markdown), banner: banner)
    }

    public init(release: ReleaseNotes.Edition, previous: [ReleaseNotes.Edition] = [], banner: NSImage? = nil) {
        let window = ReleaseNotesWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 720),
                                        styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "What’s New in OhMyShot", bundle: .module)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 540, height: 540)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        // The notes are in a plain content view, sized with it, never the content view themselves: as the window's
        // content view, a hosting view sets the window's smallest and largest sizes (`sizingOptions`), the notes' own
        // minimum, far smaller, in place of the 540 × 540 above, or none at all with no options.
        let notes = NSHostingView(rootView: ReleaseNotesView(release: release, previous: previous, banner: banner) { [weak self] in self?.close() })
        notes.sizingOptions = []
        notes.autoresizingMask = [.width, .height]
        let content = NSView()
        content.addSubview(notes)
        window.contentView = content
        notes.frame = content.bounds
        window.delegate = self
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    public func present() {
        if windowLease == nil {
            windowLease = ActiveResources.shared.acquire(.window)
        }
        showWindow(nil)
        AppActivation.bringForward(window)
    }

    public func windowWillClose(_ notification: Notification) {
        windowLease?.end()
        windowLease = nil
        AppActivation.windowWillClose(window)
        onClose?()
    }

    #if DEBUG
    /// For scripted captures: the window as it is shown, but behind the desktop picture, never in front of anyone.
    public func showBehindWallpaper() {
        guard let window else { return }
        if windowLease == nil {
            windowLease = ActiveResources.shared.acquire(.window)
        }
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.center()
        window.orderFront(nil)
    }
    #endif
}

/// Closes on Escape when no control handles it.
private final class ReleaseNotesWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

private struct ReleaseNotesView: View {
    let releases: [ReleaseNotes.Edition]
    let banner: NSImage?
    let done: () -> Void
    @Environment(\.locale) private var locale
    @State private var selection: ReleaseNotes.Edition

    init(release: ReleaseNotes.Edition, previous: [ReleaseNotes.Edition], banner: NSImage?, done: @escaping () -> Void) {
        releases = [release] + previous
        self.banner = banner
        self.done = done
        _selection = State(initialValue: release)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                ReleaseNotesDocument(edition: selection, artwork: banner)
            }
            .id(selection.version)
            Divider()
            HStack(spacing: 16) {
                if releases.count > 1 { history }
                Spacer()
                Button(action: done) { Text("Let’s Go", bundle: .module).padding(.horizontal, 12) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 30).padding(.vertical, 15)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var history: some View {
        Menu {
            ForEach(releases) { release in
                Button {
                    selection = release
                } label: {
                    let version = String(localized: "Version \(release.version)", bundle: .module)
                    let date = release.dateLabel(in: locale).map { "   ·   " + $0 } ?? ""
                    Text(verbatim: version + date)
                    if selection.id == release.id { Image(systemName: "checkmark") }
                }
                .accessibilityAddTraits(selection.id == release.id ? .isSelected : [])
            }
        } label: {
            Label {
                Text("Version History", bundle: .module)
            } icon: {
                Image(systemName: "clock.arrow.circlepath")
            }
        }
        .menuStyle(.borderlessButton).fixedSize()
    }
}
