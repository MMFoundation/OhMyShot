import CoreGraphics
import Foundation
import Testing
@testable import OMSCore

struct ExportStagingTests {
    private func fixture() throws -> (root: URL, source: URL, cache: URL) {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appending(path: "Capture.mov")
        try Data([1, 2, 3]).write(to: source)
        return (root, source, root.appending(path: "Cache", directoryHint: .isDirectory))
    }

    @Test func cacheNamesPreserveUTF8AndEachRadix() {
        #expect(String(ExportedFiles.cacheHash("/资料/测试.png"), radix: 16) == "3e5a3e2632fd158c")
        #expect(ScreenshotOutput(watermark: Watermark(text: "水印 É")).cacheKey == "png-wm1776xzdf6cvsd")
    }

    @Test func competingPublishersLeaveOneFileAndAFailedMoveLeavesNoTemporaryCopy() async throws {
        let manager = FileManager.default
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let source = folder.appending(path: "录制.mov"), cache = folder.appending(path: "Cache")
        let bytes = Data(repeating: 42, count: 16_384)
        try bytes.write(to: source)
        async let first = ExportedFiles.stagedCopyOffMain(of: source, in: cache)
        async let second = ExportedFiles.stagedCopyOffMain(of: source, in: cache)
        let (copy, other) = try await (first, second)
        #expect(copy == other)
        #expect(try Data(contentsOf: copy) == bytes)
        let parent = copy.deletingLastPathComponent()
        #expect(try manager.contentsOfDirectory(atPath: parent.path) == [copy.lastPathComponent])

        // A directory at the target path is neither a cached file nor a competing writer's success.
        try manager.removeItem(at: copy)
        try manager.createDirectory(at: copy, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try ExportedFiles.stagedCopy(of: source, in: cache) }
        #expect(try manager.contentsOfDirectory(atPath: parent.path) == [copy.lastPathComponent])
        #expect(try manager.contentsOfDirectory(atPath: copy.path).isEmpty)
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test func anInPlaceEditThatPreservesSizeAndDateInvalidatesTheStagedCopy() throws {
        let (root, source, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: source.path)
        let first = try ExportedFiles.stagedCopy(of: source, in: cache)
        let writer = try FileHandle(forWritingTo: source)
        try writer.write(contentsOf: Data([4, 5, 6]))
        try writer.close()
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: source.path)
        let second = try ExportedFiles.stagedCopy(of: source, in: cache)
        ExportedFiles.removeOld(in: cache)
        #expect(second != first)
        #expect(try Data(contentsOf: first) == Data([1, 2, 3]))
        #expect(try Data(contentsOf: second) == Data([4, 5, 6]))
        try FileManager.default.removeItem(at: source)
        let error = try #require(throws: CocoaError.self) { try ExportedFiles.revision(of: source) }
        #expect(ExportFailure.cause(of: error, folder: nil) == .sourceMissing)
    }

    @Test(arguments: [true, false])
    func aChangedHandoffIsNeverReusedForAnotherDrag(replacing: Bool) throws {
        let (root, source, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try ExportedFiles.stagedCopy(of: source, in: cache)
        let initial = try #require(RegularFileStamp(first))
        let changed = Data([7, 8, 9])
        if replacing {
            try changed.write(to: first, options: .atomic)
        } else {
            let writer = try FileHandle(forWritingTo: first)
            try writer.write(contentsOf: changed)
            try writer.close()
        }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceReferenceDate: initial.modified)], ofItemAtPath: first.path)
        let repaired = try ExportedFiles.stagedCopy(of: source, in: cache)
        #expect(try Data(contentsOf: repaired) == Data([1, 2, 3]))
        let stamp = try #require(RegularFileStamp(repaired))
        let again = try ExportedFiles.stagedCopy(of: source, in: cache)
        #expect(again == repaired && RegularFileStamp(again) == stamp)
    }

    @Test(arguments: [false, true])
    func clockCorrectionCannotPruneTheNewClipboardBatch(legacyMarkers: Bool) async throws {
        let (root, source, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let inputs = [(source, Double?.none, ScreenshotOutput.standard)]
        var copies: [URL] = []
        let future = Date.now.addingTimeInterval(60)
        for index in 0..<ExportedFiles.clipboardFilesKept {
            let old = try #require(ExportedFiles.filesForClipboard(inputs, in: cache).first)
            copies.append(old)
            let marker = old.deletingLastPathComponent().deletingLastPathComponent().appending(path: ".delivered")
            if legacyMarkers { try Data().write(to: marker) }
            let date = legacyMarkers ? future.addingTimeInterval(Double(index)) : future
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: marker.path)
        }
        let (sent, sink) = AsyncStream<URL>.makeStream()
        defer { sink.finish() }
        let copied = try await ExportedFiles.withClipboardFiles(inputs, in: cache) { urls in
            sink.yield(try #require(urls.first))
            return true
        }
        try #require(copied)
        sink.finish()
        let current = try #require(await sent.first(where: { _ in true }))
        #expect(try Data(contentsOf: current) == Data([1, 2, 3]))
        #expect(copies.filter { FileManager.default.fileExists(atPath: $0.path) } == Array(copies.dropFirst()))
    }

    @Test func rejectedClipboardWritesCannotEvictTheLastAcceptedFiles() async throws {
        let (root, source, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let inputs = [(source, Double?.none, ScreenshotOutput.standard)]
        let accepted = try #require(ExportedFiles.filesForClipboard(inputs, in: cache).first)
        for _ in 0...ExportedFiles.clipboardFilesKept {
            let copied = try await ExportedFiles.withClipboardFiles(inputs, in: cache) { urls in
                let staged = try #require(urls.first)
                #expect(try Data(contentsOf: staged) == Data([1, 2, 3]))
                return false
            }
            #expect(!copied)
        }
        let context = try #require(CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        await #expect(throws: CancellationError.self) {
            try await ExportedFiles.withClipboardFile(image, named: "New", pixelsPerPoint: 1, output: .standard, in: cache) { _ in
                throw CancellationError()
            }
        }
        #expect(try Data(contentsOf: accepted) == Data([1, 2, 3]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: cache.appending(path: "Clipboard").path).count == 1)
    }

    @Test func pendingClipboardFilesSurviveOtherBatchesAndAConcurrentSweep() async throws {
        let (root, source, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let alias = root.appending(path: "Alias", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: cache)
        let inputs = [(source, Double?.none, ScreenshotOutput.standard)]
        let copied = try await ExportedFiles.withClipboardFiles(inputs, in: alias) { urls in
            let staged = try #require(urls.first)
            for _ in 0...ExportedFiles.clipboardFilesKept {
                _ = try ExportedFiles.filesForClipboard(inputs, in: cache)
            }
            #expect(try Data(contentsOf: staged) == Data([1, 2, 3]))
            ExportedFiles.removeOld(in: cache, now: .now.addingTimeInterval(ExportedFiles.lifetime + 60))
            #expect(try Data(contentsOf: staged) == Data([1, 2, 3]))
            return true
        }
        #expect(copied)
        #expect(try FileManager.default.contentsOfDirectory(atPath: cache.appending(path: "Clipboard").path).count == 1)
    }

    @MainActor @Test func concurrentClipboardBatchesAreKeptInDeliveryOrder() async throws {
        @MainActor final class Deliveries { var files: [URL] = [] }
        let (root, source, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let deliveries = Deliveries()
        let count = ExportedFiles.clipboardFilesKept * 3
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<count {
                group.addTask {
                    let copied = try await ExportedFiles.withClipboardFiles([(source, nil, .standard)], in: cache) { urls in
                        deliveries.files.append(try #require(urls.first))
                        return true
                    }
                    #expect(copied)
                }
            }
            try await group.waitForAll()
        }
        try #require(deliveries.files.count == count)
        let existing = deliveries.files.filter { FileManager.default.fileExists(atPath: $0.path) }
        #expect(existing == Array(deliveries.files.suffix(ExportedFiles.clipboardFilesKept)))
    }
}
