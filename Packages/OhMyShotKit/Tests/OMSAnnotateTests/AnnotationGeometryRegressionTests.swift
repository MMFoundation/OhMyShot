import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSAnnotate

@MainActor
struct AnnotationGeometryRegressionTests {
    private func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> Annotation {
        let rect = CGRect(x: x, y: y, width: width, height: height)
        return Annotation(shape: .rectangle(Box(rect: rect, filled: true)), style: Style(shadow: false))
    }

    @Test func bothGuidesReachTheFinalEdges() {
        let fixed = box(200, 40, 100, 60)
        let moving = box(0, 0, 50, 100)
        let document = AnnotationDocument(pixelSize: CGSize(width: 800, height: 600), scale: 1, items: [fixed, moving])
        for y: CGFloat in [37, 43] {
            let snapped = AlignmentSnapping.snap(
                moving, translatedBy: CGSize(width: 203, height: y), in: document, threshold: 4, axisLockedX: false, axisLockedY: false
            )
            #expect(snapped.delta == CGSize(width: 200, height: 40))
            #expect(snapped.guides == [
                .init(start: CGPoint(x: 200, y: 40), end: CGPoint(x: 200, y: 140)),
                .init(start: CGPoint(x: 200, y: 40), end: CGPoint(x: 300, y: 40)),
            ])
        }
    }

    @Test func anAxisLockLeavesTheOtherAxisFreeToTakeTheFirstTiedTarget() {
        let moving = box(204, 43, 30, 30)
        let first = box(200, 40, 100, 60), second = box(208, 40, 100, 60)
        for targets in [[first, second], [second, first]] {
            let document = AnnotationDocument(pixelSize: CGSize(width: 800, height: 600), scale: 1, items: targets)
            let snapped = AlignmentSnapping.snap(moving, translatedBy: .zero, in: document, threshold: 4, axisLockedX: false, axisLockedY: true)
            #expect(snapped.delta == CGSize(width: targets[0].bounds(scale: 1).minX - 204, height: 0))
            #expect(snapped.guides.count == 1)
            let locked = AlignmentSnapping.snap(moving, translatedBy: .zero, in: document, threshold: 4, axisLockedX: true, axisLockedY: true)
            #expect(locked.delta == .zero && locked.guides.isEmpty)
        }
    }

    private func near(_ item: Annotation, _ handle: Handle, _ point: CGPoint) -> Bool {
        guard let actual = item.handles(scale: 1).first(where: { $0.handle == handle })?.point else { return false }
        return hypot(point.x - actual.x, point.y - actual.y) < 0.001
    }

    @Test func crossedSideFollowsThePointerBeyondTheRotatedAnchor() {
        let mark = box(0, 0, 100, 40).rotated(to: .pi / 2)
        let pointer = CGPoint(x: 50, y: -50)
        let moved = mark.moving(.right, to: pointer, constrained: false, scale: 1)
        #expect(near(moved, .left, pointer))
        #expect(near(moved, .right, CGPoint(x: 50, y: -30)))
    }

    @Test func crossedCornersKeepTheOriginalAnchorWithAndWithoutAspectLock() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 40)
        let image = Annotation(shape: .image(PlacedImage(rect: rect, name: "sample.png")), style: Style())
        let ellipse = Annotation(shape: .ellipse(Box(rect: rect)), style: Style(lineWidth: 4))
        for angle: CGFloat in [0, .pi / 7] {
            func turn(_ point: CGPoint) -> CGPoint { Annotation.turn(point, about: rect.middle, by: angle) }
            for mark in [box(0, 0, 100, 40), ellipse, image] {
                for shift in [false, true] {
                    let locked = mark == image ? !shift : shift
                    let turned = mark.rotated(to: angle)
                    let once = turned.moving(.bottomRight, to: turn(CGPoint(x: -50, y: 10)), constrained: shift, scale: 1)
                    #expect(near(once, .topRight, turn(.zero)))
                    #expect(near(once, .bottomLeft, turn(CGPoint(x: -50, y: locked ? 20 : 10))))
                    let twice = turned.moving(.bottomRight, to: turn(CGPoint(x: -50, y: -20)), constrained: shift, scale: 1)
                    #expect(near(twice, .bottomRight, turn(.zero)))
                    #expect(near(twice, .topLeft, turn(CGPoint(x: -50, y: -20))))
                }
            }
        }
    }

    @Test func ovalSpotlightHitTestingFollowsTheVisibleCurve() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 100)
        let oval = Annotation(shape: .spotlight(Spot(rect: rect, oval: true)), style: Style())
        let document = AnnotationDocument(pixelSize: rect.size, scale: 1, items: [oval])
        func hit(_ point: CGPoint, interior: Bool) -> Annotation? {
            document.frontmostItem { $0.contains(point, tolerance: 5, scale: 1, interior: interior) }
        }
        #expect(hit(CGPoint(x: 15, y: 15), interior: false) == oval)
        #expect(hit(CGPoint(x: 1, y: 1), interior: false) == nil)
        #expect(hit(CGPoint(x: 1, y: 1), interior: true) == nil)
        #expect(hit(rect.middle, interior: false) == nil)
        #expect(hit(rect.middle, interior: true) == oval)
        #expect(near(oval, .topLeft, .zero))
        let square = Annotation(shape: .spotlight(Spot(rect: rect)), style: Style())
        #expect(square.contains(CGPoint(x: 1, y: 1), tolerance: 5, scale: 1, interior: false))
    }

    @Test func aCounterTailGrowsAndShrinksTheCanvasWithoutMovingItsSelection() throws {
        let center = CGPoint(x: 50, y: 50)
        let counter = Annotation(shape: .counter(Counter(center: center, value: 1)), style: Style(shadow: true))
        let extended = counter.moving(.tail, to: CGPoint(x: 130, y: 50), constrained: false, scale: 1)
        #expect(extended.bounds(scale: 1) == counter.bounds(scale: 1))
        let document = AnnotationDocument(pixelSize: CGSize(width: 100, height: 100), scale: 1, items: [extended])
        var grown = document.fittingCanvas(holding: [extended.id])
        #expect(grown.canvas == CGRect(x: 0, y: 0, width: 150, height: 100))
        let base = makeBase(width: 100, height: 100)
        let output = try #require(AnnotationRenderer.flatten(grown, base: base))
        #expect(output.width == 150 && output.height == 100)
        grown.items[0] = extended.moving(.tail, to: center, constrained: false, scale: 1)
        #expect(grown.fittingCanvas(holding: [extended.id]).canvas == document.imageBounds)

        let scratch = ScratchDefaults()
        let defaults = scratch.make()
        let session = AnnotationSession(image: base, scale: 1, document: document, defaults: defaults, toolPreferences: EditorToolPreferences(defaults: defaults))
        session.locksCanvas = true
        session.fitCanvas(holding: [extended.id])
        #expect(session.document == document)
    }

    @Test func onlyTouchingACroppedRotatedBubbleRestoresItsTip() {
        let block = TextBlock(origin: CGPoint(x: 40, y: 40), string: "A", fontSize: 12, look: .bubble, tail: CGPoint(x: 50, y: -20))
        let bubble = Annotation(shape: .text(block), style: Style(), rotation: .pi / 4)
        var document = AnnotationDocument(pixelSize: CGSize(width: 120, height: 120), scale: 1, items: [bubble])
        document.canvas = CGRect(x: 10, y: 10, width: 90, height: 90)
        #expect(document.canvas.contains(bubble.bounds(scale: 1)))
        #expect(document.fittingCanvas().canvas == document.canvas)
        #expect(document.fittingCanvas(holding: [bubble.id]).canvas == CGRect(x: 10, y: -40, width: 90, height: 140))
    }

    @Test func pasteCentersOnlyTheOversizedAxisOfANegativeCrop() {
        var document = AnnotationDocument(pixelSize: CGSize(width: 150, height: 100), scale: 1)
        document.canvas = CGRect(x: -100, y: -60, width: 100, height: 80)
        let moved = AnnotationPasteboard.preparedForPaste([box(12, 30, 20, 20), box(132, 30, 20, 20)], into: document, offset: .zero)
        #expect(moved.map { $0.bounds(scale: 1) } == [
            CGRect(x: -120, y: 0, width: 20, height: 20), CGRect(x: 0, y: 0, width: 20, height: 20)
        ])
    }

    @Test func cropCornersHoldTheDiagonalAnchorEvenWhenStartingAtAPoint() {
        for rect in [CGRect(x: 12, y: 25, width: 80, height: 40), CGRect(x: 12, y: 25, width: 0, height: 0)] {
            for (corner, dx, dy): (Handle, CGFloat, CGFloat) in [(.topLeft, -20, -10), (.topRight, 20, -10), (.bottomRight, 20, 10), (.bottomLeft, -20, 10)] {
                let anchor = corner.opposite.point(on: rect)
                let target = CGPoint(x: anchor.x + dx, y: anchor.y)
                let result = CropRatio.resized(rect, dragging: corner, to: target, ratio: 2)
                #expect(corner.opposite.point(on: result) == anchor)
                #expect(corner.point(on: result) == CGPoint(x: anchor.x + dx, y: anchor.y + dy))
            }
        }
    }
}
