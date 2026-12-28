import AppKit
import Foundation
import OMSCore
import OMSDesign
import SwiftUI

public final class ReleaseNotesWindowController: NSWindowController, NSWindowDelegate {
    public var onClose: (() -> Void)?

    private var windowLease: ActiveResources.Lease?

    public init(version: String, markdown: String, banner: NSImage? = nil) {
        let window = ReleaseNotesWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 720),
                                        styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "What’s New in OhMyShot", bundle: .module)
        window.minSize = NSSize(width: 540, height: 540)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        // The notes are in a plain content view, sized with it, never the content view themselves: as the window's
        // content view, a hosting view sets the window's smallest and largest sizes (`sizingOptions`), the notes' own
        // minimum, far smaller, in place of the 540 × 540 above, or none at all with no options.
        let notes = NSHostingView(rootView: ReleaseNotesView(version: version, markdown: markdown, banner: banner) { [weak self] in self?.close() })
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
    let version: String
    let markdown: String
    let banner: NSImage?
    let done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                ReleaseNotesDocument(version: version, markdown: markdown, artwork: banner)
            }
            Divider()
            HStack {
                Spacer()
                Button(action: done) { Text("Let’s Go", bundle: .module).padding(.horizontal, 8) }
                    .prominentGlassButtonStyle().controlSize(.large).keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 28).padding(.vertical, 18)
        }.background(Color(nsColor: .windowBackgroundColor))
    }
}

struct ReleaseNotesDocument: View {
    let version: String
    let markdown: String
    let artwork: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ReleaseVersionRow(version: version, artwork: artwork)
            MarkdownNotes(markdown: markdown)
        }
        .padding(.horizontal, 28).padding(.vertical, 22)
    }
}

/// One compact brand and version row. The first heading belongs to the release itself.
struct ReleaseVersionRow: View {
    let version: String
    let artwork: NSImage?

    var body: some View {
        HStack(spacing: 14) {
            Image("Wordmark", bundle: .module).resizable().scaledToFit().frame(height: 22)
                .environment(\.colorScheme, artwork == nil ? .light : .dark)
                .accessibilityLabel(Text(verbatim: "OhMyShot"))
            Spacer(minLength: 0)
            Text("Version \(version)", bundle: .module)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(artwork == nil ? Color(cgColor: Theme.Brand.color(Theme.Brand.ink)) : .white)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20).padding(.vertical, 18)
        .frame(maxWidth: .infinity, minHeight: 70)
        .background {
            if let artwork {
                Image(nsImage: artwork).resizable().scaledToFill()
                    .overlay(.black.opacity(0.55)).accessibilityHidden(true)
            } else {
                LinearGradient(colors: [Color(cgColor: Theme.Brand.color(Theme.Brand.groundStart)),
                                        Color(cgColor: Theme.Brand.color(Theme.Brand.groundEnd))],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Block layout plus Foundation's Markdown inline parser; no web content, scripts or remote assets.
private struct MarkdownNotes: View {
    let markdown: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                if block.hasPrefix("```") {
                    Text(block.components(separatedBy: "\n").dropFirst().dropLast().joined(separator: "\n"))
                        .font(.system(size: 12, design: .monospaced)).padding(14).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                } else if block == "---" {
                    Divider()
                } else if block.hasPrefix(Self.bullet) {
                    // The bullet stands in a column of its own, so a wrapped line starts under the text, not under it.
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "•").accessibilityHidden(true)
                        Text(ReleaseNotes.inline(String(block.dropFirst(Self.bullet.count)), referencesIn: markdown))
                            .lineSpacing(6).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 14))
                } else {
                    let heading = block.prefix(while: { $0 == "#" }).count
                    let content = heading > 0 ? String(block.dropFirst(heading)).trimmingCharacters(in: .whitespaces) : block
                    Text(ReleaseNotes.inline(content, referencesIn: markdown))
                        .font(heading > 0 ? .system(size: heading <= 2 ? 20 : 16, weight: .semibold) : .system(size: 14))
                        .lineSpacing(6).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, heading > 0 && index > 0 ? 10 : 0)
                        .accessibilityAddTraits(heading > 0 ? .isHeader : [])
                }
            }
        }.textSelection(.enabled)
    }

    /// How `blocks` marks a list item.
    private static let bullet = "• "

    private var blocks: [String] {
        var result: [String] = [], paragraph: [String] = []
        var code = false
        func flush() { if !paragraph.isEmpty { result.append(paragraph.joined(separator: "\n")); paragraph = [] } }
        for line in markdown.components(separatedBy: .newlines) {
            if line.hasPrefix("```") {
                if code { paragraph.append(line); flush() } else { flush(); paragraph.append(line) }
                code.toggle()
            } else if code { paragraph.append(line) }
            else if line.hasPrefix("[") && line.contains("]: ") { continue }
            else if line.isEmpty { flush() }
            else if line.hasPrefix("#") || line.hasPrefix("- ") || line == "---" {
                flush(); result.append(line.hasPrefix("- ") ? Self.bullet + line.dropFirst(2) : line)
            } else { paragraph.append(line) }
        }
        if code { paragraph.append("```") }
        flush()
        return result
    }
}
