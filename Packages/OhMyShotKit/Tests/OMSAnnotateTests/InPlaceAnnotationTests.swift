import AppKit
import CoreGraphics
import Foundation
import OMSCore
import OMSDesign
import Testing
@testable import OMSAnnotate

@MainActor
struct InPlaceAnnotationTests {
    private let scratch = ScratchDefaults()

    /// A display's frozen frame: 400 × 300 points at 2×, white with a black block at (100, 50) pt.
    private func frame() -> CGImage {
        let context = CGContext(
            data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        // y up: 50 pt from the top of 300 pt is 250 pt from the bottom; the block is 20 pt square.
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 200, y: 600 - 100 - 40, width: 40, height: 40))
        return context.makeImage()!
    }

    private func view(
        selection: CGRect = CGRect(x: 80, y: 40, width: 100, height: 60),
        actions: InPlaceAnnotationView.Actions = .init(copy: { _ in }, save: { _ in }, openInEditor: { _ in }, cancel: {})
    ) -> InPlaceAnnotationView {
        let defaults = scratch.make()
        let annotator = InPlaceAnnotationView(
            frame: frame(), scale: 2, size: CGSize(width: 400, height: 300), selection: selection, actions: actions,
            toolPreferences: EditorToolPreferences(defaults: defaults)
        )
        annotator.canvas.shortcuts = EditorShortcuts(defaults: defaults)
        return annotator
    }

    @Test func theSelectionIsTheCanvasInWholePixels() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        #expect(InPlaceAnnotationView.pixels(CGRect(x: 10.25, y: 5, width: 50.5, height: 20), scale: 2, within: bounds) == CGRect(x: 21, y: 10, width: 101, height: 40))
        // Kept on the display.
        #expect(InPlaceAnnotationView.pixels(CGRect(x: 380, y: 280, width: 50, height: 50), scale: 2, within: bounds) == CGRect(x: 760, y: 560, width: 40, height: 40))
        let annotator = view()
        #expect(annotator.session.document.canvas == CGRect(x: 160, y: 80, width: 200, height: 120))
        #expect(annotator.selectionRect == CGRect(x: 80, y: 40, width: 100, height: 60))
    }

    @Test func theCanvasLiesOnTheScreenAtItsOwnSize() {
        let annotator = view()
        annotator.layoutSubtreeIfNeeded()
        #expect(annotator.canvas.frame == annotator.selectionRect)
        #expect(annotator.canvas.zoom == 0.5)
        #expect(annotator.canvas.pictureFrame == annotator.canvas.bounds)
    }

    @Test(arguments: [false, true])
    func escapeThroughTheCanvasCancelsTheWholeFrameDrag(moved: Bool) async throws {
        let annotator = view()
        let window = mountInPlace(annotator)
        defer { window.close() }
        annotator.session.tool = .select
        var loupe: CGPoint?
        annotator.onEdgeDrag = { loupe = $0 }
        annotator.codeFinder = CodeFinder(isOn: { true }, find: { _ in
            [FoundCode(payload: "frame", isMatrix: true, box: CGRect(x: 20, y: 10, width: 40, height: 40))]
        })
        annotator.begin()
        let before = annotator.selectionRect
        func event(_ type: NSEvent.EventType, offset: CGFloat) throws -> NSEvent {
            let point = CGPoint(x: before.maxX + offset, y: before.midY)
            return try #require(NSEvent.mouseEvent(
                with: type, location: annotator.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        annotator.mouseDown(with: try event(.leftMouseDown, offset: 0))
        if moved {
            annotator.mouseDragged(with: try event(.leftMouseDragged, offset: 25))
            #expect(annotator.selectionRect != before)
        }
        #expect(annotator.session.isInLiveChange && loupe != nil && annotator.toolbar.isHidden)
        #expect(window.firstResponder === annotator.canvas)
        try annotator.pressKey("\u{1b}", keyCode: 53)
        #expect(!annotator.session.isInLiveChange && loupe == nil && !annotator.toolbar.isHidden)
        #expect(annotator.selectionRect == before)
        annotator.mouseDragged(with: try event(.leftMouseDragged, offset: 50))
        annotator.mouseUp(with: try event(.leftMouseUp, offset: 50))
        #expect(annotator.selectionRect == before && loupe == nil)
        #expect(!annotator.session.undoManager.canUndo)
        for _ in 0..<100 where annotator.codeChips.shownPayloads.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(annotator.codeChips.shownPayloads == ["frame"] && !annotator.codeChips.isHidden)
    }

    @Test func theResultIsTheSelectionWithItsMarksMovedIntoIt() throws {
        let annotator = view()
        annotator.commitRectangle()
        let result = try #require(annotator.result())
        try #require(result.capture.width == 200 && result.capture.height == 120)
        #expect(result.document.pixelSize == CGSize(width: 200, height: 120))
        #expect(result.document.canvas == CGRect(x: 0, y: 0, width: 200, height: 120))
        guard case .rectangle(let box) = result.document.items.first?.shape else { Issue.record("no rectangle"); return }
        #expect(box.rect == CGRect(x: 10, y: 10, width: 20, height: 20))
        // The black block at (100, 50) pt is (40, 20) px into the selection.
        let pixel = Pixels(result.capture)[45, 25]
        #expect(pixel.r < 10 && pixel.a == 255)
    }

    @Test func openingInTheEditorWithoutTheToolbarKeepsTheMarks() throws {
        var opened: [InPlaceAnnotationView.Result] = [], others = 0
        let annotator = view(actions: .init(
            copy: { _ in others += 1 }, save: { _ in others += 1 }, openInEditor: { opened.append($0) }, cancel: { others += 1 }
        ))
        #expect(!annotator.hasMarks)
        annotator.commitRectangle()
        #expect(annotator.hasMarks)
        // As a display change finishes it: once, into the editor, with the marks; never copied, saved, or thrown away.
        #expect(annotator.openInEditorIfMarked())
        #expect(annotator.openInEditorIfMarked())
        let result = try #require(opened.first)
        #expect(opened.count == 1)
        #expect(others == 0)
        #expect(result.document.items.count == 1)
        #expect(result.area == CGRect(x: 80, y: 40, width: 100, height: 60))
    }

    @Test func failedEditorHandoffLeavesMarksEditableForRetry() {
        var opened = 0
        let view = self.view(actions: .init(
            copy: { _ in }, save: { _ in }, openInEditor: { opened += $0.document.items.count },
            cancel: { Issue.record("Interrupted handoff discarded the capture") }
        ))
        var document = view.session.document
        let original = document.canvas
        document.canvas = original.offsetBy(dx: 1000, dy: 0)
        document.items = [Annotation(shape: .rectangle(Box(rect: original)), style: Style())]
        view.session.commit(document, actionName: "Draw")
        #expect(!view.openInEditorIfMarked())
        #expect(opened == 0 && view.hasMarks)
        document.canvas = original
        view.session.commit(document, actionName: "Restore selection")
        #expect(view.openInEditorIfMarked())
        #expect(opened == 1)
    }

    @Test func quittingRequiresAnExplicitChoiceAndWaitsForTheNamePrompt() async {
        var prompts = 0, saves = 0, discards = 0
        var actions = InPlaceAnnotationView.Actions(
            copy: { _ in }, save: { _ in Issue.record("Missing name prompt") },
            openInEditor: { _ in }, cancel: { discards += 1 }
        )
        actions.prepareSave = { result, _ in
            await Task.yield()
            prompts += 1
            guard prompts > 1 else { return nil }
            return { saves += result.document.items.count }
        }
        func marked() -> InPlaceAnnotationView {
            let view = self.view(actions: actions)
            view.commitRectangle(view.session.document.canvas, actionName: "Draw")
            return view
        }
        let view = marked()
        #expect(await !view.finishBeforeQuitting { .cancel })
        #expect(view.hasMarks && discards == 0 && prompts == 0)
        #expect(await !view.finishBeforeQuitting { .save })
        #expect(view.hasMarks && saves == 0 && prompts == 1)
        view.canvas.save(nil)
        #expect(await view.finishBeforeQuitting { Issue.record("Duplicate prompt"); return .discard })
        #expect(saves == 1 && prompts == 2 && discards == 0)
        #expect(await marked().finishBeforeQuitting { .discard })
        #expect(discards == 1)
    }

    @Test func cancellingTheNameKeepsTheSameCanvasAndUndoStepsUntilOneConfirmedSave() async throws {
        var prompts = 0, delivered: [InPlaceAnnotationView.Result] = [], others = 0
        var actions = InPlaceAnnotationView.Actions(
            copy: { _ in others += 1 }, save: { _ in others += 1 }, openInEditor: { _ in others += 1 }, cancel: { others += 1 }
        )
        actions.prepareSave = { result, _ in
            prompts += 1
            if prompts == 1 { return nil }
            return { delivered.append(result) }
        }
        let view = self.view(actions: actions)
        let window = mountInPlace(view)
        defer { window.close() }
        window.makeFirstResponder(view.canvas)
        let session = view.session
        // Two drags are separate AppKit events. These two synthetic draws otherwise share one run-loop event.
        session.undoManager.groupsByEvent = false
        for x in [170, 215] {
            session.undoManager.beginUndoGrouping()
            var doc = session.document
            doc.items.append(Annotation(shape: .rectangle(Box(rect: CGRect(x: x, y: 90, width: 20, height: 20))), style: Style()))
            session.commit(doc, actionName: "Draw")
            session.undoManager.endUndoGrouping()
        }
        let marks = session.document.items
        view.canvas.save(nil)
        view.canvas.save(nil)
        view.canvas.copy(nil)
        await view.preparingSave?.value
        #expect(prompts == 1 && delivered.isEmpty && others == 0)
        #expect(view.session === session && window.firstResponder === view.canvas)
        view.canvas.undo(nil)
        #expect(session.document.items == [marks[0]])
        view.canvas.redo(nil)
        #expect(session.document.items == marks)
        view.canvas.save(nil)
        await view.preparingSave?.value
        view.canvas.save(nil)
        #expect(prompts == 2 && delivered.count == 1 && others == 0)
        #expect(delivered.first?.document.items.count == 2)
    }

    @Test func losingTheDisplayWhileNamingHandsMarksToTheEditorOnceEvenIfThePromptAnswersLate() async throws {
        var resume: CheckedContinuation<Void, Never>?
        var opens = 0, others = 0
        var actions = InPlaceAnnotationView.Actions(
            copy: { _ in others += 1 }, save: { _ in others += 1 },
            openInEditor: { result in opens += result.document.items.count }, cancel: { others += 1 }
        )
        actions.prepareSave = { _, _ in
            await withCheckedContinuation { resume = $0 }
            return { others += 1 }
        }
        let view = self.view(actions: actions)
        view.commitRectangle(actionName: "Draw")
        view.canvas.save(nil)
        let task = try #require(view.preparingSave)
        let deadline = ContinuousClock.now + .seconds(5)
        while resume == nil, ContinuousClock.now < deadline { await Task.yield() }
        let answer = try #require(resume)
        view.openInEditorIfMarked()
        view.openInEditorIfMarked()
        answer.resume()
        await task.value
        #expect(task.isCancelled && opens == 1 && others == 0)
    }

    @Test func aLaterMaskInvalidatesAnEarlierNamePromptAndRemainsAvailableToSave() async throws {
        var saved: [AnnotationDocument] = []
        var actions = InPlaceAnnotationView.Actions(
            copy: { _ in }, save: { _ in Issue.record("Missing prompt") }, openInEditor: { _ in }, cancel: {}
        )
        actions.prepareSave = { result, _ in
            await Task.yield()
            return { saved.append(result.document) }
        }
        let view = self.view(actions: actions)
        view.commitRectangle()
        view.canvas.save(nil)
        let pending = try #require(view.preparingSave)
        var next = view.session.document
        next.items.append(Annotation(shape: .redaction(.init(rect: next.canvas)), style: .init(color: .black)))
        view.session.commit(next, actionName: "Redact")
        await pending.value
        #expect(saved.isEmpty && view.session.document == next)
        view.canvas.save(nil)
        await view.preparingSave?.value
        #expect(saved.count == 1 && saved.first?.redactedRects.count == 1)
    }

    @Test func cancellingTheNameDoesNotCountTowardsDiscardingMarks() async throws {
        var discarded = 0
        var actions = InPlaceAnnotationView.Actions(
            copy: { _ in Issue.record("Unexpected copy") }, save: { _ in Issue.record("Unexpected save") },
            openInEditor: { _ in Issue.record("Unexpected editor") }, cancel: { discarded += 1 }
        )
        actions.prepareSave = { _, _ in nil }
        let view = self.view(actions: actions)
        view.commitRectangle(actionName: "Draw")
        let escape = try key("\u{1b}", keyCode: 53)
        view.toolbar.onAction?(.cancel)
        view.canvas.save(nil)
        view.keyDown(with: escape)
        await view.preparingSave?.value
        view.keyDown(with: escape)
        #expect(discarded == 0 && view.hasMarks)
        view.keyDown(with: escape)
        view.toolbar.onAction?(.cancel)
        #expect(discarded == 1)
    }

    @Test func aDisplayChangeWithOnlyAnEmptyTextMarkKeepsNothing() {
        var actions = 0
        let annotator = view(actions: .init(
            copy: { _ in actions += 1 }, save: { _ in actions += 1 }, openInEditor: { _ in actions += 1 }, cancel: { actions += 1 }
        ))
        // A click with Text: an empty mark, its caret waiting.
        let blank = Annotation(shape: .text(TextBlock(origin: CGPoint(x: 170, y: 90), string: "", fontSize: 20, look: .label)), style: Style())
        annotator.session.beginLiveChange()
        var document = annotator.session.document
        document.items.append(blank)
        annotator.session.updateLive(document, selecting: [blank.id])
        annotator.canvas.beginEditing(blank.id, isNew: true)
        #expect(annotator.hasMarks)
        annotator.openInEditorIfMarked()
        #expect(!annotator.hasMarks)
        #expect(actions == 0)
    }

    @Test func theResultIsWhereTheSelectionEndedUp() throws {
        let annotator = view()
        #expect(try #require(annotator.result()).area == CGRect(x: 80, y: 40, width: 100, height: 60))
        // Moved and resized, as dragging its frame does.
        var document = annotator.session.document
        document.canvas = CGRect(x: 100, y: 60, width: 300, height: 200)
        annotator.session.commit(document, actionName: "Resize Selection")
        let result = try #require(annotator.result())
        #expect(result.area == CGRect(x: 50, y: 30, width: 150, height: 100))
        #expect(result.capture.width == 300 && result.capture.height == 200)
    }

    /// Whether the selection is still the area it was chosen as, which a window marked up in place is kept as only while
    /// it is: marks drawn leave it so, moving or resizing it does not, and putting it back makes it so again.
    @Test func theResultSaysWhetherTheSelectionIsStillAsChosen() throws {
        let annotator = view()
        var document = annotator.session.document
        let chosen = document.canvas
        document.items = [Annotation(shape: .rectangle(Box(rect: CGRect(x: 170, y: 90, width: 20, height: 20))), style: Style())]
        annotator.session.commit(document, actionName: "Add")
        #expect(try #require(annotator.result()).isAsChosen)

        document.canvas = chosen.offsetBy(dx: 1, dy: 0)
        annotator.session.commit(document, actionName: "Move Selection")
        #expect(try #require(annotator.result()).isAsChosen == false)
        document.canvas = chosen.insetBy(dx: 0, dy: 2)
        annotator.session.commit(document, actionName: "Resize Selection")
        #expect(try #require(annotator.result()).isAsChosen == false)

        annotator.session.undo()
        annotator.session.undo()
        #expect(annotator.session.document.canvas == chosen)
        #expect(try #require(annotator.result()).isAsChosen)
    }

    @Test func picturesModesAreNotOfferedInPlace() throws {
        let annotator = view()
        // The toolbar offers the same tools, grouped as the rail groups them.
        #expect(InPlaceToolbar.toolGroups == [
            [.select], [.arrow, .line, .rectangle, .ellipse, .pen, .highlighter, .highlightBox], [.text, .counter], [.redact, .spotlight, .magnifier],
        ])
        #expect(Array(InPlaceToolbar.toolGroups.joined()) == AnnotationCanvasView.inPlaceTools)
        let event = try key("c", keyCode: 8)
        annotator.canvas.keyDown(with: event)
        #expect(annotator.session.tool == .select)
        let arrow = try key("a", keyCode: 0)
        annotator.canvas.keyDown(with: arrow)
        #expect(annotator.session.tool == .arrow)
    }

    @Test func inPlaceLeavesTheEditorsToolAlone() {
        let key = "annotation.tool"
        let before = UserDefaults.standard.string(forKey: key)
        let annotator = view()
        annotator.session.tool = .counter
        #expect(UserDefaults.standard.string(forKey: key) == before)
    }

    @Test func toolbarIncludesSelectAndProtectsMarksFromAccidentalSelectionMove() throws {
        let annotator = view()
        let window = mountInPlace(annotator)
        defer { window.close() }
        annotator.begin()
        #expect(annotator.toolbar.hasSelectChip)
        #expect(annotator.toolbar.selectedTool == .select)

        // With no marks yet, dragging inside moves the capture selection.
        try annotator.dragInPlace(from: CGPoint(x: 120, y: 60), to: CGPoint(x: 140, y: 70))
        #expect(annotator.selectionRect == CGRect(x: 100, y: 50, width: 100, height: 60))

        // Add a mark inside the selection (in document pixels, scale = 2 -> selection is 200..400 x 100..220).
        let mark = annotator.commitRectangle(CGRect(x: 250, y: 140, width: 30, height: 30))
        annotator.session.tool = .select

        // Now dragging on empty space inside the selection (clear of the 12 pt corner handles) marquee-selects the mark
        // instead of shifting the selection rect!
        let beforeRect = annotator.selectionRect
        try annotator.dragInPlace(from: CGPoint(x: 118, y: 65), to: CGPoint(x: 155, y: 95))
        #expect(annotator.selectionRect == beforeRect)
        #expect(annotator.session.selection == [mark.id])

        // Holding Space while dragging inside moves the selection rect even when marks exist.
        try annotator.pressKey(" ", keyCode: 49)
        try annotator.dragInPlace(from: CGPoint(x: 150, y: 80), to: CGPoint(x: 170, y: 90))
        #expect(annotator.selectionRect == beforeRect.offsetBy(dx: 20, dy: 10))
        #expect(annotator.placementZone == .below)

        // Moving the selection near the bottom of the display transitions `placementZone` to `.above`.
        try annotator.pressKey(" ", keyCode: 49)
        try annotator.dragInPlace(from: CGPoint(x: 170, y: 90), to: CGPoint(x: 170, y: 260))
        #expect(annotator.placementZone == .above)
    }

    /// An edge taken hold of a little way from the frame moves with the pointer, keeping that distance, and the
    /// magnifier follows the pixel just inside it until the drag ends.
    @Test func aDraggedEdgeKeepsWhereItWasTakenHoldOf() throws {
        let annotator = view()
        let window = mountInPlace(annotator)
        defer { window.close() }
        annotator.begin()
        var lens: [CGPoint?] = []
        annotator.onEdgeDrag = { lens.append($0) }

        // The selection is 80…180 × 40…100 pt; pressed 4 pt inside its right edge and dragged 24 pt right.
        try annotator.dragInPlace(from: CGPoint(x: 176, y: 70), to: CGPoint(x: 200, y: 70))
        #expect(annotator.selectionRect == CGRect(x: 80, y: 40, width: 124, height: 60))
        // At 2× a pixel is half a point: the lens sits a quarter point inside the edge, across from the pointer.
        #expect(lens.first == CGPoint(x: 179.75, y: 70))
        #expect(lens.dropLast().last == CGPoint(x: 203.75, y: 70))
        #expect(lens.last == .some(nil))
    }

    /// Where the selection meets the display's edge its line is drawn stepped in: the line is what is held, so it stays
    /// under the pointer from the first move.
    @Test func anEdgeAtTheDisplaysEdgeIsHeldByItsDrawnLine() throws {
        let annotator = view(selection: CGRect(x: 300, y: 40, width: 100, height: 60))
        let window = mountInPlace(annotator)
        defer { window.close() }
        annotator.begin()
        let line = SelectionChromeView.drawnFrame(for: annotator.selectionRect, in: annotator.bounds)
        #expect(line.maxX == 400 - SelectionChromeView.reach)
        // Pressed on the drawn line and moved 2 pt in: the edge lands under the pointer.
        try annotator.dragInPlace(from: CGPoint(x: line.maxX, y: 70), to: CGPoint(x: line.maxX - 2, y: 70), steps: 2)
        #expect(annotator.selectionRect.maxX == line.maxX - 2)
    }

    @Test(arguments: [640, 720, 1100], [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastDarkAqua])
    func accessoriesKeepEveryControlReachableInAllPlacements(width: Int, appearance: NSAppearance.Name) throws {
        var actions = InPlaceAnnotationView.Actions(copy: { _ in }, save: { _ in }, openInEditor: { _ in }, cancel: {})
        actions.pin = { _ in }
        actions.upload = { _ in }
        let saved = SavedColors(defaults: scratch.make())
        for index in 0..<SavedColors.limit { saved.add(RGBA(red: Double(index) / 12, green: 0.4, blue: 0.3)) }
        let host = CGRect(x: 0, y: 0, width: width, height: 460)
        let placements: [(InPlaceAnnotationView.PlacementZone, CGRect)] = [
            (.below, CGRect(x: 40, y: 30, width: 100, height: 60)),
            (.above, CGRect(x: width - 110, y: 370, width: 100, height: 60)),
            (.inside, host),
        ]
        for (zone, rect) in placements {
            let view = InPlaceAnnotationView(
                frame: try whiteCapture(width: width, height: 460), scale: 1, size: host.size, selection: rect, actions: actions,
                toolPreferences: EditorToolPreferences(defaults: scratch.make()), areaBackground: BackdropPreset(name: "Test", backdrop: Backdrop())
            )
            view.capsule.savedColors = saved
            view.session.tool = .arrow
            let window = mountInPlace(view)
            defer { window.close() }
            // Increased contrast uses a wider hairline. Establish the frames in
            // each appearance before comparing them across the scroll gesture.
            window.appearance = NSAppearance(named: appearance)
            window.layoutIfNeeded()
            #expect(view.placementZone == zone)
            let bar = view.toolbar
            let tools = bar.toolsViewport
            let pill = try #require(view.capsule.enclosingScrollView)
            #expect(!bar.frame.intersects(pill.frame))
            #expect(host.insetBy(dx: 8, dy: 8).contains(bar.frame))
            #expect(tools.hasHorizontalScroller == (width < 1000))
            let chips = buttons(in: view.toolbar).compactMap { $0 as? RailChip }
            #expect(chips.count == InPlaceToolbar.toolGroups.joined().count + InPlaceToolbar.Action.allCases.count)
            let fixed = try ["Open in Editor", "Save", "Pin to Screen", "Upload", "Cancel", "Copy"].map { try toolbarChip($0, in: bar) }
            #expect(fixed.suffix(2).map(\.title) == ["Cancel", "Copy"])
            let initial = fixed.map { $0.convert($0.bounds, to: view) }
            let toolsMenu = try #require(bar.menu(for: key("\t", keyCode: 48, modifiers: .option)))
            #expect(toolsMenu.items.suffix(6).map(\.title) == fixed.compactMap { $0.accessibilityLabel() })
            #expect(chips.suffix(6).compactMap { $0.accessibilityLabel() } == fixed.compactMap { $0.accessibilityLabel() })
            #expect(initial.allSatisfy { bar.frame.contains($0) && $0.width >= 30 && $0.height >= 30 })
            for pair in zip(initial, initial.dropFirst()) { #expect(pair.0.maxX <= pair.1.minX) }
            if zone == .inside { try renderToolbarIfRequested(bar, width: width, appearance: appearance) }
            if tools.hasHorizontalScroller {
                for chip in bar.toolChips.values where !chip.visibleRect.isEmpty {
                    #expect(chip.visibleRect == chip.bounds)
                }
                let next = try #require(buttons(in: bar).first { $0.accessibilityLabel() == "Next Tools" })
                let previous = try #require(buttons(in: bar).first { $0.accessibilityLabel() == "Previous Tools" })
                #expect(next.isEnabled && !previous.isEnabled)
                for _ in 0..<8 where next.isEnabled { next.performClick(nil) }
                #expect(!next.isEnabled && previous.isEnabled)
                #expect(fixed.map { $0.convert($0.bounds, to: view) } == initial)
                for _ in 0..<8 where previous.isEnabled { previous.performClick(nil) }
                #expect(next.isEnabled && !previous.isEnabled)
            }
            for viewport in [tools, pill] {
                let row = try #require(viewport.documentView)
                let frame = viewport.convert(viewport.bounds, to: view)
                #expect(host.insetBy(dx: 8, dy: 8).contains(frame))
                #expect(viewport.contentSize.height >= row.fittingSize.height)
                #expect(viewport.hasHorizontalScroller == (row.fittingSize.width > viewport.contentSize.width),
                        "Content \(row.fittingSize), viewport \(viewport.contentSize)")
                let controls = buttons(in: row)
                try #require(!controls.isEmpty)
                for button in controls where !button.isHidden {
                    button.scrollToVisible(button.bounds)
                    #expect(frame.contains(button.convert(button.bounds, to: view)))
                    #expect(fixed.map { $0.convert($0.bounds, to: view) } == initial)
                }
            }
        }
    }

    /// Render the very first page. Paging first would hide a missing Copy or Cancel.
    private func renderToolbarIfRequested(_ bar: InPlaceToolbar, width: Int, appearance: NSAppearance.Name) throws {
        guard let path = ProcessInfo.processInfo.environment["OMS_INPLACE_PREVIEW_DIR"] else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = appearance == .aqua ? "light" : appearance == .darkAqua ? "dark" : "contrast"
        let rep = try #require(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
        bar.cacheDisplay(in: bar.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: folder.appending(path: "toolbar-\(width)-\(name).png"))
    }

    @Test(arguments: [640, 720, 1100])
    func movingBothRowsFreesEachCornerAndPreservesTheSelection(width: Int) throws {
        let host = CGRect(x: 0, y: 0, width: width, height: 460)
        let annotator = InPlaceAnnotationView(
            frame: try whiteCapture(width: width, height: 460), scale: 1, size: host.size, selection: host,
            actions: .init(copy: { _ in }, save: { _ in }, openInEditor: { _ in }, cancel: {}),
            toolPreferences: EditorToolPreferences(defaults: scratch.make())
        )
        let window = mountInPlace(annotator)
        defer { window.close() }
        annotator.begin()
        let session = annotator.session
        session.undoManager.groupsByEvent = false
        session.tool = .pen
        let pill = try #require(annotator.capsule.enclosingScrollView)
        try #require(annotator.placementZone == .inside)
        try toolbarChip("Move Controls to Top", in: annotator.toolbar).performClick(nil)
        #expect(!session.undoManager.canUndo && annotator.placementZone == .top)
        #expect(annotator.toolbar.frame.maxY <= pill.frame.minY)
        let top = annotator.toolbar.frame
        for x in [24, width - 24] {
            try step(session) { try annotator.dragInPlace(from: CGPoint(x: x, y: 430), to: CGPoint(x: x + 10, y: 409)) }
        }
        #expect(annotator.toolbar.frame == top && session.document.items.count == 2)
        let event = try key("\t", keyCode: 48, modifiers: .option, windowNumber: window.windowNumber)
        var menu: NSMenu?
        annotator.canvas.onToolsMenu = { [weak annotator] event in menu = annotator?.toolbar.menu(for: event) }
        #expect(window.performKeyEquivalent(with: event))
        let move = try #require(menu?.items.first)
        #expect(move.title == "Move Controls to Bottom")
        menu?.performActionForItem(at: 0)
        #expect(annotator.placementZone == .bottom && pill.frame.maxY <= annotator.toolbar.frame.minY)
        for x in [24, width - 24] {
            try step(session) { try annotator.dragInPlace(from: CGPoint(x: x, y: 30), to: CGPoint(x: x + 10, y: 51)) }
        }
        #expect(session.document.items.count == 4 && annotator.selectionRect == host)
        #expect(window.firstResponder === annotator.canvas)
        for _ in 0..<4 { session.undo() }
        #expect(!session.undoManager.canUndo && session.document.items.isEmpty)
        #expect(annotator.placementZone == .bottom && annotator.selectionRect == host)
    }

    private func dragFrame(_ view: InPlaceAnnotationView, from start: CGPoint, to end: CGPoint, shift: Bool) throws {
        let window = try #require(view.window)
        func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try mouseEvent(type, at: view.convert(point, to: nil), in: window, modifiers: shift ? .shift : [])
        }
        view.mouseDown(with: try event(.leftMouseDown, at: start))
        view.mouseDragged(with: try event(.leftMouseDragged, at: end))
        view.mouseUp(with: try event(.leftMouseUp, at: end))
    }

    @Test(arguments: [20, 380], [50, 250])
    func shiftDragAgainstEitherSideKeepsASquareInEveryQuadrant(x: Int, y: Int) throws {
        let view = view(selection: CGRect(x: 160, y: 120, width: 80, height: 60))
        let window = mountInPlace(view)
        defer { window.close() }
        let start = CGPoint(x: x, y: y)
        let end = CGPoint(x: x == 20 ? 10 : 390, y: 150)
        try dragFrame(view, from: start, to: end, shift: true)
        #expect(view.selectionRect == CGRect(x: x == 20 ? 0 : 380, y: y == 50 ? 50 : 230, width: 20, height: 20))
        view.session.undo()
        try dragFrame(view, from: start, to: end, shift: false)
        #expect(view.selectionRect == Geometry.rect(from: start, to: end, square: false))
    }

    @Test func tooLittleRoomForASquareKeepsTheOriginalSelection() throws {
        let view = view()
        let window = mountInPlace(view)
        defer { window.close() }
        let original = view.selectionRect
        try dragFrame(view, from: CGPoint(x: 395, y: 40), to: CGPoint(x: 400, y: 140), shift: true)
        #expect(view.selectionRect == original && !view.session.undoManager.canUndo)
    }

    @Test func shiftResizingKeepsTheOppositeCornerAndProportionsEvenAfterCrossingIt() throws {
        let rect = CGRect(x: 300, y: 70, width: 60, height: 30)
        let view = view(selection: rect)
        let window = mountInPlace(view)
        defer { window.close() }
        try dragFrame(view, from: CGPoint(x: 360, y: 100), to: CGPoint(x: 330, y: 180), shift: true)
        #expect(view.selectionRect == CGRect(x: 300, y: 70, width: 100, height: 50))
        view.session.undo()
        try dragFrame(view, from: rect.origin, to: CGPoint(x: 395, y: 240), shift: true)
        #expect(view.selectionRect == CGRect(x: 360, y: 100, width: 40, height: 20))
        view.session.undo()
        try dragFrame(view, from: rect.origin, to: CGPoint(x: 395, y: 240), shift: false)
        #expect(view.selectionRect == CGRect(x: 360, y: 100, width: 35, height: 140))
    }

    /// A right-click away from the marks backs out one step, as Escape does, but never cancels with marks drawn.
    @Test func aRightClickBacksOutAStepAndKeepsTheMarks() {
        var cancelled = false
        let annotator = view(actions: .init(
            copy: { _ in }, save: { _ in }, openInEditor: { _ in }, cancel: { cancelled = true }
        ))
        annotator.session.tool = .counter
        annotator.backOut()
        #expect(annotator.session.tool == .select)

        let mark = annotator.commitRectangle(CGRect(x: 250, y: 140, width: 30, height: 30))
        annotator.session.select([mark.id])
        annotator.backOut()
        #expect(annotator.session.selection.isEmpty)
        annotator.backOut()
        #expect(!cancelled && annotator.session.document.items.count == 1)

        // With nothing drawn, the last step cancels.
        annotator.session.undo()
        #expect(annotator.session.document.items.isEmpty)
        annotator.backOut()
        #expect(cancelled)
    }

    /// The codes in the selection get chips over them, in the view's points, once it is shown; a tool in hand puts them
    /// away, as a mark drawn to point at one would be copied without it, and Settings saying no look for none.
    @Test func chipsStandOverTheCodesInTheSelectionUntilAToolIsInHand() async throws {
        let code = FoundCode(payload: "https://example.com", isMatrix: true, box: CGRect(x: 20, y: 10, width: 40, height: 40))
        let annotator = view()
        annotator.codeFinder = CodeFinder(isOn: { true }, find: { _ in [code] })
        annotator.begin()
        for _ in 0..<100 where annotator.codeChips.shownPayloads.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(annotator.codeChips.shownPayloads == ["https://example.com"])
        // The selection's canvas starts at (160, 80) pixels at 2×: the code lies at (90, 45) points, 20 across, and
        // its chip stands half over its top-right corner.
        let chip = try #require(annotator.codeChips.subviews.compactMap { $0 as? NSButton }.first).frame
        #expect(chip.midX == 110 && chip.midY == 45)
        #expect(!annotator.codeChips.isHidden)
        annotator.session.tool = .pen
        #expect(annotator.codeChips.isHidden)
        annotator.session.tool = .select
        #expect(!annotator.codeChips.isHidden)

        let off = view()
        off.codeFinder = CodeFinder(isOn: { false }, find: { _ in [code] })
        off.begin()
        try await Task.sleep(for: .milliseconds(50))
        #expect(off.codeChips.shownPayloads.isEmpty)
    }

    /// Q opens a code's card, which has the keyboard while it is open (Escape closes it, and the canvas has the keys
    /// again); over marks a card offers to copy the code but not to open its page, which would end the capture.
    @Test func aCodesCardHasTheKeysWhileOpenAndOffersNoLinkOverMarks() async throws {
        let annotator = view()
        let window = mountInPlace(annotator)
        defer { window.close() }
        annotator.codeFinder = CodeFinder(isOn: { true }, find: { _ in
            [FoundCode(payload: "https://example.com", isMatrix: true, box: CGRect(x: 20, y: 10, width: 40, height: 40))]
        })
        annotator.begin()
        for _ in 0..<100 where annotator.codeChips.shownPayloads.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        try annotator.pressKey("q", keyCode: 12)
        #expect(annotator.codeChips.isShowingCard)
        let actions = buttons(in: annotator.codeChips).map(\.title)
        #expect(actions.contains(CodeChipWording.copy) && actions.contains(CodeChipWording.openLink))
        #expect(window.firstResponder is NSButton)
        try annotator.pressKey("\u{1b}", keyCode: 53)
        #expect(!annotator.codeChips.isShowingCard)
        #expect(window.firstResponder === annotator.canvas)

        annotator.commitRectangle(CGRect(x: 250, y: 140, width: 30, height: 30))
        try annotator.pressKey("q", keyCode: 12)
        #expect(annotator.codeChips.isShowingCard)
        let remaining = buttons(in: annotator.codeChips).map(\.title)
        #expect(remaining.contains(CodeChipWording.copy) && !remaining.contains(CodeChipWording.openLink))
    }

    @Test func blankDoubleClickDoesNotCopyWithMarksAndCommandEOpensInEditor() throws {
        var copied = 0
        var opened = 0
        let annotator = view(actions: .init(
            copy: { _ in copied += 1 }, save: { _ in }, openInEditor: { _ in opened += 1 }, cancel: {}
        ))
        let window = mountInPlace(annotator)
        defer { window.close() }
        annotator.begin()

        // Add a mark so the session has annotations to protect.
        annotator.commitRectangle(CGRect(x: 250, y: 140, width: 30, height: 30))
        annotator.session.tool = .select

        // Double-clicking blank canvas with marks drawn must not close & copy.
        try annotator.dragInPlace(from: CGPoint(x: 95, y: 55), to: CGPoint(x: 95, y: 55), steps: 1, clickCount: 2)
        #expect(copied == 0)

        // ⌘E opens the marked selection in the editor.
        let open = try key("e", keyCode: 14, modifiers: .command, windowNumber: window.windowNumber)
        #expect(window.performKeyEquivalent(with: open))
        #expect(opened == 1)
    }
}
