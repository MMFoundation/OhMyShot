import AppKit
import OMSDesign
import SwiftUI

/// The same sheet shows progress and the affected pages. Cancelling while reviewing must also
/// resume the reader so History can release every file it holds for the batch.
@Observable
final class CombinedTextSheet: NSObject, NSWindowDelegate {
    let count: Int
    private(set) var page = 1
    private(set) var completed = 0
    private(set) var issues: CombinedText.Issues?
    @ObservationIgnored private var panel: NSWindow?
    @ObservationIgnored private var closing: (any NSObjectProtocol)?
    @ObservationIgnored private var onCancel: (() -> Void)?
    @ObservationIgnored private var pending: CheckedContinuation<CombinedText.Decision, Never>?

    init(count: Int) {
        self.count = count
    }

    func show(on parent: NSWindow?, onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
        let host = NSHostingController(rootView: CombinedTextView(model: self))
        host.sizingOptions = .preferredContentSize
        let panel = NSWindow(contentViewController: host)
        self.panel = panel
        panel.title = String(localized: "Copy Combined Text", bundle: .module)
        panel.styleMask = parent == nil ? [.titled, .closable] : [.titled]
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        if let parent {
            closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            }
            parent.beginSheet(panel) { [weak self] _ in self?.cancel() }
        } else {
            panel.center()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func update(page: Int, completed: Int) {
        self.page = page
        self.completed = completed
    }

    func review(_ issues: CombinedText.Issues) async -> CombinedText.Decision {
        guard !Task.isCancelled, let panel else { return .cancel }
        return await withCheckedContinuation { continuation in
            pending = continuation
            self.issues = issues
            VoiceOver.announce(issues.summary, from: panel)
        }
    }

    func decide(_ decision: CombinedText.Decision) {
        let waiting = pending
        pending = nil
        issues = nil
        waiting?.resume(returning: decision)
    }

    func cancel() { onCancel?() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancel()
        return false
    }

    func dismiss() {
        onCancel = nil
        if let closing { NotificationCenter.default.removeObserver(closing) }
        closing = nil
        if let panel {
            panel.delegate = nil
            panel.sheetParent?.endSheet(panel)
            panel.orderOut(nil)
            panel.contentViewController = nil
            self.panel = nil
        }
        decide(.cancel)
    }
}

extension CombinedText.Issues {
    var summary: String {
        var lines: [String] = []
        if !blank.isEmpty {
            let pages = blank.map(String.init).joined(separator: ", ")
            lines.append(blank.count == 1
                ? String(localized: "No text found on page \(pages).", bundle: .module)
                : String(localized: "No text found on pages \(pages).", bundle: .module))
        }
        if !failed.isEmpty {
            let pages = failed.map(String.init).joined(separator: ", ")
            lines.append(failed.count == 1
                ? String(localized: "Couldn’t read page \(pages).", bundle: .module)
                : String(localized: "Couldn’t read pages \(pages).", bundle: .module))
        }
        return lines.joined(separator: "\n")
    }
}

private struct CombinedTextView: View {
    let model: CombinedTextSheet

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label { Text("Copy Combined Text", bundle: .module) } icon: { Image(systemName: "text.viewfinder") }
                .font(.headline)
            if let issues = model.issues {
                ScrollView {
                    Text(verbatim: issues.summary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .scrollBounceBehavior(.basedOnSize)
                ViewThatFits(in: .horizontal) {
                    HStack { Spacer(); choices(issues) }
                    VStack(alignment: .trailing, spacing: 6) { choices(issues) }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                ProgressView(value: Double(model.completed), total: Double(model.count)) {
                    Text("Reading screenshot \(model.page) of \(model.count) on this Mac…", bundle: .module)
                        .monospacedDigit()
                }
                .frame(maxHeight: .infinity)
                HStack { Spacer(); cancel }
            }
        }
        .frame(width: 420, height: 166)
        .padding(20)
    }

    private var cancel: some View {
        Button { model.cancel() } label: { Text("Cancel", bundle: .module) }
            .keyboardShortcut(.cancelAction)
    }

    @ViewBuilder private func choices(_ issues: CombinedText.Issues) -> some View {
        if issues.failed.isEmpty && !issues.hasText {
            Button { model.cancel() } label: { Text("OK", bundle: .module) }
                .keyboardShortcut(.defaultAction)
                .onExitCommand { model.cancel() }
        } else {
            cancel
            if issues.hasText {
                Button { model.decide(.copyAvailable) } label: { Text("Copy Available Text", bundle: .module) }
                    .keyboardShortcut(issues.failed.isEmpty ? .defaultAction : nil)
            }
            if !issues.failed.isEmpty {
                Button { model.decide(.retry) } label: { Text("Retry", bundle: .module) }
                    .help(Text("Retry Failed Pages", bundle: .module))
                    .accessibilityLabel(Text("Retry Failed Pages", bundle: .module))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
