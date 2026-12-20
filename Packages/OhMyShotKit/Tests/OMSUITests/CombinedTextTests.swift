import AppKit
import Foundation
import OMSCore
import Testing
@testable import OMSUI

@MainActor
struct CombinedTextTests {
    private func fixture(_ body: (HistoryStore, [HistoryItem], NSPasteboard, TextCopier) async throws -> Void) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let board = NSPasteboard(name: .init("CombinedTextTests-\(UUID().uuidString)"))
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: folder)
        }
        board.clearContents()
        try #require(board.setString("before", forType: .string))
        let store = HistoryStore(directory: folder)
        let entries = try ["中文", "English", "    let x = 42", ""].map {
            try store.add(data: Data($0.utf8), fileExtension: "png", kind: .screenshot, pixelWidth: 4, pixelHeight: 4, appName: nil)
        }
        try await body(store, entries, board, TextCopier(pasteboard: board) { _ in "single" })
    }

    private func text(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    @Test func copiesOnceInTheSuppliedOrderWithOneBlankLineAndIntactIndentation() async throws {
        try await fixture { store, entries, board, copier in
            let selection = [entries[2], entries[0], entries[1]]
            let before = board.changeCount
            var pages = [Int]()
            let result = await copier.startCombinedText(selection, in: store, read: { url in
                #expect(board.changeCount == before)
                return try self.text(url) + "\n\n"
            }, progress: { page, _ in pages.append(page) }, review: { _ in
                Issue.record("Unnecessary review for readable pages")
                return .cancel
            }).value
            let expected = "    let x = 42\n\n中文\n\nEnglish"
            #expect(result == .copied(expected.count))
            #expect(pages == [1, 2, 3])
            #expect(board.pasteboardItems?.count == 1)
            #expect(board.string(forType: .string) == expected)
        }
    }

    @Test func retriesOnlyFailedPagesAndReportsTheirOriginalNumbersSeparatelyFromBlankPages() async throws {
        try await fixture { store, entries, board, copier in
            var seen = [Int](), reviews = [CombinedText.Issues]()
            let result = await copier.startCombinedText(entries, in: store, read: { url in
                if seen == [1, 2] { throw CocoaError(.fileReadCorruptFile) }
                return try self.text(url)
            }, progress: { page, _ in seen.append(page) }, review: { issues in
                #expect(board.string(forType: .string) == "before")
                reviews.append(issues)
                return reviews.count == 1 ? .retry : .copyAvailable
            }).value
            #expect(seen == [1, 2, 3, 4, 2])
            #expect(reviews == [.init(blank: [4], failed: [2], hasText: true), .init(blank: [4], failed: [], hasText: true)])
            let expected = "中文\n\nEnglish\n\n    let x = 42"
            #expect(result == .copied(expected.count))
            #expect(board.string(forType: .string) == expected)
        }
    }

    @Test(arguments: [true, false])
    func failedPagesRequireConsentToCopyTheRest(accept: Bool) async throws {
        try await fixture { store, entries, board, copier in
            let result = await copier.startCombinedText(entries, in: store, read: { url in
                guard url == store.fileURL(for: entries[0]) else { throw CocoaError(.fileReadCorruptFile) }
                return "中文"
            }, review: { issues in
                #expect(issues.failed == [2, 3, 4])
                #expect(board.string(forType: .string) == "before")
                return accept ? .copyAvailable : .cancel
            }).value
            #expect(result == (accept ? .copied(2) : .cancelled))
            #expect(board.string(forType: .string) == (accept ? "中文" : "before"))
        }
    }

    @Test func entirelyBlankOrFailedSelectionsDoNotReplaceClipboardContents() async throws {
        try await fixture { store, entries, board, copier in
            let before = board.changeCount
            for failed in [false, true] {
                let result = await copier.startCombinedText(entries, in: store, read: { _ in
                    if failed { throw CocoaError(.fileReadCorruptFile) }
                    return " \n\t"
                }, review: { issues in
                    #expect(!issues.hasText)
                    #expect((failed ? issues.failed : issues.blank) == [1, 2, 3, 4])
                    return .copyAvailable
                }).value
                #expect(result == .noText)
                #expect(board.changeCount == before)
            }
        }
    }

    @Test func theClipboardCanChangeWhileReviewing() async throws {
        try await fixture { store, entries, board, copier in
            let result = await copier.startCombinedText(entries, in: store, read: { try self.text($0) }, review: { _ in
                board.clearContents()
                board.setString("copied meanwhile", forType: .string)
                return .copyAvailable
            }).value
            #expect(result == .clipboardChanged)
            #expect(board.string(forType: .string) == "copied meanwhile")
        }
    }

    @Test(arguments: [true, false])
    func aDeletedOrEditedPageCannotPublishAnOlderReading(delete: Bool) async throws {
        try await fixture { store, entries, board, copier in
            let result = await copier.startCombinedText(entries, in: store, read: { url in
                let text = try self.text(url)
                if url == store.fileURL(for: entries[1]) {
                    if delete { store.delete(entries[0]) }
                    else { _ = try store.replaceImage(of: entries[0], with: Data("遮挡".utf8), pixelWidth: 4, pixelHeight: 4, annotations: Data([1])) }
                }
                return text
            }, review: { _ in
                Issue.record("An invalidated batch should end before review")
                return .copyAvailable
            }).value
            #expect(result == .selectionChanged)
            #expect(board.string(forType: .string) == "before")
        }
    }

    @Test func dirtyEditsOrChangesDuringReviewPreventPublishing() async throws {
        try await fixture { store, entries, board, copier in
            var dirty = false
            let result = await copier.startCombinedText(entries, in: store, canRead: { _ in !dirty }, read: { try self.text($0) }, review: { _ in
                dirty = true
                return .copyAvailable
            }).value
            #expect(result == .selectionChanged)
            #expect(board.string(forType: .string) == "before")
        }
    }

    @Test func cancellingStopsFurtherReadsAndReleasesTheBatchOnce() async throws {
        try await fixture { store, entries, board, copier in
            var reads = 0, finishes = 0
            let result = await copier.startCombinedText(entries, in: store, read: { _ in
                reads += 1
                copier.cancelCombinedText()
                return "late"
            }, review: { _ in .copyAvailable }, completion: { _ in finishes += 1 }).value
            #expect(result == .cancelled && reads == 1 && finishes == 1)
            #expect(board.string(forType: .string) == "before")
        }
    }

    @Test(arguments: [true, false])
    func aNewSingleOrCombinedRequestCancelsAnOlderBatch(single: Bool) async throws {
        try await fixture { store, entries, board, copier in
            let first = copier.startCombinedText(entries, in: store, read: { _ in "late" }, review: { _ in .copyAvailable })
            if single {
                #expect(await copier.copyText(ofPictureAt: store.fileURL(for: entries[0])) == .copied(characters: 6))
            } else {
                _ = await copier.startCombinedText(Array(entries.prefix(2)), in: store, read: { _ in "new" }, review: { _ in .cancel }).value
            }
            #expect(await first.value == .cancelled)
            #expect(board.string(forType: .string) == (single ? "single" : "new\n\nnew"))
        }
    }

    @Test func startingABatchSupersedesASingleReadingEvenIfNothingWasCopied() async throws {
        try await fixture { store, entries, board, _ in
            let (arrival, signal) = AsyncStream.makeStream(of: Void.self)
            var resume: CheckedContinuation<String?, Never>?
            let copier = TextCopier(pasteboard: board) { _ in
                await withCheckedContinuation { continuation in
                    resume = continuation
                    signal.finish()
                }
            }
            let single = Task { await copier.copyText(ofPictureAt: store.fileURL(for: entries[0])) }
            for await _ in arrival {}
            let result = await copier.startCombinedText(entries, in: store, read: { _ in nil }, review: { _ in .cancel }).value
            try #require(resume).resume(returning: "stale")
            #expect(await single.value == .superseded)
            #expect(result == .cancelled && board.string(forType: .string) == "before")
        }
    }

    @Test func mixedAndSingleSelectionsNeverStartTheReader() async throws {
        try await fixture { store, entries, board, copier in
            let movie = try store.add(data: Data([0]), fileExtension: "mp4", kind: .recording, pixelWidth: 4, pixelHeight: 4, appName: nil)
            for selection in [[entries[0]], [movie, entries[1]], [entries[0], entries[0]]] {
                let result = await copier.startCombinedText(selection, in: store, read: { _ in
                    Issue.record("Invalid selection read a file")
                    return "unexpected"
                }, review: { _ in .cancel }).value
                #expect(result == .invalidSelection)
                #expect(board.string(forType: .string) == "before")
            }
        }
    }
}
