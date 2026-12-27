import CoreGraphics
import Foundation
import Testing
@testable import OMSCore
import OMSStudio

nonisolated struct StudioMovieCommitTests {
    private struct Recording {
        let root: URL
        let store: HistoryStore
        let item: HistoryItem
        let unmasked: Data
        let masked: Data

        init(studio: Bool = true) throws {
            root = URL.temporaryDirectory.appending(path: "StudioMovieCommit-\(UUID())", directoryHint: .isDirectory)
            store = HistoryStore(directory: root.appending(path: "History", directoryHint: .isDirectory))
            item = try store.add(data: Data([1]), fileExtension: "mp4", kind: .recording, pixelWidth: 10, pixelHeight: 10, appName: nil)
            unmasked = try JSONEncoder().encode(StudioProject())
            masked = try JSONEncoder().encode(StudioProject(redactions: [
                .init(start: 0, end: 1, rect: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.4))
            ]))
            if studio {
                try export(to: store, settings: unmasked, byte: 2)
                try masked.write(to: store.studioURL(for: item).appending(path: StudioFiles.project))
            }
        }

        func export(to history: HistoryStore, settings: Data? = nil, byte: UInt8 = 3) throws {
            let incoming = root.appending(path: "\(UUID()).mp4")
            try Data([byte]).write(to: incoming)
            try history.replaceStudioMovie(
                of: item, withFileAt: incoming, pixelWidth: Int(byte), pixelHeight: 10, duration: 2, project: settings ?? masked
            )
        }
    }

    @Test func interruptionBeforeMovieRenameBlocksBothDeliveryChecksUntilACompleteRetry() throws {
        let recording = try Recording()
        defer { try? FileManager.default.removeItem(at: recording.root) }
        let snapshot = recording.root.appending(path: "Interrupted", directoryHint: .isDirectory)
        let store = HistoryStore(directory: recording.store.directory) { bytes, record in
            try bytes.write(to: record, options: .atomic)
            // Freeze exactly the files another process would see if the writer quit here.
            try FileManager.default.copyItem(at: recording.store.directory, to: snapshot)
        }
        try recording.export(to: store)
        #expect(StudioProject.canDeliverMovie(in: store.studioURL(for: recording.item)))

        let reopened = HistoryStore(directory: snapshot)
        let entry = try #require(reopened.item(id: recording.item.id))
        let folder = reopened.studioURL(for: entry)
        #expect(entry.pixelWidth == 3)
        #expect(try Data(contentsOf: reopened.fileURL(for: entry)) == Data([2]))
        #expect(try Data(contentsOf: folder.appending(path: StudioFiles.exportedProject)) == recording.unmasked)
        #expect(reopened.studioMovieProject(of: entry) == nil)
        #expect(!StudioProject.canDeliverMovie(in: folder))
        #expect(!StudioProject.canDeliverMovie(in: folder, liveProject: StudioProject()))

        // Even a matching marker cannot authorize the old pixels while publication is pending.
        try recording.masked.write(to: folder.appending(path: StudioFiles.exportedProject))
        let retry = HistoryStore(directory: snapshot) { bytes, record in
            try bytes.write(to: record, options: .atomic)
            throw CocoaError(.fileWriteOutOfSpace)
        }
        #expect(throws: CocoaError(.fileWriteOutOfSpace)) { try recording.export(to: retry) }
        #expect(reopened.item(id: entry.id)?.contentRevision == entry.contentRevision)
        #expect(reopened.studioMovieProject(of: entry) == nil)
        #expect(!StudioProject.canDeliverMovie(in: folder))

        try recording.export(to: reopened)
        #expect(try Data(contentsOf: reopened.fileURL(for: entry)) == Data([3]))
        #expect(try Data(contentsOf: reopened.studioSourceURL(for: entry)) == Data([1]))
        #expect(reopened.studioMovieProject(of: entry) == recording.masked)
        #expect(StudioProject.canDeliverMovie(in: folder))
    }

    @Test(arguments: [false, true])
    func failedRenameAndRecordRollbackStillUndoOtherSidecars(studio: Bool) throws {
        let recording = try Recording(studio: studio)
        defer { try? FileManager.default.removeItem(at: recording.root) }
        let directory = recording.store.directory
        let store = HistoryStore(directory: directory) { bytes, record in
            let manager = FileManager.default
            try bytes.write(to: record, options: .atomic)
            // Fail rename and make the JSON restoration fail too, even under a privileged test runner.
            let files = try manager.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
            let stage = try #require(files.first { $0.hasPrefix(".ohmyshot-export-") })
            try manager.removeItem(at: directory.appending(path: stage))
            try manager.removeItem(at: record)
            try manager.createDirectory(at: record, withIntermediateDirectories: false)
            try bytes.write(to: record.appending(path: "occupied"))
        }
        let item = recording.item
        let failure = #expect(throws: POSIXError.self) {
            if studio {
                try recording.export(to: store)
            } else {
                let incoming = recording.root.appending(path: "trim.mp4")
                try Data([3]).write(to: incoming)
                try store.replaceRecording(of: item, withFileAt: incoming, pixelWidth: 3, pixelHeight: 10, duration: 2)
            }
        }
        #expect(failure?.code == .ENOENT)
        #expect(try Data(contentsOf: store.fileURL(for: item)) == Data([studio ? 2 : 1]))
        if studio {
            let folder = store.studioURL(for: item)
            #expect(try Data(contentsOf: folder.appending(path: StudioFiles.exportedProject)) == recording.unmasked)
            #expect(store.studioMovieProject(of: item) == nil)
            #expect(!StudioProject.canDeliverMovie(in: folder, liveProject: StudioProject()))
        } else {
            #expect(!FileManager.default.fileExists(atPath: store.originalURL(for: item).path(percentEncoded: false)))
        }
    }

    @Test func completeRollbackRestoresPriorMovieAndMarker() throws {
        let recording = try Recording()
        defer { try? FileManager.default.removeItem(at: recording.root) }
        let store = HistoryStore(directory: recording.store.directory) { bytes, record in
            try bytes.write(to: record, options: .atomic)
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let item = recording.item
        let prior = try #require(store.item(id: item.id))
        #expect(throws: CocoaError(.fileWriteOutOfSpace)) { try recording.export(to: store) }
        #expect(store.item(id: item.id) == prior)
        #expect(try Data(contentsOf: store.fileURL(for: item)) == Data([2]))
        #expect(store.studioMovieProject(of: item) == recording.unmasked)
        #expect(StudioProject.canDeliverMovie(in: store.studioURL(for: item), liveProject: StudioProject()))
        #expect(!StudioProject.canDeliverMovie(in: store.studioURL(for: item)))
    }

    @Test func failedMarkerRenameKeepsTheNewMovieBlockedAndItsRecordIntact() throws {
        let recording = try Recording(studio: false)
        defer { try? FileManager.default.removeItem(at: recording.root) }
        let folder = recording.store.studioURL(for: recording.item)
        let marker = folder.appending(path: StudioFiles.exportedProject)
        let store = HistoryStore(directory: recording.store.directory) { bytes, record in
            try bytes.write(to: record, options: .atomic)
            try recording.masked.write(to: folder.appending(path: StudioFiles.project))
            try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        }
        #expect(throws: POSIXError.self) { try recording.export(to: store) }
        try FileManager.default.removeItem(at: marker)
        let item = try #require(store.item(id: recording.item.id))
        #expect(item.pixelWidth == 3)
        #expect(try Data(contentsOf: store.fileURL(for: item)) == Data([3]))
        #expect(store.hasStudioMovie(item))
        #expect(store.studioMovieProject(of: item) == nil)
        #expect(!StudioProject.canDeliverMovie(in: folder, liveProject: StudioProject()))
        try recording.export(to: recording.store)
        #expect(StudioProject.canDeliverMovie(in: folder))
    }

    @Test func anotherStoreCannotPublishOverAnActiveExport() throws {
        let recording = try Recording()
        defer { try? FileManager.default.removeItem(at: recording.root) }
        let store = HistoryStore(directory: recording.store.directory) { bytes, record in
            try bytes.write(to: record, options: .atomic)
            #expect(throws: POSIXError.self) {
                try recording.export(to: recording.store, settings: recording.unmasked, byte: 4)
            }
        }
        try recording.export(to: store)
        #expect(try Data(contentsOf: store.fileURL(for: recording.item)) == Data([3]))
        #expect(store.studioMovieProject(of: recording.item) == recording.masked)
    }
}
