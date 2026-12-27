import AppKit
import OMSCore
import Testing
@testable import OMSAnnotate

/// Exercise the editor's actual responder chain without bringing a window to the front.
@MainActor
struct EditorEscapeTests {
    private let scratch = ScratchDefaults()

    private func editor() throws -> AnnotationEditorWindowController {
        let controller = makeEditor(suite: "Escape")
        let window = try #require(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let canvas = controller.content.canvas
        canvas.shortcuts = EditorShortcuts(defaults: scratch.make())
        try #require(window.makeFirstResponder(canvas))
        return controller
    }

    private func escape(_ window: NSWindow, held: Bool = false) throws {
        let responder = try #require(window.firstResponder)
        responder.keyDown(with: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: held, keyCode: 53
        )))
    }

    @Test func untouchedOpeningToolAllowsOnePressToCloseOnlyItsOwnWindow() throws {
        let controller = try editor()
        let other = try editor()
        defer { controller.close(); other.close() }
        let window = try #require(controller.window)
        try escape(window, held: true)
        #expect(!controller.didClose)
        try escape(window)
        #expect(controller.didClose)
        #expect(!other.didClose)
    }

    @Test func choosingTheOpeningToolAgainMakesEscapePutItDown() throws {
        let controller = try editor()
        defer { controller.close() }
        let window = try #require(controller.window)
        let canvas = controller.content.canvas
        controller.session.tool = .arrow
        canvas.openingTool = .arrow
        canvas.keyDown(with: try key("a", windowNumber: window.windowNumber))
        try #require(canvas.keyboardPlacement != nil)
        try escape(window)
        #expect(canvas.keyboardPlacement == nil)
        try escape(window, held: true)
        #expect(controller.session.tool == .arrow && !controller.didClose)
        try escape(window)
        #expect(controller.session.tool == .select && !controller.didClose)
        try escape(window)
        #expect(controller.didClose)
    }

    @Test(arguments: [false, true])
    func choosingTheOpeningToolFromTheRailOrVoiceOver(accessibility: Bool) throws {
        let controller = try editor()
        defer { controller.close() }
        let window = try #require(controller.window)
        let canvas = controller.content.canvas
        controller.session.tool = .arrow
        canvas.openingTool = .arrow
        if accessibility {
            canvas.toggleToolLock(.arrow, trigger: .accessibility, from: controller.content)
        } else {
            try toolbarChip(AnnotationTool.pen.name, in: controller.content).performClick(nil)
            try toolbarChip(AnnotationTool.arrow.name, in: controller.content).performClick(nil)
        }
        try #require(controller.session.tool == .arrow)
        try escape(window)
        #expect(controller.session.tool == .select && !controller.didClose)
    }

    @Test func focusedControlCannotApplyADraftCropWhenEscaping() throws {
        let controller = try editor()
        defer { controller.close() }
        let window = try #require(controller.window)
        let canvas = controller.content.canvas
        let original = controller.session.document
        controller.session.tool = .crop
        canvas.chooseCropRatio(.fixed(1, 1))
        try #require(canvas.pendingCrop != original.canvas)
        try #require(window.makeFirstResponder(nil))
        try escape(window)
        #expect(canvas.pendingCrop == original.canvas)
        #expect(controller.session.document == original && !controller.didClose)
        try escape(window, held: true)
        #expect(controller.session.tool == .crop)
        try escape(window)
        #expect(!controller.session.tool.isPictureMode && !controller.didClose)
        try escape(window)
        #expect(controller.didClose)
    }

    @Test func escapeCancelsAPanBeforeClosing() throws {
        let controller = try editor()
        defer { controller.close() }
        let window = try #require(controller.window)
        let canvas = controller.content.canvas
        canvas.keyDown(with: try key(" ", keyCode: 49, windowNumber: window.windowNumber))
        let point = canvas.convert(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: nil)
        canvas.mouseDown(with: try mouseEvent(.leftMouseDown, at: point, in: window))
        try #require(canvas.isDragging)
        try escape(window)
        #expect(!canvas.isDragging && !controller.didClose)
    }

    @Test func escapeDuringAnotherControlsLiveEditCannotCloseTheWindow() throws {
        let controller = try editor()
        defer { controller.close() }
        let window = try #require(controller.window)
        controller.session.beginLiveChange()
        try escape(window)
        #expect(controller.session.isInLiveChange && !controller.didClose)
        controller.session.cancelLiveChange()
    }

    @Test func cancellingTheProjectPromptAfterEscapeKeepsTheEditorOpen() async throws {
        let controller = try editor()
        defer { controller.close() }
        let window = try #require(controller.window)
        controller.confirmsSaveOnClose = true
        var confirmations = 0
        controller.confirmSaveOnClose = { _, reply in confirmations += 1; reply(.cancel) }
        step(controller.session) { controller.session.crop(to: CGRect(x: 10, y: 10, width: 120, height: 70)) }
        let edited = controller.session.document
        try escape(window)
        #expect(await !controller.closeBeforeQuitting())
        #expect(confirmations == 1 && !controller.didClose)
        #expect(controller.session.document == edited && controller.session.hasUnkeptChanges)
    }
}
