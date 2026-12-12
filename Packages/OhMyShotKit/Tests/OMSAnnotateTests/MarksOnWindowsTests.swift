import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSAnnotate

/// Marks drawn in place over windows, kept on the windows' own picture: moved past the room their shadow takes to where
/// the area marked up lies in it, grown with a sharper picture, and drawn over it without filling its clear corners.
struct MarksOnWindowsTests {
    /// The room a window's shadow takes in its picture at 2×, in pixels: 24 pt to each side, 16 above, 32 below.
    private let room = (left: 48, top: 32, right: 48, bottom: 64)

    /// What in-place annotation hands over for a 250 × 180 pt window at `scale`: its pixels, with a 4 pt red frame at
    /// (10, 10) pt and a black redaction at (100, 60) pt drawn on it.
    private func marked(scale: CGFloat = 2) -> AnnotationDocument {
        let frame = Annotation(
            shape: .rectangle(Box(rect: CGRect(x: 10 * scale, y: 10 * scale, width: 40 * scale, height: 30 * scale))), style: Style(shadow: false)
        )
        let redaction = Annotation(
            shape: .redaction(Redaction(rect: CGRect(x: 100 * scale, y: 60 * scale, width: 50 * scale, height: 40 * scale))),
            style: Style(color: .black, shadow: false)
        )
        return AnnotationDocument(pixelSize: CGSize(width: 250 * scale, height: 180 * scale), scale: scale, items: [frame, redaction])
    }

    /// The window's picture at 2× as a capture of it takes it: clear all round, the window opaque green with its corners
    /// rounded off, inside the room for its shadow.
    private func windowPicture() throws -> CGImage {
        let width = room.left + 500 + room.right, height = room.top + 360 + room.bottom
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // y up: the room below the window is at the bottom of the context.
        let body = CGRect(x: room.left, y: room.bottom, width: 500, height: 360)
        context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        context.addPath(CGPath(roundedRect: body, cornerWidth: 20, cornerHeight: 20, transform: nil))
        context.fillPath()
        return try #require(context.makeImage())
    }

    private func rects(_ document: AnnotationDocument) -> [CGRect] {
        document.items.compactMap { item in
            switch item.shape {
            case .rectangle(let box): box.rect
            case .redaction(let redaction): redaction.rect
            default: nil
            }
        }
    }

    /// Without a shadow the window's picture is the area itself; with one, the marks move past the room it takes above
    /// and to the left, and are no larger: the picture is at the scale they were drawn at.
    @Test(arguments: [false, true])
    func marksGoWhereTheAreaLiesInTheWindowsPicture(withShadow: Bool) {
        let marks = marked()
        let origin = withShadow ? CGPoint(x: room.left, y: room.top) : .zero
        let size = withShadow ? CGSize(width: room.left + 500 + room.right, height: room.top + 360 + room.bottom) : CGSize(width: 500, height: 360)

        let placed = marks.placed(onto: size, scale: 2, at: origin)

        #expect(placed.pixelSize == size)
        #expect(placed.canvas == CGRect(origin: .zero, size: size))
        #expect(placed.scale == 2)
        #expect(placed.backdrop == nil)
        #expect(rects(placed) == rects(marks).map { $0.offsetBy(dx: origin.x, dy: origin.y) })
        #expect(placed.items.map(\.id) == marks.items.map(\.id))
        #expect(placed.items.map(\.style) == marks.items.map(\.style))
    }

    /// Windows from a sharper display than the one marked up on make a sharper picture: the marks grow with it, as
    /// resizing a picture carries them, and keep their sizes in points, which its scale draws twice as wide.
    @Test func marksDrawnOnAPlainerScreenGrowWithASharperPicture() {
        let marks = marked(scale: 1)

        let placed = marks.placed(onto: CGSize(width: 596, height: 456), scale: 2, at: CGPoint(x: room.left, y: room.top))

        #expect(placed.scale == 2)
        #expect(rects(placed) == [
            CGRect(x: 48 + 20, y: 32 + 20, width: 80, height: 60),
            CGRect(x: 48 + 200, y: 32 + 120, width: 100, height: 80),
        ])
        #expect(placed.items.map(\.style.lineWidth) == [4, 4])
    }

    /// Rendered as a capture is kept, the marks are drawn over the window while its rounded-off corners and the room
    /// for its shadow stay clear. A mark reaching past the window's edge is kept whole over that room, as marks are over
    /// a background, rather than cut where the window ends.
    @Test func theWindowsClearCornersStayClearUnderItsMarks() async throws {
        let window = try windowPicture()
        var marks = marked()
        marks.items.append(Annotation(
            shape: .redaction(Redaction(rect: CGRect(x: 480, y: 300, width: 40, height: 20))), style: Style(color: .black, shadow: false)
        ))
        let placed = marks.placed(onto: CGSize(width: window.width, height: window.height), scale: 2, at: CGPoint(x: room.left, y: room.top))

        let shown = try #require(await CaptureRendition.render(marks: placed, adding: nil, to: window))

        let pixels = Pixels(shown.image)
        #expect(shown.image.width == window.width && shown.image.height == window.height)
        // The window's top-left corner, rounded off, and the room for its shadow.
        #expect(pixels[room.left + 1, room.top + 1].a == 0)
        #expect(pixels[10, 10].a == 0)
        #expect(pixels[window.width - 10, window.height - 10].a == 0)
        // The window, and the redaction drawn on it, past the room above and to its left.
        #expect(pixels[room.left + 400, room.top + 300] == (0, 255, 0, 255))
        #expect(pixels[room.left + 250, room.top + 160] == (0, 0, 0, 255))
        // The mark reaching 20 px past the window's right edge.
        #expect(pixels[room.left + 510, room.top + 310] == (0, 0, 0, 255))
    }

    /// A lens keeps its size in points on the windows' picture, whatever its scale: the smallest lens, drawn on a Retina
    /// display and kept on a plainer picture, shrinks with it, rather than doubling to the smallest the Retina one takes.
    @Test(arguments: [(2, 1), (1, 2), (2, 2)] as [(CGFloat, CGFloat)])
    func aLensKeepsItsSizeInPointsOnThePicture(drawnAt: CGFloat, keptAt: CGFloat) throws {
        let lens = Annotation(shape: .magnifier(Magnifier(
            source: CGPoint(x: 40 * drawnAt, y: 40 * drawnAt), center: CGPoint(x: 120 * drawnAt, y: 60 * drawnAt),
            radius: Magnifier.smallestRadius * drawnAt
        )), style: Style())
        let marks = AnnotationDocument(pixelSize: CGSize(width: 250 * drawnAt, height: 180 * drawnAt), scale: drawnAt, items: [lens])

        let placed = marks.placed(onto: CGSize(width: 250 * keptAt, height: 180 * keptAt), scale: keptAt, at: .zero)

        guard case .magnifier(let kept) = placed.items.first?.shape else {
            Issue.record("Not a magnifier")
            return
        }
        #expect(kept.radius == Magnifier.smallestRadius * keptAt)
        #expect(kept.center == CGPoint(x: 120 * keptAt, y: 60 * keptAt))
    }
}
