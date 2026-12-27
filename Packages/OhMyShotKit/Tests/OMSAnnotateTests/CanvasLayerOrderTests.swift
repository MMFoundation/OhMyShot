import AppKit
import Foundation
import OMSCore
import QuartzCore
import Testing
@testable import OMSAnnotate

@MainActor
struct CanvasLayerOrderTests {
    private let scratch = ScratchDefaults()
    private let box = CGRect(x: 40, y: 40, width: 80, height: 60)

    private func makeSession(_ items: [Annotation], tool: AnnotationTool = .select) throws -> AnnotationSession {
        let defaults = scratch.make()
        let document = AnnotationDocument(pixelSize: CGSize(width: 400, height: 200), scale: 1, items: items)
        return AnnotationSession(
            image: try whiteCapture(), scale: 1, document: document, tool: tool,
            defaults: defaults, toolPreferences: EditorToolPreferences(defaults: defaults)
        )
    }

    private func rectangle(_ color: RGBA) -> Annotation {
        Annotation(shape: .rectangle(Box(rect: box, filled: true)), style: Style(color: color, shadow: false))
    }

    private func spot(_ dimming: Spot.Dimming) -> Annotation {
        Annotation(shape: .spotlight(Spot(rect: box, dimming: dimming.rawValue)), style: Style(shadow: false))
    }

    @Test func oneStepCrossesInterveningPictureLayersForHitTestingAndExport() throws {
        PictureStore.use(URL.temporaryDirectory.appending(path: "OhMyShotKit Tests \(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory))
        let name = try PictureStore.shared.add(whiteCapture(width: 80, height: 60))
        let image = Annotation(shape: .image(PlacedImage(rect: box, name: name)), style: Style(shadow: false))
        let red = rectangle(.red), blue = rectangle(.blue), light = spot(.light)
        let original = [red, image, light, blue]
        let session = try makeSession(original)
        let (canvas, window) = mountCanvas(session)
        defer { window.close() }
        func frontPixel() throws -> (r: Int, g: Int, b: Int, a: Int) {
            Pixels(try #require(AnnotationRenderer.flatten(session.document, base: session.base)))[80, 70]
        }
        #expect(canvas.mark(at: canvas.viewPoint(box.middle)) == blue.id)
        #expect(try frontPixel().b > 200)
        // Neither an image nor a spotlight can move forward or backward among these marks.
        session.select([image.id, light.id])
        session.bringForward()
        session.sendBackward()
        session.bringSelectionToFront()
        session.sendSelectionToBack()
        #expect(session.document.items == original && !session.undoManager.canUndo && !session.hasUnkeptChanges)

        session.undoManager.groupsByEvent = false
        session.select([red.id])
        step(session) { session.bringForward() }
        #expect(session.document.items == [blue, image, light, red])
        #expect(canvas.mark(at: canvas.viewPoint(box.middle)) == red.id)
        #expect(try frontPixel().r > 200)
        session.undo()
        #expect(session.document.items == original && !session.hasUnkeptChanges && !session.undoManager.canUndo)
        session.redo()
        step(session) { session.sendBackward() }
        #expect(session.document.items == original)
        #expect(canvas.mark(at: canvas.viewPoint(box.middle)) == blue.id)
    }

    @Test func movingMultipleLayersPreservesTheirOrderIndependentlyInEachTier() throws {
        let a = rectangle(.red), b = rectangle(.blue), c = rectangle(.yellow), d = rectangle(.green)
        let p = Annotation(shape: .image(PlacedImage(rect: box, name: "first.png")), style: Style())
        let q = Annotation(shape: .image(PlacedImage(rect: box, name: "second.png")), style: Style())
        let x = spot(.light), y = spot(.light)
        let original = [a, p, x, b, y, c, q, d]
        let session = try makeSession(original)
        session.undoManager.groupsByEvent = false
        session.select([b.id, a.id, x.id, p.id])
        step(session) { session.bringForward() }
        #expect(session.document.items == [c, q, y, a, x, b, p, d])
        #expect(session.document.frontmostItem { $0.drawingTier == .image }?.id == p.id)
        #expect(session.document.frontmostItem { $0.drawingTier == .spotlight }?.id == x.id)
        step(session) { session.sendBackward() }
        #expect(session.document.items == original)
        step(session) { session.bringSelectionToFront() }
        #expect(session.document.items == [c, q, y, d, x, a, p, b])
        step(session) { session.sendSelectionToBack() }
        #expect(session.document.items == original)
    }

    @Test func newSpotsUseTheReopenedPicturesDimmingAcrossDragKeyboardPasteAndUndo() throws {
        let original = spot(.dark)
        let session = try makeSession([original], tool: .spotlight)
        session.undoManager.groupsByEvent = false
        let (canvas, window) = mountCanvas(session)
        defer { window.close() }
        let dark = Spot.Dimming.dark.rawValue
        #expect(ToolSettings.defaults(for: .spotlight).spotlightDimming != dark)
        #expect(session.currentSettings.spotlightDimming == dark)
        try drag(canvas, in: window, session: session, from: CGPoint(x: 140, y: 20), to: CGPoint(x: 170, y: 50))
        session.tool = .spotlight
        step(session) { #expect(canvas.insertMark()) }
        step(session) { #expect(session.pasteAnnotations([spot(.light)]).count == 1) }
        #expect(session.document.spots.map(\.dimming) == [dark, dark, dark, dark])
        for mark in session.document.items {
            session.select([mark.id])
            #expect(session.currentSettings.spotlightDimming == dark)
        }
        let rects = session.document.spots.map(\.rect)
        step(session) { session.changeSettings("Dim") { $0.spotlightDimming = Spot.Dimming.medium.rawValue } }
        #expect(session.document.spots.map(\.rect) == rects)
        #expect(session.document.spots.allSatisfy { $0.dimming == Spot.Dimming.medium.rawValue })
        session.undo()
        #expect(session.settings(for: .spotlight).spotlightDimming == dark)
        session.undo()
        #expect(session.document.spots.map(\.dimming) == [dark, dark, dark])
        session.undo()
        session.undo()
        #expect(session.document.items == [original] && !session.hasUnkeptChanges)
    }

    @Test func historicalSpotsKeepTheirRenderedDimmingWhenReopenedOrPastedTogether() throws {
        let mixed = [spot(.light), spot(.dark)]
        let reopened = try makeSession(mixed)
        #expect(!reopened.hasUnkeptChanges && !reopened.undoManager.canUndo)
        let pasted = try makeSession([])
        pasted.pasteAnnotations(mixed)
        for session in [reopened, pasted] {
            #expect(session.document.spots.map(\.dimming) == [Spot.Dimming.dark.rawValue, Spot.Dimming.dark.rawValue])
        }
    }

    @Test func suggestionLayersFollowViewportChangesWithoutImplicitMotion() throws {
        let canvas = AnnotationCanvasView(session: try makeSession([]))
        let overlay = SuggestionOverlay(on: canvas)
        let root = CALayer()
        overlay.install(in: root)
        let suggestion = RedactionSuggestion(rect: box, label: "Email")
        overlay.show([suggestion], in: box, fadingIn: false) { $0.rect }
        let element = try #require(overlay.accessibilityElements.first)
        let moved = box.offsetBy(dx: 20, dy: 30)
        let zoomed = box.applying(CGAffineTransform(scaleX: 1.5, y: 1.5))
        overlay.show([suggestion], in: moved, fadingIn: false) { _ in zoomed }
        #expect(overlay.accessibilityElements.first === element)
        let shapes = root.sublayers?.compactMap { $0 as? CAShapeLayer } ?? []
        #expect(shapes.count == 2)
        for shape in shapes {
            #expect(shape.frame == moved && shape.path?.boundingBoxOfPath == zoomed)
            #expect(shape.animation(forKey: "path") == nil && shape.animation(forKey: "position") == nil)
        }
        overlay.show([], in: moved, fadingIn: false) { $0.rect }
        #expect(shapes.allSatisfy { $0.isHidden && $0.animation(forKey: "hidden") == nil })
    }

    @Test func drawingOverlaysRedrawOnResizeAndCopiesKeepImplicitAnimationsOff() {
        let overlays: [CALayer] = [SpotlightLayer(), WatermarkLayer(), SelectionLayer(), CropLayer()]
        let copies: [CALayer] = [
            SpotlightLayer(layer: overlays[0]), WatermarkLayer(layer: overlays[1]),
            SelectionLayer(layer: overlays[2]), CropLayer(layer: overlays[3]),
        ]
        for layer in overlays {
            #expect(layer.needsDisplayOnBoundsChange)
            layer.bounds = box
            #expect(layer.needsDisplay())
        }
        for copy in copies { #expect(copy.action(forKey: "bounds") is NSNull) }
        #expect(!StillLayer().needsDisplayOnBoundsChange)
    }
}
