import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSAnnotate

@MainActor
struct AnnotationBitmapRegressionTests {
    private let scratch = ScratchDefaults()
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!

    @Test func imageSizeRejectsAnOversizedFinishedBitmapBeforeAllocatingIt() throws {
        let portrait = Backdrop(padding: 0, shadow: 0, ratio: .init(9, 16))
        var document = AnnotationDocument(pixelSize: CGSize(width: 8000, height: 2000), scale: 1, backdrop: portrait)
        let model = ImageSizeModel(document: document)
        model.setPercent(200)
        #expect(!model.allowed && !model.canResize)
        let target = CGSize(width: 16000, height: 4000)
        #expect(!document.allowsCanvas(of: target))
        #expect(document.applying(.resize(to: target)) == nil)
        model.setPercent(75)
        #expect(model.allowed && model.canResize)

        document.backdrop = nil
        let resized = try #require(document.applying(.resize(to: target)))
        #expect(resized.pictureSize == target)
        let long = AnnotationDocument(pixelSize: CGSize(width: 400, height: 32000), scale: 1, backdrop: Backdrop(padding: 0))
        #expect(long.allowsOutput(edges: EdgeAnalysis(opaque: true, edgeColor: .white, content: nil)))
    }

    @Test func aDirectResizeReportsAnImpossibleSizeButIgnoresAnUnchangedSize() {
        let defaults = scratch.make()
        let document = AnnotationDocument(
            pixelSize: CGSize(width: 64, height: 40), scale: 1, backdrop: Backdrop(padding: 0, shadow: 0, ratio: .init(4000, 1))
        )
        let session = AnnotationSession(
            image: makeBase(width: 64, height: 40), scale: 1, document: document, defaults: defaults, toolPreferences: EditorToolPreferences(defaults: defaults)
        )
        var failures = 0
        session.onImageTooLarge = { failures += 1 }
        session.apply(.resize(to: document.pixelSize))
        #expect(failures == 0)
        session.apply(.resize(to: CGSize(width: 128, height: 80)))
        #expect(failures == 1)
        #expect(session.document == document && !session.undoManager.canUndo)
    }

    @Test func actualEdgeInsetIsCheckedInBothEditOrders() throws {
        var bitmap = Bitmap(width: 64, height: 40, colorSpace: space)
        bitmap.bytes = [UInt8](repeating: 255, count: bitmap.bytes.count)
        let base = try #require(bitmap.makeImage())
        // A narrow test image reaches the side limit only with an opaque edge and the inset applied.
        let backdrop = Backdrop(padding: 0, inset: 0.12, shadow: 0, ratio: .init(3000, 1))
        let target = CGSize(width: 128, height: 80)
        for resizeFirst in [true, false] {
            let defaults = scratch.make()
            let session = AnnotationSession(image: base, scale: 1, defaults: defaults, toolPreferences: EditorToolPreferences(defaults: defaults))
            var failures = 0
            session.onImageTooLarge = { failures += 1 }
            session.undoManager.groupsByEvent = false
            session.undoManager.beginUndoGrouping()
            if resizeFirst {
                session.apply(.resize(to: target))
                #expect(session.document.pictureSize == target)
            } else {
                session.setBackdrop(backdrop, actionName: "Background")
                #expect(session.document.backdrop == backdrop)
                #expect(session.document.allowsCanvas(of: target))
            }
            session.undoManager.endUndoGrouping()
            #expect(failures == 0)
            let previous = session.document, remembered = session.lastBackdrop
            let picture = session.picture
            session.undoManager.removeAllActions()
            session.undoManager.groupsByEvent = true
            if resizeFirst {
                session.setBackdrop(backdrop, actionName: "Background")
            } else {
                session.apply(.resize(to: target))
            }
            #expect(failures == 1)
            #expect(session.document == previous && session.lastBackdrop == remembered)
            #expect(session.picture === picture)
            #expect(!session.undoManager.canUndo)
            if resizeFirst {
                session.beginLiveChange()
                session.setBackdrop(backdrop, actionName: "Background")
                session.endLiveChange(actionName: "Background")
                #expect(failures == 2)
                #expect(session.document == previous && !session.undoManager.canUndo)
            }
        }
    }

    @Test func minimumLensKeepsItsPointSizeAndSampleAsThePictureScales() throws {
        let lens = Magnifier(source: CGPoint(x: 40, y: 60), center: CGPoint(x: 140, y: 90), radius: 24)
        let mark = Annotation(shape: .magnifier(lens), style: Style())
        let document = AnnotationDocument(pixelSize: CGSize(width: 400, height: 200), scale: 2, items: [mark])
        let half = try #require(document.applying(.resize(to: CGSize(width: 200, height: 100))))
        guard case .magnifier(let smaller) = half.items[0].shape else {
            Issue.record("Missing magnifier")
            return
        }
        #expect(half.scale == 1 && smaller.radius == 12)
        #expect(smaller.sourceRect == lens.sourceRect.applying(CGAffineTransform(scaleX: 0.5, y: 0.5)))
        #expect(smaller.center == CGPoint(x: 70, y: 45))
        #expect(half.applying(.resize(to: document.pixelSize)) == document)
    }

    @Test func equalEdgeBucketsGiveTheSameMatteAndBalanceInEitherOrder() throws {
        let document = AnnotationDocument(
            pixelSize: CGSize(width: 100, height: 80), scale: 1, backdrop: Backdrop(padding: 0, balanced: true, shadow: 0)
        )
        for reversed in [false, true] {
            var bitmap = Bitmap(width: 100, height: 80, colorSpace: space)
            for y in 0..<80 {
                for x in 0..<100 {
                    let gray: UInt8 = (x < 50) != reversed ? 15 : 20
                    let value: UInt8 = x == 20 && y == 20 ? 30 : gray
                    let offset = y * bitmap.rowBytes + x * 4
                    bitmap.bytes[offset] = 255
                    for channel in 1...3 { bitmap.bytes[offset + channel] = value }
                }
            }
            let image = try #require(bitmap.makeImage())
            let edges = EdgeAnalysis.of(image, canvas: document.canvas)
            let shade = 15.0 / 255
            #expect(edges.edgeColor == RGBA(red: shade, green: shade, blue: shade))
            #expect(edges.content == CGRect(x: 20, y: 20, width: 1, height: 1))
            let preview = try #require(document.backdropLayout(edges: edges))
            #expect(preview.matte == edges.edgeColor)
            #expect(preview.output.size == CGSize(width: 159, height: 119))
            let export = try #require(AnnotationRenderer.flatten(document, base: image))
            #expect(CGSize(width: export.width, height: export.height) == preview.output.size)
        }
    }

    @Test func aFallbackCanvasColorDoesNotEnableInsetOrBalance() throws {
        var document = AnnotationDocument(pixelSize: CGSize(width: 100, height: 80), scale: 1, backdrop: Backdrop(padding: 0, inset: 0.1, balanced: true))
        document.canvas = CGRect(x: -10, y: 0, width: 110, height: 80)
        let edges = EdgeAnalysis(opaque: true, edgeColor: nil, content: CGRect(x: 20, y: 20, width: 1, height: 1), canvasColor: .blue)
        let layout = try #require(document.backdropLayout(edges: edges))
        #expect(layout.matte == .blue)
        #expect(layout.card == document.canvas)
    }

    @Test func colorAndCornerProbesRespectAlphaAndImageBounds() throws {
        var bitmap = Bitmap(width: 3, height: 1, colorSpace: space)
        bitmap.bytes = [255, 255, 0, 0, 128, 0, 128, 0, 0, 0, 0, 0]
        let image = try #require(bitmap.makeImage())
        #expect(PixelProbe.color(at: .zero, in: image) == RGBA(red: 1, green: 0, blue: 0))
        #expect(PixelProbe.color(at: CGPoint(x: 1.9, y: 0), in: image) == RGBA(red: 0, green: 1, blue: 0))
        #expect(PixelProbe.color(at: CGPoint(x: 2, y: 0), in: image) == nil)
        #expect(PixelProbe.color(at: CGPoint(x: -0.1, y: 0), in: image) == nil)
        #expect(PixelProbe.color(at: CGPoint(x: 3, y: 0), in: image) == nil)
        #expect(!PixelProbe.hasOpaqueCorners(image))
        #expect(PixelProbe.hasOpaqueCorners(makeBase(width: 40, height: 40)))
    }

    @Test func lineWidthsIgnoreTrailingWhitespaceAndRespectWrapping() {
        func layout(_ text: String, width: CGFloat? = nil) -> TextLayout {
            TextLayout(TextBlock(origin: .zero, string: text, width: width), scale: 1)
        }
        #expect(layout("").textSize.width == 1)
        let multiple = layout("A\nWide line     \n")
        #expect(multiple.lines.count == 3 && multiple.textSize.width == layout("Wide line").textSize.width)
        let wrapped = layout("Wide line with several words", width: 40)
        #expect(wrapped.lines.count > 1 && wrapped.textSize.width == 40)
    }
}
