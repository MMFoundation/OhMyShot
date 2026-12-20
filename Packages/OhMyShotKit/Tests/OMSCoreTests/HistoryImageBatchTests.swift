import Foundation
import Testing
@testable import OMSCore

struct HistoryImageBatchTests {
    private func fixture(_ body: (HistoryStore, HistoryItem, HistoryItem) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HistoryStore(directory: folder)
        let a = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 4, pixelHeight: 4, appName: nil)
        let b = try store.add(data: Data([2]), fileExtension: "png", kind: .screenshot, pixelWidth: 4, pixelHeight: 4, appName: nil)
        try body(store, a, b)
    }

    @Test func keepsDisplayOrderAcrossMetadataChanges() throws {
        try fixture { store, a, b in
            let batch = try HistoryImageBatch([b, a], store: store)
            try store.setFavorite(true, of: a)
            try batch.validate()
            #expect(try batch.file(at: 0) == store.fileURL(for: b))
            #expect(try batch.file(at: 1) == store.fileURL(for: a))
            #expect(throws: HistoryImageBatch.Failure.invalidSelection) { try batch.file(at: -1) }
        }
    }

    @Test func rejectsMissingEntriesMixedMediaAndDuplicateSelections() throws {
        try fixture { store, a, b in
            let movie = try store.add(data: Data([3]), fileExtension: "mp4", kind: .recording, pixelWidth: 1, pixelHeight: 1, appName: nil)
            for items in [[], [movie, a], [a, a]] {
                #expect(throws: HistoryImageBatch.Failure.invalidSelection) { try HistoryImageBatch(items, store: store) }
            }
            let batch = try HistoryImageBatch([a, b], store: store)
            store.delete(b)
            #expect(throws: HistoryImageBatch.Failure.changed) { try batch.validate() }
            let other = try store.add(data: Data([3]), fileExtension: "png", kind: .screenshot, pixelWidth: 4, pixelHeight: 4, appName: nil)
            #expect(other.fileName == b.fileName)
            #expect(throws: HistoryImageBatch.Failure.changed) { try batch.file(at: 1) }
        }
    }

    @Test func invalidatesAfterEditingOrReplacingSameSizePixels() throws {
        try fixture { store, a, b in
            let batch = try HistoryImageBatch([a, b], store: store)
            let marked = try store.replaceImage(of: a, with: Data([3]), pixelWidth: 4, pixelHeight: 4, annotations: Data([9]))
            #expect(throws: HistoryImageBatch.Failure.changed) { try batch.validate() }
            #expect(throws: HistoryImageBatch.Failure.changed) { try HistoryImageBatch([a], store: store) }
            let next = try HistoryImageBatch([marked, b], store: store)
            let url = try next.file(at: 0)
            #expect(try Data(contentsOf: url) == Data([3]))
            let oldDate = try #require(url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            try Data([4]).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: url.path)
            #expect(throws: HistoryImageBatch.Failure.changed) { try next.validate() }
        }
    }
}
