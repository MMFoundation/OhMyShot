import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSAnnotate

@MainActor
struct ColorAdjustmentsTests {
    private static func solidRed(width: Int = 40, height: Int = 30) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(colorSpace: space, components: [0.85, 0.2, 0.15, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(ctx.makeImage())
    }

    @Test func projectUsesVersionFiveOnlyWhenAdjustmentsAreActiveAndRoundTrips() throws {
        let image = try Self.solidRed()
        var doc = AnnotationDocument(pixelSize: CGSize(width: 40, height: 30), scale: 1)
        #expect(doc.isEmpty)
        #expect(AnnotationProject.version(for: doc) == 1)

        doc.adjustments = MediaColorAdjustments(isColorEnabled: true, brightness: 70, filter: .sepia, filterStrength: 80)
        #expect(!doc.isEmpty)
        #expect(AnnotationProject.version(for: doc) == 5)

        let data = try AnnotationProject(capture: image, document: doc).data()
        let restored = try AnnotationProject.read(data)
        #expect(restored.document.adjustments == doc.adjustments)
    }

    @Test func sessionAdjustmentsUndoCoalesceAndRevert() throws {
        let image = try Self.solidRed()
        let scratch = ScratchDefaults()
        let session = AnnotationSession(image: image, scale: 1, defaults: scratch.make())
        #expect(session.picture === image)
        var histories = 0
        session.observe { event in if event == .history { histories += 1 } }

        session.beginLiveChange()
        session.changeAdjustments("Brightness") {
            $0.isColorEnabled = true
            $0.brightness = 65
        }
        #expect(histories == 0)
        session.changeAdjustments("Brightness") {
            $0.isColorEnabled = true
            $0.brightness = 80
        }
        #expect(histories == 0)
        session.endLiveChange(actionName: "Brightness")
        #expect(histories == 1)

        #expect(session.document.adjustments?.brightness == 80)
        #expect(session.picture !== image)
        #expect(session.canRevertToOriginal)

        // Single undo returns all the way to neutral.
        session.undoManager.undo()
        #expect(session.document.adjustments == nil)
        #expect(session.picture === image)

        // Redo restores the adjustment; revert clears it back.
        session.undoManager.redo()
        #expect(session.document.adjustments?.brightness == 80)
        session.revertToOriginal()
        #expect(session.document.adjustments == nil)
        #expect(session.document.isEmpty)
    }

    @Test func flattenedImageIncludesColorAdjustments() throws {
        let image = try Self.solidRed()
        var doc = AnnotationDocument(pixelSize: CGSize(width: 40, height: 30), scale: 1)
        doc.adjustments = MediaColorAdjustments(filter: .mono, filterStrength: 100)
        let flattened = try #require(AnnotationRenderer.flatten(doc, base: image))

        try #require(flattened.width == 40 && flattened.height == 30)
        let pixel = Pixels(flattened)[20, 14]
        #expect(pixel.a == 255 && (32...223).contains(pixel.r))
        #expect(abs(pixel.r - pixel.g) <= 3)
        #expect(abs(pixel.g - pixel.b) <= 3)
    }
}
