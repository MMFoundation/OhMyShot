import Darwin
import Foundation

/// An ordered selection of the visible images. The caller holds retention leases while reading.
/// A history ID survives edits, so also check the content revision and the file actually on disk.
public struct HistoryImageBatch: Sendable {
    public enum Failure: LocalizedError, Equatable, Sendable {
        case invalidSelection
        case changed
        public var errorDescription: String? {
            switch self {
            case .invalidSelection: String(localized: "Select screenshots only.", bundle: .module)
            case .changed: String(localized: "A selected screenshot changed or was deleted. Select it again.", bundle: .module)
            }
        }
    }

    public let items: [HistoryItem]
    private let store: HistoryStore
    private struct Revision: Sendable, Equatable {
        let file: UInt64
        let size: Int64
        let seconds: Int
        let nanos: Int
    }

    private let fileRevisions: [Revision]

    public init(_ items: [HistoryItem], store: HistoryStore) throws {
        guard !items.isEmpty, items.allSatisfy({ $0.kind == .screenshot }),
              Set(items.map(\.id)).count == items.count else { throw Failure.invalidSelection }
        self.items = items
        self.store = store
        fileRevisions = try items.map { item in
            try Task.checkCancellation()
            return try Self.revision(of: item, store: store)
        }
    }

    public func file(at index: Int) throws -> URL {
        try Task.checkCancellation()
        guard items.indices.contains(index) else { throw Failure.invalidSelection }
        let item = items[index]
        guard try Self.revision(of: item, store: store) == fileRevisions[index] else { throw Failure.changed }
        return store.fileURL(for: item)
    }

    /// Call after asynchronous reads and before publishing any result from the batch.
    public func validate() throws {
        for index in items.indices { _ = try file(at: index) }
    }

    private static func revision(of item: HistoryItem, store: HistoryStore) throws -> Revision {
        // Include the status-change time. An external editor may preserve mtime and byte count.
        let url = store.fileURL(for: item)
        var info = stat()
        guard let current = store.item(forFileAt: url), current.id == item.id, current.kind == .screenshot,
              current.effectiveContentRevision == item.effectiveContentRevision,
              lstat(url.path(percentEncoded: false), &info) == 0, (info.st_mode & S_IFMT) == S_IFREG
        else { throw Failure.changed }
        return Revision(file: UInt64(info.st_ino), size: info.st_size,
                        seconds: info.st_ctimespec.tv_sec, nanos: info.st_ctimespec.tv_nsec)
    }
}
