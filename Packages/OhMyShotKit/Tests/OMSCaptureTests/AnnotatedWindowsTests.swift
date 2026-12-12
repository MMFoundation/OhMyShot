import AppKit
import Foundation
import Testing
@testable import OMSCapture
@testable import OMSCore

#if DEBUG
/// In-place Mark Up begun from windows (a window clicked or taken with Return, or windows chosen with Shift) is handed
/// the windows with the area, their own picture taken before it begins and shown where they lie, so what is kept while
/// the area is still theirs is their capture, the marks where the area lies in it, over the pixels they were drawn on.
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

    /// `target`'s picture, of the window at `place` when it was taken (where it was chosen unless given), or cut from
    /// the frozen screen as a window that could not be taken is.
    private func snapshot(
        of target: WindowTarget, _ picture: CapturedFrame, scale: CGFloat, sessionID: UUID = UUID(), at place: CGRect? = nil,
        cut: Bool = false
    ) -> WindowSnapshot {
        let window = CapturedFrame(image: picture.image, hdrImage: nil, displayID: picture.displayID, frame: place ?? target.frame)
        return WindowSnapshot(
            sessionID: sessionID, target: target, frame: window, pictureFrame: picture.frame, pixelsPerPoint: scale, capturedAt: Date(),
            isFrozenDisplayCrop: cut
        )
    }

    private func windows(_ snapshots: [WindowSnapshot], targets: [WindowTarget]) throws -> AnnotatedWindows {
        try #require(AnnotatedWindows(targets: targets, layout: Self.layout, snapshots: snapshots))
    }

    /// A press or drag of the mouse at `point` (global points) over `view`, as the system hands it over.
    private func mouse(_ type: NSEvent.EventType, at point: CGPoint, on view: OverlayView) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: CGPoint(x: point.x - view.display.frame.minX, y: point.y - view.display.frame.minY),
            modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1
        ))
    }

    /// The marking up begun, once the windows' pictures it waits for have come.
    private func begun(
        _ annotated: () -> [OverlayController.AnnotationRequest]
    ) async throws -> OverlayController.AnnotationRequest {
        try await waitUntil(1000, interval: .milliseconds(10)) { !annotated().isEmpty }
        return try #require(annotated().first)
    }

    /// The pixel of `frame` at `point` (global points, y up).
    private func pixel(_ frame: CapturedFrame, at point: CGPoint) throws -> [UInt8] {
        let scale = frame.pixelsPerPoint
        return try pixel(frame.image, Int((point.x - frame.frame.minX) * scale), Int((frame.frame.maxY - point.y) * scale))
    }

    /// The session's window pixels: each window's picture, from `pictures` by its id.
    private func inject(_ pictures: [CGWindowID: CapturedFrame], into controller: OverlayController) {
        controller.injectWindowSnapshots { sessionID, target in
            guard let picture = pictures[target.id] else { throw CaptureError.windowNotFound(target.id) }
            return snapshot(of: target, picture, scale: 2, sessionID: sessionID)
        }
    }

    /// All-In-One over a screen held still (blue), once the session's own frame has come, so marking up starts over it at
    /// once rather than once a frame has come, and nothing comes after it.
    private func beginAllInOne(
        _ controller: OverlayController, marksUp: Bool, windows: [WindowTarget],
        annotated: @escaping (OverlayController.AnnotationRequest) -> Void
    ) async throws -> OverlayView {
        controller.freezesScreen = false
        controller.onAnnotate = annotated
        let (frames, presented) = AsyncStream<CGDirectDisplayID>.makeStream()
        controller.injectedFramePresented = { presented.yield($0) }
        controller.begin(options: .init(allInOne: .init(marksUpChosenArea: marksUp))) { _ in }
        controller.injectHoverWindows(windows)
        // A whole run of tests holds the main actor long past the second marking up waits for the pictures.
        controller.annotatedWindowsDeadline = .seconds(60)
        for await display in frames where display == Self.displayA.id { break }
        controller.injectedFramePresented = nil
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
        let annotated = try windows([snapshot(of: target, picture, scale: scale)], targets: [target])
        let kept = try #require(await annotated.picture())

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
        let annotated = try windows(snapshots, targets: [first, second])
        let kept = try #require(await annotated.picture())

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

    /// Only the windows' own pictures, of them where they were chosen, are kept: a point either way is where the window
    /// is, as the system rounds its frame; one moved or resized further, a picture cut from the frozen screen (its window
    /// couldn't be taken), or none at all leaves the area to be marked up alone.
    @Test func onlyTheWindowsOwnPicturesWhereTheyWereChosenAreKept() throws {
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        let picture = try windowPicture(frame, padding: shadow, scale: 2)
        func kept(_ snapshots: [WindowSnapshot]) -> Bool {
            AnnotatedWindows(targets: [target], layout: Self.layout, snapshots: snapshots) != nil
        }

        #expect(kept([snapshot(of: target, picture, scale: 2)]))
        #expect(kept([snapshot(of: target, picture, scale: 2, at: frame.offsetBy(dx: 1, dy: -1))]))
        #expect(!kept([snapshot(of: target, picture, scale: 2, at: frame.offsetBy(dx: 2, dy: 0))]))
        #expect(!kept([snapshot(of: target, picture, scale: 2, at: frame.insetBy(dx: 0, dy: 5))]))
        #expect(!kept([snapshot(of: target, picture, scale: 2, cut: true)]))
        #expect(!kept([]))
    }

    // MARK: Which areas are windows

    /// Go straight to Mark Up: a window clicked is marked up in place with its own picture, its shadow and clear corners
    /// and all, the area where it lies in it.
    @Test func aWindowMarkedUpAtOnceComesWithItsOwnPicture() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: "Window")
        let view = try await beginAllInOne(controller, marksUp: true, windows: [target]) { annotated.append($0) }
        let picture = try windowPicture(frame, padding: shadow, scale: 2)
        inject([target.id: picture], into: controller)

        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))

        let request = try await begun { annotated }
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
        let view = try await beginAllInOne(controller, marksUp: true, windows: [first, second]) { annotated.append($0) }
        inject([
            first.id: try windowPicture(first.frame, padding: shadow, scale: 2),
            second.id: try windowPicture(second.frame, padding: shadow, scale: 2),
        ], into: controller)

        click(view, on: controller, at: CGPoint(x: first.frame.midX, y: first.frame.midY), modifiers: [.shift])
        click(view, on: controller, at: CGPoint(x: second.frame.midX, y: second.frame.midY))

        let request = try await begun { annotated }
        let windows = try #require(request.windows)
        // The first chosen first: what is kept is named after it.
        #expect(windows.targets == [first, second])
        let kept = try #require(await windows.picture())
        #expect(kept.frame.frame == first.frame.union(second.frame))
        #expect(kept.pixels(of: request.area).origin == CGPoint(x: 48, y: 32))
    }

    @Test func anAreaDraggedOutComesWithNoWindows() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        let view = try await beginAllInOne(controller, marksUp: true, windows: [target]) { annotated.append($0) }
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
        let view = try await beginAllInOne(controller, marksUp: false, windows: [target]) { annotated.append($0) }
        inject([target.id: try windowPicture(frame, padding: shadow, scale: 2)], into: controller)
        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))
        let setup = try #require(controller.allInOneSetup)
        if adjusted { _ = setup.debugAct("right") }

        _ = setup.debugAct("e")

        let request = try await begun { annotated }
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
        controller.annotatedWindowsDeadline = .seconds(60)
        let picture = try windowPicture(frame, padding: shadow, scale: 2)
        inject([target.id: picture], into: controller)
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        view.show(try Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 1), frozen: true)

        controller.overlayView(view, didSelectWindow: target, modifiers: [])

        let request = try await begun { annotated }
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

    // MARK: What the marks are drawn over

    /// The window's picture, taken at another moment than the screen was (a hover's, or after the screen was frozen),
    /// is what marking up shows where the window lies: the marks are drawn over the pixels kept with them, never over a
    /// screen the window has changed on since. Its clear corners show the screen behind, and past the window it is the
    /// screen as it was.
    @Test func markingUpShowsTheWindowsOwnPictureWhereItLies() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: "Window")
        let view = try await beginAllInOne(controller, marksUp: true, windows: [target]) { annotated.append($0) }
        let picture = try windowPicture(frame, padding: shadow, scale: 2)
        inject([target.id: picture], into: controller)

        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))

        let request = try await begun { annotated }
        let green: [UInt8] = [0, 255, 0, 255]
        let screen: [UInt8] = [0, 0, 255, 255]
        #expect(try pixel(request.frame, at: CGPoint(x: frame.midX, y: frame.midY)) == green)
        #expect(try pixel(request.frame, at: CGPoint(x: frame.minX + 1, y: frame.maxY - 1)) == screen)
        #expect(try pixel(request.frame, at: CGPoint(x: frame.minX - 10, y: frame.midY)) == screen)
        // The overlay shows what the marks are drawn over, and the window's own picture is what is kept.
        #expect(view.frame()?.image === request.frame.image)
        #expect(await request.windows?.picture()?.frame.image === picture.image)
    }

    /// Marking up waits a moment at most for the pictures: past it, the area is marked up alone, over the screen as it
    /// was, and kept as it is.
    @Test func withoutThePicturesInTimeTheAreaIsMarkedUpAlone() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        let view = try await beginAllInOne(controller, marksUp: true, windows: [target]) { annotated.append($0) }
        let picture = try windowPicture(frame, padding: shadow, scale: 2)
        var waiting: CheckedContinuation<Void, Never>?
        defer { waiting?.resume() }
        controller.injectWindowSnapshots { sessionID, target in
            await withCheckedContinuation { waiting = $0 }
            return snapshot(of: target, picture, scale: 2, sessionID: sessionID)
        }
        controller.annotatedWindowsDeadline = .milliseconds(50)

        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))
        #expect(annotated.isEmpty)

        let request = try await begun { annotated }
        #expect(request.area == frame)
        #expect(request.windows == nil)
        #expect(try pixel(request.frame, at: CGPoint(x: frame.midX, y: frame.midY)) == [0, 0, 255, 255])
    }

    /// Escape while the pictures are being taken marks nothing up, and lets them go: after a click that marks a window up
    /// at once, and after Mark Up on the bar, whose frame has gone by then.
    @Test(arguments: [false, true])
    func escapeWhileThePicturesAreTakenMarksNothingUp(fromTheBar: Bool) async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        let view = try await beginAllInOne(controller, marksUp: !fromTheBar, windows: [target]) { annotated.append($0) }
        let picture = try windowPicture(frame, padding: shadow, scale: 2)
        var waiting: [CheckedContinuation<Void, Never>] = []
        defer { waiting.forEach { $0.resume() } }
        controller.injectWindowSnapshots { sessionID, target in
            await withCheckedContinuation { waiting.append($0) }
            return snapshot(of: target, picture, scale: 2, sessionID: sessionID)
        }
        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))
        if fromTheBar { _ = try #require(controller.allInOneSetup).debugAct("e") }
        try await waitUntil(1000, interval: .milliseconds(10)) { !waiting.isEmpty }

        view.keyDown(with: try key("\u{1b}", code: 53))
        waiting.forEach { $0.resume() }
        waiting = []
        try await Task.sleep(for: .milliseconds(100))

        #expect(!controller.isActive)
        #expect(annotated.isEmpty)
    }

    /// A drag begun while the pictures are being taken chooses nothing: the display is held for marking up, which then
    /// begins on the window as it was chosen.
    @Test func aDragWhileThePicturesAreTakenChoosesNothing() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        let view = try await beginAllInOne(controller, marksUp: true, windows: [target]) { annotated.append($0) }
        let picture = try windowPicture(frame, padding: shadow, scale: 2)
        var waiting: CheckedContinuation<Void, Never>?
        controller.injectWindowSnapshots { sessionID, target in
            await withCheckedContinuation { waiting = $0 }
            return snapshot(of: target, picture, scale: 2, sessionID: sessionID)
        }
        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))
        try await waitUntil(1000, interval: .milliseconds(10)) { waiting != nil }

        view.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 100_500, y: 100), on: view))
        view.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 100_700, y: 300), on: view))
        #expect(!view.isDraggingSelection)
        #expect(annotated.isEmpty)
        waiting?.resume()

        let request = try await begun { annotated }
        #expect(request.area == frame)
        #expect(request.windows?.targets == [target])
    }

    /// The bars go while the pictures are being taken, as they will once marking up begins: a mode, Screen, or a delay
    /// chosen there meanwhile would set off something else, and marking up would begin after it all the same.
    @Test func theBarsGoWhileThePicturesAreTaken() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        let view = try await beginAllInOne(controller, marksUp: true, windows: [target]) { annotated.append($0) }
        let picture = try windowPicture(frame, padding: shadow, scale: 2)
        var waiting: CheckedContinuation<Void, Never>?
        controller.injectWindowSnapshots { sessionID, target in
            await withCheckedContinuation { waiting = $0 }
            return snapshot(of: target, picture, scale: 2, sessionID: sessionID)
        }
        try #require(!view.toolbar.isHidden)
        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))
        try await waitUntil(1000, interval: .milliseconds(10)) { waiting != nil }

        #expect(view.toolbar.isHidden && view.selfTimerBar.isHidden)
        #expect(annotated.isEmpty)
        waiting?.resume()

        let request = try await begun { annotated }
        #expect(request.windows?.targets == [target])
    }

    /// A window moved since it was chosen, or one whose own picture couldn't be taken (cut from the frozen screen
    /// instead), is marked up as its area, over the screen as it was: alone, or chosen with another window.
    @Test(arguments: [(false, false), (true, false), (false, true)] as [(Bool, Bool)])
    func windowsNotAsChosenAreMarkedUpAsTheirArea(together: Bool, cut: Bool) async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let first = WindowTarget(id: 71, frame: frame, ownerName: "First", title: nil)
        let second = WindowTarget(id: 72, frame: frame.offsetBy(dx: 300, dy: 0), ownerName: "Second", title: nil)
        let view = try await beginAllInOne(controller, marksUp: true, windows: [first, second]) { annotated.append($0) }
        let pictures = try [first, second].map { try windowPicture($0.frame, padding: shadow, scale: 2) }
        controller.injectWindowSnapshots { sessionID, target in
            guard target.id == first.id else { return snapshot(of: target, pictures[1], scale: 2, sessionID: sessionID) }
            // The first window has moved 20 pt to the right since the windows were listed, or couldn't be taken.
            return snapshot(
                of: target, pictures[0], scale: 2, sessionID: sessionID, at: cut ? nil : frame.offsetBy(dx: 20, dy: 0), cut: cut
            )
        }

        if together { click(view, on: controller, at: CGPoint(x: second.frame.midX, y: second.frame.midY), modifiers: [.shift]) }
        click(view, on: controller, at: CGPoint(x: first.frame.midX, y: first.frame.midY))

        let request = try await begun { annotated }
        #expect(request.windows == nil)
        #expect(try pixel(request.frame, at: CGPoint(x: frame.midX, y: frame.midY)) == [0, 0, 255, 255])
    }

    /// Marking up begun anew while the pictures are being taken (another area chosen) is the one marked up: the pictures,
    /// once they come, begin nothing more.
    @Test func markingUpBegunAnewWhileThePicturesAreTakenIsTheOneMarkedUp() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var annotated: [OverlayController.AnnotationRequest] = []
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        let view = try await beginAllInOne(controller, marksUp: true, windows: [target]) { annotated.append($0) }
        let picture = try windowPicture(frame, padding: shadow, scale: 2)
        var waiting: CheckedContinuation<Void, Never>?
        controller.injectWindowSnapshots { sessionID, target in
            await withCheckedContinuation { waiting = $0 }
            return snapshot(of: target, picture, scale: 2, sessionID: sessionID)
        }
        click(view, on: controller, at: CGPoint(x: frame.midX, y: frame.midY))
        try await waitUntil(1000, interval: .milliseconds(10)) { waiting != nil }

        let area = CGRect(x: 100_500, y: 100, width: 200, height: 150)
        controller.startAnnotating(on: Self.displayA.id, area: area)
        waiting?.resume()
        try await Task.sleep(for: .milliseconds(200))

        #expect(annotated.map(\.area) == [area])
        #expect(annotated.first?.windows == nil)
    }
}
#endif
