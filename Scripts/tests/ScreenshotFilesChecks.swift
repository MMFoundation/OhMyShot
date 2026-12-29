import AppKit
import Foundation
import OMSCore
import UniformTypeIdentifiers
@testable import OhMyShot
@testable import OMSAnnotate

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

        try await checkExportIdentities(files, image: image, entry: store.item(id: edited.id)!, store: store, root: root)
        let images = (png, try ImageExporter.encoded(context.makeImage()!, as: .png))
        try await checkSavedCopyIsReplaced(files, store: store, settings: settings, images: images)
        await checkCounter(files, settings: settings, picture: picture, destination: destination)
        try await checkEditorShortcuts(board: board, png: png, root: root)
        print("Verified file type, revision-aware Save and Save As, counter rollback and private clipboard delivery.")
    }

    /// Drive the real canvas and application save callbacks in the disposable home created by
    /// test-capture-delivery.sh. No app launch, global hotkeys or general pasteboard required.
    private static func checkEditorShortcuts(board: NSPasteboard, png: Data, root: URL) async throws {
        let home = URL(filePath: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]!).resolvingSymlinksInPath()
        let app = CompositionRoot()
        precondition(app.history.directory.resolvingSymlinksInPath().path.hasPrefix(home.path + "/"))
        app.settings.asksForFileName = false
        app.settings.exportDirectory = root.appending(path: "Editor", directoryHint: .isDirectory)
        app.settings.clipboardFormat = .pictureOnly
        app.settings.screenshotFormat = .png
        app.files.pasteboard = board
        app.wireAnnotationActions()
        let entry = try app.history.add(data: png, name: "Shortcut", fileExtension: "png", kind: .screenshot,
                                        pixelWidth: 100, pixelHeight: 60, appName: nil, pixelsPerPoint: 1)
        let saved = await app.files.saveCapture(entry, asks: false).url!
        let shown = await app.annotations.annotateAndWait(entry, scale: 1)
        precondition(shown)
        let editor = app.annotations.openEditors.first!
        defer { editor.window?.close() }
        let tools = editor.session.toolPreferences
        let prior = (tools.replacesSavedCopy, tools.closesAfterCopyOrSave)
        defer { (tools.replacesSavedCopy, tools.closesAfterCopyOrSave) = prior }
        tools.replacesSavedCopy = true
        tools.closesAfterCopyOrSave = false
        try await exerciseKey("c", width: 80, editor: editor)
        try checkPixels(saved, board: board, width: 80)
        try await exerciseKey("s", width: 60, editor: editor) {
            app.settings.screenshotFormat = .jpeg
        }
        try checkPixels(saved, board: board, width: 60)
        app.settings.screenshotFormat = .png
        tools.closesAfterCopyOrSave = true
        try await exerciseKey("c", width: 40, editor: editor) {
            board.clearContents()
            precondition(board.setString("Newer Copy", forType: .string))
        }
        let latest = try Data(contentsOf: saved)
        precondition(NSBitmapImageRep(data: latest)?.pixelsWide == 40)
        precondition(board.string(forType: .string) == "Newer Copy")
        let names = try FileManager.default.contentsOfDirectory(atPath: app.settings.exportDirectory.path)
        precondition(names == [saved.lastPathComponent])
        print("Command-C and Command-S updated one export and the private clipboard through the editor window.")
    }

    private static func exerciseKey(
        _ character: String, width: CGFloat, editor: AnnotationEditorWindowController, duringRender: () -> Void = {}
    ) async throws {
        let canvas = editor.content.canvas
        editor.session.crop(to: CGRect(x: 0, y: 0, width: width, height: 50))
        let window = editor.window!
        precondition(window.makeFirstResponder(canvas))
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: character == "c" ? 8 : 1
        )!
        precondition(canvas.performKeyEquivalent(with: event))
        duringRender()
        await editor.waitForPendingWork()
        precondition(!editor.didClose)
    }

    private static func checkPixels(_ url: URL, board: NSPasteboard, width: Int) throws {
        let data = try Data(contentsOf: url)
        let picture = NSBitmapImageRep(data: data)
        precondition(picture?.pixelsWide == width && picture?.pixelsHigh == 50)
        precondition(board.data(forType: .png) == data)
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

    /// Save in the editor with Copy and Save replace the saved copy on: over the copy while it is as it was written.
    private static func checkSavedCopyIsReplaced(
        _ files: ScreenshotFiles, store: HistoryStore, settings: SettingsStore, images: (Data, Data)
    ) async throws {
        let (png, edited) = images
        let names = { try FileManager.default.contentsOfDirectory(atPath: settings.exportDirectory.path).count }
        let entry = try store.add(data: png, name: "Marked", fileExtension: "png", kind: .screenshot,
                                  pixelWidth: 100, pixelHeight: 60, appName: nil)
        let first = await files.saveScreenshot(fileAt: store.fileURL(for: entry), entry: entry, asks: false).url!
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: first.path)
        let count = try names()
        let marked = try store.replaceImage(of: store.item(id: entry.id)!, with: edited, pixelWidth: 100, pixelHeight: 60, annotations: Data([1]))
        let again = await files.saveScreenshot(fileAt: store.fileURL(for: marked), entry: marked, asks: false, replacesSavedCopy: true)
        let replaced = try Data(contentsOf: first)
        precondition(again.url?.path == first.path && replaced == edited)
        let unchanged = try names()
        precondition(unchanged == count)
        let mode = try FileManager.default.attributesOfItem(atPath: first.path)[.posixPermissions] as? Int
        precondition(mode == 0o600)

        let bare = try store.replaceImage(of: marked, with: png, pixelWidth: 100, pixelHeight: 60, annotations: Data([1]))
        try await checkEditorClipboard(files, store: store, savedCopy: (bare, first), images: images)
        try await checkDestinationRace(files, store: store, entry: entry, first: first)
        print("Verified private in-place replacement, redacted clipboard delivery and new-copy fallback during external edits.")
    }

    private static func checkEditorClipboard(
        _ files: ScreenshotFiles, store: HistoryStore, savedCopy: (HistoryItem, URL), images: (Data, Data)
    ) async throws {
        // History still has the bare picture while the editor's own render has the redaction: only the render goes out.
        let (bare, first) = savedCopy
        let (png, edited) = images
        let folder = ExportedFiles.standardFolder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let render = folder.appending(path: "Rendered.png")
        try edited.write(to: render)
        let redacted = await files.saveScreenshot(fileAt: render, entry: bare, asks: false, editorRender: true, replacesSavedCopy: true)
        let saved = try Data(contentsOf: first)
        let stamp = RegularFileStamp(render)
        let intent = files.editorCopyIntent(for: bare)
        let copied = await files.copyEditorRender(fileAt: render, entry: bare, stamp: stamp, intent: intent)
        precondition(redacted.url?.path == first.path && saved == edited && png != edited)
        precondition(copied && files.pasteboard.data(forType: .png) == edited)
        let interrupted = files.editorCopyIntent(for: bare)
        files.pasteboard.clearContents()
        files.pasteboard.setString("Newer Copy", forType: .string)
        let overwrote = await files.copyEditorRender(fileAt: render, entry: bare, stamp: stamp, intent: interrupted)
        precondition(!overwrote && files.pasteboard.string(forType: .string) == "Newer Copy")
        // Edited again since: nothing is copied.
        try store.replaceImage(of: bare, with: png, pixelWidth: 100, pixelHeight: 60, annotations: Data([2]))
        let stale = await files.copyEditorRender(fileAt: render, entry: bare, stamp: stamp, intent: files.editorCopyIntent(for: bare))
        precondition(!stale)
    }

    private static func checkDestinationRace(
        _ files: ScreenshotFiles, store: HistoryStore, entry: HistoryItem, first: URL
    ) async throws {
        // Off, as it is by default, Save makes a new copy; that one is then the copy to write over.
        let current = store.item(id: entry.id)!
        let new = await files.saveScreenshot(fileAt: store.fileURL(for: current), entry: current, asks: false).url!
        precondition(new.path != first.path)
        // Changed by another app: left alone, and a new copy is saved.
        let foreign = Data([7])
        try foreign.write(to: new)
        let latest = store.item(id: entry.id)!
        let beside = await files.saveScreenshot(fileAt: store.fileURL(for: latest), entry: latest, asks: false, replacesSavedCopy: true).url!
        let kept = try Data(contentsOf: new)
        precondition(beside.path != new.path && kept == foreign)
        let fresh = store.item(id: entry.id)!
        let encode = files.encodeScreenshotFile
        files.encodeScreenshotFile = { url, scale, output in
            let result = try await encode(url, scale, output)
            try foreign.write(to: beside, options: .atomic)
            return result
        }
        let raced = await files.saveScreenshot(fileAt: store.fileURL(for: fresh), entry: fresh, asks: false,
                                               output: .init(addsBorder: true), replacesSavedCopy: true)
        files.encodeScreenshotFile = encode
        let remains = try Data(contentsOf: beside)
        precondition(remains == foreign && raced.url != nil && raced.url != beside)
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
