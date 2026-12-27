import AppKit
import OMSCore
import Testing
@testable import OMSAnnotate

@MainActor
struct StyleControlsTests {
    private let scratch = ScratchDefaults()

    private func makeSession() -> AnnotationSession {
        let defaults = scratch.make()
        let session = AnnotationSession(
            image: makeBase(), scale: 1, tool: .select, defaults: defaults,
            toolPreferences: EditorToolPreferences(defaults: defaults)
        )
        session.undoManager.groupsByEvent = false
        return session
    }

    private func step(_ session: AnnotationSession, _ change: () -> Void) {
        session.undoManager.beginUndoGrouping()
        change()
        session.undoManager.endUndoGrouping()
    }

    private func chips(in view: NSView) -> [CapsuleChip] {
        if let chip = view as? CapsuleChip { return [chip] }
        return view.subviews.flatMap(chips)
    }

    @Test func mixedSelectionGivesWayToBackgroundAndItsWatermarkAnchor() throws {
        let session = makeSession()
        let canvas = AnnotationCanvasView(session: session)
        let capsule = StyleCapsule()
        capsule.savedColors = SavedColors(defaults: scratch.make())
        capsule.bind(to: session, canvas: canvas, refresh: {})
        let text = Annotation(shape: .text(TextBlock(origin: .zero, string: "Label")), style: Style())
        let box = Annotation(shape: .rectangle(Box(rect: CGRect(x: 40, y: 30, width: 20, height: 20))), style: Style(lineWidth: 2))
        var document = session.document
        document.items = [text, box]
        step(session) { session.commit(document, selecting: [text.id, box.id], actionName: "Add") }
        capsule.refresh(from: session, canvas: canvas)
        #expect(capsule.accessibilityLabel() == "Selection Style")
        let size = try #require(chips(in: capsule).first { $0.accessibilityLabel() == "6 points" })
        step(session) { size.performClick(nil) }
        #expect(session.document.item(box.id)?.style.lineWidth == 6)
        #expect(session.document.item(text.id)?.shape == text.shape)

        session.tool = .background
        capsule.showBackground(.init(backdrop: nil))
        let adjust = try #require(capsule.adjustChip as? CapsuleChip)
        capsule.showBackground(.init(backdrop: nil))
        #expect(capsule.adjustChip === adjust)
        #expect(capsule.accessibilityLabel() == "Background")
        #expect(adjust.accessibilityLabel() == "Adjust Background")
        #expect(chips(in: capsule).contains { $0.accessibilityLabel() == "Background Presets" })
        #expect(!chips(in: capsule).contains { $0.accessibilityLabel() == "Delete" })
        var anchor: NSView?
        capsule.onBackdropAdjust = { anchor = $0 }
        adjust.performClick(nil)
        #expect(anchor === adjust)
    }

    @Test func backgroundShortcutChangesInPlaceEvenWhenTheFillStaysTheSame() throws {
        let session = makeSession()
        let canvas = AnnotationCanvasView(session: session)
        let capsule = StyleCapsule()
        let shortcuts = EditorShortcuts(defaults: scratch.make())
        capsule.shortcuts = shortcuts
        let state = StyleCapsule.BackgroundState(backdrop: Backdrop(fill: .clear))
        capsule.bind(to: session, canvas: canvas) { [weak capsule] in capsule?.showBackground(state) }
        capsule.showBackground(state)
        let anchor = try #require(capsule.adjustChip)
        let eyedropper = try #require(chips(in: capsule).first { $0.accessibilityLabel() == "Pick Color from Canvas (I)" })
        shortcuts.setKey(EditorKey("j"), for: .pickColor)
        #expect(eyedropper.accessibilityLabel() == "Pick Color from Canvas (J)")
        #expect(eyedropper.toolTip == eyedropper.accessibilityLabel())
        shortcuts.setKey(nil, for: .pickColor)
        #expect(eyedropper.accessibilityLabel() == "Pick Color from Canvas")
        #expect(eyedropper.toolTip == eyedropper.accessibilityLabel())
        capsule.showBackground(.init(backdrop: Backdrop(fill: .clear, padding: 0.2)))
        #expect(capsule.adjustChip === anchor)
    }

    @Test func zeroStrengthPreservesTheFilterDuringADragAndUndoRestoresTheStartingStrength() {
        let session = makeSession()
        let model = ColorAdjustmentsModel(session: session)
        step(session) { model.set("Filter") { $0.filter = .sepia } }
        model.dragChanged("Strength", editing: true)
        model.set("Strength") { $0.filterStrength = 0 }
        #expect(session.document.adjustments == nil)
        #expect(model.adjustments.filter == .sepia && model.adjustments.filterStrength == 0)
        model.dragChanged("Strength", editing: true)
        model.set("Strength") { $0.filterStrength = 50 }
        step(session) { model.finish() }
        #expect(session.document.adjustments == MediaColorAdjustments(filter: .sepia, filterStrength: 50))
        session.undo()
        #expect(model.adjustments == MediaColorAdjustments(filter: .sepia))
        session.redo()
        #expect(model.adjustments.filterStrength == 50)
        step(session) { session.revertToOriginal() }
        #expect(model.adjustments == .identity)
    }

    @Test func turningOffTheOnlyAdjustmentKeepsItsValueUntilReset() {
        let session = makeSession()
        let model = ColorAdjustmentsModel(session: session)
        step(session) { model.set("Brightness") { $0 = MediaColorAdjustments(isColorEnabled: true, brightness: 76) } }
        step(session) { model.set("Color") { $0.isColorEnabled = false } }
        #expect(session.document.adjustments == nil)
        #expect(!model.adjustments.isColorEnabled && model.adjustments.brightness == 76)
        step(session) { model.set("Color") { $0.isColorEnabled = true } }
        #expect(session.document.adjustments?.brightness == 76)
        step(session) { model.set("Color") { $0.isColorEnabled = false } }
        model.reset()
        #expect(model.adjustments == .identity)
        #expect(session.document.adjustments == nil)
    }

    @Test func endingWatermarkFocusLateDoesNotEndTheNewSliderDrag() {
        let session = makeSession()
        let model = BackdropAdjustments(session: session)
        model.dragChanged("Text", editing: true)
        model.setWatermark("Text") { $0 = Watermark(text: "Draft") }
        step(session) { model.dragChanged("Opacity", editing: true) }
        model.dragChanged("Text", editing: false)
        #expect(session.isInLiveChange)
        model.setWatermark("Opacity") { $0?.opacity = 0.4 }
        step(session) { model.finish() }
        #expect(!session.isInLiveChange)
        session.undo()
        #expect(session.document.watermark == Watermark(text: "Draft"))
        session.undo()
        #expect(session.document.watermark == nil)
    }
}
