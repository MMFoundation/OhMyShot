import AppKit
import Foundation
import Observation
import OMSCore
import OMSDesign

/// The active transaction outlives the History window and the card stack. A lease protects the
/// existing file even under Never retention. No screenshots, views or thumbnails live here.
@MainActor
@Observable
public final class CaptureUndoController {
    private struct Ticket {
        let capture: UUID
        let wording: String
        let history: HistoryModel.PendingTrash?
        let release: () -> Void
        let undo: () -> Bool
        let commit: () -> Void
        let irreversible: () -> Bool
        let pause: () -> () -> Void
        var detached = false
    }

    public private(set) var revision = 0
    private var tickets: [Ticket] = [] { didSet { revision &+= 1 } }
    @ObservationIgnored private var resumes: [() -> Void]?
    @ObservationIgnored private var historyDeadlines: [UUID: ContinuousClock.Instant] = [:]
    @ObservationIgnored var confirmQuit: (Int) -> Bool = { count in
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Finish pending deletions and quit?", bundle: .module)
        alert.informativeText = String(localized: "Quitting ends Undo. Captures or editable originals that can’t be restored: \(count).", bundle: .module)
        alert.addButton(withTitle: String(localized: "Keep Open", bundle: .module))
        alert.addButton(withTitle: String(localized: "Delete and Quit", bundle: .module)).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
    private let acquireLease: (UUID) -> () -> Void
    private let restoreCard: (HistoryItem) -> Void
    @ObservationIgnored private weak var historyOwner: HistoryModel?
    @ObservationIgnored private var historyTimers: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var historyHovered = false
    @ObservationIgnored private var delay = Duration.seconds(5)
    @ObservationIgnored private let notice = DeliveryNotice()
    @ObservationIgnored private let error = CopiedHUD(minimumHold: .seconds(3))
    @ObservationIgnored var showsNotice = true

    public init(acquireLease: @escaping (UUID) -> () -> Void = { _ in {} }, restoreCard: @escaping (HistoryItem) -> Void = { _ in }) {
        self.acquireLease = acquireLease
        self.restoreCard = restoreCard
    }

    public var canUndo: Bool { !tickets.isEmpty }
    public var pendingIDs: Set<UUID> { Set(tickets.map(\.capture)) }
    var historyPending: [HistoryModel.PendingTrash] { tickets.compactMap(\.history) }
    func contains(_ id: UUID) -> Bool { tickets.contains { $0.capture == id } }

    @discardableResult
    public func undoLast() -> Bool {
        guard let last = tickets.last else { return false }
        return last.undo()
    }

    /// A modal event loop can run timers. Freeze both surfaces before asking about any other loss.
    /// A cancelled Quit restores exactly the unexpired part of each countdown.
    public func whilePaused<T>(_ operation: () -> T) -> T {
        guard resumes == nil else { return operation() }
        resumes = tickets.map { $0.pause() }
        defer {
            let pending = resumes ?? []
            resumes = nil
            for resume in pending { resume() }
        }
        return operation()
    }

    public func canQuit() -> Bool {
        guard canUndo else { return true }
        let losses = tickets.filter { $0.irreversible() }.count
        guard losses > 0 else { return true }
        let previous = revision
        return whilePaused { confirmQuit(losses) && previous == revision }
    }

    /// Finder can restore an ordinary, unedited file and the accompanying Studio project.
    /// An editable original or annotation sidecar is permanently removed by HistoryStore.
    static func losesEdits(_ item: HistoryItem, in store: HistoryStore) -> Bool {
        store.hasOriginal(item) || FileManager.default.fileExists(atPath: store.annotationsURL(for: item).path(percentEncoded: false))
    }

    public func finishOnQuit() {
        for ticket in tickets where contains(ticket.capture) { ticket.commit() }
    }

    /// Card timers remain attached to their original request even after Close All hides the stack.
    func trackCard(id: UUID, wording: String, undo: @escaping () -> Bool, commit: @escaping () -> Void,
                   irreversible: @escaping () -> Bool, pause: @escaping () -> () -> Void) {
        guard !contains(id) else { return }
        tickets.append(Ticket(capture: id, wording: wording, history: nil, release: acquireLease(id), undo: undo,
                              commit: commit, irreversible: irreversible, pause: pause))
        if resumes != nil { let resume = pause(); resumes?.append(resume) }
    }

    func detachCard(_ id: UUID) {
        guard let index = tickets.firstIndex(where: { $0.capture == id && $0.history == nil }) else { return }
        tickets[index].detached = true
        refreshNotice()
    }

    func finishCard(_ id: UUID) {
        guard let index = tickets.firstIndex(where: { $0.capture == id && $0.history == nil }) else { return }
        let ticket = tickets.remove(at: index)
        ticket.release()
        refreshNotice()
    }

    func attach(_ model: HistoryModel) {
        historyOwner = model
        for index in tickets.indices where tickets[index].history != nil { tickets[index].detached = false }
        refreshNotice()
    }

    func detach(_ model: HistoryModel) {
        guard historyOwner === model else { return }
        historyOwner = nil
        setHistoryHovered(false)
        for index in tickets.indices where tickets[index].history != nil { tickets[index].detached = true }
        refreshNotice()
    }

    func stageHistory(_ pending: HistoryModel.PendingTrash, store: HistoryStore, delay: Duration,
                      isBeingEdited: @escaping (HistoryItem) -> Bool, remove: @escaping (HistoryItem) throws -> Void) {
        let item = pending.item
        guard !contains(item.id) else { return }
        self.delay = delay
        let id = pending.id
        tickets.append(Ticket(capture: item.id, wording: CaptureDeletionWording(immediately: pending.immediately).done, history: pending, release: acquireLease(item.id), undo: { [weak self] in
            guard let self, let ticket = takeHistory(id) else { return false }
            defer { ticket.release() }
            guard FileManager.default.fileExists(atPath: store.fileURL(for: item).path(percentEncoded: false)) else {
                historyOwner?.items.removeAll { $0.id == item.id }
                return false
            }
            // An open history grid is not a file holder. Give a transient capture a real card
            // before releasing its last hold, even when the grid is still on screen.
            let current = store.item(id: item.id) ?? item
            if historyOwner == nil || historyOwner?.settings.historyRetention == .never { restoreCard(current) }
            historyOwner?.restorePendingTrash(current)
            VoiceOver.announce(String(localized: "Restored", bundle: .module), from: historyOwner?.window)
            return true
        }, commit: { [weak self] in
            guard let self, let ticket = takeHistory(id) else { return }
            defer { ticket.release() }
            if let historyOwner {
                if !historyOwner.commit([pending]), historyOwner.settings.historyRetention == .never {
                    restoreCard(store.item(id: item.id) ?? item)
                }
                return
            }
            // Capture only the operation and the item. Retaining the model here would keep its
            // window, search index and cached thumbnails alive across close/reopen.
            guard let current = store.item(id: item.id),
                  current.effectiveContentRevision == item.effectiveContentRevision,
                  RegularFileStamp(store.fileURL(for: current)) == pending.expectedPrimary else {
                if let latest = store.item(id: item.id) { restoreCard(latest) }
                if showsNotice { self.error.show(String(localized: "The capture changed. Nothing was deleted.", bundle: .module),
                                                 near: NSEvent.mouseLocation) }
                return
            }
            do {
                guard !isBeingEdited(item) else { throw CocoaError(.userCancelled) }
                try remove(item)
            } catch {
                restoreCard(store.item(id: item.id) ?? item)
                let message = isBeingEdited(item) ? String(localized: "Close the capture’s editor first.", bundle: .module)
                    : error.localizedDescription
                if showsNotice { self.error.show(message, near: NSEvent.mouseLocation) }
            }
        }, irreversible: {
            pending.immediately || Self.losesEdits(item, in: store)
        }, pause: { [weak self] in self?.pauseHistory(id) ?? {} }))
        if !historyHovered { schedule(id) }
    }

    private func pauseHistory(_ id: UUID) -> () -> Void {
        guard let deadline = historyDeadlines.removeValue(forKey: id) else { return {} }
        historyTimers.removeValue(forKey: id)?.cancel()
        let remaining = max(.zero, ContinuousClock.now.duration(to: deadline))
        return { [weak self] in
            guard let self, !historyHovered, historyTimers[id] == nil, historyPending.contains(where: { $0.id == id }) else { return }
            schedule(id, remaining: remaining)
        }
    }

    private func schedule(_ id: UUID, remaining: Duration? = nil) {
        historyTimers[id]?.cancel()
        let delay = remaining ?? self.delay
        historyDeadlines[id] = ContinuousClock.now.advanced(by: delay)
        if resumes != nil {
            let resume = pauseHistory(id)
            resumes?.append(resume)
            return
        }
        historyTimers[id] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.tickets.first { $0.history?.id == id }?.commit()
        }
    }

    func setHistoryHovered(_ hovered: Bool) {
        guard hovered != historyHovered else { return }
        historyHovered = hovered
        if hovered {
            for timer in historyTimers.values { timer.cancel() }
            historyTimers.removeAll()
            historyDeadlines.removeAll()
        } else {
            for pending in historyPending { schedule(pending.id) }
        }
    }

    private func takeHistory(_ id: UUID) -> Ticket? {
        guard let index = tickets.firstIndex(where: { $0.history?.id == id }) else { return nil }
        historyTimers.removeValue(forKey: id)?.cancel()
        historyDeadlines[id] = nil
        let ticket = tickets.remove(at: index)
        if !tickets.contains(where: { $0.history != nil }) { historyHovered = false }
        refreshNotice()
        return ticket
    }

    /// Stops a superseded timer without executing a second removal. The caller holds on to the
    /// returned release until its own removal (or restoration on failure) is finished.
    func takeHistoryRelease(_ id: UUID) -> (() -> Void)? { takeHistory(id)?.release }

    func undoHistory() -> Bool {
        while let ticket = tickets.last(where: { $0.history != nil }) {
            if ticket.undo() { return true }
            if contains(ticket.capture) { break }
        }
        return false
    }

    func commitHistory() {
        for ticket in tickets where ticket.history != nil { ticket.commit() }
    }

    private func refreshNotice() {
        guard showsNotice else { return }
        guard let ticket = tickets.last(where: \.detached) else { notice.hide(); return }
        notice.show(title: ticket.wording, message: "",
                    symbol: "trash", actions: [.init(String(localized: "Undo", bundle: .module)) { _ = ticket.undo() }])
    }
}
