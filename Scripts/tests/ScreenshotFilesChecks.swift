import AppKit
import Foundation
import OMSCore
import UniformTypeIdentifiers
@testable import OhMyShot

/// Exercise Save, Save As and clipboard races with a private pasteboard and controlled panel responses.
@main @MainActor
struct ScreenshotFilesChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let id = "ScreenshotFilesChecks-\(UUID())"
        let root = URL.temporaryDirectory.appending(path: id, directoryHint: .isDirectory)
        let board = NSPasteboard(name: .init(id))
        let defaults = UserDefaults(suiteName: id)!
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: root)
        }
        let settings = SettingsStore(defaults: defaults)
        settings.exportDirectory = root.appending(path: "Output", directoryHint: .isDirectory)
        settings.fileNamePattern = "Test-{counter}"
        settings.clipboardFormat = .pictureOnly
        let store = HistoryStore(directory: root.appending(path: "History"))
        let files = ScreenshotFiles(settings: settings, history: store)
        files.pasteboard = board
        let bytes = Data([1, 2, 3])
        let recording = try store.add(data: bytes, name: "Movie", fileExtension: "mov", kind: .recording,
                                      pixelWidth: 100, pixelHeight: 60, appName: nil)
        let movieOutput = root.appending(path: "Existing.mov")
        let existing = Data([9])
        try existing.write(to: movieOutput)
        try await checkRecordingPanel(files, recording, movieOutput, existing: existing, bytes: bytes)
        try await checkReplacedRecording(files, recording, movieOutput, store: store, bytes: bytes)
        let handoffs = root.appending(path: "Handoffs", directoryHint: .isDirectory)
        func handOver(_ entry: HistoryItem) -> URL? {
            try? files.fileToHandOver(store.fileURL(for: entry), output: .standard, expected: entry, in: handoffs).get()
        }
        precondition(handOver(recording) == nil)
        let context = CGContext(data: nil, width: 100, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(gray: 0.25, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 60))
        let image = context.makeImage()!
        let png = try ImageExporter.encoded(image, as: .png)
        let entry = try store.add(data: try ImageExporter.encoded(image, as: .jpeg), fileExtension: "jpg",
                                  kind: .screenshot, pixelWidth: 100, pixelHeight: 60, appName: nil, pixelsPerPoint: 2)
        let file = store.fileURL(for: entry)
        let retina = try ImageExporter.encoded(image, as: .jpeg, pixelsPerPoint: 2)
        func imported(_ name: String) throws -> HistoryItem {
            try store.add(data: retina, name: name, fileExtension: "jpg", kind: .screenshot,
                          pixelWidth: 100, pixelHeight: 60, appName: nil)
        }
        let selected = try imported("Second")
        let second = try imported("Third")
        guard let collage = await CompositionRoot.collagePictures(
            [entry, selected], from: store, in: root.appending(path: "Collage")
        ), let inferred = await CompositionRoot.collagePictures(
            [selected, second], from: store, in: root.appending(path: "Inferred")
        ) else { throw CocoaError(.fileReadUnknown) }
        precondition(abs(inferred.scale - 2) < 0.001 && abs(collage.scale - inferred.scale) < 0.001)
        precondition(collage.pictures.allSatisfy { abs($0.size.width - 50) < 0.01 && abs($0.size.height - 30) < 0.01 })
        var opened = false
        try await files.openExternalCopy(of: selected, scale: 2) { copy in
            opened = true
            precondition(copy != store.fileURL(for: selected) && FileManager.default.fileExists(atPath: copy.path))
        }
        precondition(opened)
        store.delete(selected)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 60))
        let replacement = try store.add(data: ImageExporter.encoded(context.makeImage()!, as: .jpeg), name: "Second",
                                        fileExtension: "jpg", kind: .screenshot, pixelWidth: 100, pixelHeight: 60, appName: nil)
        precondition(selected.fileName == replacement.fileName && selected.id != replacement.id)
        precondition(files.finderURL(for: selected) == nil)
        // The History grid may still display the first picture while its replacement is already on disk.
        precondition(handOver(selected) == nil && !FileManager.default.fileExists(atPath: handoffs.path))
        let replacementBytes = try Data(contentsOf: store.fileURL(for: replacement))
        let stagedBytes = try handOver(replacement).map { try Data(contentsOf: $0) }
        precondition(stagedBytes == replacementBytes)
        let staleSave = await files.saveCapture(selected, asks: false)
        precondition(staleSave.failure != nil)
        let staleCollage = await CompositionRoot.collagePictures(
            [entry, selected], from: store, in: root.appending(path: "Stale")
        )
        precondition(staleCollage == nil)
        do {
            try await files.openExternalCopy(of: selected, scale: 2) { _ in preconditionFailure("Opened another capture") }
            preconditionFailure("Accepted a same-name replacement")
        } catch let error as CocoaError {
            precondition(error.code == .fileReadUnknown)
        }
        let named = try store.add(data: png, name: "Named", fileExtension: "png", kind: .screenshot,
                                  pixelWidth: 100, pixelHeight: 60, appName: nil, pixelsPerPoint: 2, isTemplateNamed: true)
        let beforePrompt = settings.nextFileNumber
        settings.asksForFileName = true
        files.chooseFileName = { name, _, _ in
            await Task.yield()
            _ = try! store.replacePicture(of: named, with: png, pixelWidth: 100, pixelHeight: 60, pixelsPerPoint: 1)
            return name
        }
        let changedAtPrompt = await files.saveCapture(named, output: .standard)
        precondition(changedAtPrompt.failure != nil && settings.nextFileNumber == beforePrompt)
        precondition(!FileManager.default.fileExists(atPath: settings.exportDirectory.path))
        guard let revised = store.item(id: named.id) else { throw CocoaError(.fileReadUnknown) }
        precondition(revised.effectiveContentRevision != named.effectiveContentRevision)
        files.chooseFileName = { name, _, _ in name }
        let retried = await files.saveCapture(revised, output: .standard)
        let savedBytes = try retried.url.map { try Data(contentsOf: $0) }
        precondition(savedBytes == png && settings.nextFileNumber == beforePrompt + 1)

        // A replacement on disk need not update the History record. Reject the completed conversion too.
        let encode = files.encodeScreenshotFile
        let otherPNG = try ImageExporter.encoded(context.makeImage()!, as: .png)
        let revisedFile = store.fileURL(for: revised)
        files.encodeScreenshotFile = { url, scale, output in
            let result = try await encode(url, scale, output)
            precondition(url == revisedFile)
            try otherPNG.write(to: revisedFile, options: .atomic)
            return result
        }
        let changedDuringConversion = await files.saveCapture(revised, asks: false, output: .init(format: .jpeg))
        files.encodeScreenshotFile = encode
        let currentBytes = try Data(contentsOf: revisedFile)
        let outputs = try FileManager.default.contentsOfDirectory(atPath: settings.exportDirectory.path)
        precondition(currentBytes == otherPNG && changedDuringConversion.failure != nil)
        precondition(outputs.count == 1 && outputs.first == retried.url?.lastPathComponent && settings.nextFileNumber == beforePrompt + 1)

        let original = try await files.shortcutFile(for: entry)
        precondition(original.type == .jpeg)
        let edited = try store.replacePicture(of: entry, with: png, pixelWidth: 100, pixelHeight: 60, pixelsPerPoint: 1)
        precondition(handOver(entry) == nil)
        let editedBytes = try handOver(edited).map { try Data(contentsOf: $0) }
        precondition(editedBytes == png)
        let saved = await files.saveScreenshot(fileAt: file, entry: edited, asks: false, output: .standard)
        precondition(saved.url?.pathExtension == "png")
        precondition(files.finderURL(for: entry) == nil)
        precondition(files.finderURL(for: edited) == saved.url)
        let shortcut = try await files.shortcutFile(for: edited)
        precondition(shortcut.type == .png && shortcut.name.hasSuffix(".png") && shortcut.data == png)

        let picture = ScreenshotFiles.Picture(image)
        let profile = ScreenshotFiles.OutputProfile(output: .standard, clipboardFormat: .pictureOnly)
        let initial = board.changeCount
        let stale = await files.copy(picture, png: png, name: "old", scale: 2, source: entry, profile: profile)
        precondition(!stale && board.changeCount == initial)
        board.clearContents()
        precondition(board.setString("Newer", forType: .string))
        let late = await files.copy(picture, png: png, name: "late", scale: 1, source: edited, profile: profile, ifUnchangedSince: initial)
        precondition(!late && board.string(forType: .string) == "Newer")
        let copied = await files.copy(picture, png: png, name: "current", scale: 1, source: edited, profile: profile)
        precondition(copied && board.data(forType: .png) == png)

        let destination = root.appending(path: "chosen.png")
        let protected = Data([7])
        try protected.write(to: destination)
        files.choosePictureDestination = { _, output, _, _ in
            precondition(output.format == .png)
            _ = try! store.replacePicture(of: edited, with: png, pixelWidth: 100, pixelHeight: 60, pixelsPerPoint: 2)
            return (destination, output)
        }
        let changed = await files.saveScreenshotAs(fileAt: file, entry: edited, output: .standard)
        let remaining = try Data(contentsOf: destination)
        precondition(changed.failure != nil && remaining == protected)

        try await checkExportIdentities(files, image: image, entry: store.item(id: edited.id)!, store: store, root: root)
        let images = (png, try ImageExporter.encoded(context.makeImage()!, as: .png))
        try await checkSavedCopyIsReplaced(files, store: store, settings: settings, images: images)
        try await checkRecordingLocations(files, store: store, external: movieOutput)
        await checkCounter(files, settings: settings, picture: picture, destination: destination)
        try await checkEditorShortcuts(board: board, png: png, root: root)
        print("Verified file type, revision-aware Save and Save As, counter rollback and private clipboard delivery.")
    }

    private static func checkRecordingPanel(
        _ files: ScreenshotFiles, _ recording: HistoryItem, _ movieOutput: URL, existing: Data, bytes: Data
    ) async throws {
        var deliverable = true
        files.chooseRecordingDestination = { _, _, _ in
            await Task.yield()
            deliverable = false
            return movieOutput
        }
        let denied = await files.saveCaptureAs(recording) { deliverable }
        precondition(denied == .cancelled)
        let afterPanel = try Data(contentsOf: movieOutput)
        precondition(afterPanel == existing)
        files.chooseRecordingDestination = { _, _, _ in movieOutput }
        var checks = 0
        let changedDuringCopy = await files.saveCaptureAs(recording) {
            checks += 1
            return checks < 3
        }
        precondition(changedDuringCopy == .cancelled && checks == 3)
        let afterStaging = try Data(contentsOf: movieOutput)
        precondition(afterStaging == existing)
        let successful = await files.saveCaptureAs(recording) { true }
        let published = try Data(contentsOf: movieOutput)
        precondition(successful.url == movieOutput && published == bytes)
    }

    private static func checkReplacedRecording(
        _ files: ScreenshotFiles, _ recording: HistoryItem, _ movieOutput: URL, store: HistoryStore, bytes: Data
    ) async throws {
        files.chooseRecordingDestination = { _, _, _ in
            store.delete(recording)
            _ = try! store.add(data: Data([9]), name: "Movie", fileExtension: "mov", kind: .recording,
                               pixelWidth: 100, pixelHeight: 60, appName: nil)
            return movieOutput
        }
        let replaced = await files.saveCaptureAs(recording) { true }
        let afterReplacement = try Data(contentsOf: movieOutput)
        precondition(replaced.failure != nil && afterReplacement == bytes)
        let staleMovie = await files.saveCapture(recording, asks: false)
        precondition(staleMovie.failure != nil)
        precondition(files.finderURL(for: recording) == nil)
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
        precondition(first != second && files.finderURL(for: movie) == second)
        try Data([3]).write(to: second, options: .atomic)
        precondition(files.finderURL(for: movie) == source)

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

    private static func checkCounter(
        _ files: ScreenshotFiles, settings: SettingsStore, picture: ScreenshotFiles.Picture, destination: URL
    ) async {
        let counter = settings.nextFileNumber
        for anotherReservation in [false, true] {
            files.choosePictureDestination = { name, output, _, _ in
                if anotherReservation { _ = settings.reserveFileName(date: .now, appName: nil, windowTitle: nil) }
                return (destination.appending(path: name + ".png"), output)
            }
            let failure = await files.saveScreenshotAs(picture, scale: 1, output: .standard)
            precondition(failure.failure != nil)
            precondition(settings.nextFileNumber == counter + (anotherReservation ? 2 : 0))
        }
    }

    private static func checkExportIdentities(
        _ files: ScreenshotFiles, image: CGImage, entry: HistoryItem, store: HistoryStore, root: URL
    ) async throws {
        let source = store.fileURL(for: entry)
        let initial = try Data(contentsOf: source)
        let alias = root.appending(path: "same-inode.png")
        try FileManager.default.linkItem(at: source, to: alias)
        for target in [source, alias] {
            files.choosePictureDestination = { _, output, _, _ in (target, output) }
            let result = await files.saveScreenshotAs(.init(image), scale: 2, output: .standard, protecting: source)
            let data = try Data(contentsOf: target)
            precondition(result.failure != nil && data == initial)
        }
        let input = HistorySaveBatch.Input(entry, in: store)
        precondition(input.isCurrent(in: store))
        let folder = ExportedFiles.standardFolder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let render = folder.appending(path: "Rendered.png")
        let png = try ImageExporter.encoded(image, as: .png)
        try png.write(to: render)
        let unrelated = await files.saveScreenshot(fileAt: render, entry: entry, asks: false)
        precondition(unrelated.failure != nil)
        let exported = await files.saveScreenshot(fileAt: render, entry: entry, asks: false, output: .standard, editorRender: true)
        let outputBytes = try Data(contentsOf: exported.url!)
        precondition(outputBytes == png)
        let chosen = root.appending(path: "editor.png")
        files.choosePictureDestination = { _, output, _, _ in (chosen, output) }
        let exportedAs = await files.saveScreenshotAs(fileAt: render, entry: entry, output: .standard, editorRender: true)
        let chosenBytes = try Data(contentsOf: chosen)
        precondition(exportedAs.url == chosen && chosenBytes == png)
        files.choosePictureDestination = { _, output, _, _ in
            try! Data([1, 2, 3]).write(to: render, options: .atomic)
            return (chosen, output)
        }
        let stale = await files.saveScreenshotAs(fileAt: render, entry: entry, output: .standard, editorRender: true)
        let after = try Data(contentsOf: chosen)
        precondition(stale.failure != nil && after == png)

        // Finder must not reveal an unrelated file if the first export
        // changes before the rest of the batch has finished.
        let batch = HistorySaveBatch()
        var holds = 2, ran = 0
        let second = try store.add(data: png, name: "Second", fileExtension: "png", kind: .screenshot,
                                   pixelWidth: image.width, pixelHeight: image.height, appName: nil)
        for item in [entry, second] {
            batch.enqueue(item, in: store, release: { holds -= 1 }) { inputs in
                precondition(inputs.count == 2 && holds == 2)
                let saved = HistorySaveBatch.Export(chosen)!
                precondition(saved.validatedURL == chosen)
                await Task.yield()
                try! Data([4, 5]).write(to: chosen, options: .atomic)
                try! Data([7, 8]).write(to: store.fileURL(for: second), options: .atomic)
                precondition(inputs[0].isCurrent(in: store) && !inputs[1].isCurrent(in: store))
                precondition(saved.validatedURL == nil && holds == 2)
                ran += 1
            }
        }
        let until = ContinuousClock.now + .seconds(5)
        while holds > 0 && ContinuousClock.now < until { await Task.yield() }
        precondition(holds == 0 && ran == 1)
        print("Rejected same-file pin saves and stale editor renders. Held and validated each History batch input and Finder result.")
    }
}
