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
        files.chooseRecordingDestination = { _, _, _ in
            store.delete(recording)
            _ = try! store.add(data: existing, name: "Movie", fileExtension: "mov", kind: .recording,
                               pixelWidth: 100, pixelHeight: 60, appName: nil)
            return movieOutput
        }
        let replaced = await files.saveCaptureAs(recording) { true }
        let afterReplacement = try Data(contentsOf: movieOutput)
        precondition(replaced.failure != nil && afterReplacement == bytes)
        let staleMovie = await files.saveCapture(recording, asks: false)
        precondition(staleMovie.failure != nil)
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
        print("Verified file type, revision-aware Save and Save As, counter rollback and private clipboard delivery.")
    }
}
