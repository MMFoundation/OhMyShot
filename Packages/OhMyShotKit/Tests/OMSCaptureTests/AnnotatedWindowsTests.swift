import AppKit
import Foundation
import Testing
@testable import OMSCapture
@testable import OMSCore

#if DEBUG
/// In-place Mark Up begun from windows (a window clicked or taken with Return, or windows chosen with Shift) is handed
/// the windows with the area, their own picture taken from the moment it begins, so what is kept while the area is
/// still theirs is their capture, the marks where the area lies in it.
@MainActor
struct AnnotatedWindowsTests: OverlayControllerTestSupport {
    private let frame = CGRect(x: 100_150, y: 220, width: 250, height: 180)
    /// Room for a window's shadow, in points: more below it than above, as macOS draws it.
    private let shadow = NSEdgeInsets(top: 16, left: 24, bottom: 32, right: 24)

    /// A window's picture as a capture of it takes it: clear all round, the window opaque green with 10 pt corners
    /// rounded off, inside `padding` of clear room where its shadow is. Its place on screen is `picture.frame`.
    private func windowPicture(_ window: CGRect, padding: NSEdgeInsets, scale: CGFloat) throws -> CapturedFrame {
        let pictureFrame = CGRect(
            x: window.minX - padding.left, y: window.minY - padding.bottom,
            width: window.width + padding.left + padding.right, height: window.height + padding.top + padding.bottom
        )
        let context = try #require(CGContext(
            data: nil, width: Int(pictureFrame.width * scale), height: Int(pictureFrame.height * scale), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let body = CGRect(x: padding.left * scale, y: padding.bottom * scale, width: window.width * scale, height: window.height * scale)
        context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        context.addPath(CGPath(roundedRect: body, cornerWidth: 10 * scale, cornerHeight: 10 * scale, transform: nil))
        context.fillPath()
        return CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: Self.displayA.id, frame: pictureFrame)
    }

    private func snapshot(of target: WindowTarget, _ picture: CapturedFrame, scale: CGFloat, sessionID: UUID = UUID()) -> WindowSnapshot {
        let window = CapturedFrame(image: picture.image, hdrImage: nil, displayID: picture.displayID, frame: target.frame)
        return WindowSnapshot(
            sessionID: sessionID, target: target, frame: window, pictureFrame: picture.frame, pixelsPerPoint: scale, capturedAt: Date()
        )
    }

    private func windows(_ snapshots: [WindowSnapshot]?, targets: [WindowTarget]) -> AnnotatedWindows {
        AnnotatedWindows(targets: targets, layout: Self.layout, snapshots: Task { snapshots })
    }

    /// The session's window pixels: each window's picture, from `pictures` by its id.
    private func inject(_ pictures: [CGWindowID: CapturedFrame], into controller: OverlayController) {
        controller.injectWindowSnapshots { sessionID, target in
            guard let picture = pictures[target.id] else { throw CaptureError.windowNotFound(target.id) }
            return snapshot(of: target, picture, scale: 2, sessionID: sessionID)
        }
    }

    /// All-In-One over a screen held still, so marking up starts at once rather than once a frame has come.
    private func beginAllInOne(
        _ controller: OverlayController, marksUp: Bool, windows: [WindowTarget],
        annotated: @escaping (OverlayController.AnnotationRequest) -> Void
    ) throws -> OverlayView {
        controller.freezesScreen = false
        controller.onAnnotate = annotated
        controller.begin(options: .init(allInOne: .init(marksUpChosenArea: marksUp))) { _ in }
        controller.injectHoverWindows(windows)
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        view.show(try Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 1), frozen: true)
        return view
    }

    private func click(_ view: OverlayView, on controller: OverlayController, at point: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        controller.overlayView(view, didMovePointerTo: point)
        controller.overlayView(view, didPressAt: point)
        controller.overlayView(view, didReleaseWith: modifiers)
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        let sample = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setBlendMode(.copy)
        context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        return Array(UnsafeBufferPointer(start: bytes, count: 4))
    }

    // MARK: Where the marks go

    /// The area lies in the window's picture past the room its shadow takes above and to the left, in the picture's own
    /// pixels: twice the points on a Retina display.
    @Test(arguments: [(false, 1), (true, 1), (false, 2), (true, 2)] as [(Bool, CGFloat)])
    func theAreaLiesInThePicturePastItsShadow(withShadow: Bool, scale: CGFloat) async throws {
        let padding = withShadow ? shadow : NSEdgeInsets()
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: "Window")
        let picture = try windowPicture(frame, padding: padding, scale: scale)
        let kept = try #require(await windows([snapshot(of: target, picture, scale: scale)], targets: [target]).picture())

        #expect(kept.frame.image === picture.image)
        #expect(kept.frame.frame == frame)
        #expect(kept.pictureFrame == picture.frame)
        #expect(kept.pixelsPerPoint == scale)
        // Past the shadow to its left and above it, which is y down in the picture.
        let (left, top): (CGFloat, CGFloat) = withShadow ? (24, 16) : (0, 0)
        #expect(kept.pixels(of: frame) == CGRect(x: left * scale, y: top * scale, width: 250 * scale, height: 180 * scale))
        // A part of it, as a window partly off its display leaves to mark up, lies where that part of the window is: the
        // lower 100 pt are 80 pt down from its top.
        let part = CGRect(x: frame.minX + 50, y: frame.minY, width: 200, height: 100)
        #expect(kept.pixels(of: part) == CGRect(x: (left + 50) * scale, y: (top + 80) * scale, width: 200 * scale, height: 100 * scale))
    }

    /// Windows chosen together are put together as a capture of them puts them, each with its shadow on a clear canvas:
    /// the area marked up is where both lie in it, and between them it is clear.
    @Test func windowsChosenTogetherArePutTogetherClearBetweenThem() async throws {
        let first = WindowTarget(id: 71, frame: frame, ownerName: "First", title: nil)
        let second = WindowTarget(id: 72, frame: frame.offsetBy(dx: 400, dy: 0), ownerName: "Second", title: nil)
        let snapshots = try [first, second].map { snapshot(of: $0, try windowPicture($0.frame, padding: shadow, scale: 2), scale: 2) }
        let kept = try #require(await windows(snapshots, targets: [first, second]).picture())

        let union = first.frame.union(second.frame)
        #expect(kept.pictureFrame == CGRect(x: union.minX - 24, y: union.minY - 32, width: union.width + 48, height: union.height + 48))
        #expect(kept.frame.image.width == Int(kept.pictureFrame.width * 2) && kept.frame.image.height == Int(kept.pictureFrame.height * 2))
        #expect(kept.pixels(of: union) == CGRect(x: 48, y: 32, width: union.width * 2, height: union.height * 2))
        // Between the windows, past both shadows, and at a window's rounded corner, nothing is drawn.
        let gap = kept.pixels(of: CGRect(x: frame.maxX + 100, y: frame.midY, width: 1, height: 1))
        #expect(try pixel(kept.frame.image, Int(gap.minX), Int(gap.minY))[3] == 0)
        #expect(try pixel(kept.frame.image, 48, 32)[3] == 0)
        #expect(try pixel(kept.frame.image, 48 + 40, 32 + 40) == [0, 255, 0, 255])
    }

    @Test func withoutTheirPicturesTheAreaIsKept() async {
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        #expect(await windows(nil, targets: [target]).picture() == nil)
        #expect(await windows([], targets: [target]).picture() == nil)
    }

    // MARK: Which areas are windows

    /// Go straight to Mark Up: a window clicked is marked up in place with its own picture, its shadow and clear corners
    /// and all, the area where it lies in it.
    @Test func aWindowMarkedUpAtOnceComesWithItsOwnPicture() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: "Window")
        let view = try beginAllInOne(controller, marksUp: true, windows: [target]) { annotated.append($0) }
        let picture = try windowPicture(frame, padding: shadow, scale: 2)
        inject([target.id: picture], into: controller)

        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))

        let request = try #require(annotated.first)
        #expect(request.area == frame)
        let windows = try #require(request.windows)
        #expect(windows.targets == [target])
        let kept = try #require(await windows.picture())
        #expect(kept.frame.image === picture.image)
        #expect(kept.pixels(of: request.area) == CGRect(x: 48, y: 32, width: 500, height: 360))
    }

    @Test func windowsChosenWithShiftAreMarkedUpTogether() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let first = WindowTarget(id: 71, frame: frame, ownerName: "First", title: nil)
        let second = WindowTarget(id: 72, frame: frame.offsetBy(dx: 300, dy: 0), ownerName: "Second", title: nil)
        let view = try beginAllInOne(controller, marksUp: true, windows: [first, second]) { annotated.append($0) }
        inject([
            first.id: try windowPicture(first.frame, padding: shadow, scale: 2),
            second.id: try windowPicture(second.frame, padding: shadow, scale: 2),
        ], into: controller)

        click(view, on: controller, at: CGPoint(x: first.frame.midX, y: first.frame.midY), modifiers: [.shift])
        click(view, on: controller, at: CGPoint(x: second.frame.midX, y: second.frame.midY))

        let request = try #require(annotated.first)
        let windows = try #require(request.windows)
        // The first chosen first: what is kept is named after it.
        #expect(windows.targets == [first, second])
        let kept = try #require(await windows.picture())
        #expect(kept.frame.frame == first.frame.union(second.frame))
        #expect(kept.pixels(of: request.area).origin == CGPoint(x: 48, y: 32))
    }

    @Test func anAreaDraggedOutComesWithNoWindows() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        let view = try beginAllInOne(controller, marksUp: true, windows: [target]) { annotated.append($0) }
        inject([target.id: try windowPicture(frame, padding: shadow, scale: 2)], into: controller)

        controller.overlayView(view, didMovePointerTo: CGPoint(x: 100_200, y: 200))
        controller.overlayView(view, didPressAt: CGPoint(x: 100_200, y: 200))
        controller.overlayView(view, didDragTo: CGPoint(x: 100_420, y: 380), modifiers: [])
        controller.overlayView(view, didReleaseWith: [])

        let request = try #require(annotated.first)
        #expect(request.windows == nil)
    }

    /// Mark Up on the bar takes the window the frame was opened on while the frame is as the click framed it; moved or
    /// resized there first, it is an area of the screen like any other.
    @Test(arguments: [false, true])
    func markUpOnTheBarTakesTheFramedWindowUntilTheFrameIsAdjusted(adjusted: Bool) async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        let view = try beginAllInOne(controller, marksUp: false, windows: [target]) { annotated.append($0) }
        inject([target.id: try windowPicture(frame, padding: shadow, scale: 2)], into: controller)
        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))
        let setup = try #require(controller.allInOneSetup)
        if adjusted { _ = setup.debugAct("right") }

        _ = setup.debugAct("e")

        let request = try #require(annotated.first)
        if adjusted {
            #expect(request.windows == nil)
        } else {
            #expect(request.windows?.targets == [target])
            #expect(await request.windows?.picture() != nil)
        }
    }

    /// Annotate Area: a window chosen (Space, then a click or Return) is marked up with its own picture too, taken as
    /// Capture Window takes one, with its shadow while Settings keep it.
    @Test func annotateAreaTakesTheWindowChosen() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        controller.injectHoverWindows([target])
        controller.onAnnotate = { annotated.append($0) }
        controller.begin(
            mode: .window, purpose: .annotate, options: .init(windowSelectionSnapshots: .init(shadow: true, showsCursor: false))
        ) { _ in }
        let picture = try windowPicture(frame, padding: shadow, scale: 2)
        inject([target.id: picture], into: controller)
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        view.show(try Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 1), frozen: true)

        controller.overlayView(view, didSelectWindow: target, modifiers: [])

        let request = try #require(annotated.first)
        #expect(request.area == frame)
        #expect(request.windows?.targets == [target])
        #expect(await request.windows?.picture()?.frame.image === picture.image)
    }

    /// A session that takes no window pictures (none asked for, no window pixels of its own) hands over none.
    @Test func aSessionWithoutWindowPicturesHandsOverNone() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        controller.injectHoverWindows([target])
        controller.onAnnotate = { annotated.append($0) }
        controller.begin(mode: .window, purpose: .annotate) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        view.show(try Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 1), frozen: true)

        controller.overlayView(view, didSelectWindow: target, modifiers: [])

        let request = try #require(annotated.first)
        #expect(request.area == frame)
        #expect(request.windows == nil)
    }

    /// The pictures still being taken go on only for marks kept: thrown away (Escape, Cancel), they are let go.
    @Test(arguments: [false, true])
    func thePicturesGoOnOnlyForMarksKept(kept: Bool) async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        let view = try beginAllInOne(controller, marksUp: true, windows: [target]) { annotated.append($0) }
        let picture = try windowPicture(frame, padding: shadow, scale: 2)
        var waiting: CheckedContinuation<Void, Never>?
        controller.injectWindowSnapshots { sessionID, target in
            await withCheckedContinuation { waiting = $0 }
            return snapshot(of: target, picture, scale: 2, sessionID: sessionID)
        }
        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))
        let windows = try #require(annotated.first?.windows)

        if kept { controller.finishAnnotation() } else { controller.cancel() }
        waiting?.resume()

        #expect(windows.snapshots.isCancelled == !kept)
        if !kept { #expect(await windows.picture() == nil) }
    }
}
#endif
