import AppKit
import Foundation
import OMSCore
@testable import OhMyShot
@testable import OMSAnnotate

/// The editor's combined Save and Copy path, exercised by Scripts/test-capture-delivery.sh --files.
extension ScreenshotFilesChecks {
    /// Drive the real canvas and application save callbacks in the disposable home created by
    /// test-capture-delivery.sh. No app launch, global hotkeys or general pasteboard required.
    static func checkEditorShortcuts(board: NSPasteboard, png: Data, root: URL) async throws {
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
        defer { for open in app.annotations.openEditors { open.window?.close() } }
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
        tools.closesAfterCopyOrSave = false
        let image = NSBitmapImageRep(data: png)!.cgImage!
        try await checkImportedScale(app, image: image, root: root)
        try await checkEditedImportScale(app, image: image, root: root, dpiScale: nil)
        try await checkEditedImportScale(app, image: image, root: root, dpiScale: 2)
        try await checkResizedImport(app, image: image, root: root)
        try await checkLegacyRender(app, image: image, root: root)
        try await checkRecoveredProfile(app, image: image, root: root)
        print("Command-C and Command-S updated one export and the private clipboard through the editor window.")
    }

    private static func checkImportedScale(_ app: CompositionRoot, image: CGImage, root: URL) async throws {
        let file = root.appending(path: "Imported@2x.png")
        try ImageExporter.encoded(image, as: .png, pixelsPerPoint: 2).write(to: file)
        let entry = try await app.history.add(copyOf: file)
        precondition(entry.pixelsPerPoint == nil)
        app.settings.savesRetinaAtOneX = true
        defer { app.settings.savesRetinaAtOneX = false }
        let url = app.history.fileURL(for: entry)
        let intent = app.files.editorCopyIntent(for: entry)
        let saved = await app.files.saveScreenshot(fileAt: url, entry: entry, asks: false, output: intent.profile.output,
                                                   editorRender: true, replacesSavedCopy: true).url!
        let copied = await app.files.copyEditorRender(fileAt: url, entry: entry, stamp: RegularFileStamp(url), intent: intent)
        precondition(copied)
        let width = image.width / 2, height = image.height / 2
        try checkDimensions(Data(contentsOf: saved), width: width, height: height)
        try checkDimensions(app.files.pasteboard.data(forType: .png), width: width, height: height)
        let ordinaryCopy = await app.files.copyToClipboard(fileAt: url, expectedID: entry.id)
        precondition(ordinaryCopy)
        try checkDimensions(app.files.pasteboard.data(forType: .png), width: width, height: height)
        print("Imported 2x image saved and copied at \(width)×\(height).")
    }

    private static func checkEditedImportScale(
        _ app: CompositionRoot, image: CGImage, root: URL, dpiScale: Double?
    ) async throws {
        let directory = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let file = root.appending(path: "\(UUID()).png")
        try ImageExporter.encoded(image, as: .png, pixelsPerPoint: dpiScale).write(to: file)
        let entry = try await app.history.add(copyOf: file)
        app.settings.exportDirectory = directory
        app.settings.savesRetinaAtOneX = true
        defer { app.settings.savesRetinaAtOneX = false }
        let existing = Set(app.annotations.openEditors.map(ObjectIdentifier.init))
        let opened = await app.annotations.annotateAndWait(entry, scale: dpiScale == nil ? 2 : 1)
        precondition(opened)
        let editor = app.annotations.openEditors.first { !existing.contains(ObjectIdentifier($0)) }!
        defer { editor.window?.orderOut(nil) }
        try await exerciseKey("s", width: 80, editor: editor)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        precondition(files.count == 1)
        let expected = dpiScale == nil ? (80, 50) : (40, 25)
        try checkDimensions(Data(contentsOf: files[0]), width: expected.0, height: expected.1)
        try checkDimensions(app.files.pasteboard.data(forType: .png), width: expected.0, height: expected.1)
        let source = app.history.fileURL(for: entry)
        let copied = await app.files.copyToClipboard(fileAt: source, expectedID: entry.id)
        precondition(copied)
        try checkDimensions(app.files.pasteboard.data(forType: .png), width: expected.0, height: expected.1)
        print("Edited import respected source resolution at \(expected.0)×\(expected.1).")
    }

    private static func checkResizedImport(_ app: CompositionRoot, image: CGImage, root: URL) async throws {
        let file = root.appending(path: "Resized.png")
        try ImageExporter.encoded(image, as: .png, pixelsPerPoint: 2).write(to: file)
        let entry = try await app.history.add(copyOf: file)
        let directory = root.appending(path: "Resized", directoryHint: .isDirectory)
        app.settings.exportDirectory = directory
        app.settings.savesRetinaAtOneX = true
        defer { app.settings.savesRetinaAtOneX = false }
        let existing = Set(app.annotations.openEditors.map(ObjectIdentifier.init))
        let opened = await app.annotations.annotateAndWait(entry, scale: 1)
        precondition(opened)
        let editor = app.annotations.openEditors.first { !existing.contains(ObjectIdentifier($0)) }!
        defer { editor.window?.orderOut(nil) }
        editor.session.apply(.resize(to: CGSize(width: 200, height: 120)))
        editor.save()
        await editor.waitForPendingWork()
        let saved = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        precondition(saved.count == 1)
        let other = directory.appending(path: "Save As.png")
        let choose = app.files.choosePictureDestination
        defer { app.files.choosePictureDestination = choose }
        app.files.choosePictureDestination = { _, output, _, _ in (other, output) }
        editor.saveAs()
        await editor.waitForPendingWork()
        guard let drag = editor.fileForDragging() else { throw CocoaError(.fileReadUnknown) }
        for destination in [saved[0], other, drag] {
            try checkDimensions(Data(contentsOf: destination), width: 50, height: 30)
        }
        try checkDimensions(app.files.pasteboard.data(forType: .png), width: 50, height: 30)
        print("Resized 2x import produced 50×30 through Save, Save As, drag and the clipboard.")
    }

    /// Before scale provenance was tracked, an old marked PNG could carry the monitor DPI
    /// even though the retained original did not. It can be copied without reopening an editor.
    private static func checkLegacyRender(_ app: CompositionRoot, image: CGImage, root: URL) async throws {
        let source = root.appending(path: "Legacy.png")
        try ImageExporter.encoded(image, as: .png).write(to: source)
        let entry = try await app.history.add(copyOf: source)
        let generated = try ImageExporter.encoded(image, as: .png, pixelsPerPoint: 2)
        let marked = try app.history.replaceImage(of: entry, with: generated, pixelWidth: image.width, pixelHeight: image.height,
                                                 annotations: Data([1]))
        app.settings.savesRetinaAtOneX = true
        defer { app.settings.savesRetinaAtOneX = false }
        let file = app.history.fileURL(for: marked)
        let saved = await app.files.saveScreenshot(fileAt: file, entry: marked, asks: false, replacesSavedCopy: true).url!
        let copied = await app.files.copyToClipboard(fileAt: file, expectedID: marked.id)
        precondition(copied)
        try checkDimensions(Data(contentsOf: saved), width: image.width, height: image.height)
        try checkDimensions(app.files.pasteboard.data(forType: .png), width: image.width, height: image.height)
        let intent = app.files.editorCopyIntent(for: marked)
        let combined = await app.files.copyEditorRender(fileAt: file, entry: marked, stamp: RegularFileStamp(file), intent: intent)
        precondition(combined)
        try checkDimensions(app.files.pasteboard.data(forType: .png), width: image.width, height: image.height)
        print("An old display-derived DPI did not shrink the edited import.")
    }

    private static func checkRecoveredProfile(_ app: CompositionRoot, image: CGImage, root: URL) async throws {
        let directory = root.appending(path: "Recovered", directoryHint: .isDirectory)
        app.settings.exportDirectory = directory
        let existing = Set(app.annotations.openEditors.map(ObjectIdentifier.init))
        let profile = ScreenshotFiles.OutputProfile(output: .init(format: .jpeg, retinaAtOneX: true), clipboardFormat: .fileAndPicture)
        app.annotations.annotate(notKept: image, document: nil, scale: 2, title: "Recovered", record: nil) { _, data, rendered in
            let entry = try app.history.add(data: data, name: "Recovered", fileExtension: "png", kind: .screenshot,
                                            pixelWidth: rendered.width, pixelHeight: rendered.height, appName: nil, pixelsPerPoint: 2)
            app.keepOutputProfile(profile, for: entry)
            return entry
        }
        let editor = app.annotations.openEditors.first { !existing.contains(ObjectIdentifier($0)) }!
        defer { editor.window?.close() }
        try await exerciseKey("s", width: 80, editor: editor)
        let saved = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        precondition(saved.count == 1)
        precondition(saved[0].pathExtension == ImageExporter.Format.jpeg.fileExtension)
        try checkDimensions(Data(contentsOf: saved[0]), width: 40, height: 25)
        try checkDimensions(app.files.pasteboard.data(forType: .png), width: 40, height: 25)
        guard let attachment = app.files.pasteboard.string(forType: .fileURL).flatMap(URL.init(string:)) else {
            throw CocoaError(.fileReadUnknown)
        }
        let bytes = try Data(contentsOf: attachment)
        precondition(bytes.starts(with: [0xff, 0xd8]))
        try checkDimensions(bytes, width: 40, height: 25)
        print("Recovered shortcut used its JPEG, 1x and file-and-picture settings on the first save.")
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

    private static func checkDimensions(_ data: Data?, width: Int, height: Int) throws {
        guard let data, let image = NSBitmapImageRep(data: data) else { throw CocoaError(.fileReadCorruptFile) }
        precondition(image.pixelsWide == width, "Expected width \(width), got \(image.pixelsWide)")
        precondition(image.pixelsHigh == height, "Expected height \(height), got \(image.pixelsHigh)")
    }

    private static func checkPixels(_ url: URL, board: NSPasteboard, width: Int) throws {
        let data = try Data(contentsOf: url)
        try checkDimensions(data, width: width, height: 50)
        precondition(board.data(forType: .png) == data)
    }

    /// Save in the editor with Copy and Save replace the saved copy on: over the copy while it is as it was written.
    static func checkSavedCopyIsReplaced(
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
}
