import Foundation
import OMSCore
@testable import OhMyShot

extension ScreenshotFilesChecks {
    static func checkReplacedRecording(
        _ files: ScreenshotFiles, recording: HistoryItem, store: HistoryStore, destination: URL, saved: Data
    ) async throws {
        files.chooseRecordingDestination = { _, _, _ in
            store.delete(recording)
            _ = try! store.add(data: Data([9]), name: "Movie", fileExtension: "mov", kind: .recording,
                               pixelWidth: 100, pixelHeight: 60, appName: nil)
            return destination
        }
        let replaced = await files.saveCaptureAs(recording) { true }
        let afterReplacement = try Data(contentsOf: destination)
        precondition(replaced.failure != nil && afterReplacement == saved)
        let staleMovie = await files.saveCapture(recording, asks: false)
        precondition(staleMovie.failure != nil)
        precondition(files.finderURL(for: recording) == nil)
    }

    static func checkFinderLocations(
        _ files: ScreenshotFiles, store: HistoryStore, stale: [HistoryItem], current: HistoryItem, export: URL?, external: URL
    ) async throws {
        // These rows predate an edit or a same-name replacement, and the current row predates its export.
        for entry in stale { precondition(files.finderURL(for: entry) == nil) }
        precondition(export != nil && files.finderURL(for: current) == export)
        try await checkRecordingLocations(files, store: store, external: external)
    }

    private static func checkReplacedExport(_ files: ScreenshotFiles, movie: HistoryItem, exported: URL, source: URL) throws {
        precondition(files.finderURL(for: movie) == exported)
        try Data([3]).write(to: exported, options: .atomic)
        precondition(files.finderURL(for: movie) == source)
    }

    private static func checkRecordingLocations(
        _ files: ScreenshotFiles, store: HistoryStore, external: URL
    ) async throws {
        let movie = try store.add(data: Data([1, 2]), name: "Clip", fileExtension: "mov", kind: .recording,
                                  pixelWidth: 100, pixelHeight: 60, appName: nil)
        let source = store.fileURL(for: movie)
        precondition(files.finderURL(for: movie) == source)
        // The playback window and Studio save by URL. History saves by item.
        guard let first = files.saveRecording(fileAt: source).url else { throw CocoaError(.fileWriteUnknown) }
        precondition(files.finderURL(for: movie) == first)
        checkExternalRecording(files, external: external, movie: movie, saved: first)
        guard let second = await files.saveCapture(movie, asks: false).url else { throw CocoaError(.fileWriteUnknown) }
        precondition(first != second)
        try checkReplacedExport(files, movie: movie, exported: second, source: source)
        try checkReadOnlyHistory(files, store: store, movie: movie)
    }

    private static func checkExternalRecording(_ files: ScreenshotFiles, external: URL, movie: HistoryItem, saved: URL) {
        let outside = files.saveRecording(fileAt: external)
        precondition(outside.url != nil && files.finderURL(for: movie) == saved)
        precondition(files.saveRecording(fileAt: external, of: movie).failure != nil)
    }

    // Deny only the sidecar write. A successful export remains a success.
    private static func checkReadOnlyHistory(_ files: ScreenshotFiles, store: HistoryStore, movie: HistoryItem) throws {
        let source = store.fileURL(for: movie)
        var notice: URL?
        files.savedLocationFailed = { notice = $0 }
        defer { files.savedLocationFailed = nil }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: store.directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.directory.path) }
        guard let saved = files.saveRecording(fileAt: source).url else { throw CocoaError(.fileWriteUnknown) }
        let contents = try Data(contentsOf: saved)
        precondition(contents == Data([1, 2]) && notice == saved && files.finderURL(for: movie) == source)
    }
}
