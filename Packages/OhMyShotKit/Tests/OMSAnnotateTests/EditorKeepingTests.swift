import AppKit
import Foundation
import ImageIO
import OMSCore
import Testing
@testable import OMSAnnotate

@MainActor
func makeEditor(suite: String = "Keeping", actions: AnnotationEditorWindowController.Actions? = nil) -> AnnotationEditorWindowController {
    let file = URL.temporaryDirectory.appending(path: "OhMyShot \(suite) Test \(UUID().uuidString).png")
    let controller = AnnotationEditorWindowController(
        image: makeBase(), scale: 2, document: nil, title: "\(suite) test", fileURL: file,
        actions: actions ?? .init(keep: { _, _, _ in nil }, save: { _ in nil })
    )
    controller.session.undoManager.groupsByEvent = false
    return controller
}

/// What the editor keeps in the capture when it copies, and when keeping fails.
@MainActor
struct EditorKeepingTests {
    @MainActor private final class UploadFixture {
        var first = UploadDestination(name: "A", configuration: .webDAV(WebDAVSettings(
            baseURL: URL(string: "https://example.invalid/first")!, username: "test")))
        let second = UploadDestination(name: "B", configuration: .webDAV(WebDAVSettings(
            baseURL: URL(string: "https://example.invalid/second")!, username: "test")))
        var useSecond = false
        var enabled = true
        var prepared: AnnotationEditorWindowController.PreparedUpload?
        var notices = 0
        var lookups = 0

        func resolve(_ destination: UUID?) -> UploadDestination? {
            lookups += 1
            guard enabled else { return nil }
            if let destination { return [first, second].first { $0.id == destination } }
            return useSecond ? second : first
        }
    }

    /// The click and the first Task turn are separate events. Undo/redo can restore equal content
    /// while changing the revision, and a default destination can change without changing its name.
    @Test(arguments: ["undo", "undoRedo", "default", "reconfigured", "removed", "cancelled"])
    func projectUploadUsesTheRevisionAndDestinationAtTheClick(change: String) async throws {
        let fixture = UploadFixture()
        try await withUploadProject(fixture) { editor in
            let task = editor.upload()
            #expect(fixture.lookups == 1)
            switch change {
            case "undo": editor.session.undo()
            case "undoRedo":
                editor.session.undo()
                editor.session.redo()
            case "default": fixture.useSecond = true
            case "reconfigured": fixture.first.configuration = fixture.second.configuration
            case "removed": fixture.enabled = false
            default: task.cancel()
            }
            await task.value
            #expect(fixture.prepared == nil)
            #expect(fixture.notices == (change == "cancelled" ? 0 : 1))
        }
    }

    @Test(arguments: ["undo", "undoRedo", "default", "reconfigured", "removed", "file", "closed", "explicit", "unchanged"])
    func projectUploadRechecksThePreparedFileBeforeTransferAndRetry(change: String) async throws {
        let fixture = UploadFixture()
        try await withUploadProject(fixture) { editor in
            await editor.upload(to: change == "explicit" ? fixture.first.id : nil).value
            let upload = try #require(fixture.prepared)
            let revision = upload.sourceVersion()
            try #require(revision.isVersioned && upload.whileAuthorized())
            #expect(upload.destinationID == fixture.first.id)
            let source = try #require(CGImageSourceCreateWithURL(upload.file as CFURL, nil))
            let rendered = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(Pixels(rendered)[20, 20].r == 0)
            // The app prepares its outgoing image after this handoff. Nothing here sends a file.
            switch change {
            case "undo": editor.session.undo()
            case "undoRedo":
                editor.session.undo()
                editor.session.redo()
            case "default", "explicit": fixture.useSecond = true
            case "reconfigured": fixture.first.configuration = fixture.second.configuration
            case "removed": fixture.enabled = false
            case "file":
                let original = try Data(contentsOf: upload.file)
                try original.write(to: upload.file, options: .atomic)
            case "closed": editor.close()
            default: break
            }
            let sourceChanged = ["undo", "undoRedo", "file", "closed"].contains(change)
            #expect(revision.matches(upload.sourceVersion()) == !sourceChanged)
            #expect(!revision.matches(.untracked))
            #expect(upload.whileAuthorized() == ["explicit", "unchanged"].contains(change))
        }
    }

    private func withUploadProject(
        _ fixture: UploadFixture, test: (AnnotationEditorWindowController) async throws -> Void
    ) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let scratch = ScratchDefaults()
        let session = AnnotationSession(image: try whiteCapture(), scale: 1, defaults: scratch.make(),
                                        toolPreferences: EditorToolPreferences(defaults: scratch.make()))
        session.undoManager.groupsByEvent = false
        var actions = AnnotationEditorWindowController.Actions(
            keep: { _, _, _ in Issue.record("Upload must never overwrite the project"); return nil }, save: { _ in nil })
        actions.uploadDestination = { fixture.resolve($0) }
        actions.uploadPrepared = { fixture.prepared = $0 }
        actions.tell = { _ in fixture.notices += 1 }
        let preview = folder.appending(path: "Masked.png")
        let editor = AnnotationEditorWindowController(session: session, title: "Project", fileURL: preview, actions: actions)
        editor.confirmsSaveOnClose = true
        defer { editor.window?.delegate = nil; editor.close() }
        var redacted = session.document
        let mask = Redaction(rect: CGRect(x: 10, y: 10, width: 40, height: 40), method: .solid)
        redacted.items.append(Annotation(shape: .redaction(mask), style: Style(color: .black)))
        step(session) { session.commit(redacted, actionName: "Redact") }
        try await test(editor)
    }

    private func withMaskedHistory(
        _ fixture: UploadFixture, mismatchedAtOpen: Bool = false,
        configure: (inout AnnotationEditorWindowController.Actions, URL, Data) -> Void = { _, _, _ in },
        test: (AnnotationEditorWindowController, URL, Data) async throws -> Void
    ) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "History.png")
        let base = try whiteCapture()
        let unmasked = try ImageExporter.encoded(base, as: .png)
        let mask = Redaction(rect: CGRect(x: 10, y: 10, width: 50, height: 30), method: .solid)
        let document = AnnotationDocument(pixelSize: CGSize(width: base.width, height: base.height), scale: 1, items: [
            Annotation(shape: .redaction(mask), style: Style(color: .black))
        ])
        let flat = try #require(AnnotationRenderer.flatten(document, base: base))
        let masked = try ImageExporter.encoded(flat, as: .png)
        try (mismatchedAtOpen ? unmasked : masked).write(to: file, options: .atomic)
        let scratch = ScratchDefaults()
        let session = AnnotationSession(image: base, scale: 1, document: document, defaults: scratch.make(),
                                        toolPreferences: EditorToolPreferences(defaults: scratch.make()))
        session.undoManager.groupsByEvent = false
        var actions = AnnotationEditorWindowController.Actions(
            keep: { _, png, _ in
                guard (try? png.write(to: file, options: .atomic)) != nil else { return nil }
                return file
            }, save: { _ in Issue.record("Unexpected save"); return nil })
        actions.uploadDestination = { fixture.resolve($0) }
        actions.uploadPrepared = { fixture.prepared = $0 }
        actions.tell = { _ in fixture.notices += 1 }
        configure(&actions, file, unmasked)
        let editor = AnnotationEditorWindowController(session: session, title: "History", fileURL: file, actions: actions)
        editor.handoffFolder = folder.appending(path: "Staged", directoryHint: .isDirectory)
        defer { editor.window?.delegate = nil; editor.close() }
        try await test(editor, file, unmasked)
    }

    private func isMasked(_ url: URL) throws -> Bool {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let rendered = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return Pixels(rendered)[20, 20].r == 0
    }

    @Test(arguments: [false, true])
    func historyUploadCannotAdoptAFileReplacedBeforeOrAfterTheClick(afterClick: Bool) async throws {
        let fixture = UploadFixture()
        try await withMaskedHistory(fixture) { editor, file, replacement in
            if !afterClick { try replacement.write(to: file, options: .atomic) }
            let upload = editor.upload()
            if afterClick { try replacement.write(to: file, options: .atomic) }
            await upload.value
            #expect(fixture.prepared == nil && fixture.notices == 1)
            #expect(editor.fileForDragging() == nil)
            #expect(await editor.fileForSharing() == nil)
            editor.save()
            await editor.waitForPendingWork()
            #expect(fixture.notices == 2)
            #expect(try Data(contentsOf: file) == replacement)
        }
    }

    @Test(arguments: [false, true])
    func protectedHistoryHandoffsRenderTheVisibleMaskEvenWhenTheOldRenditionDisagrees(saveAs: Bool) async throws {
        let fixture = UploadFixture()
        var exported: URL?
        try await withMaskedHistory(fixture, mismatchedAtOpen: true, configure: { actions, _, _ in
            actions.save = { url in exported = url; return url }
            actions.saveAs = actions.save
        }) { editor, file, replacement in
            let drag = try #require(editor.fileForDragging())
            let share = try #require(await editor.fileForSharing())
            if saveAs { editor.saveAs() } else { editor.save() }
            await editor.waitForPendingWork()
            let saved = try #require(exported)
            await editor.upload().value
            let prepared = try #require(fixture.prepared)
            let files = [drag, share, saved, prepared.file]
            #expect(Set(files).count == 4 && !files.contains(file))
            for url in files { #expect(try isMasked(url)) }
            #expect(try Data(contentsOf: file) == replacement)
            #expect(prepared.whileAuthorized())
            try replacement.write(to: file, options: .atomic)
            #expect(!prepared.whileAuthorized())
            #expect(prepared.sourceVersion() == .unavailable)
            #expect(try isMasked(prepared.file))
        }
    }

    @Test(arguments: [false, true])
    func aChangedSourceOrStagedPictureInvalidatesAShareDuringConversion(replaceStage: Bool) async throws {
        let fixture = UploadFixture()
        var conversions = 0
        try await withMaskedHistory(fixture, configure: { actions, source, replacement in
            actions.fileToHandOver = { stage in
                conversions += 1
                try? replacement.write(to: replaceStage ? stage : source, options: .atomic)
                return stage
            }
        }) { editor, _, _ in
            #expect(await editor.fileForSharing() == nil)
            #expect(conversions == 1)
        }
    }

    @Test func replacementDuringPendingKeepCannotBeOverwrittenOrUploaded() async throws {
        let fixture = UploadFixture()
        var keeps = 0
        try await withMaskedHistory(fixture, configure: { actions, file, replacement in
            actions.copy = { _, _, _ in
                try? replacement.write(to: file, options: .atomic)
                return true
            }
            actions.keep = { _, _, _ in keeps += 1; return file }
        }) { editor, file, replacement in
            step(editor.session) { editor.session.crop(to: CGRect(x: 0, y: 0, width: 200, height: 80)) }
            let copy = editor.copy(thenClose: false)
            let upload = editor.upload()
            await copy.value
            await upload.value
            #expect(fixture.prepared == nil && keeps == 0)
            #expect(editor.session.hasUnkeptChanges)
            let bytes = try Data(contentsOf: file)
            #expect(bytes == replacement)
        }
    }

    @Test func aSuccessfulHistoryKeepBindsItsOwnFileAndStagedRevision() async throws {
        let fixture = UploadFixture()
        try await withMaskedHistory(fixture) { editor, file, replacement in
            let before = try #require(RegularFileStamp(file))
            step(editor.session) { editor.session.crop(to: CGRect(x: 0, y: 0, width: 200, height: 80)) }
            await editor.upload().value
            let prepared = try #require(fixture.prepared)
            #expect(RegularFileStamp(file) != before && !editor.session.hasUnkeptChanges)
            #expect(try isMasked(file))
            #expect(prepared.file != file && prepared.whileAuthorized())
            try replacement.write(to: prepared.file, options: .atomic)
            #expect(!prepared.whileAuthorized())
            #expect(try isMasked(file))
            let shared = try #require(await editor.fileForSharing())
            #expect(try isMasked(shared))
        }
    }

    @Test func startingAnotherMaskStopsAnEditorHandoffEvenBeforeItsFirstDragUpdate() async throws {
        let fixture = UploadFixture()
        try await withMaskedHistory(fixture) { editor, _, _ in
            let canvas = editor.content.canvas
            let window = try #require(editor.window)
            window.contentView?.layoutSubtreeIfNeeded()
            editor.session.tool = .redact
            await editor.upload().value
            let original = try #require(fixture.prepared)
            try #require(original.whileAuthorized())
            fixture.prepared = nil
            let start = CGPoint(x: 120, y: 60)
            canvas.mouseDown(with: try canvas.documentMouse(.leftMouseDown, at: start))
            try #require(canvas.isDragging)
            #expect(!original.whileAuthorized())
            await editor.upload().value
            #expect(fixture.prepared == nil)
            #expect(await editor.fileForSharing() == nil)
            #expect(editor.fileForDragging() == nil)
            canvas.mouseUp(with: try canvas.documentMouse(.leftMouseUp, at: start))
        }
    }

    @Test(arguments: [false, true])
    func projectExportKeepsTheMaskAndScaleAtTheClickDespiteImmediateUndo(saveAs: Bool) async throws {
        let fixture = UploadFixture()
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let scratch = ScratchDefaults()
        let session = AnnotationSession(image: try whiteCapture(), scale: 2, defaults: scratch.make(),
                                        toolPreferences: EditorToolPreferences(defaults: scratch.make()))
        session.undoManager.groupsByEvent = false
        session.toolPreferences.closesAfterCopyOrSave = true
        var exported: (URL, Double, Bool)?
        var actions = AnnotationEditorWindowController.Actions(
            keep: { _, _, _ in Issue.record("Unexpected project write"); return nil },
            save: { _ in Issue.record("Expected the project export path"); return nil })
        actions.saveAs = actions.save
        actions.exportProjectImage = { file, scale, asks in exported = (file, scale, asks); return file }
        actions.tell = { _ in fixture.notices += 1 }
        let editor = AnnotationEditorWindowController(
            session: session, title: "Project", fileURL: folder.appending(path: "Project.png"), actions: actions
        )
        editor.confirmsSaveOnClose = true
        defer { editor.window?.delegate = nil; editor.close() }
        step(session) {
            session.apply(.resize(to: CGSize(width: 200, height: 100)))
            var document = session.document
            let mask = Redaction(rect: CGRect(x: 10, y: 10, width: 50, height: 30))
            document.items.append(Annotation(shape: .redaction(mask), style: Style(color: .black)))
            session.commit(document, actionName: "Mask")
        }
        if saveAs { editor.saveAs() } else { editor.save() }
        session.undo()
        await editor.waitForPendingWork()
        let result = try #require(exported)
        #expect(result.1 == 1 && result.2 == saveAs)
        #expect(try isMasked(result.0))
        #expect(session.document.scale == 2 && session.document.items.isEmpty)
        #expect(editor.window?.subtitle == "Earlier Image Exported")
        #expect(!editor.didClose && fixture.notices == 0)
    }

    @Test func anUploadCannotLeaveWithAnEarlierUnredactedRevision() async throws {
        weak var active: AnnotationEditorWindowController?
        var uploads = 0, notices = 0
        var actions = AnnotationEditorWindowController.Actions(keep: { doc, _, _ in
            guard let session = active?.session else { return nil }
            var newer = doc
            let mask = Redaction(rect: CGRect(x: 20, y: 20, width: 20, height: 20))
            newer.items.append(Annotation(shape: .redaction(mask), style: .init(color: .black)))
            step(session) { session.commit(newer, actionName: "Redact") }
            return URL.temporaryDirectory.appending(path: "earlier.png")
        }, save: { _ in nil })
        actions.upload = { _, _ in uploads += 1 }
        actions.tell = { _ in notices += 1 }
        let scratch = ScratchDefaults()
        let editor = try makeIsolatedEditor(defaults: scratch.make(), actions: actions)
        active = editor
        defer { editor.window?.delegate = nil; editor.close() }
        step(editor.session) { editor.session.crop(to: CGRect(x: 0, y: 0, width: 100, height: 70)) }
        await editor.upload().value
        #expect(uploads == 0 && notices == 1)
        #expect(editor.session.hasUnkeptChanges && editor.session.document.redactedRects.count == 1)
    }

    @Test(arguments: [false, true])
    func projectExportsAreImagesAndOnlySaveProjectChangesTheOpenedFile(saveAs: Bool) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let base = try whiteCapture()
        let original = AnnotationDocument(pixelSize: CGSize(width: base.width, height: base.height), scale: 1)
        let project = folder.appending(path: "Example.ohmyshot")
        let preview = folder.appending(path: "Example.png")
        try AnnotationProject(capture: base, document: original).write(to: project)
        let saved = try Data(contentsOf: project)
        var exported: URL?
        var actions = AnnotationEditorWindowController.Actions(keep: { doc, png, _ in
            try? AnnotationProject(capture: base, document: doc).keep(at: project, preview: png, previewURL: preview)
        }, save: { file in exported = file; return file })
        actions.saveAs = actions.save
        let scratch = ScratchDefaults()
        let preferences = EditorToolPreferences(defaults: scratch.make())
        preferences.closesAfterCopyOrSave = false
        let session = AnnotationSession(image: base, scale: 1, document: original, defaults: scratch.make(), toolPreferences: preferences)
        session.undoManager.groupsByEvent = false
        let editor = AnnotationEditorWindowController(session: session, title: "Example", fileURL: preview, actions: actions)
        let window = try #require(editor.window)
        defer { window.delegate = nil; editor.close() }
        let item = NSMenuItem(title: "", action: #selector(AnnotationEditorWindowController.saveCurrentProject(_:)), keyEquivalent: "")
        #expect(!editor.validateMenuItem(item))
        editor.confirmsSaveOnClose = true
        var edited = original
        edited.items = [Annotation(shape: .redaction(.init(rect: CGRect(x: 20, y: 10, width: 30, height: 30))), style: Style(color: .black))]
        step(session) { session.commit(edited, actionName: "Redact") }
        #expect(editor.validateMenuItem(item))
        if saveAs { editor.content.canvas.saveScreenshotAs(nil) } else { editor.content.canvas.save(nil) }
        await editor.waitForPendingWork()
        let imageURL = try #require(exported)
        let source = try #require(CGImageSourceCreateWithURL(imageURL as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(Pixels(image)[30, 20].r == 0)
        #expect(try Data(contentsOf: project) == saved)
        #expect(session.hasUnkeptChanges && window.isDocumentEdited && window.subtitle == "Image Exported")
        editor.saveCurrentProject(nil)
        await editor.waitForPendingWork()
        #expect(try AnnotationProject.read(from: project).document == edited)
        #expect(!session.hasUnkeptChanges && !window.isDocumentEdited && window.subtitle == "Project Saved")
        #expect(!editor.didClose)
    }

    @Test(arguments: [false, true])
    func aPendingProjectWriteNeverClearsANewerEdit(succeeds: Bool) async throws {
        var written: AnnotationDocument?
        var failures: [String] = []
        var actions = AnnotationEditorWindowController.Actions(keep: { document, _, _ in
            written = document
            return succeeds ? URL.temporaryDirectory.appending(path: "preview.png") : nil
        }, save: { _ in Issue.record("Unexpected image export"); return nil })
        actions.tell = { failures.append($0) }
        let scratch = ScratchDefaults()
        let editor = try makeIsolatedEditor(defaults: scratch.make(), actions: actions)
        defer { editor.window?.delegate = nil; editor.close() }
        editor.confirmsSaveOnClose = true
        let session = editor.session
        let initial = session.document
        step(session) { session.crop(to: CGRect(x: 0, y: 0, width: 90, height: 75)) }
        let requested = session.document
        editor.saveCurrentProject(nil)
        step(session) { session.crop(to: CGRect(x: 0, y: 0, width: 80, height: 60)) }
        await editor.waitForPendingWork()
        #expect(written == requested)
        #expect(session.keptDocument == (succeeds ? requested : initial))
        #expect(session.hasUnkeptChanges && editor.window?.isDocumentEdited == true)
        #expect(failures.count == (succeeds ? 0 : 1))
        #expect(editor.window?.subtitle != "Project Saved" && !editor.didClose)
        if succeeds { #expect(editor.window?.subtitle == "Earlier Project Version Saved") }
    }

    @Test func thumbnailWorkIsSharedByDocumentAndHistoryNotificationsOfOneRevision() async throws {
        let controller = makeEditor()
        defer { controller.window?.delegate = nil; controller.close() }
        var documentTask: Task<Void, Never>?, historyTask: Task<Void, Never>?
        controller.session.observe { [weak controller] event in
            if event == .document { documentTask = controller?.thumbnailTask }
            if event == .history { historyTask = controller?.thumbnailTask }
        }
        step(controller.session) { controller.session.crop(to: CGRect(x: 2, y: 4, width: 160, height: 80)) }
        let render = try #require(documentTask)
        #expect(render == historyTask)
        await render.value
        let thumbnail = try #require(controller.currentThumbnail)
        #expect(thumbnail.width == 128 && thumbnail.height == 64)
    }

    @Test(arguments: [false, true])
    func successfulCopyKeepsTheRenderedEditsAndClosesOnlyWhenRequested(thenClose: Bool) async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var keptDocument: AnnotationDocument?
        var closed = false
        var actions = AnnotationEditorWindowController.Actions(keep: { document, _, _ in
            keptDocument = document
            return URL.temporaryDirectory.appending(path: "kept.png")
        }, save: { _ in nil })
        actions.copy = { image, png, _ in
            #expect(!closed)
            return PasteboardWriter.write(png: png, image: image, to: pasteboard)
        }
        let controller = makeEditor(actions: actions)
        defer { controller.window?.delegate = nil; controller.close() }
        controller.onClose = { closed = true }
        step(controller.session) { controller.session.crop(to: CGRect(x: 10, y: 10, width: 120, height: 70)) }
        let document = controller.session.document

        await controller.copy(thenClose: thenClose).value

        let data = try #require(pasteboard.data(forType: .png))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 120 && image.height == 70)
        #expect(keptDocument == document)
        #expect(!controller.session.hasUnkeptChanges)
        #expect(closed == thenClose)
    }

    @Test func failedCopyLeavesTheEditorAndEditsOpen() async {
        var closed = false
        var kept = false
        var actions = AnnotationEditorWindowController.Actions(keep: { _, _, _ in
            kept = true
            return URL.temporaryDirectory.appending(path: "kept.png")
        }, save: { _ in nil })
        actions.copy = { _, _, _ in false }
        let controller = makeEditor(actions: actions)
        defer { controller.window?.delegate = nil; controller.close() }
        controller.onClose = { closed = true }
        step(controller.session) { controller.session.crop(to: CGRect(x: 10, y: 10, width: 120, height: 70)) }
        let document = controller.session.document

        await controller.copy(thenClose: true).value

        #expect(!closed)
        #expect(!kept)
        #expect(controller.session.hasUnkeptChanges)
        #expect(controller.session.document == document)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true], [false, true])
    func closeAndQuitWaitForTheSavedCopyAfterHistoryIsCurrent(saveAs: Bool, succeeds: Bool) async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        let (started, signal) = AsyncStream<Void>.makeStream()
        defer { signal.finish(); release.finish() }
        var finished = false
        var closed = false
        let write: (URL) async -> URL? = { file in
            signal.yield(())
            var waiting = gate.makeAsyncIterator()
            _ = await waiting.next()
            #expect(!closed)
            finished = true
            return succeeds ? file : nil
        }
        var actions = AnnotationEditorWindowController.Actions(
            keep: { _, _, _ in URL.temporaryDirectory.appending(path: "kept.png") },
            save: write
        )
        actions.saveAs = write
        let controller = makeEditor(actions: actions)
        let window = try #require(controller.window)
        defer { window.delegate = nil; controller.close() }
        controller.onClose = { closed = true }
        step(controller.session) { controller.session.crop(to: CGRect(x: 10, y: 10, width: 120, height: 70)) }
        if saveAs { controller.saveAs() } else { controller.save() }
        var writes = started.makeAsyncIterator()
        try #require(await writes.next() != nil)
        try #require(!controller.session.hasUnkeptChanges)

        #expect(!controller.windowShouldClose(window))
        Task { await Task.yield(); release.finish() }
        #expect(await controller.closeBeforeQuitting() == succeeds)
        #expect(finished && closed == succeeds)
        // Cancelling an export only vetoes the close requested during that export.
        if !succeeds { #expect(await controller.closeBeforeQuitting()) }
    }

    @Test func closingInTheSameTurnAsSaveAlsoSeesASecondFailedExport() async throws {
        var saved = false
        var cancelled = false
        var actions = AnnotationEditorWindowController.Actions(keep: { _, _, _ in nil }, save: { file in
            await Task.yield()
            saved = true
            return file
        })
        actions.saveAs = { _ in cancelled = true; return nil }
        let controller = makeEditor(actions: actions)
        let window = try #require(controller.window)
        defer { window.delegate = nil; controller.close() }
        controller.save()
        #expect(!controller.windowShouldClose(window))
        controller.saveAs()
        #expect(await !controller.closeBeforeQuitting())
        #expect(saved && cancelled && !controller.didClose)
        #expect(await controller.closeBeforeQuitting())
    }

    /// A mark made while the copy renders and goes to the clipboard is not kept as the copied picture's marks: the
    /// capture keeps the marks its picture shows, and the new mark waits to be kept.
    @Test func aMarkMadeDuringACopyIsNotKeptWithTheCopiedPicture() async throws {
        var keptDocument: AnnotationDocument?
        var copiedImage: CGImage?
        var keptImage: CGImage?
        var copiedPNG: Data?
        var keptPNG: Data?
        weak var editor: AnnotationEditorWindowController?
        var actions = AnnotationEditorWindowController.Actions(keep: { document, png, image in
            keptDocument = document
            keptImage = image
            keptPNG = png
            return URL.temporaryDirectory.appending(path: "kept.png")
        }, save: { _ in nil })
        actions.copy = { image, png, _ in
            copiedImage = image
            copiedPNG = png
            guard let session = editor?.session else { return false }
            step(session) {
                var document = session.document
                document.items.append(Annotation(shape: .redaction(Redaction(rect: CGRect(x: 50, y: 40, width: 30, height: 15), method: .solid)), style: Style()))
                session.commit(document, actionName: "Redact")
            }
            return true
        }
        let controller = makeEditor(actions: actions)
        editor = controller
        defer { controller.window?.delegate = nil; controller.close() }
        step(controller.session) {
            var document = controller.session.document
            document.items.append(Annotation(shape: .rectangle(Box(rect: CGRect(x: 20, y: 20, width: 30, height: 20))), style: Style()))
            controller.session.commit(document, actionName: "Add Rectangle")
        }
        let copiedDocument = controller.session.document
        await controller.copy().value
        #expect(keptDocument == copiedDocument)
        #expect(keptImage === copiedImage)
        #expect(keptPNG == copiedPNG && copiedPNG != nil)
        #expect(controller.session.document.items.count == 2)
        #expect(controller.session.hasUnkeptChanges)
        controller.session.undo()
        #expect(controller.session.document == copiedDocument && !controller.session.hasUnkeptChanges)
        controller.session.undo()
        #expect(controller.session.document.items.isEmpty && controller.session.hasUnkeptChanges)
        #expect(await controller.closeBeforeQuitting())
        #expect(keptDocument?.items.isEmpty == true)
    }

    @Test func overlappingKeepsPersistTheirSnapshotsInRequestOrder() async throws {
        enum Event { case copying, copyFinished, pinFinished }
        let (events, signal) = AsyncStream<Event>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        var writes: [AnnotationDocument] = []
        var pinKept: Bool?
        var actions = AnnotationEditorWindowController.Actions(keep: { document, _, _ in
            writes.append(document)
            return URL.temporaryDirectory.appending(path: "kept.png")
        }, save: { _ in nil })
        actions.copy = { _, _, _ in
            signal.yield(.copying)
            var waiting = gate.makeAsyncIterator()
            return await waiting.next() != nil
        }
        actions.pin = { _, _, kept in pinKept = kept }
        let controller = makeEditor(actions: actions)
        defer { controller.window?.delegate = nil; controller.close() }
        let session = controller.session
        step(session) { session.crop(to: CGRect(x: 5, y: 5, width: 140, height: 80)) }
        let a = session.document
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            signal.finish()
        }
        defer { timeout.cancel(); signal.finish(); release.finish() }
        let copy = controller.copy(thenClose: false)
        Task { await copy.value; signal.yield(.copyFinished) }
        var progress = events.makeAsyncIterator()
        // An early render failure finishes Copy without ever entering its callback.
        try #require(await progress.next() == .copying, "Copy did not reach the handoff")
        step(session) { session.crop(to: CGRect(x: 10, y: 10, width: 120, height: 70)) }
        let b = session.document
        let pin = controller.pin()
        Task { await pin.value; signal.yield(.pinFinished) }
        session.undo()
        release.yield(())
        let first = try #require(await progress.next(), "Timed out waiting for Copy and Pin")
        let second = try #require(await progress.next(), "Timed out waiting for the other handoff")
        #expect(Set([first, second]) == [.copyFinished, .pinFinished])
        #expect(pinKept == true)
        #expect(writes == [a, b])
        #expect(session.document == a && session.hasUnkeptChanges)
    }

    @Test func synchronousDragSupersedesAnEarlierCopyStillInFlight() async {
        let file = URL.temporaryDirectory.appending(path: "kept.png")
        var writes: [AnnotationDocument] = []
        weak var editor: AnnotationEditorWindowController?
        var actions = AnnotationEditorWindowController.Actions(keep: { document, _, _ in
            writes.append(document)
            return file
        }, save: { _ in nil })
        actions.copy = { _, _, _ in
            guard let editor else { return false }
            step(editor.session) { editor.session.crop(to: CGRect(x: 10, y: 10, width: 120, height: 70)) }
            #expect(editor.fileForDragging() == file)
            return true
        }
        let controller = makeEditor(actions: actions)
        editor = controller
        defer { controller.window?.delegate = nil; controller.close() }
        step(controller.session) { controller.session.crop(to: CGRect(x: 5, y: 5, width: 140, height: 80)) }
        await controller.copy(thenClose: false).value
        #expect(writes == [controller.session.document])
        #expect(!controller.session.hasUnkeptChanges)
    }

    enum Handoff: CaseIterable {
        case drag, share, upload
    }

    @Test(arguments: Handoff.allCases)
    func undoRestoresRedactionInImmutableProjectHandoffs(destination: Handoff) async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let preview = directory.appending(path: "Review.png")
        let base = makeBase()
        let cover = Annotation(shape: .redaction(Redaction(rect: CGRect(x: 10, y: 10, width: 20, height: 20), method: .solid)),
                               style: Style(color: .black))
        let original = AnnotationDocument(pixelSize: CGSize(width: base.width, height: base.height), scale: 1, items: [cover])
        let flat = try #require(AnnotationRenderer.flatten(original, base: base))
        try ImageExporter.encoded(flat, as: .png).write(to: preview)
        var uploaded: URL?
        var actions = AnnotationEditorWindowController.Actions(keep: { _, _, _ in Issue.record("Unexpected project write"); return nil }, save: { _ in nil })
        actions.upload = { file, _ in uploaded = file }
        let controller = AnnotationEditorWindowController(image: base, scale: 1, document: original, title: "Review", fileURL: preview, actions: actions)
        defer { controller.window?.delegate = nil; controller.close() }
        controller.confirmsSaveOnClose = true
        let session = controller.session
        session.undoManager.groupsByEvent = false
        step(session) {
            var uncovered = original
            uncovered.items = []
            session.commit(uncovered, actionName: "Delete Redaction")
        }
        func handoff() async throws -> URL {
            switch destination {
            case .drag: return try #require(controller.fileForDragging())
            case .share: return try #require(await controller.fileForSharing())
            case .upload:
                uploaded = nil
                await controller.upload().value
                return try #require(uploaded)
            }
        }
        func red(at url: URL) throws -> Int {
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            return Pixels(image)[20, 20].r
        }
        let unredacted = try await handoff()
        #expect(try red(at: unredacted) == 255)
        session.undo()
        #expect(!session.hasUnkeptChanges)
        let redacted = try await handoff()
        #expect(try red(at: redacted) == 0)
        #expect(try red(at: preview) == 0)
        #expect(redacted != unredacted && redacted != preview)
        let recipientCopy = try await handoff()
        try Data(contentsOf: unredacted).write(to: recipientCopy, options: .atomic)
        #expect(try red(at: try await handoff()) == 0)
        session.redo()
        _ = try await handoff()
        #expect(try red(at: redacted) == 0)
        #expect(try red(at: unredacted) == 255)
    }

    /// A copy the app could not make in the format Settings choose leaves nothing to drag, not the file without it.
    @Test func aCopyThatCannotBeMadeHandsNothingOver() {
        var actions = AnnotationEditorWindowController.Actions(keep: { _, _, _ in nil }, save: { _ in nil })
        actions.fileToHandOver = { _ in nil }
        let controller = makeEditor(actions: actions)
        defer { controller.window?.delegate = nil; controller.close() }
        #expect(controller.fileForDragging() == nil)
    }

    /// A drag out of the toolbar's thumbnail asks for its copy once a press: one that can't be made is not tried again,
    /// and said again, at every move after it.
    @Test func aDragWhoseCopyCannotBeMadeAsksOnce() throws {
        let handle = DragOutView(frame: CGRect(x: 0, y: 0, width: 34, height: 24))
        var asked = 0
        handle.prepare = {
            asked += 1
            return nil
        }
        func event(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: x, y: 5), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        handle.mouseDown(with: try event(.leftMouseDown, x: 5))
        for x in [12.0, 20, 28] { handle.mouseDragged(with: try event(.leftMouseDragged, x: x)) }
        #expect(asked == 1)
    }

    /// A capture History couldn't take opens in an editor with no file. Its marks start unkept, so nothing that needs the
    /// file goes without them: each keep tries again (adding it to History), and the drag waits for one that works.
    @Test func anEditorOnAPictureInNoFileHandsNothingOverUntilItsMarksAreKept() throws {
        let file = URL.temporaryDirectory.appending(path: "kept.png")
        var keeps = false
        var kept: [AnnotationDocument] = []
        let actions = AnnotationEditorWindowController.Actions(keep: { document, _, _ in
            kept.append(document)
            return keeps ? file : nil
        }, save: { _ in nil })
        var document = AnnotationDocument(pixelSize: CGSize(width: 200, height: 100), scale: 2)
        document.items = [Annotation(shape: .rectangle(Box(rect: CGRect(x: 20, y: 20, width: 30, height: 20))), style: Style())]
        let controller = AnnotationEditorWindowController(
            image: makeBase(), scale: 2, document: document, title: "Not kept", fileURL: nil, actions: actions
        )
        defer { controller.window?.delegate = nil; controller.close() }
        #expect(controller.session.document == document)
        #expect(controller.session.hasUnkeptChanges)
        #expect(controller.fileForDragging() == nil)
        #expect(kept == [document])
        keeps = true
        #expect(controller.fileForDragging() == file)
        #expect(kept == [document, document])
        #expect(!controller.session.hasUnkeptChanges)
    }

    /// Closing such an editor keeps its marks first, where an editor on a capture's file closes at once with nothing
    /// changed: the picture would otherwise go with the window.
    @Test func closingAnEditorOnAPictureInNoFileKeepsItsMarksFirst() async throws {
        var kept: [AnnotationDocument] = []
        var closed = false
        let actions = AnnotationEditorWindowController.Actions(keep: { document, _, _ in
            kept.append(document)
            return URL.temporaryDirectory.appending(path: "kept.png")
        }, save: { _ in nil })
        var document = AnnotationDocument(pixelSize: CGSize(width: 200, height: 100), scale: 2)
        document.items = [Annotation(shape: .rectangle(Box(rect: CGRect(x: 20, y: 20, width: 30, height: 20))), style: Style())]
        let controller = AnnotationEditorWindowController(
            image: makeBase(), scale: 2, document: document, title: "Not kept", fileURL: nil, actions: actions
        )
        defer { controller.window?.delegate = nil; controller.close() }
        controller.onClose = { closed = true }
        #expect(!controller.windowShouldClose(try #require(controller.window)))
        #expect(await controller.closeBeforeQuitting())
        #expect(kept == [document])
        #expect(closed)
    }

    /// Edits that could not be kept stay unkept, and dragging out does not hand over the file without them.
    @Test func aFailedKeepLeavesTheEditsUnkeptAndHandsNothingOver() {
        let controller = makeEditor()
        defer { controller.window?.delegate = nil; controller.close() }
        step(controller.session) { controller.session.crop(to: CGRect(x: 10, y: 10, width: 120, height: 70)) }
        controller.keepNow()
        #expect(controller.session.hasUnkeptChanges)
        #expect(controller.fileForDragging() == nil)
        #expect(controller.session.hasUnkeptChanges)
    }

    @Test func documentEditedFollowsUnkeptStateAndProjectCloseConfirmsBeforeOverwriting() async throws {
        var keepCount = 0
        var pinnedKept: Bool?
        var actions = AnnotationEditorWindowController.Actions(keep: { _, _, _ in
            keepCount += 1
            return URL.temporaryDirectory.appending(path: "project-kept.png")
        }, save: { _ in nil })
        actions.copy = { _, _, _ in true }
        actions.pin = { _, _, kept in pinnedKept = kept }

        let controller = makeEditor(actions: actions)
        let window = try #require(controller.window)
        defer { window.delegate = nil; controller.close() }
        controller.confirmsSaveOnClose = true
        #expect(!window.isDocumentEdited)

        step(controller.session) { controller.session.crop(to: CGRect(x: 10, y: 10, width: 120, height: 70)) }
        #expect(window.isDocumentEdited)

        // Copying or pinning from an external project does not silently overwrite the `.ohmyshot` file.
        await controller.copy(thenClose: false).value
        #expect(keepCount == 0 && controller.session.hasUnkeptChanges && window.isDocumentEdited)
        await controller.pin().value
        #expect(keepCount == 0 && pinnedKept == false && controller.session.hasUnkeptChanges)

        // Closing with Cancel leaves the window open and untouched.
        var promptCount = 0
        controller.confirmSaveOnClose = { _, respond in
            promptCount += 1
            respond(.cancel)
        }
        #expect(!controller.windowShouldClose(window))
        #expect(!(await controller.closeBeforeQuitting()))
        #expect(promptCount == 1 && keepCount == 0 && !controller.didClose)

        // Choosing Don't Save closes without calling keep.
        var closed = false
        controller.onClose = { closed = true }
        controller.confirmSaveOnClose = { _, respond in
            promptCount += 1
            respond(.dontSave)
        }
        #expect(!controller.windowShouldClose(window))
        #expect(await controller.closeBeforeQuitting())
        #expect(promptCount == 2 && keepCount == 0 && closed)

        // Choosing Save calls keep and clears isDocumentEdited.
        let second = makeEditor(actions: actions)
        let secondWindow = try #require(second.window)
        defer { secondWindow.delegate = nil; second.close() }
        second.confirmsSaveOnClose = true
        step(second.session) { second.session.crop(to: CGRect(x: 10, y: 10, width: 120, height: 70)) }
        var secondClosed = false
        second.onClose = { secondClosed = true }
        second.confirmSaveOnClose = { _, respond in respond(.save) }
        #expect(!second.windowShouldClose(secondWindow))
        #expect(await second.closeBeforeQuitting())
        #expect(keepCount == 1 && !second.session.hasUnkeptChanges && !secondWindow.isDocumentEdited && secondClosed)
    }

    @Test func recognizeTextReflectsConfiguredCallbackAndRendersEditedCapture() async throws {
        let bare = makeEditor()
        defer { bare.window?.delegate = nil; bare.close() }
        #expect(!bare.offersRecognizeText)

        var recognized: (image: CGImage, scale: CGFloat, title: String)?
        var actions = AnnotationEditorWindowController.Actions(keep: { _, _, _ in nil }, save: { _ in nil })
        actions.recognizeText = { image, scale, title in
            recognized = (image, scale, title)
        }
        let wired = makeEditor(actions: actions)
        defer { wired.window?.delegate = nil; wired.close() }
        #expect(wired.offersRecognizeText)
        step(wired.session) { wired.session.crop(to: CGRect(x: 10, y: 10, width: 120, height: 70)) }

        await wired.recognizeText().value
        let result = try #require(recognized)
        #expect(result.image.width == 120 && result.image.height == 70 && result.scale == 2 && result.title == "Keeping test")
    }
}
