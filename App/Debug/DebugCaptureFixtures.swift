#if DEBUG
import Foundation
import OMSCapture
import OMSCore

/// Only the exact files created by these checks in this run are eligible for cleanup. A retained
/// card can be edited, or its file replaced, while a check is waiting for another operation.
final class DebugCaptureFixtures {
    typealias File = RegularFileStamp

    private let history: HistoryStore
    private let didRemove: ([UUID]) -> Void
    private var records: [UUID: (item: HistoryItem, file: File)] = [:]

    init(history: HistoryStore, didRemove: @escaping ([UUID]) -> Void) {
        self.history = history
        self.didRemove = didRemove
    }

    func register(_ item: HistoryItem) {
        let url = history.fileURL(for: item)
        guard let current = history.item(forFileAt: url), current.id == item.id,
              current.effectiveContentRevision == item.effectiveContentRevision, let file = File(url) else { return }
        records[item.id] = (current, file)
    }

    func current(_ item: HistoryItem) -> HistoryItem? {
        guard let record = records[item.id], record.item.fileName == item.fileName,
              record.item.effectiveContentRevision == item.effectiveContentRevision else { return nil }
        let url = history.fileURL(for: item)
        guard let current = history.item(forFileAt: url), current == record.item, File(url) == record.file else { return nil }
        return current
    }

    func remove(_ item: HistoryItem) {
        if delete(item) { didRemove([item.id]) }
    }

    func removeAll(since cutoff: Date = .distantPast) -> Int {
        let candidates = records.values.map(\.item).filter { $0.createdAt > cutoff }
        let removed = candidates.filter(delete).map(\.id)
        if !removed.isEmpty { didRemove(removed) }
        return removed.count
    }

    private func delete(_ item: HistoryItem) -> Bool {
        guard let current = current(item), !current.isFavorite, history.deleteIfPresent(current) else { return false }
        records[item.id] = nil
        return true
    }
}

/// Carried by one overlay and its eventual delivery, even when the demo URL handler has returned.
enum DebugCaptureSource {
    case frozen
    case allInOne(keepsArea: Bool)
    case timer(CapturedFrame)
}
#endif
