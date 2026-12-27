import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import OMSAnnotate

/// Return in the annotation editor copies and closes, unless it has something of its own to finish. Nothing is shown.
@MainActor
struct EditorReturnTests {
    private let scratch = ScratchDefaults()

    init() {
        PictureStore.use(URL.temporaryDirectory.appending(path: "OhMyShotKit Tests \(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory))
    }

    private func returnKey(code: UInt16 = 36) throws -> NSEvent {
        try key("\r", keyCode: code)
    }

    @Test func returnCopiesAndClosesWithNothingToFinish() throws {
        let (canvas, _, window) = try makeEditorCanvas(defaults: scratch.make(), tool: .arrow)
        defer { window.close() }
        var returned = 0
        canvas.onReturn = { returned += 1 }
        canvas.keyDown(with: try returnKey())
        canvas.keyDown(with: try returnKey(code: 76))
        #expect(returned == 2)
    }

    /// Crop's Return applies the frame and leaves Crop mode, as Done does: the window stays.
    @Test func cropKeepsItsReturn() throws {
        let (canvas, session, window) = try makeEditorCanvas(defaults: scratch.make(), tool: .crop)
        defer { window.close() }
        var returned = 0
        canvas.onReturn = { returned += 1 }
        canvas.keyDown(with: try returnKey())
        #expect(returned == 0)
        #expect(session.tool != .crop && !session.tool.isPictureMode)
    }

    @Test func theInitialCropCanChangeRatioAndMoveBeforeReturn() throws {
        let (canvas, session, window) = try makeEditorCanvas(defaults: scratch.make(), tool: .crop)
        defer { window.close() }
        canvas.onReturn = { Issue.record("Crop should consume Return") }
        #expect(canvas.pendingCrop == session.document.canvas && canvas.cropDimensionText != nil)
        canvas.chooseCropRatio(.fixed(1, 1))
        #expect(canvas.pendingCrop == CGRect(x: 100, y: 0, width: 200, height: 200))
        try press(canvas, in: window, from: CGPoint(x: 200, y: 100), to: CGPoint(x: 230, y: 100))
        let moved = CGRect(x: 130, y: 0, width: 200, height: 200)
        #expect(canvas.pendingCrop == moved)
        canvas.keyDown(with: try returnKey())
        #expect(session.document.canvas == moved)
        #expect(session.tool != .crop && !session.tool.isPictureMode)
        session.undo()
        #expect(session.document.canvas == session.document.imageBounds)
    }

    @Test func spaceDragPansAZoomedCanvasWithoutDrawingMarks() throws {
        let (canvas, session, window) = try makeEditorCanvas(defaults: scratch.make(), tool: .arrow)
        defer { window.close() }
        canvas.zoomIn()
        let initialFocus = try #require(canvas.viewportFocus)
        let spaceDown = try key(" ", keyCode: 49, windowNumber: window.windowNumber)
        canvas.keyDown(with: spaceDown)
        #expect(canvas.isSpaceHeld)
        let down = try mouseEvent(.leftMouseDown, at: CGPoint(x: 200, y: 100), in: window)
        let dragged = try mouseEvent(.leftMouseDragged, at: CGPoint(x: 150, y: 80), in: window)
        let up = try mouseEvent(.leftMouseUp, at: CGPoint(x: 150, y: 80), in: window)
        canvas.mouseDown(with: down)
        canvas.mouseDragged(with: dragged)
        canvas.mouseUp(with: up)
        #expect(session.document.items.isEmpty)
        let updatedFocus = try #require(canvas.viewportFocus)
        #expect(updatedFocus.x > initialFocus.x)
        let spaceUp = try #require(NSEvent.keyEvent(
            with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
        ))
        canvas.keyUp(with: spaceUp)
        #expect(!canvas.isSpaceHeld)
    }

    @Test func marqueeSelectionSelectsEnclosedMarksAndSupportsShiftAdditiveSelection() throws {
        let (canvas, session, window) = try makeEditorCanvas(defaults: scratch.make(), tool: .select)
        defer { window.close() }
        let first = Annotation(shape: .rectangle(Box(rect: CGRect(x: 20, y: 20, width: 30, height: 30))), style: Style())
        let second = Annotation(shape: .rectangle(Box(rect: CGRect(x: 200, y: 100, width: 40, height: 40))), style: Style())
        var document = session.document
        document.items = [first, second]
        session.commit(document, actionName: "Add")

        func drag(from start: CGPoint, to end: CGPoint, modifiers: NSEvent.ModifierFlags = []) throws {
            let down = try mouseEvent(.leftMouseDown, at: canvas.convert(start, to: nil), in: window, modifiers: modifiers)
            let move = try mouseEvent(.leftMouseDragged, at: canvas.convert(end, to: nil), in: window, modifiers: modifiers)
            let up = try mouseEvent(.leftMouseUp, at: canvas.convert(end, to: nil), in: window, modifiers: modifiers)
            canvas.mouseDown(with: down)
            canvas.mouseDragged(with: move)
            #expect(canvas.marqueeRect != nil)
            canvas.mouseUp(with: up)
            #expect(canvas.marqueeRect == nil)
        }

        try drag(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 60, y: 60))
        #expect(session.selection == [first.id])

        try drag(from: CGPoint(x: 190, y: 90), to: CGPoint(x: 250, y: 150), modifiers: .shift)
        #expect(session.selection == [first.id, second.id])
    }

    @Test func doubleClickTextEditCommandClickSelectionEyedropperAndSmartGuides() throws {
        let (canvas, session, window) = try makeEditorCanvas(defaults: scratch.make(), tool: .arrow)
        defer { window.close() }

        // 1. Canvas color eyedropper (I key) samples capture pixel color and sets current tool color.
        let iDown = try key("i", keyCode: 34, windowNumber: window.windowNumber)
        canvas.keyDown(with: iDown)
        #expect(canvas.isPickingColor)
        let sampled = try #require(canvas.sampleColor(at: CGPoint(x: 10, y: 10)))
        let clickPick = try mouseEvent(.leftMouseDown, at: canvas.convert(CGPoint(x: 50, y: 50), to: nil), in: window)
        canvas.mouseDown(with: clickPick)
        #expect(!canvas.isPickingColor)
        #expect(session.settings(for: .arrow).color == sampled)

        // 2. Command-click selects an unselected area mark (filled rectangle) even while holding .arrow.
        let filledBox = Annotation(
            shape: .rectangle(Box(rect: CGRect(x: 40, y: 40, width: 100, height: 80), filled: true)),
            style: Style()
        )
        let targetBox = Annotation(
            shape: .rectangle(Box(rect: CGRect(x: 200, y: 40, width: 60, height: 60))),
            style: Style()
        )
        let textMark = Annotation(
            shape: .text(TextBlock(origin: CGPoint(x: 300, y: 120), string: "Hello", fontSize: 20, look: .plain)),
            style: Style()
        )
        var doc = session.document
        doc.items = [filledBox, targetBox, textMark]
        session.commit(doc, actionName: "Setup")
        session.select([])

        let interior = CGPoint(x: 90, y: 80)
        try #require(!filledBox.contains(interior, tolerance: 5 / canvas.zoom, scale: doc.scale, interior: false))
        let click = canvas.testWindowPoint(forDocument: interior)
        let cmdDown = try mouseEvent(.leftMouseDown, at: click, in: window, modifiers: .command)
        let cmdUp = try mouseEvent(.leftMouseUp, at: click, in: window, modifiers: .command)
        canvas.mouseDown(with: cmdDown)
        canvas.mouseUp(with: cmdUp)
        #expect(session.selection == [filledBox.id])

        // 3. Moving `targetBox` near `filledBox`'s top edge (y = 40) activates smart alignment guides when Command is not held.
        // Click on the top edge at x = 215 (between the topLeft handle at 200 and top handle at 230) so it moves rather than reshapes.
        session.tool = .select
        session.select([targetBox.id])
        let edgePt = canvas.testWindowPoint(forDocument: CGPoint(x: 215, y: 40))
        let nearTopPt = canvas.testWindowPoint(forDocument: CGPoint(x: 215, y: 41))
        let moveDown = try mouseEvent(.leftMouseDown, at: edgePt, in: window)
        let moveDrag = try mouseEvent(.leftMouseDragged, at: nearTopPt, in: window)
        let moveUp = try mouseEvent(.leftMouseUp, at: nearTopPt, in: window)
        canvas.mouseDown(with: moveDown)
        canvas.mouseDragged(with: moveDrag)
        #expect(!canvas.alignmentGuides.isEmpty)
        canvas.mouseUp(with: moveUp)
        #expect(canvas.alignmentGuides.isEmpty)

        // 4. Double-clicking `textMark` while `.pen` is selected enters inline text editing directly.
        session.tool = .pen
        let textPt = canvas.testWindowPoint(forDocument: CGPoint(x: 310, y: 130))
        let doubleClick = try mouseEvent(.leftMouseDown, at: textPt, in: window, clickCount: 2)
        canvas.mouseDown(with: doubleClick)
        #expect(canvas.isEditingText)
    }

    @Test func primaryCopyButtonLabelAndTooltipDescribeCopyAndCloseVsCommandC() {
        #expect(EditorView.copyActionTitle == "Copy & Close")
        #expect(EditorView.copyActionHelp == "Copy the edited capture and close this window (Return). Press ⌘C to copy without closing.")
        #expect(EditorView.copyWithoutClosingTitle == "Copy Without Closing (⌘C)")
    }

    @Test func eyedropperReturnCancelsSupportsBackgroundRejectsNonColorToolsAndSamplesPlacedImages() throws {
        let (canvas, session, window) = try makeEditorCanvas(defaults: scratch.make(), tool: .arrow)
        defer { window.close() }
        var returned = 0
        canvas.onReturn = { returned += 1 }
        let iKey = try key("i", keyCode: 34, windowNumber: window.windowNumber)

        // Return cancels an active eyedropper instead of copying and closing.
        canvas.keyDown(with: iKey)
        #expect(canvas.isPickingColor)
        canvas.keyDown(with: try returnKey())
        #expect(!canvas.isPickingColor)
        #expect(returned == 0)

        // Non-color tools ignore pressing I instead of entering a dead eyedropper state.
        for tool in [AnnotationTool.spotlight, .magnifier, .crop, .select] {
            session.tool = tool
            canvas.keyDown(with: iKey)
            #expect(!canvas.isPickingColor, "Tool \(tool) should not enter eyedropper")
        }
        session.tool = .redact
        session.changeSettings("Redaction") { $0.redaction = .blur }
        canvas.keyDown(with: iKey)
        #expect(!canvas.isPickingColor)
        session.changeSettings("Redaction") { $0.redaction = .erase }
        canvas.keyDown(with: iKey)
        #expect(!canvas.isPickingColor)
        session.changeSettings("Redaction") { $0.redaction = .solid }
        canvas.keyDown(with: iKey)
        #expect(canvas.isPickingColor)
        canvas.cancelColorPicker()

        // Sampling over a combined PlacedImage returns the placed image's color rather than only the white base.
        let greenContext = try #require(CGContext(
            data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        greenContext.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        greenContext.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        let placedName = try PictureStore.shared.add(try #require(greenContext.makeImage()))
        session.addImages([(name: placedName, size: CGSize(width: 40, height: 40))], at: CGPoint(x: 100, y: 100))
        let sampledPlaced = try #require(canvas.sampleColor(at: CGPoint(x: 100, y: 100)))
        #expect(sampledPlaced.green > 0.9 && sampledPlaced.red < 0.1)

        // In Background mode, picking a color with the eyedropper sets the backdrop fill to `.color(sampled)`.
        session.tool = .background
        canvas.keyDown(with: iKey)
        #expect(canvas.isPickingColor)
        let clickGreen = try mouseEvent(.leftMouseDown, at: canvas.testWindowPoint(forDocument: CGPoint(x: 100, y: 100)), in: window)
        canvas.mouseDown(with: clickGreen)
        #expect(!canvas.isPickingColor)
        guard case .color(let backdropColor) = session.document.backdrop?.fill else {
            Issue.record("Expected solid backdrop fill from eyedropper, got \(String(describing: session.document.backdrop?.fill))")
            return
        }
        #expect(backdropColor.green > 0.9 && backdropColor.red < 0.1)
    }
}
