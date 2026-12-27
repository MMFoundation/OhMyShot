import Foundation
import Testing
@testable import OMSCore

struct HistoryRecordingRestoreTests {
    @Test(arguments: [false, true])
    func aFailedRevertLeavesTheEditAndBackupAvailableForRetry(corruptBackup: Bool) async throws {
        let folder = URL.temporaryDirectory.appending(path: "HistoryRevert-\(UUID())")
        let store = HistoryStore(directory: folder)
        let source = try await TestMedia.movie(of: TestMedia.frame(at: 0))
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: folder)
        }
        let original = try Data(contentsOf: source)
        let item = try store.add(movingFileAt: source, kind: .recording, pixelWidth: 320, pixelHeight: 240, appName: nil, duration: 1)
        let movie = store.fileURL(for: item), backup = store.originalURL(for: item)
        let edit = folder.appending(path: "edit.mov")
        try Data([1, 2, 3]).write(to: edit)
        let trimmed = try store.replaceRecording(of: item, withFileAt: edit, pixelWidth: 160, pixelHeight: 120, duration: 0.5)
        let before = try Data(contentsOf: movie.appendingPathExtension("json"))
        if corruptBackup { try Data([4]).write(to: backup) }
        let failed = HistoryStore(directory: folder) { _, _ in
            #expect(!corruptBackup)
            throw CocoaError(.fileWriteOutOfSpace)
        }
        if corruptBackup {
            await #expect(throws: (any Error).self) { try await failed.restoreRecording(of: trimmed) }
        } else {
            await #expect(throws: CocoaError(.fileWriteOutOfSpace)) { try await failed.restoreRecording(of: trimmed) }
        }
        #expect(try Data(contentsOf: movie) == Data([1, 2, 3]))
        #expect(try Data(contentsOf: backup) == (corruptBackup ? Data([4]) : original))
        #expect(try Data(contentsOf: movie.appendingPathExtension("json")) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path()).count == 3)
        if corruptBackup { try original.write(to: backup) }
        let restored = try await store.restoreRecording(of: trimmed)
        #expect(restored.pixelWidth == 320 && restored.pixelHeight == 240)
        #expect(abs((restored.duration ?? 0) - 1) < 0.03)
        #expect(try Data(contentsOf: movie) == original)
        #expect(!store.hasOriginal(restored))
    }
}
