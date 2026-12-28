import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSAnnotate

/// Pin and Upload when marking up in place: offered beside Save, finished with the marked selection, on ⇧⌘P and
/// ⇧⌘U, and a pin that shows the marks.
@MainActor
struct InPlaceOutcomesTests {
    private let scratch = ScratchDefaults()

    private func view(
        pin: ((InPlaceAnnotationView.Result) -> Void)? = nil, upload: ((InPlaceAnnotationView.Result) -> Void)? = nil,
        background: BackdropPreset? = nil, startsOnWindows: Bool = false
    ) throws -> InPlaceAnnotationView {
        var actions = InPlaceAnnotationView.Actions(copy: { _ in }, save: { _ in }, openInEditor: { _ in }, cancel: {})
        actions.pin = pin
        actions.upload = upload
        return InPlaceAnnotationView(
            frame: try whiteCapture(width: 800, height: 600), scale: 2, size: CGSize(width: 400, height: 300),
            selection: CGRect(x: 80, y: 40, width: 100, height: 60), actions: actions,
            toolPreferences: EditorToolPreferences(defaults: scratch.make()), areaBackground: background, startsOnWindows: startsOnWindows
        )
    }

    private func key(_ character: String, keyCode: UInt16, also: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: also.union([.command, .shift]), timestamp: 0, windowNumber: 0, context: nil,
            characters: character.uppercased(), charactersIgnoringModifiers: character.uppercased(), isARepeat: false, keyCode: keyCode
        ))
    }

    @Test func pinAndUploadStandBetweenSaveAndCancelOnlyWhenOffered() throws {
        #expect(try view().toolbar.shownActions == [.undo, .redo, .moveControls, .openInEditor, .save, .cancel, .copy])
        #expect(try view(pin: { _ in }).toolbar.shownActions == [.undo, .redo, .moveControls, .openInEditor, .save, .pin, .cancel, .copy])
        #expect(try view(pin: { _ in }, upload: { _ in }).toolbar.shownActions == [.undo, .redo, .moveControls, .openInEditor, .save, .pin, .upload, .cancel, .copy])
    }

    @Test func screenshotBackgroundCanBeTurnedOffForJustThisSelection() async throws {
        let preset = BackdropPresets.roundedShadow
        let annotator = try view(background: preset)
        #expect(annotator.toolbar.offersBackground)
        var document = annotator.session.document
        let box = Box(rect: CGRect(x: 170, y: 90, width: 40, height: 40), cornerRadius: 0)
        document.items = [Annotation(shape: .rectangle(box), style: Style(shadow: false))]
        annotator.session.commit(document, actionName: "Add")
        let original = try #require(annotator.result())
        #expect(original.areaBackground == preset.backdrop)
        let decorated = try #require(await CaptureRendition.render(
            marks: original.document, adding: original.areaBackground, to: original.capture
        ))
        #expect(decorated.image.width > original.capture.width)

        #expect(annotator.performKeyEquivalent(with: try key("b", keyCode: 11)))
        let plain = try #require(annotator.result())
        #expect(plain.areaBackground == nil)
        #expect(plain.document == original.document)
        let rendered = try #require(await CaptureRendition.render(
            marks: plain.document, adding: plain.areaBackground, to: plain.capture
        ))
        try #require(rendered.image.width == 200 && rendered.image.height == 120)
        #expect(Pixels(rendered.image)[0, 0].a == 255)
        #expect(try JSONDecoder().decode(AnnotationDocument.self, from: rendered.document).backdrop == nil)
        let perform = try #require(annotator.toolbar.onAction)
        perform(.background)
        #expect(annotator.result()?.areaBackground == preset.backdrop)
        #expect(try view(background: preset).result()?.areaBackground == preset.backdrop)
        #expect(try !view().performKeyEquivalent(with: try key("b", keyCode: 11)))
    }

    @Test func windowUsesItsOwnBackgroundUntilAdjustedToAnArea() throws {
        let annotator = try view(background: BackdropPresets.roundedShadow, startsOnWindows: true)
        #expect(!annotator.toolbar.offersBackground)
        var changed = annotator.session.document
        changed.canvas.size.width -= 10
        annotator.session.commit(changed, actionName: "Resize")
        #expect(annotator.toolbar.offersBackground)
        let perform = try #require(annotator.toolbar.onAction)
        perform(.background)
        #expect(annotator.result()?.areaBackground == nil)
        perform(.undo)
        #expect(!annotator.toolbar.offersBackground)
    }

    @Test func pinFinishesWithTheMarkedSelectionOnce() throws {
        var pinned: [InPlaceAnnotationView.Result] = []
        var uploaded = 0
        let annotator = try view(pin: { pinned.append($0) }, upload: { _ in uploaded += 1 })
        annotator.commitRectangle()

        let perform = try #require(annotator.toolbar.onAction)
        withExtendedLifetime(annotator) {
            perform(.pin)
            perform(.upload)
        }

        let result = try #require(pinned.first)
        #expect(pinned.count == 1 && uploaded == 0)
        #expect(result.capture.width == 200 && result.capture.height == 120)
        #expect(result.document.items.count == 1)
    }

    /// With Command, P and U are Pin and Upload; the tools keep their plain letters. Upload answers only when offered.
    @Test func commandShiftKeysPinAndUploadWhileTheLettersStayTools() throws {
        var pins = 0
        let annotator = try view(pin: { _ in pins += 1 })
        #expect(!annotator.performKeyEquivalent(with: try key("u", keyCode: 32)))
        #expect(annotator.performKeyEquivalent(with: try key("p", keyCode: 35)))
        #expect(pins == 1 && annotator.session.tool == .select)

        var uploads = 0
        let uploading = try view(upload: { _ in uploads += 1 })
        #expect(!uploading.performKeyEquivalent(with: try key("p", keyCode: 35)))
        #expect(uploading.performKeyEquivalent(with: try key("u", keyCode: 32)))
        #expect(uploads == 1)
    }

    @Test func theUploadKeyCannotFinishAMaskBeforeMouseUp() throws {
        var uploaded: [AnnotationDocument] = []
        let annotator = try view(upload: { uploaded.append($0.document) })
        let window = mountInPlace(annotator)
        defer { window.close() }
        annotator.begin()
        annotator.session.tool = .redact
        let canvas = annotator.canvas
        let upload = try key("u", keyCode: 32)
        let start = CGPoint(x: 175, y: 95), end = CGPoint(x: 265, y: 150)
        canvas.mouseDown(with: try canvas.documentMouse(.leftMouseDown, at: start))
        #expect(annotator.performKeyEquivalent(with: upload))
        canvas.mouseDragged(with: try canvas.documentMouse(.leftMouseDragged, at: end))
        #expect(annotator.performKeyEquivalent(with: upload))
        #expect(uploaded.isEmpty && canvas.isDragging)
        canvas.mouseUp(with: try canvas.documentMouse(.leftMouseUp, at: end))
        #expect(annotator.performKeyEquivalent(with: upload))
        #expect(uploaded.count == 1 && uploaded.first?.redactedRects.count == 1)
    }

    /// Caps Lock leaves the keys as they are, as on a card; Option or Control makes them other keys.
    @Test func capsLockLeavesPinAndUploadKeys() throws {
        var pins = 0, uploads = 0
        #expect(try view(pin: { _ in pins += 1 }).performKeyEquivalent(with: try key("p", keyCode: 35, also: .capsLock)))
        #expect(try view(upload: { _ in uploads += 1 }).performKeyEquivalent(with: try key("u", keyCode: 32, also: .capsLock)))
        #expect(try !view(pin: { _ in pins += 1 }).performKeyEquivalent(with: try key("p", keyCode: 35, also: .option)))
        #expect(pins == 1 && uploads == 1)
    }

    /// A pin over the area shows what was drawn there, a redaction included, at the capture's own size: never the
    /// capture without its marks, and never a background, which would not fit the area.
    @Test func aPinShowsTheMarksAndNoBackground() async throws {
        let base = try whiteCapture(width: 200, height: 100)
        var document = AnnotationDocument(pixelSize: CGSize(width: 200, height: 100), scale: 2)
        document.items = [Annotation(shape: .redaction(Redaction(rect: CGRect(x: 20, y: 20, width: 60, height: 40), method: .solid)), style: Style())]
        document.backdrop = Backdrop(padding: 0.1)

        let pinned = try #require(await CaptureRendition.pinned(document, on: base))

        try #require(pinned.width == 200 && pinned.height == 100)
        let pixels = Pixels(pinned)
        let covered = pixels[50, 40]
        #expect(!(covered.r > 250 && covered.g > 250 && covered.b > 250))
        let clear = pixels[150, 80]
        #expect(clear.r > 250 && clear.g > 250 && clear.b > 250)
    }
}
