import Foundation
import Testing
@testable import OMSCore

/// Where a capture's copy was saved last: kept in its record, and only good while the file is as it was written.
struct HistorySavedCopyTests {
    @Test func theSavedCopyOutlivesEditsAndIsLetGoOnceChanged() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "HistorySavedCopyTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(directory: directory.appending(path: "History"))
        let item = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        #expect(item.savedCopy == nil)
        let copy = directory.appending(path: "copy.png")
        try Data([1]).write(to: copy)
        try store.setSavedCopy(at: copy, of: item)

        // An editor's record is from before the save; the edit and a favorite keep where the copy is.
        try store.replaceImage(of: item, with: Data([2]), pixelWidth: 1, pixelHeight: 1, annotations: Data([3]))
        try store.setFavorite(true, of: item)
        let kept = try #require(store.item(id: item.id)?.savedCopy)
        #expect(kept.unchangedURL?.path(percentEncoded: false) == copy.path(percentEncoded: false))

        try Data([1, 2, 3]).write(to: copy)
        #expect(kept.unchangedURL == nil)
        try FileManager.default.removeItem(at: copy)
        #expect(kept.unchangedURL == nil)
    }
}
