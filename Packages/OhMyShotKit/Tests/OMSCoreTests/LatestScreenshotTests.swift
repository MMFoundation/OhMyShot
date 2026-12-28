import Foundation
import Testing
@testable import OMSCore

struct LatestScreenshotTests {
    @Test func aStoreWithNothingInItHasNoLatestScreenshot() {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(store.latestScreenshot() == nil)
        #expect(!store.hasScreenshot())
    }

    @Test func aRecordingNewerThanTheLastScreenshotIsPassedOver() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let older = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 10, pixelHeight: 20, appName: nil, date: .now.addingTimeInterval(-120))
        let newer = try store.add(data: Data([2]), fileExtension: "png", kind: .screenshot, pixelWidth: 10, pixelHeight: 20, appName: nil, date: .now.addingTimeInterval(-60))
        _ = try store.add(data: Data([3]), fileExtension: "mp4", kind: .recording, pixelWidth: 10, pixelHeight: 20, appName: nil, duration: 3, date: .now)
        #expect(store.hasScreenshot())
        #expect(store.latestScreenshot()?.id == newer.id)
        store.delete(newer)
        #expect(store.hasScreenshot())
        #expect(store.latestScreenshot()?.id == older.id)
        store.delete(older)
        #expect(!store.hasScreenshot())
        #expect(store.latestScreenshot() == nil)
    }

    @Test func menuChecksTheCurrentPrimaryAndRecordEvenWhenTheNameIsCached() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let item = try store.add(data: Data([1]), name: "截图 📸.json", fileExtension: "png", kind: .screenshot,
                                 pixelWidth: 1, pixelHeight: 1, appName: nil)
        let file = store.fileURL(for: item), record = file.appendingPathExtension("json")
        let saved = try Data(contentsOf: record)
        #expect(store.hasScreenshot())
        try Data("broken".utf8).write(to: record)
        #expect(!store.hasScreenshot())
        try saved.write(to: record)
        #expect(store.hasScreenshot())
        try FileManager.default.removeItem(at: file)
        #expect(!store.hasScreenshot())
        try Data([2]).write(to: file)
        #expect(store.hasScreenshot())
        let mismatched = HistoryItem(kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil, fileName: "Other.png")
        try JSONEncoder.records.encode(mismatched).write(to: record)
        #expect(!store.hasScreenshot())
    }

    @Test func menuUsesTheSameDuplicateRepresentativeAsTheFullListing() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let image = try store.add(data: Data([1]), name: "Capture.mov.a", fileExtension: "png",
                                  kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        #expect(store.hasScreenshot())
        // A restored recording sorts first by the primary name, but last by the sidecar name.
        let movie = HistoryItem(id: image.id, kind: .recording, pixelWidth: 1, pixelHeight: 1,
                                appName: nil, fileName: "Capture.mov")
        let file = store.fileURL(for: movie), record = file.appendingPathExtension("json")
        try Data([2]).write(to: file)
        try JSONEncoder.records.encode(movie).write(to: record)
        #expect(!store.hasScreenshot())
        #expect(store.latestScreenshot() == nil)

        // A broken earlier record is skipped, then retried even with a cached screenshot.
        try Data().write(to: record)
        #expect(store.hasScreenshot())
        #expect(store.hasScreenshot())
        try JSONEncoder.records.encode(movie).write(to: record)
        #expect(!store.hasScreenshot())

        // An in-place change to an earlier record need not touch the directory timestamp.
        let other = HistoryItem(kind: .recording, pixelWidth: 1, pixelHeight: 1, appName: nil, fileName: movie.fileName)
        try JSONEncoder.records.encode(other).write(to: record)
        #expect(store.hasScreenshot())
        try JSONEncoder.records.encode(movie).write(to: record)
        #expect(!store.hasScreenshot())
        try FileManager.default.removeItem(at: file)
        #expect(store.hasScreenshot())
        #expect(store.latestScreenshot()?.id == image.id)
    }

    @Test func aMissingCachedPictureDoesNotHideOtherPictures() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let first = try store.add(data: Data([1]), name: "A", fileExtension: "png",
                                  kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        let other = try store.add(data: Data([2]), name: "B", fileExtension: "png",
                                  kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        #expect(store.hasScreenshot())
        try Data().write(to: store.fileURL(for: first).appendingPathExtension("json"))
        #expect(store.hasScreenshot())
        #expect(store.latestScreenshot()?.id == other.id)
    }

    @Test func anExternalEditCanTurnAnAllRecordingHistoryIntoAPicture() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let movie = try store.add(data: Data([1]), name: "Clip", fileExtension: "mov",
                                  kind: .recording, pixelWidth: 1, pixelHeight: 1, appName: nil)
        let record = store.fileURL(for: movie).appendingPathExtension("json")
        let image = HistoryItem(id: movie.id, kind: .screenshot, createdAt: movie.createdAt,
                                pixelWidth: 1, pixelHeight: 1, appName: nil, fileName: movie.fileName)
        // Keep file size and modification date. The metadata inside the file is authoritative.
        let old = try JSONEncoder.records.encode(movie) + Data([0x20])
        let replacement = try JSONEncoder.records.encode(image)
        try #require(old.count == replacement.count)
        try old.write(to: record)
        let date = try #require(record.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        #expect(!store.hasScreenshot())
        #expect(!store.hasScreenshot())
        try replacement.write(to: record)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: record.path(percentEncoded: false))
        #expect(store.hasScreenshot())
        #expect(store.latestScreenshot()?.id == image.id)
        try old.write(to: record)
        #expect(!store.hasScreenshot())
    }

    @Test func hiddenRecordsAndLinksMatchTheHistoryWindow() throws {
        let store = makeStore()
        let manager = FileManager.default
        try manager.createDirectory(at: store.directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: store.directory) }
        let item = HistoryItem(kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil, fileName: ".hidden.png")
        let image = store.directory.appending(path: "image"), data = store.directory.appending(path: "metadata")
        let file = store.fileURL(for: item)
        try Data([1]).write(to: image)
        try JSONEncoder.records.encode(item).write(to: data)
        try manager.createSymbolicLink(at: file, withDestinationURL: image)
        try manager.createSymbolicLink(at: file.appendingPathExtension("json"), withDestinationURL: data)
        #expect(store.latestScreenshot()?.id == item.id)
        #expect(store.hasScreenshot())
        try Data().write(to: data)
        #expect(store.latestScreenshot() == nil)
        #expect(!store.hasScreenshot())
        try JSONEncoder.records.encode(item).write(to: data)
        try manager.removeItem(at: image)
        #expect(store.latestScreenshot() == nil)
        #expect(!store.hasScreenshot())
        #expect(!store.hasScreenshot())
        try Data([1]).write(to: image)
        #expect(store.hasScreenshot())
    }
}
