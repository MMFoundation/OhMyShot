import AppKit
import Foundation
import OMSCore

/// A batch keeps only the text between pages. Page numbers always refer to the original grid order,
/// including when a retry reads only the missing pages.
enum CombinedText {
    struct Issues: Equatable {
        let blank: [Int]
        let failed: [Int]
        let hasText: Bool
    }

    enum Decision { case retry, copyAvailable, cancel }

    enum Outcome: Equatable, Sendable {
        case copied(Int), noText, cancelled, clipboardChanged, selectionChanged, invalidSelection, writeFailed

        var message: String? {
            switch self {
            case .copied(let count): TextCopy.copied(characters: count).message
            case .noText: TextCopy.noText.message
            case .cancelled: nil
            case .clipboardChanged: String(localized: "The clipboard changed. No text was copied.", bundle: .module)
            case .selectionChanged: HistoryImageBatch.Failure.changed.errorDescription
            case .invalidSelection: HistoryImageBatch.Failure.invalidSelection.errorDescription
            case .writeFailed: String(localized: "Couldn’t copy", bundle: .module)
            }
        }
    }

    @concurrent
    private nonisolated static func prepare(_ items: [HistoryItem], in store: HistoryStore) async throws -> HistoryImageBatch {
        try HistoryImageBatch(items, store: store)
    }

    static func run(
        _ items: [HistoryItem], in store: HistoryStore, canRead: (HistoryItem) -> Bool,
        read: (URL) async throws -> String?, progress: (Int, Int) -> Void, review: (Issues) async -> Decision,
        pasteboard: NSPasteboard, changeCount: Int, isLatest: () -> Bool
    ) async -> Outcome {
        guard items.count >= 2 else { return .invalidSelection }
        func checkRequest() throws {
            guard isLatest(), !Task.isCancelled else { throw CancellationError() }
            guard pasteboard.changeCount == changeCount else { throw ClipboardChanged() }
        }
        do {
            let batch = try await prepare(items, in: store)
            var pending = Array(items.indices)
            var pages = [String?](repeating: nil, count: items.count)
            var blank = [Int]()
            while true {
                var failed = [Int]()
                for (offset, index) in pending.enumerated() {
                    try checkRequest()
                    guard canRead(items[index]) else { return .selectionChanged }
                    let file = try batch.file(at: index)
                    progress(index + 1, items.count - pending.count + offset)
                    do {
                        let text = try await read(file)
                        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            // Keep code indentation. Supply the gap between pages exactly once.
                            pages[index] = text.trimmingCharacters(in: .newlines)
                        } else {
                            blank.append(index + 1)
                        }
                    } catch is CancellationError {
                        return .cancelled
                    } catch {
                        failed.append(index)
                    }
                    try checkRequest()
                    _ = try batch.file(at: index)
                }
                guard !blank.isEmpty || !failed.isEmpty else { break }
                try batch.validate()
                guard items.allSatisfy(canRead) else { return .selectionChanged }
                let issues = Issues(blank: blank.sorted(), failed: failed.map { $0 + 1 }, hasText: pages.contains { $0 != nil })
                switch await review(issues) {
                case .retry:
                    guard !failed.isEmpty else { return .noText }
                    pending = failed
                    continue
                case .cancel:
                    return .cancelled
                case .copyAvailable:
                    break
                }
                break
            }
            let joined = pages.compactMap { $0 }.joined(separator: "\n\n")
            guard !joined.isEmpty else { return .noText }
            let item = NSPasteboardItem()
            guard item.setString(joined, forType: .string) else { return .writeFailed }
            // Review can stay open for a long time. No suspension between the final checks and publication.
            try batch.validate()
            guard items.allSatisfy(canRead) else { return .selectionChanged }
            try checkRequest()
            pasteboard.clearContents()
            return pasteboard.writeObjects([item]) ? .copied(joined.count) : .writeFailed
        } catch is CancellationError {
            return .cancelled
        } catch is ClipboardChanged {
            return .clipboardChanged
        } catch HistoryImageBatch.Failure.invalidSelection {
            return .invalidSelection
        } catch {
            return .selectionChanged
        }
    }

    private struct ClipboardChanged: Error {}
}
