import CoreGraphics
import Testing
@testable import OMSStudio

struct StudioVideoGeometryTests {
    private let size = CGSize(width: 320, height: 180)

    @Test func quarterTurnRotatesSamplesAndCanvasTogether() throws {
        // The left half of the encoded landscape image becomes the top half on display.
        // Nonstandard offsets must not leave the picture outside the canvas.
        let geometry = try StudioVideoGeometry(
            naturalSize: size, preferredTransform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 15, ty: -12)
        )
        #expect(geometry.displaySize == CGSize(width: 180, height: 320))
        let left = CGRect(x: 0, y: 0, width: 160, height: 180)
        #expect(left.applying(geometry.transform) == CGRect(x: 0, y: 0, width: 180, height: 160))
        #expect(left.applying(geometry.imageTransform) == CGRect(x: 0, y: 160, width: 180, height: 160))
    }

    @Test func unchangedAndMirroredTracksPreserveSize() throws {
        let unchanged = try StudioVideoGeometry(naturalSize: size, preferredTransform: .identity)
        #expect(unchanged.displaySize == size)
        #expect(unchanged.imageTransform.isIdentity)
        let mirrored = try StudioVideoGeometry(naturalSize: size, preferredTransform: CGAffineTransform(scaleX: -1, y: 1))
        #expect(mirrored.displaySize == size)
        #expect(CGPoint(x: 10, y: 25).applying(mirrored.imageTransform) == CGPoint(x: 310, y: 25))
        let flipped = try StudioVideoGeometry(naturalSize: size, preferredTransform: CGAffineTransform(scaleX: 1, y: -1))
        #expect(CGPoint(x: 10, y: 25).applying(flipped.imageTransform) == CGPoint(x: 10, y: 155))
    }

    @Test func invalidTrackDoesNotProduceAnUnusableCanvas() {
        #expect(throws: (any Error).self) {
            try StudioVideoGeometry(naturalSize: .zero, preferredTransform: .identity)
        }
        #expect(throws: (any Error).self) {
            try StudioVideoGeometry(naturalSize: size, preferredTransform: CGAffineTransform(scaleX: 0, y: 1))
        }
    }
}
