import AppKit
import Foundation
import ImageIO
import OMSCore
import OMSUI

/// Only used for failed manual delivery when there is no usable card, editor, saved file or retained
/// History record. No preview or disk backing, and no automatic clipboard write, upload or expiry.
@MainActor
final class ScreenshotRecovery {
    enum Problem: Equatable {
        case clipboardChanged, copyFailed, historyFailed, uploadFailed, uploadPending, targetFailed, saveCancelled, saveFailed(String)

        var message: String {
            switch self {
            case .clipboardChanged: String(localized: "Your clipboard changed. The newer item is still there.")
            case .copyFailed: String(localized: "Copy again or save the screenshot as a file.")
            case .historyFailed: String(localized: "The screenshot couldn’t be added to History.")
            case .uploadFailed: String(localized: "The upload didn’t finish. Save a copy or copy the screenshot.")
            case .uploadPending: String(localized: "The upload is still in progress. There’s no other saved copy.")
            case .targetFailed: String(localized: "The screenshot couldn’t be opened. Copy it or save a file.")
            case .saveCancelled: String(localized: "Saving was canceled. You can still copy or save this screenshot.")
            case .saveFailed(let message): message
            }
        }
    }

    /// A rendered PNG already exists for nearly every capture. Never store a whole CapturedFrame,
    /// original pixels behind redactions, editable marks, app names or the capture’s window title.
    private enum Pixels {
        case png(Data)
        case bitmap(CGImage)

        var cost: Int {
            switch self {
            case .png(let data): data.count
            case .bitmap(let image): image.bytesPerRow * image.height
            }
        }

        func image() async -> CGImage? {
            switch self {
            case .png(let data): await ScreenshotRecovery.decode(data)
            case .bitmap(let image): image
            }
        }
    }

    @concurrent private nonisolated static func decode(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private struct Item {
        let id = UUID()
        let pixels: Pixels
        let scale: Double
        let profile: ScreenshotFiles.OutputProfile
        var problem: Problem
    }

    private weak var files: ScreenshotFiles?
    private let panel = DeliveryNotice()
    private let receipt = DeliveryNotice()
    private(set) var revision: Int = 0
    private var queue: [Item] = [] { didSet { revision &+= 1 } }
    // Keep the exact rendered bytes while the only destination is an upload. A file
    // reopened by name after a transfer fails might already contain different pixels.
    private var inFlight: [UUID: Item] = [:]
    // Starting a new attempt supersedes a previous Discard and Quit, including
    // when the attempt ends with a canceled Save panel and the queue is unchanged.
    private var busy: UUID? { didSet { revision &+= 1 } }
    private var confirming: UUID?
    private var urgent = 0 { didSet { revision &+= 1 } }
    private let budget = 128 * 1024 * 1024
    private var canShow = true
    var hasPending: Bool { !queue.isEmpty || urgent > 0 }
    var count: Int { queue.count }
    var firstProblem: Problem? { queue.first?.problem }
    #if DEBUG
    func suppressPresentationForChecks() { canShow = false }
    func renderBehindDesktopForChecks() {
        panel.rendersBehindDesktop = true
        receipt.rendersBehindDesktop = true
    }
    var previewWindow: NSWindow? { panel.previewWindow }
    #endif

    init(files: ScreenshotFiles) { self.files = files }

    private func hasRoom(for pixels: Pixels) -> Bool {
        let used = queue.reduce(0) { $0 + $1.pixels.cost } + inFlight.values.reduce(0) { $0 + $1.pixels.cost }
        return queue.count + inFlight.count < 20 && pixels.cost <= budget - used
    }

    func reserveUpload(_ id: UUID, png: Data, scale: Double, profile: ScreenshotFiles.OutputProfile) -> Bool {
        guard inFlight[id] == nil, hasRoom(for: .png(png)) else { return false }
        inFlight[id] = Item(pixels: .png(png), scale: scale, profile: profile, problem: .uploadFailed)
        return true
    }

    func resolveUpload(_ id: UUID, recover: Bool) {
        guard let item = inFlight.removeValue(forKey: id) else { return }
        if recover { enqueue(item) }
        else { returnPages(after: item.pixels.cost) }
    }

    private func removeFirst() {
        let cost = queue.removeFirst().pixels.cost
        returnPages(after: cost)
    }

    /// Wait for the caller's local reference to drop. Large scrolling captures
    /// otherwise leave the allocator's free pages in a long-idle menu bar app.
    private func returnPages(after bytes: Int) {
        guard bytes >= 4 * 1024 * 1024 else { return }
        Task { @MainActor in MemoryRelief.returnFreedPages() }
    }

    func offer(
        image: CGImage? = nil, png: Data?, scale: Double, profile: ScreenshotFiles.OutputProfile, problem: Problem
    ) async {
        guard let pixels = png.map(Pixels.png) ?? image.map(Pixels.bitmap) else { return }
        let item = Item(pixels: pixels, scale: scale, profile: profile, problem: problem)
        // Large scrolling captures may exceed the entire budget. Do not evict an unrelated sole copy.
        if !hasRoom(for: pixels) {
            await resolveNow(item)
            return
        }
        enqueue(item)
    }

    private func enqueue(_ item: Item) {
        queue.append(item)
        if busy == nil, confirming == nil { show() }
    }

    private func resolveNow(_ item: Item) async {
        urgent += 1
        defer { urgent -= 1 }
        var reason = item.problem.message
        while true {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Save this screenshot before continuing?")
            alert.informativeText = reason + "\n" + String(localized: "There isn’t room to keep another screenshot in memory. Discarding it removes the only copy.")
            alert.addButton(withTitle: String(localized: "Save As…"))
            alert.addButton(withTitle: String(localized: "Discard")).hasDestructiveAction = true
            if alert.runModal() == .alertSecondButtonReturn { return }
            switch await save(item) {
            case .saved(let url): showSaved(url); return
            case .cancelled: continue
            case .failed(let failure): reason = failure.summary
            }
        }
    }

    func showPending() { show(focus: true) }

    /// If some other operation vetoes Quit, the screenshot must still be available.
    func canQuit() -> Bool {
        guard hasPending else { return true }
        guard busy == nil, urgent == 0 else { return false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Discard unsaved screenshots and quit?")
        alert.informativeText = String(localized: "These screenshots are only in memory. Quitting will discard them.")
        alert.addButton(withTitle: String(localized: "Keep Open"))
        alert.addButton(withTitle: String(localized: "Discard and Quit")).hasDestructiveAction = true
        let asked = revision
        guard alert.runModal() == .alertSecondButtonReturn, revision == asked, busy == nil, urgent == 0 else {
            showPending()
            return false
        }
        return true
    }

    private func show(focus: Bool = false) {
        guard canShow else { return }
        guard let current = queue.first else { panel.hide(); return }
        let id = current.id
        if confirming == id {
            let cancel = DeliveryNotice.Action(String(localized: "Keep Open")) { [weak self] in
                self?.confirming = nil
                self?.show()
            }
            panel.show(title: String(localized: "Discard the only copy?"),
                       message: String(localized: "You won’t be able to recover this screenshot."),
                       actions: [cancel, .init(String(localized: "Discard"), destructive: true) { [weak self] in
                           self?.discard(id)
                       }], close: cancel, focus: focus)
            return
        }
        let title: String = switch current.problem {
        case .historyFailed, .saveCancelled, .saveFailed, .uploadFailed, .uploadPending, .targetFailed: String(localized: "Screenshot wasn’t saved")
        case .copyFailed, .clipboardChanged: String(localized: "Screenshot wasn’t copied")
        }
        let message = current.problem.message + (queue.count > 1 ? "\n" + String(localized: "Unsaved screenshots: \(queue.count)") : "")
        let actions: [DeliveryNotice.Action] = [
            .init(String(localized: "Copy Again")) { [weak self] in
                Task { guard self?.queue.first?.id == id else { return }; await self?.copyAgain() }
            },
            .init(String(localized: "Save As…")) { [weak self] in
                Task { guard self?.queue.first?.id == id else { return }; await self?.saveAs() }
            },
        ]
        panel.show(title: title, message: message, actions: busy == nil ? actions : [],
                   close: busy == nil ? .init(String(localized: "Discard…")) { [weak self] in
                       guard let self, queue.first?.id == id, busy == nil else { return }
                       confirming = id
                       show(focus: true)
                   } : nil, focus: focus)
    }

    private func discard(_ id: UUID) {
        guard busy == nil, confirming == id, queue.first?.id == id else { return }
        confirming = nil
        removeFirst()
        show()
    }

    func copyAgain() async {
        guard let item = queue.first, let files, busy == nil, confirming == nil else { return }
        busy = item.id
        let before = files.pasteboard.changeCount
        show()
        defer { busy = nil; show() }
        guard let image = await item.pixels.image() else { queue[0].problem = .copyFailed; return }
        let png: Data? = if case .png(let data) = item.pixels { data } else { nil }
        let copied = await files.copy(.init(image), png: png, name: "OhMyShot", scale: item.scale, profile: item.profile,
                                      ifUnchangedSince: before, announcesFailure: false)
        if copied {
            removeFirst()
            if canShow {
                receipt.show(title: String(localized: "Screenshot copied"), message: "", symbol: "checkmark.circle.fill",
                             actions: [], duration: .seconds(2))
            }
        } else {
            queue[0].problem = files.pasteboard.changeCount != before ? .clipboardChanged : .copyFailed
        }
    }

    func saveAs() async {
        guard let item = queue.first, busy == nil, confirming == nil else { return }
        busy = item.id
        panel.hide()
        defer { busy = nil; show() }
        switch await save(item) {
        case .saved(let url): removeFirst(); showSaved(url)
        case .cancelled: break
        case .failed(let failure): queue[0].problem = .saveFailed(failure.summary)
        }
    }

    private func save(_ item: Item) async -> SaveOutcome {
        guard let files, let image = await item.pixels.image() else {
            return .failed(.converting(ImageExporter.ExportError.cannotRead))
        }
        let outcome = await files.saveScreenshotAs(.init(image), scale: item.scale, output: item.profile.output)
        if let saved = outcome.url, RegularFileStamp(saved) == nil {
            return .failed(.saving(CocoaError(.fileNoSuchFile), into: saved.deletingLastPathComponent()))
        }
        return outcome
    }

    func showSaved(_ url: URL) {
        showSaved([url], attempted: 1)
    }

    func showSaved(_ urls: [URL], attempted: Int) {
        guard canShow, attempted > 0 else { return }
        let files = urls.compactMap { url in RegularFileStamp(url).map { (url, $0) } }
        // Each failed save already explains the problem on the affected card.
        guard let first = files.first?.0 else { return }
        let folders = Set(files.map { $0.0.deletingLastPathComponent() })
        let folder = FileManager.default.displayName(atPath: first.deletingLastPathComponent().path(percentEncoded: false))
        let summary = String(localized: "Saved \(files.count) of \(attempted) captures")
        let title = folders.count == 1 ? String(localized: "Saved to \(folder)") : summary
        let detail = attempted == 1 ? first.lastPathComponent : folders.count == 1 ? summary : ""
        let reveal = DeliveryNotice.Action(String(localized: "Show in Finder")) { [weak self] in
            guard files.allSatisfy({ RegularFileStamp($0.0) == $0.1 }) else {
                self?.receipt.show(title: String(localized: "The saved copy moved or changed."),
                                   message: "", actions: [], duration: .seconds(4))
                return
            }
            self?.receipt.hide()
            NSWorkspace.shared.activateFileViewerSelecting(files.map(\.0))
        }
        receipt.show(title: title, message: detail, symbol: "checkmark.circle.fill", actions: [reveal],
                     close: .init(String(localized: "Dismiss")) { [weak self] in self?.receipt.hide() },
                     duration: NSWorkspace.shared.isVoiceOverEnabled ? .seconds(12) : .seconds(4))
    }
}
