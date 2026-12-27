import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import OMSCore

struct HistoryStoreSafetyTests {
    private let root = URL.temporaryDirectory.appending(path: "HistorySafety-\(UUID())", directoryHint: .isDirectory)
    private var history: URL { root.appending(path: "History", directoryHint: .isDirectory) }

    private func screenshot(_ store: HistoryStore) throws -> HistoryItem {
        try store.add(data: Data([1]), name: "Shot", fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
    }

    private func picture() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return try #require(context.makeImage())
    }

    private func type(of url: URL) throws -> String {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceGetType(source)) as String
    }

    @Test(arguments: ["Scan", "Scan.dat", "Scan.jpg", "Scan.original", "Scan.annotations", "Scan.text", "Scan.json", "Scan.studio"])
    func importsUseTheImageTypeAndApplyOutputSettingsToDragAndSelectionCopy(name: String) async throws {
        let store = HistoryStore(directory: history)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: name), cache = root.appending(path: "Exports")
        let bytes = try ImageExporter.encoded(picture(), as: .png)
        try bytes.write(to: source)
        let imported = try await store.add(copyOf: source)
        let item = try store.setFavorite(true, of: imported)
        #expect(item.fileName == "Scan.png" && item.kind == .screenshot)
        #expect(item.sourcePath == source.path(percentEncoded: false))
        #expect(store.removeExpired(retention: .never, keeping: [item.id]) == 0)
        let file = store.fileURL(for: item)
        #expect(try Data(contentsOf: file) == bytes)
        #expect(try Data(contentsOf: source) == bytes)
        let output = ScreenshotOutput(format: .jpeg)
        let drag = try ExportedFiles.file(for: file, pixelsPerPoint: nil, output: output, in: cache)
        let copies = try ExportedFiles.filesForClipboard([(file, nil, output), (source, nil, output)], in: cache)
        #expect(copies.count == 2)
        for url in [drag] + copies {
            #expect(url.pathExtension == "jpg")
            #expect(try type(of: url) == UTType.jpeg.identifier)
        }
    }

    @Test func aMisnamedGIFStaysARecording() async throws {
        let store = HistoryStore(directory: history)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "Animation.dat")
        let destination = try #require(CGImageDestinationCreateWithURL(source as CFURL, UTType.gif.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try picture(), nil)
        try #require(CGImageDestinationFinalize(destination))
        let item = try await store.add(copyOf: source)
        #expect(item.fileName == "Animation.gif" && item.kind == .recording)
        let file = store.fileURL(for: item)
        #expect(try ExportedFiles.file(for: file, pixelsPerPoint: nil, output: .init(format: .jpeg), in: root) == file)
        #expect(try Data(contentsOf: file) == Data(contentsOf: source))
    }

    @Test(arguments: [ImageExporter.Format.jpeg, .heic])
    func aMarkedImportPublishesAPNGAndRevertRestoresTheOriginalFormat(format: ImageExporter.Format) async throws {
        let store = HistoryStore(directory: history)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "Photo.\(format.fileExtension)"), cache = root.appending(path: "Exports")
        let image = try picture()
        let original = try ImageExporter.encoded(image, as: format)
        try original.write(to: source)
        let item = try await store.add(copyOf: source)
        let file = store.fileURL(for: item)
        #expect(ExportedFiles.unchangedFileExtension(of: file) == format.fileExtension)
        let png = try ImageExporter.encoded(image, as: .png)
        let marked = try store.replaceImage(of: item, with: png, pixelWidth: 64, pixelHeight: 48, annotations: Data([3]))
        #expect(try Data(contentsOf: store.originalURL(for: marked)) == original)
        #expect(ExportedFiles.unchangedFileExtension(of: file) == "png")
        let drag = try ExportedFiles.file(for: file, pixelsPerPoint: nil, output: .standard, in: cache)
        let staged = try ExportedFiles.stagedCopy(of: file, in: cache)
        let disposable = try ExportedFiles.disposableCopy(of: file, in: cache)
        let copies = try ExportedFiles.filesForClipboard([(file, nil, .standard)], in: cache)
        for url in [drag, staged, disposable] + copies {
            #expect(url.lastPathComponent == "Photo.png")
            #expect(try type(of: url) == UTType.png.identifier)
            #expect(try Data(contentsOf: url) == png)
        }
        let upload = try await ExportedFiles.fileOffMain(for: file, pixelsPerPoint: nil, output: .standard, in: cache)
        let host = "edited-import-\(format.fileExtension).test"
        StubURLProtocol.install(host: host) { _ in (200, [:], "") }
        let destination = UploadDestination(name: "Fixture", fileNaming: .original, configuration: .s3(.init(
            endpoint: URL(string: "https://\(host)")!, bucket: "images", publicBaseURL: URL(string: "https://pictures.test/")!
        )))
        let secrets = InMemorySecretStore()
        try secrets.setSecret("a", field: SecretField.s3AccessKeyID, of: destination.id)
        try secrets.setSecret("b", field: SecretField.s3SecretAccessKey, of: destination.id)
        let uploader = Uploader(secrets: secrets, resources: ActiveResources(), sessionConfiguration: StubURLProtocol.configuration)
        let sent = try await uploader.upload(fileAt: upload, to: destination, originalName: upload.lastPathComponent)
        let request = try #require(StubURLProtocol.requests(host: host).first)
        #expect(sent.fileName == "Photo.png")
        #expect(request.url.lastPathComponent == "Photo.png")
        #expect(request.headers["Content-Type"] == "image/png" && request.body == png)
        let reverted = try store.restoreOriginal(of: marked)
        let restored = store.fileURL(for: reverted)
        #expect(try await ExportedFiles.fileOffMain(for: restored, pixelsPerPoint: nil, output: .standard, in: cache) == restored)
        #expect(ExportedFiles.unchangedFileExtension(of: restored) == format.fileExtension)
        #expect(try type(of: restored) == format.type.identifier)
        #expect(try Data(contentsOf: restored) == original)
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func lateActionsCannotChangeAReplacementOrARecordWhoseFileIsGone() throws {
        let store = HistoryStore(directory: history)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try screenshot(store)
        store.delete(first)
        let second = try screenshot(store)
        #expect(first.fileName == second.fileName && first.id != second.id)
        let marked = try store.replaceImage(of: second, with: Data([2]), pixelWidth: 3, pixelHeight: 2, annotations: Data([3]))
        let output = ScreenshotOutput(format: .jpeg)
        #expect(throws: CocoaError.self) { try store.setFavorite(true, of: first) }
        #expect(throws: CocoaError.self) { try store.setOutputProfile(output, clipboardFormat: .pictureOnly, of: first) }
        #expect(throws: CocoaError.self) { try store.replaceImage(of: first, with: Data(), pixelWidth: 0, pixelHeight: 0, annotations: Data()) }
        #expect(throws: CocoaError.self) { try store.moveToTrash(first) { _ in Issue.record("Trashed a replacement") } }
        store.flatten(first)
        store.delete(first)
        #expect(store.item(id: second.id) == marked)
        #expect(try Data(contentsOf: store.fileURL(for: second)) == Data([2]))
        #expect(try Data(contentsOf: store.annotationsURL(for: second)) == Data([3]))
        #expect(try Data(contentsOf: store.originalURL(for: second)) == Data([1]))

        let profiled = try store.setOutputProfile(output, clipboardFormat: .pictureOnly, of: second)
        #expect(profiled.pixelWidth == 3 && profiled.contentRevision == marked.contentRevision)
        try FileManager.default.removeItem(at: store.fileURL(for: second))
        #expect(throws: CocoaError.self) { try store.setFavorite(true, of: second) }
        #expect(throws: CocoaError.self) { try store.setOutputProfile(.standard, clipboardFormat: .pictureOnly, of: second) }
        #expect(store.item(fileName: second.fileName) == profiled)
        #expect(store.deleteIfPresent(second))
        #expect(try FileManager.default.contentsOfDirectory(atPath: history.path()).isEmpty)
    }

    @Test func failedAutomaticRemovalKeepsEveryCompanionAndOnlyCountsSuccesses() throws {
        let store = HistoryStore(directory: history)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try screenshot(store)
        let marked = try store.replaceImage(of: first, with: Data([2]), pixelWidth: 3, pixelHeight: 2, annotations: Data([3]))
        try store.setText("retained", of: marked, readFrom: #require(store.stamp(of: marked)))
        let project = store.studioURL(for: marked)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        try Data([4]).write(to: store.studioSourceURL(for: marked))
        let other = try screenshot(store)
        let blocked = HistoryStore(directory: history, removingPrimary: { url in
            if url.lastPathComponent == marked.fileName { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.removeItem(at: url)
        }, writingRecords: { try $0.write(to: $1, options: .atomic) })
        #expect(blocked.removeExpired(retention: .never) == 1)
        #expect(blocked.item(id: other.id) == nil)
        #expect(blocked.item(id: marked.id) == marked)
        #expect(try Data(contentsOf: store.fileURL(for: marked)) == Data([2]))
        #expect(try Data(contentsOf: store.originalURL(for: marked)) == Data([1]))
        #expect(try Data(contentsOf: store.annotationsURL(for: marked)) == Data([3]))
        #expect(try Data(contentsOf: store.studioSourceURL(for: marked)) == Data([4]))
        #expect(blocked.text(of: marked) == "retained")
        #expect(store.removeExpired(retention: .never) == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: history.path()).isEmpty)
    }

    @MainActor @Test func anUnreadableRecordIsNotAnEmptyPreviewAndDoesNotBreakListing() async throws {
        let store = HistoryStore(directory: history)
        defer { try? FileManager.default.removeItem(at: root) }
        let capture = try screenshot(store)
        let held = try screenshot(store)
        let record = store.fileURL(for: capture).appendingPathExtension("json")
        let bytes = try Data(contentsOf: record)
        let expected = RetentionPreviewCounts(count: 1, favorites: 0)
        #expect(await store.loadRetentionPreview(retention: .never, keeping: { [held.id] }) == expected)
        try FileManager.default.removeItem(at: record)
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: false)
        #expect(await store.loadRetentionPreview(retention: .never, keeping: { [held.id] }) == nil)
        #expect(store.items().map(\.id) == [held.id])
        try FileManager.default.removeItem(at: record)
        try bytes.write(to: record)
        #expect(await store.loadRetentionPreview(retention: .never, keeping: { [held.id] }) == expected)
    }

    @Test(arguments: ["original", "annotations", "text"])
    func oldImportsCannotBeSweptAsSidecars(suffix: String) async throws {
        let store = HistoryStore(directory: history)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = HistoryItem(kind: .screenshot, createdAt: .distantPast, pixelWidth: 2, pixelHeight: 2,
                              appName: nil, fileName: "Scan.\(suffix)", favorite: true)
        let file = store.fileURL(for: old)
        try Data([1]).write(to: file)
        try JSONEncoder.records.encode(old).write(to: file.appendingPathExtension("json"))
        let orphan = history.appending(path: "Gone.png.\(suffix)")
        try Data([2]).write(to: orphan)
        #expect(await store.loadExpired(retention: .never, keeping: [old.id]).isEmpty)
        #expect(store.expired(retention: .oneDay).isEmpty)
        #expect(store.item(id: old.id)?.isFavorite == true)
        #expect(try Data(contentsOf: file) == Data([1]))
        #expect(!FileManager.default.fileExists(atPath: orphan.path()))
    }

    @Test(arguments: ["original", "annotations", "text", "studio"])
    func abandonedCompanionsReserveTheName(suffix: String) throws {
        let store = HistoryStore(directory: history)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let orphan = history.appending(path: "Shot.png.\(suffix)")
        try Data([9]).write(to: orphan)
        let capture = try screenshot(store)
        #expect(capture.fileName == "Shot (2).png")
        #expect(!store.hasOriginal(capture) && !store.hasStudioProject(capture))
        #expect(try Data(contentsOf: orphan) == Data([9]))
    }

    @Test(arguments: [244, 245])
    func studioPublicationReservesSpaceAndNeverReplacesAProject(length: Int) throws {
        let store = HistoryStore(directory: history), manager = FileManager.default
        let movie = root.appending(path: "incoming.mp4"), project = root.appending(path: "project", directoryHint: .isDirectory)
        let name = String(repeating: "x", count: length)
        let old = history.appending(path: "\(name.prefix(244)).mp4.studio", directoryHint: .isDirectory)
        try manager.createDirectory(at: old, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        try Data([7]).write(to: old.appending(path: "source.mp4"))
        try Data([8]).write(to: movie)
        try manager.createDirectory(at: project, withIntermediateDirectories: false)
        try Data([9]).write(to: project.appending(path: "source.mp4"))
        let item = try store.add(movingFileAt: movie, name: name, kind: .recording, pixelWidth: 10, pixelHeight: 10, appName: nil,
                                 movingStudioAt: project)
        #expect(store.studioURL(for: item).lastPathComponent.utf8.count <= 255)
        #expect(try Data(contentsOf: old.appending(path: "source.mp4")) == Data([7]))
        #expect(try Data(contentsOf: store.fileURL(for: item)) == Data([8]))
        #expect(try Data(contentsOf: store.studioSource(for: item)) == Data([9]))
        #expect(store.items().map(\.id) == [item.id])
    }

    @Test(arguments: [false, true])
    func aFailedStudioImportReturnsTheStagedAssets(projectPresent: Bool) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: history, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let movie = root.appending(path: "incoming.mp4"), project = root.appending(path: "project", directoryHint: .isDirectory)
        try Data([1]).write(to: movie)
        if projectPresent {
            try manager.createDirectory(at: project, withIntermediateDirectories: false)
            try Data([2]).write(to: project.appending(path: "source.mp4"))
        }
        let store = HistoryStore(directory: history) { _, record in
            #expect(projectPresent)
            let installed = record.deletingPathExtension().appendingPathExtension("studio")
            #expect(try Data(contentsOf: installed.appending(path: "source.mp4")) == Data([2]))
            throw CocoaError(.fileWriteOutOfSpace)
        }
        #expect(throws: (any Error).self) {
            try store.add(movingFileAt: movie, name: "Recording", kind: .recording, pixelWidth: 2, pixelHeight: 2,
                          appName: nil, movingStudioAt: project)
        }
        #expect(try Data(contentsOf: movie) == Data([1]))
        if projectPresent { #expect(try Data(contentsOf: project.appending(path: "source.mp4")) == Data([2])) }
        #expect(try manager.contentsOfDirectory(atPath: history.path()).isEmpty)
    }

    @Test func aMovieWithoutItsRecordAndARecordWithoutItsMovieAreUncertain() throws {
        let store = HistoryStore(directory: history)
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try store.add(data: Data([1]), fileExtension: "mp4", kind: .recording, pixelWidth: 2, pixelHeight: 2, appName: nil)
        let movie = store.fileURL(for: item), record = movie.appendingPathExtension("json")
        let bytes = try Data(contentsOf: record)
        try FileManager.default.removeItem(at: record)
        #expect(throws: (any Error).self) { try store.withRecoveryItem(id: item.id) { _ in Issue.record("Unverified removal") } }
        try bytes.write(to: record)
        try FileManager.default.removeItem(at: movie)
        #expect(throws: (any Error).self) { try store.withRecoveryItem(id: item.id) { _ in Issue.record("Missing movie") } }
        try FileManager.default.removeItem(at: record)
        #expect(try store.withRecoveryItem(id: item.id) { $0 == nil })
    }

    @Test func aCombinedMarkOrVariationSelectorDoesNotCountAsASecondCharacter() {
        for single in ["が", "か\u{3099}", "漢\u{E0100}"] {
            #expect(!HistoryText.mayReadBetter(single))
            #expect(HistoryText.mayReadBetter(single + "語"))
            #expect(HistoryText.mayReadBetter("語　" + single))
        }
    }

    @Test func cancelledAudioScanStopsInsideTheFirstBufferAndTheNextScanCanRead() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "silence.caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = 48_000
        try #require(buffer.floatChannelData?[0]).update(repeating: 0, count: 48_000)
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            for _ in 0..<4 { try file.write(from: buffer) }
        }
        let checks = Mutex(0)
        let cancelled = await AudioWaveform.peaks(of: url, count: 8) {
            checks.withLock { $0 += 1; return $0 == 4 }
        }
        #expect(cancelled == nil)
        #expect(checks.withLock { $0 } == 4)
        #expect(await AudioWaveform.peaks(of: url, count: 8) == Array(repeating: 0, count: 8))
    }
}
