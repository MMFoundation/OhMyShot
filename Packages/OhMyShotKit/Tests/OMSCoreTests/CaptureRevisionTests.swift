import Foundation
import Testing
@testable import OMSCore

struct CaptureRevisionTests {
    private func add(_ store: HistoryStore) throws -> HistoryItem {
        try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil,
                      date: Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test func sameSizeEditsMustInvalidatePreviousShareIdentity() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HistoryStore(directory: folder)
        let original = try add(store)
        let marked = try store.replaceImage(of: original, with: Data([2]), pixelWidth: 1, pixelHeight: 1, annotations: Data([3]))
        #expect(marked.id == original.id)
        #expect(marked != original)
        #expect(HistoryStore(directory: folder).item(id: original.id) == marked)
        let restored = try store.restoreOriginal(of: marked)
        #expect(restored != marked)
        #expect(restored != original)
        let rotated = try store.replacePicture(of: restored, with: Data([4]), pixelWidth: 1, pixelHeight: 1)
        #expect(rotated != restored)
    }

    @Test func metadataDoesNotInvalidateButUndoAndRestartDoNotRestoreAnOldVersion() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HistoryStore(directory: folder)
        let original = try add(store)
        #expect(original.effectiveContentRevision == original.id)
        let marked = try store.replaceImage(of: original, with: Data([2]), pixelWidth: 1, pixelHeight: 1, annotations: Data([3]))
        let favorite = try store.setFavorite(true, of: original)
        #expect(favorite.effectiveContentRevision == marked.effectiveContentRevision)
        #expect(favorite.withOutputProfile(nil, clipboardFormat: .pictureOnly).effectiveContentRevision == marked.effectiveContentRevision)
        let restored = try store.restoreOriginal(of: favorite)
        #expect(restored.effectiveContentRevision != original.effectiveContentRevision)
        #expect(HistoryStore(directory: folder).item(id: original.id)?.effectiveContentRevision == restored.effectiveContentRevision)
    }

    @Test func sameSizeMovieReexportsChangeTheVersion() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HistoryStore(directory: folder)
        let original = try store.add(data: Data([1]), fileExtension: "mp4", kind: .recording,
                                     pixelWidth: 12, pixelHeight: 10, appName: nil, duration: 5)
        let replacement = folder.appending(path: "new.mp4")
        try Data([2]).write(to: replacement)
        let next = try store.replaceRecording(of: original, withFileAt: replacement, pixelWidth: 12, pixelHeight: 10, duration: 5)
        #expect(original.effectiveContentRevision != next.effectiveContentRevision)
        #expect(store.item(id: original.id)?.effectiveContentRevision == next.effectiveContentRevision)
    }

    @Test func aNewEditedScreenshotCanReopenWithItsMarksAndOriginal() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HistoryStore(directory: folder)
        let item = try store.add(data: Data([2]), fileExtension: "png", kind: .screenshot, pixelWidth: 4, pixelHeight: 2,
                                 appName: nil, editable: .init(original: Data([1]), annotations: Data([3])))
        let reopened = HistoryStore(directory: folder)
        let kept = try #require(reopened.item(id: item.id))
        #expect(try Data(contentsOf: reopened.fileURL(for: kept)) == Data([2]))
        #expect(try Data(contentsOf: reopened.originalURL(for: kept)) == Data([1]))
        #expect(try Data(contentsOf: reopened.annotationsURL(for: kept)) == Data([3]))
        #expect(kept.effectiveContentRevision == item.effectiveContentRevision)
        #expect(kept.pixelWidth == 4 && kept.pixelHeight == 2)
    }

    @Test func failurePublishingAnEditedScreenshotNeverPublishesTheOriginal() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HistoryStore(directory: folder) { _, _ in
            #expect(HistoryStore(directory: folder).items().isEmpty)
            #expect(try Data(contentsOf: folder.appending(path: "Marked.png")) == Data([2]))
            #expect(try Data(contentsOf: folder.appending(path: "Marked.png.original")) == Data([1]))
            #expect(try Data(contentsOf: folder.appending(path: "Marked.png.annotations")) == Data([3]))
            throw CocoaError(.fileWriteOutOfSpace)
        }
        #expect(throws: CocoaError.self) {
            try store.add(data: Data([2]), name: "Marked", fileExtension: "png", kind: .screenshot,
                          pixelWidth: 1, pixelHeight: 1, appName: nil, editable: .init(original: Data([1]), annotations: Data([3])))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func failureToWritePictureRevisionLeavesPreviousFileUntouched() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = try add(HistoryStore(directory: folder))
        let failed = HistoryStore(directory: folder) { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        #expect(throws: CocoaError.self) {
            try failed.replacePicture(of: original, with: Data([2]), pixelWidth: 1, pixelHeight: 1)
        }
        #expect(try Data(contentsOf: failed.fileURL(for: original)) == Data([1]))
        #expect(failed.item(id: original.id) == original)
    }
}
