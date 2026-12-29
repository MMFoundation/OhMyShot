import AppKit
import OMSCore
import Testing
@testable import OMSAnnotate

/// Wait for the same work that Close and Quit drain. Nothing touches the general pasteboard or a real image file.
@MainActor
struct EditorOutputCloseTests {
    private let scratch = ScratchDefaults()
    private let kept = URL.temporaryDirectory.appending(path: "Kept.png")

    enum Output: CaseIterable {
        case copy, save, saveAs

        func perform(in controller: AnnotationEditorWindowController) {
            let canvas = controller.content.canvas
            switch self {
            case .copy: canvas.copy(nil)
            case .save: canvas.save(nil)
            case .saveAs: canvas.saveScreenshotAs(nil)
            }
        }
    }

    private func edit(_ editor: AnnotationEditorWindowController) {
        step(editor.session) { editor.session.crop(to: CGRect(x: 10, y: 10, width: 120, height: 70)) }
    }

    private func editor(
        closes: Bool = true, keepSucceeds: Bool = true, deliver: @escaping (Output) -> Bool
    ) throws -> AnnotationEditorWindowController {
        var actions = AnnotationEditorWindowController.Actions(
            keep: { [kept] _, _, _ in keepSucceeds ? kept : nil },
            save: { file in deliver(.save) ? file : nil }
        )
        actions.copy = { _, _, _ in deliver(.copy) }
        actions.prepareSaveAndCopy = { { file in deliver(.save) ? file : nil } }
        actions.saveAs = { file in deliver(.saveAs) ? file : nil }
        actions.tell = { _ in }
        let editor = try makeIsolatedEditor(defaults: scratch.make(), actions: actions)
        editor.session.toolPreferences.closesAfterCopyOrSave = closes
        return editor
    }

    @Test(arguments: Output.allCases, [false, true])
    func successfulOutputFollowsSettings(_ output: Output, closes: Bool) async throws {
        var delivered: [Output] = []
        let controller = try editor(closes: closes) { delivered.append($0); return true }
        defer { controller.close() }
        edit(controller)
        output.perform(in: controller)
        await controller.waitForPendingWork()
        #expect(delivered == [output])
        #expect(!controller.session.hasUnkeptChanges)
        #expect(controller.didClose == closes)
        let key = EditorView.keyCopyingWithoutClosing(controller.session.toolPreferences)
        #expect(key == (closes ? nil : EditorShortcuts.shared.key(for: .copy)))
    }

    /// Copy and Save replace the saved copy: ⌘C goes the way Save does, which also copies.
    @Test(arguments: [Output.copy, .save], [false, true])
    func copyAndSaveAreOneActionWhereSettingsSaySo(_ output: Output, succeeds: Bool) async throws {
        var delivered: [Output] = []
        let controller = try editor { delivered.append($0); return succeeds }
        defer { controller.close() }
        controller.session.toolPreferences.replacesSavedCopy = true
        edit(controller)
        output.perform(in: controller)
        await controller.waitForPendingWork()
        #expect(delivered == [.save])
        #expect(controller.didClose == succeeds)
    }

    @Test func theCombinedActionIsChosenBeforeRenderingAndExplicitCopiesStayIndependent() async throws {
        var prepared = 0
        var outputs: [Output] = []
        var actions = AnnotationEditorWindowController.Actions(
            keep: { [kept] _, _, _ in kept }, save: { url in outputs.append(.save); return url }
        )
        actions.prepareSaveAndCopy = {
            prepared += 1
            return { url in outputs.append(.save); return url }
        }
        actions.copy = { _, _, _ in outputs.append(.copy); return true }
        actions.saveAs = { url in outputs.append(.saveAs); return url }
        let controller = try makeIsolatedEditor(defaults: scratch.make(), actions: actions)
        defer { controller.close() }
        controller.session.toolPreferences.replacesSavedCopy = true
        #expect(EditorView.keyCopyingWithoutClosing(controller.session.toolPreferences) == nil)
        edit(controller)
        Output.copy.perform(in: controller)
        #expect(prepared == 1)
        controller.session.toolPreferences.replacesSavedCopy = false
        await controller.waitForPendingWork()
        controller.session.toolPreferences.replacesSavedCopy = true
        await controller.copy(thenClose: false).value
        Output.saveAs.perform(in: controller)
        await controller.waitForPendingWork()
        #expect(outputs == [.save, .copy, .saveAs])
        #expect(prepared == 1)
    }

    @Test(arguments: Output.allCases)
    func failedOrCancelledOutputLeavesTheEditorOpen(_ output: Output) async throws {
        var delivered: [Output] = []
        let controller = try editor { delivered.append($0); return false }
        defer { controller.close() }
        edit(controller)
        let document = controller.session.document
        output.perform(in: controller)
        await controller.waitForPendingWork()
        #expect(delivered == [output])
        #expect(!controller.didClose && controller.session.document == document)
        #expect(controller.session.hasUnkeptChanges == (output == .copy))
    }

    @Test(arguments: Output.allCases)
    func failingToKeepEditsOnDiskVetoesAutomaticClose(_ output: Output) async throws {
        var delivered: [Output] = []
        let controller = try editor(keepSucceeds: false) { delivered.append($0); return true }
        defer { controller.close() }
        edit(controller)
        output.perform(in: controller)
        await controller.waitForPendingWork()
        #expect(delivered == (output == .copy ? [.copy] : []))
        #expect(!controller.didClose && controller.session.hasUnkeptChanges)
    }

    @Test(arguments: Output.allCases)
    func editingBeforeOutputFinishesKeepsTheNewerRevisionOpen(_ output: Output) async throws {
        weak var active: AnnotationEditorWindowController?
        let controller = try editor { _ in
            if let active { edit(active) }
            return true
        }
        active = controller
        defer { controller.close() }
        output.perform(in: controller)
        await controller.waitForPendingWork()
        #expect(controller.session.hasUnkeptChanges && !controller.didClose)
        #expect(controller.session.document.canvas.width == 120)
    }

    @Test func aNewCropDraftCannotBeCommittedByAnEarlierSave() async throws {
        weak var active: AnnotationEditorWindowController?
        let controller = try editor { _ in
            active?.session.tool = .crop
            active?.content.canvas.chooseCropRatio(.fixed(1, 1))
            return true
        }
        active = controller
        defer { controller.close() }
        let original = controller.session.document
        controller.save()
        await controller.waitForPendingWork()
        #expect(controller.content.canvas.pendingCrop?.width == 100)
        #expect(controller.session.document == original && !controller.didClose)
    }

    @Test func explicitCopyWithoutClosingStillKeepsTheWindow() async throws {
        let controller = try editor { $0 == .copy }
        defer { controller.close() }
        edit(controller)
        await controller.copy(thenClose: false).value
        #expect(!controller.didClose && !controller.session.hasUnkeptChanges)
    }

    @Test func overlappingCancellationVetoesCloseUntilTheNextSuccessfulRequest() async throws {
        let controller = try editor { $0 == .save }
        defer { controller.close() }
        controller.save()
        controller.saveAs()
        await controller.waitForPendingWork()
        #expect(!controller.didClose)
        controller.save()
        await controller.waitForPendingWork()
        #expect(controller.didClose)
    }

    @Test func aLaterCopyWithoutClosingSupersedesAnEarlierCloseRequest() async throws {
        let controller = try editor { $0 == .copy }
        defer { controller.close() }
        controller.content.canvas.copy(nil)
        await controller.copy(thenClose: false).value
        await controller.waitForPendingWork()
        #expect(!controller.didClose)
    }

    @Test func customCopyShortcutFollowsTheSamePreference() async throws {
        let controller = try editor { $0 == .copy }
        defer { controller.close() }
        let canvas = controller.content.canvas
        _ = canvas.shortcuts.setKey(EditorKey("j", modifiers: .command), for: .copy)
        let event = try key("j", modifiers: .command)
        try #require(canvas.performKeyEquivalent(with: event))
        await controller.waitForPendingWork()
        #expect(controller.didClose)
    }

    @Test func copyFailureWhileEscapeIsClosingVetoesThatClose() async throws {
        let controller = try editor { _ in false }
        defer { controller.close() }
        controller.content.canvas.copy(nil)
        controller.content.canvas.keyDown(with: try key("\u{1b}", keyCode: 53))
        let closing = try #require(controller.closing)
        #expect(await !closing.value)
        #expect(!controller.didClose)
        #expect(await controller.closeBeforeQuitting())
    }

    @Test func copyingFromAProjectStillAsksBeforeOverwritingIt() async throws {
        let controller = try editor { $0 == .copy }
        defer { controller.close() }
        controller.confirmsSaveOnClose = true
        var asked = false
        controller.confirmSaveOnClose = { _, reply in asked = true; reply(.cancel) }
        edit(controller)
        controller.content.canvas.copy(nil)
        await controller.waitForPendingWork()
        if let closing = controller.closing { #expect(await !closing.value) }
        #expect(asked && !controller.didClose && controller.session.hasUnkeptChanges)
    }

    @Test(arguments: [false, true])
    func projectImageFeedbackFollowsTheRevisionThatReachedTheDestination(succeeds: Bool) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let preferences = EditorToolPreferences(defaults: scratch.make())
        preferences.closesAfterCopyOrSave = true
        let session = AnnotationSession(image: makeBase(), scale: 2, defaults: scratch.make(), toolPreferences: preferences)
        session.undoManager.groupsByEvent = false
        let actions = AnnotationEditorWindowController.Actions(keep: { _, _, _ in
            Issue.record("Export must leave the open project alone")
            return nil
        }, save: { file in
            step(session) { session.crop(to: CGRect(x: 0, y: 0, width: 95, height: 65)) }
            return succeeds ? file : nil
        })
        let controller = AnnotationEditorWindowController(
            session: session, title: "Project", fileURL: folder.appending(path: "preview.png"), actions: actions
        )
        controller.confirmsSaveOnClose = true
        defer { controller.close() }
        edit(controller)
        controller.save()
        await controller.waitForPendingWork()
        #expect(!controller.didClose && controller.session.hasUnkeptChanges)
        #expect(controller.session.document.canvas.width == 95)
        #expect(controller.window?.isDocumentEdited == true)
        if succeeds {
            #expect(controller.window?.subtitle == "Earlier Image Exported")
        } else {
            #expect(controller.window?.subtitle.contains("Exported") == false)
        }
    }

    @Test func earlierProjectWritesAndExportsDoNotCheckTheCurrentToolbarButton() {
        let model = EditorModel()
        defer { model.cancelFlashes() }
        for output in [EditorSaveFeedback.project, .image] {
            let current = model.flashSaved(output, current: true)
            #expect(model.saved == output && model.saveMessage == current)
            let earlier = model.flashSaved(output, current: false)
            #expect(earlier != current && model.saveMessage == earlier)
            #expect(model.saved == nil)
            model.clearSaveFeedback()
            #expect(model.saveMessage == nil && model.saved == nil)
        }
    }
}
