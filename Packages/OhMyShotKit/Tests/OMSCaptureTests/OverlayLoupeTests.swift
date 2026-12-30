import AppKit
import OMSCore
import OMSDesign
import Testing
@testable import OMSCapture

#if DEBUG
@MainActor
struct OverlayLoupeTests {
    private let size = CGSize(width: 800, height: 600)

    /// One marked physical pixel in a generated frame, including displays with negative origins.
    private func fixture(
        scale: Int = 2, origin: CGPoint = .zero, point: CGPoint = CGPoint(x: 400, y: 300)
    ) throws -> (display: DisplayInfo, frame: CapturedFrame, global: CGPoint) {
        let width = Int(size.width) * scale, height = Int(size.height) * scale
        let context = try OverlayPanelTestFixtures.filledContext(width: width, height: height)
        let x = Int((point.x * CGFloat(scale)).rounded(.down))
        let y = Int(((size.height - point.y) * CGFloat(scale)).rounded(.down))
        context.setFillColor(CGColor(srgbRed: 18.0 / 255, green: 52.0 / 255, blue: 86.0 / 255, alpha: 1))
        context.fill(CGRect(x: x, y: height - y - 1, width: 1, height: 1))
        let image = try #require(context.makeImage())
        let display = DisplayInfo(
            id: origin.x < 0 ? 1 : 2, name: "Synthetic loupe screen", frame: CGRect(origin: origin, size: size),
            pixelSize: CGSize(width: width, height: height), backingScale: CGFloat(scale), maximumPotentialEDR: 1
        )
        return (
            display, CapturedFrame(image: image, hdrImage: nil, displayID: display.id, frame: display.frame),
            CGPoint(x: origin.x + point.x, y: origin.y + point.y)
        )
    }

    private func firstPress(on display: DisplayInfo, at point: CGPoint) -> SelectionModel {
        var selection = SelectionModel(bounds: display.frame, pixelsPerPoint: display.pixelsPerPoint)
        selection.begin(at: point)
        return selection
    }

    /// Once an area is begun: the lens and its reading gone, the crosshair marking the hidden pointer.
    private func expectLensHidden(_ view: OverlayView, crosshair: Bool = true) {
        #expect(view.debugPointerLayers.crosshair == crosshair)
        #expect(view.debugPointerLayers.loupe == nil)
        #expect(view.debugPointerLayers.colorReading == nil)
    }

    private func contrastFixture(
        colors: [CGColor], scale: Int
    ) throws -> (display: DisplayInfo, frame: CapturedFrame, points: [CGPoint]) {
        let width = Int(size.width) * scale, height = Int(size.height) * scale
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let points = colors.indices.map { CGPoint(x: 100.5 + CGFloat($0) * 80, y: 300.5) }
        for (point, color) in zip(points, colors) {
            let x = Int((point.x * CGFloat(scale)).rounded(.down))
            let y = Int(((size.height - point.y) * CGFloat(scale)).rounded(.down))
            context.setFillColor(color)
            context.fill(CGRect(x: x - 8, y: height - y - 9, width: 17, height: 17))
        }
        let display = DisplayInfo(
            id: 2, name: "Synthetic contrast screen", frame: CGRect(origin: .zero, size: size),
            pixelSize: CGSize(width: width, height: height), backingScale: CGFloat(scale), maximumPotentialEDR: 1
        )
        let image = try #require(context.makeImage())
        return (display, CapturedFrame(image: image, hdrImage: nil, displayID: display.id, frame: display.frame), points)
    }

    @Test func captureAndAnnotationCenterTheLoupeOnTheSelectedPixelAtBothScales() throws {
        for scale in [1, 2] {
            let point = CGPoint(x: 250 + 0.5 / CGFloat(scale), y: 300 + 0.5 / CGFloat(scale))
            let fixture = try fixture(scale: scale, origin: CGPoint(x: -800, y: 100), point: point)
            for purpose in [OverlayController.Purpose.screenshot, .annotate] {
                let view = OverlayView(display: fixture.display)
                defer { view.clear() }
                view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: purpose, captureLoupeStyle: .actualSize)
                view.show(fixture.frame, frozen: true)
                let lens = try #require(view.debugPointerLayers.loupe)
                #expect(lens.midX == point.x && lens.midY == point.y)
                #expect(lens.size == CGSize(width: 75, height: 75))
                #expect(view.color(at: fixture.global)?.hex == "#123456")
                #expect(!view.debugPointerLayers.crosshair, "The lens center marks the target instead of a second crosshair")
                #expect(view.debugPointerLayers.colorReading != nil)
            }
        }
    }

    @Test func screenEdgesClipTheCenteredLensWhileKeepingItsColorReadingOnScreen() throws {
        for scale in [1, 2] {
            let halfPixel = 0.5 / CGFloat(scale)
            for point in [
                CGPoint(x: halfPixel, y: halfPixel), CGPoint(x: halfPixel, y: size.height - halfPixel),
                CGPoint(x: size.width - halfPixel, y: halfPixel),
                CGPoint(x: size.width - halfPixel, y: size.height - halfPixel),
            ] {
                let fixture = try fixture(scale: scale, point: point)
                let view = OverlayView(display: fixture.display)
                defer { view.clear() }
                view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, captureLoupeStyle: .actualSize)
                view.show(fixture.frame, frozen: true)
                let lens = try #require(view.debugPointerLayers.loupe)
                let reading = try #require(view.debugPointerLayers.colorReading)
                #expect(lens.midX == point.x && lens.midY == point.y)
                #expect(!view.bounds.contains(lens), "Keeping the lens on screen must not move it off the target")
                #expect(view.bounds.insetBy(dx: 6, dy: 6).contains(reading))
                #expect(view.color(at: fixture.global)?.hex == "#123456")
            }
        }
    }

    @Test func theCapturePickerKeepsTheOriginalScaleAndStandaloneColorRestoresItsZoom() throws {
        for scale in [1, 2] {
            let fixture = try fixture(scale: scale)
            let view = OverlayView(display: fixture.display)
            defer { view.clear() }
            for purpose in [OverlayController.Purpose.screenshot, .annotate] {
                for size in CaptureLoupeSize.allCases {
                    view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: purpose, captureLoupeStyle: .actualSize, captureLoupeSize: size)
                    view.show(fixture.frame, frozen: true)
                    let image = view.debugLoupeImageGeometry
                    let pixelsAcross = image.contentsRect.width * CGFloat(fixture.frame.image.width)
                    #expect(abs(pixelsAcross / image.frame.width - CGFloat(scale)) < 0.0001,
                            "A picker point must cover exactly one screen point at each display scale")
                    #expect(!image.gridVisible)
                    #expect(view.color(at: fixture.global)?.hex == "#123456")
                }
            }
            view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: .color, captureLoupeStyle: .actualSize)
            view.show(fixture.frame, frozen: true)
            let image = view.debugLoupeImageGeometry
            #expect(abs(image.contentsRect.width * CGFloat(fixture.frame.image.width) - 15) < 0.0001)
            #expect(image.gridVisible)
        }
    }

    @Test func theFirstPressHidesThePickerBeforeTheSelectionHasAnySize() throws {
        let fixture = try fixture()
        for (purpose, allInOne) in [
            (OverlayController.Purpose.screenshot, false), (.screenshot, true), (.annotate, false),
        ] {
            let view = OverlayView(display: fixture.display)
            defer { view.clear() }
            view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: allInOne, purpose: purpose, captureLoupeStyle: .actualSize, allInOne: allInOne)
            view.show(fixture.frame, frozen: true)
            #expect(view.debugPointerLayers.loupe != nil)
            let selection = firstPress(on: fixture.display, at: fixture.global)
            #expect(selection.rect == nil)
            view.show(selection: selection, showsReading: false, isDragging: true)
            expectLensHidden(view)
        }
    }

    @Test func lateFramesAndPointerMovesKeepTheLensAwayUntilAClickLeavesNoSelection() throws {
        let fixture = try fixture()
        let view = OverlayView(display: fixture.display)
        defer { view.clear() }
        view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, captureLoupeStyle: .actualSize)
        var selection = firstPress(on: fixture.display, at: fixture.global)
        view.show(selection: selection, showsReading: false, isDragging: true)
        expectLensHidden(view)
        view.show(fixture.frame, frozen: true)
        view.movePointer(to: CGPoint(x: fixture.global.x + 0.5, y: fixture.global.y - 0.5))
        view.switchMode(to: .window, windows: [])
        view.switchMode(to: .area, windows: [])
        view.viewDidChangeEffectiveAppearance()
        expectLensHidden(view)
        // A click too small to keep a selection leaves none: the lens comes back, or nothing would show where the
        // hidden pointer is.
        selection.reset()
        view.show(selection: selection, showsReading: false, isDragging: false)
        let lens = try #require(view.debugPointerLayers.loupe)
        #expect(lens.midX == fixture.global.x + 0.5 && lens.midY == fixture.global.y - 0.5)
        #expect(view.debugPointerLayers.colorReading != nil)
        #expect(!view.debugPointerLayers.crosshair)
        // And the next press puts it away again.
        view.show(selection: firstPress(on: fixture.display, at: fixture.global), showsReading: false, isDragging: true)
        expectLensHidden(view)
    }

    @Test func theSharedFirstPressSuppressesThePickerOnOtherDisplaysToo() throws {
        let left = try fixture(origin: CGPoint(x: -800, y: 100))
        let right = try fixture(origin: CGPoint(x: 0, y: 100))
        let views = [OverlayView(display: left.display), OverlayView(display: right.display)]
        defer { views.forEach { $0.clear() } }
        for (view, frame) in zip(views, [left.frame, right.frame]) {
            view.reset(pointer: left.global, mode: .area, windows: [], showsToolbar: false, captureLoupeStyle: .actualSize)
            view.show(frame, frozen: true)
        }
        #expect(views[0].debugPointerLayers.loupe != nil)
        var selection = SelectionModel(bounds: left.display.frame.union(right.display.frame), pixelsPerPoint: 2)
        selection.begin(at: left.global)
        for view in views { view.show(selection: selection, showsReading: false, isDragging: true) }
        for view in views { view.movePointer(to: right.global) }
        // The pointer is over the right display now: its crosshair shows there alone.
        expectLensHidden(views[0], crosshair: false)
        expectLensHidden(views[1])
    }

    @Test func aNewSessionRestoresTheCenteredPickerOnAReusedView() throws {
        let fixture = try fixture()
        let view = OverlayView(display: fixture.display)
        defer { view.clear() }
        view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: .annotate, captureLoupeStyle: .actualSize)
        view.show(fixture.frame, frozen: true)
        view.show(selection: firstPress(on: fixture.display, at: fixture.global), showsReading: false, isDragging: true)
        view.enterAnnotation()
        expectLensHidden(view, crosshair: false)
        view.clear()
        view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, captureLoupeStyle: .actualSize)
        view.show(fixture.frame, frozen: true)
        let lens = try #require(view.debugPointerLayers.loupe)
        #expect(lens.midX == fixture.global.x && lens.midY == fixture.global.y)
        #expect(view.debugPointerLayers.colorReading != nil)
    }

    @Test func theMagnifierIsTheDefaultAndStaysThroughTheDrag() throws {
        let fixture = try fixture()
        for purpose in [OverlayController.Purpose.screenshot, .annotate] {
            let view = OverlayView(display: fixture.display)
            defer { view.clear() }
            view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: purpose, captureLoupeSize: .large)
            view.show(fixture.frame, frozen: true)
            let lens = try #require(view.debugPointerLayers.loupe)
            let offset = Theme.Loupe.offset + Theme.Loupe.diameter / 2
            #expect(lens.midX == fixture.global.x + offset && lens.midY == fixture.global.y - offset)
            #expect(lens.width == Theme.Loupe.diameter)
            #expect(view.debugLoupeImageGeometry.gridVisible)
            #expect(abs(view.debugLoupeImageGeometry.contentsRect.width * CGFloat(fixture.frame.image.width) - 15) < 0.0001)
            #expect(view.debugPointerLayers.crosshair)
            // The center cell is the accent's, as before the actual-size lens.
            let accent = ScreenColor(Theme.cgColor(.controlAccentColor, for: view.effectiveAppearance))?.hex
            #expect(view.debugLoupeCenterColors.stroke.flatMap { ScreenColor($0) }?.hex == accent)
            view.show(selection: firstPress(on: fixture.display, at: fixture.global), showsReading: false, isDragging: true)
            #expect(view.debugPointerLayers.loupe == lens && view.debugPointerLayers.crosshair)
        }
    }

    /// Settings can put the round and the square lens on the pointer; Pick Color's, and any other by default, stand beside it.
    @Test func theLensStandsOnThePointerOnlyWhenChosen() throws {
        let fixture = try fixture()
        for style in [CaptureLoupeStyle.magnified, .square] {
            for position in CaptureLoupeLook.Position.allCases {
                for purpose in [OverlayController.Purpose.screenshot, .color] {
                    var look = CaptureLoupeLook()
                    look.position = position
                    let view = OverlayView(display: fixture.display)
                    defer { view.clear() }
                    view.reset(
                        pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: purpose,
                        captureLoupeStyle: style, captureLoupeLook: look
                    )
                    view.show(fixture.frame, frozen: true)
                    let lens = try #require(view.debugPointerLayers.loupe)
                    let isCentered = position == .centered && purpose == .screenshot
                    #expect(lens.contains(fixture.global) == isCentered && view.debugPointerLayers.crosshair == !isCentered)
                    if isCentered { #expect(lens.midX == fixture.global.x && lens.midY == fixture.global.y) }
                }
            }
        }
    }

    @Test func offLeavesTheSystemCrosshairAloneExceptWhenPickingAColor() throws {
        let fixture = try fixture(scale: 2, point: CGPoint(x: 250.25, y: 300.25))
        for purpose in [OverlayController.Purpose.screenshot, .annotate, .record, .scroll, .color] {
            let view = OverlayView(display: fixture.display)
            defer { view.clear() }
            view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: purpose, captureLoupeStyle: .off)
            view.show(fixture.frame, frozen: true)
            #expect(view.debugPointerLayers.crosshair == (purpose == .color), "The system's crosshair marks the pointer")
            #expect((view.debugPointerLayers.loupe != nil) == (purpose == .color))
            #expect((view.debugPointerLayers.colorReading != nil) == (purpose == .color))
        }
    }

    @Test func theSquareLensKeepsAnOddPixelInItsMiddleAtEverySize() throws {
        let fixture = try fixture(scale: 2, point: CGPoint(x: 250.25, y: 300.25))
        for (size, across) in [(CaptureLoupeSize.small, 11), (.medium, 15), (.large, 21)] {
            let view = OverlayView(display: fixture.display)
            defer { view.clear() }
            var look = CaptureLoupeLook()
            look.position = .centered
            view.reset(
                pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, captureLoupeStyle: .square, captureLoupeSize: size,
                captureLoupeLook: look
            )
            view.show(fixture.frame, frozen: true)
            let lens = try #require(view.debugPointerLayers.loupe)
            #expect(lens.size == CGSize(width: across * 8, height: across * 8))
            #expect(lens.midX == 250.25 && lens.midY == 300.25 && !view.debugPointerLayers.crosshair)
            let rect = view.debugLoupeImageGeometry.contentsRect
            let image = fixture.frame.image
            #expect(abs(rect.width * CGFloat(image.width) - CGFloat(across)) < 0.001)
            #expect(abs(rect.midX * CGFloat(image.width) - 500.5) < 0.001, "The target pixel is the middle one")
        }
    }

    @Test func guideLinesFollowTheirSettingAndTheCommandKey() throws {
        let fixture = try fixture(scale: 2, point: CGPoint(x: 250.25, y: 300.25))
        for (setting, plain, held) in [(CaptureGuideLines.off, false, false), (.whileCommandHeld, false, true), (.always, true, true)] {
            for purpose in [OverlayController.Purpose.screenshot, .record, .color] {
                let view = OverlayView(display: fixture.display)
                defer { view.clear() }
                view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: purpose, guideLines: setting)
                #expect((view.debugGuideLines != nil) == (plain && purpose != .color))
                view.holdCommand(true)
                #expect((view.debugGuideLines != nil) == (held && purpose != .color))
                if let center = view.debugGuideLines { #expect(center == CGPoint(x: 250.25, y: 300.25)) }
                view.holdCommand(false)
                #expect((view.debugGuideLines != nil) == (plain && purpose != .color))
            }
        }
    }

    /// Settings' look of the magnifier, at every zoom, with and without its border, lines, and reading.
    @Test func theLensTakesTheLookChosen() throws {
        let fixture = try fixture()
        for zoom in CaptureLoupeLook.Zoom.allCases {
            for (style, size) in [(CaptureLoupeStyle.square, CaptureLoupeSize.small), (.square, .large), (.magnified, .small)] {
                var look = CaptureLoupeLook()
                look.zoom = zoom
                look.border = .none
                look.showsReading = false
                look.showsLines = false
                let view = OverlayView(display: fixture.display)
                defer { view.clear() }
                view.reset(
                    pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: .screenshot,
                    captureLoupeStyle: style, captureLoupeSize: size, captureLoupeLook: look
                )
                view.show(fixture.frame, frozen: true)
                let across = zoom.pixelsAcross(style == .square ? size : .medium)
                #expect(!across.isMultiple(of: 2))
                #expect(view.debugPointerLayers.loupe?.width == CGFloat(across) * zoom.cell)
                #expect(view.debugPointerLayers.colorReading == nil)
                let contents = view.debugLoupeImageGeometry.contentsRect
                #expect(abs(contents.width * CGFloat(fixture.frame.image.width) - CGFloat(across)) < 0.001)
            }
        }
    }

    /// On a live screen the square lens gives way to the system's crosshair, even once a picture of the screen is in.
    @Test(arguments: [OverlayController.Purpose.record, .scroll])
    func noSquareLensOnTheLiveScreen(purpose: OverlayController.Purpose) throws {
        let fixture = try fixture()
        let view = OverlayView(display: fixture.display)
        defer { view.clear() }
        view.reset(
            pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: purpose, captureLoupeStyle: .square
        )
        view.show(fixture.frame, frozen: false)
        #expect(view.debugPointerLayers.loupe == nil && view.debugPointerLayers.colorReading == nil)
    }

    /// Z brings the square lens whatever the magnifier is, the dimming in it meeting the selection's edge in its middle.
    @Test(arguments: [CaptureLoupeStyle.off, .square, .magnified, .actualSize])
    func holdingZMagnifiesTheSelectionsEdge(style: CaptureLoupeStyle) throws {
        let fixture = try fixture()
        let view = OverlayView(display: fixture.display)
        defer { view.clear() }
        view.reset(
            pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: .screenshot, captureLoupeStyle: style
        )
        view.show(fixture.frame, frozen: true)
        let before = view.debugPointerLayers.loupe
        #expect(view.debugLoupeRoom == nil)
        view.holdMagnifier(true)
        #expect(view.debugPointerLayers.loupe?.width == 88)
        #expect(!view.debugPointerLayers.crosshair && view.debugPointerLayers.colorReading == nil)

        var selection = SelectionModel(bounds: fixture.display.frame, pixelsPerPoint: fixture.display.pixelsPerPoint)
        selection.begin(at: CGPoint(x: fixture.global.x - 60, y: fixture.global.y + 50))
        selection.drag(to: fixture.global)
        view.show(selection: selection, showsReading: true, isDragging: true)
        let room = try #require(view.debugLoupeRoom)
        // Up and to the left of the pointer is the selection; the rest is dimmed.
        for (x, y, dimmed) in [(43.0, 45.0, false), (45, 45, true), (43, 43, true), (45, 43, true)] {
            #expect(room.contains(CGPoint(x: x, y: y), using: .evenOdd) == dimmed, "\(x), \(y)")
        }
        view.show(selection: SelectionModel(bounds: fixture.display.frame, pixelsPerPoint: 1), showsReading: false, isDragging: false)
        view.holdMagnifier(false)
        #expect(view.debugPointerLayers.loupe == before && view.debugLoupeRoom == nil)
    }

    @Test func switchingToActualSizeRespectsACornerAlreadySet() throws {
        let fixture = try fixture()
        let view = OverlayView(display: fixture.display)
        defer { view.clear() }
        var look = CaptureLoupeLook()
        look.withCommand = .actualSize
        view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false,
                   captureLoupeLook: look, guideLines: .whileCommandHeld)
        view.show(fixture.frame, frozen: true)
        var selection = SelectionModel(bounds: fixture.display.frame, pixelsPerPoint: 2)
        selection.begin(at: fixture.global, usingKeyboard: true)
        view.show(selection: selection, showsReading: true, isDragging: true)
        view.holdCommand(true)
        expectLensHidden(view)
        view.holdCommand(false)
        #expect(view.debugPointerLayers.loupe != nil)
        selection.reset()
        view.show(selection: selection, showsReading: false, isDragging: false)
        view.holdCommand(true)
        #expect(view.debugPointerLayers.loupe != nil)
    }

    @Test func pendingSelectionPutsAwayGuideLinesAndTheHeldMagnifier() throws {
        let fixture = try fixture()
        let view = OverlayView(display: fixture.display)
        defer { view.clear() }
        view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false,
                   captureLoupeStyle: .off, guideLines: .always)
        view.show(fixture.frame, frozen: true)
        view.magnifierKey = 6
        view.holdMagnifier(true)
        #expect(view.debugGuideLines != nil && view.debugPointerLayers.loupe != nil)
        view.awaitAnnotation()
        #expect(view.magnifierKey == nil && !view.magnifierHeld)
        #expect(view.debugGuideLines == nil && view.debugPointerLayers.loupe == nil)
        view.show(fixture.frame, frozen: true)
        #expect(view.debugGuideLines == nil)
        expectLensHidden(view, crosshair: false)
    }

    /// Whatever the magnifier the rest of the time, Command brings its own, or none.
    @Test func commandBringsTheMagnifierChosenForIt() throws {
        let fixture = try fixture()
        var look = CaptureLoupeLook()
        for (style, shows) in [(CaptureLoupeStyle.off, false), (.magnified, true), (.actualSize, true)] {
            look.withCommand = style
            let view = OverlayView(display: fixture.display)
            defer { view.clear() }
            view.reset(
                pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: .screenshot,
                captureLoupeStyle: .square, captureLoupeLook: look, guideLines: .whileCommandHeld
            )
            view.show(fixture.frame, frozen: true)
            #expect(view.debugPointerLayers.loupe != nil)
            view.holdCommand(true)
            #expect((view.debugPointerLayers.loupe != nil) == shows)
            // Only a lens beside the pointer leaves the pointer's place to the crosshair.
            #expect(view.debugPointerLayers.crosshair == (style == .magnified))
            view.holdCommand(false)
            #expect(view.debugPointerLayers.loupe?.width == 88)
        }
    }

    /// With no magnifier chosen, Command brings up the square one beside its guide lines, and puts it away again.
    @Test func commandBringsUpTheSquareLensWithItsGuideLines() throws {
        let fixture = try fixture()
        for (lines, purpose, shows) in [
            (CaptureGuideLines.whileCommandHeld, OverlayController.Purpose.screenshot, true),
            (.always, .screenshot, false), (.whileCommandHeld, .record, false),
        ] {
            let view = OverlayView(display: fixture.display)
            defer { view.clear() }
            view.reset(
                pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: purpose,
                captureLoupeStyle: .off, captureLoupeSize: .medium, guideLines: lines
            )
            view.show(fixture.frame, frozen: true)
            #expect(view.debugPointerLayers.loupe == nil)
            view.holdCommand(true)
            #expect(view.debugPointerLayers.loupe?.width == (shows ? 120 : nil))
            #expect(view.debugPointerLayers.crosshair == shows)
            view.holdCommand(false)
            #expect(view.debugPointerLayers.loupe == nil && !view.debugPointerLayers.crosshair)
        }
    }

    @Test func standaloneColorPickingKeepsItsOffsetLensAndCrosshair() throws {
        let fixture = try fixture()
        let view = OverlayView(display: fixture.display)
        defer { view.clear() }
        view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: .color, captureLoupeStyle: .actualSize)
        view.show(fixture.frame, frozen: true)
        let lens = try #require(view.debugPointerLayers.loupe)
        let offset = Theme.Loupe.offset + Theme.Loupe.diameter / 2
        #expect(lens.midX == fixture.global.x + offset && lens.midY == fixture.global.y - offset)
        #expect(view.debugPointerLayers.crosshair)
        view.show(selection: firstPress(on: fixture.display, at: fixture.global), showsReading: false, isDragging: true)
        #expect(view.debugPointerLayers.loupe == lens && view.debugPointerLayers.colorReading != nil)
    }

    @Test func reusedViewsApplyEverySizeAndRestoreTheStandaloneColorLens() throws {
        let fixture = try fixture()
        let view = OverlayView(display: fixture.display)
        defer { view.clear() }
        for size in [CaptureLoupeSize.large, .small, .medium] {
            view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, captureLoupeStyle: .actualSize, captureLoupeSize: size)
            view.show(fixture.frame, frozen: true)
            let lens = try #require(view.debugPointerLayers.loupe)
            #expect(lens.size == CGSize(width: size.diameter, height: size.diameter))
            #expect(lens.midX == fixture.global.x && lens.midY == fixture.global.y)
            #expect(view.color(at: fixture.global)?.hex == "#123456")
        }
        view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: .color, captureLoupeStyle: .actualSize, captureLoupeSize: .small)
        view.show(fixture.frame, frozen: true)
        #expect(view.debugPointerLayers.loupe?.width == Theme.Loupe.diameter)
        #expect(view.debugPointerLayers.crosshair)
    }

    @Test func selectedPixelContrastFollowsDarkLightAndSaturatedPixelsAcrossAppearanceChanges() throws {
        let samples: [(color: CGColor, pixel: String, stroke: String)] = [
            (CGColor(gray: 0, alpha: 1), "#000000", "#FFFFFF"),
            (CGColor(gray: 1, alpha: 1), "#FFFFFF", "#000000"),
            // Saturated red and blue need opposite strokes despite the same average RGB value.
            (CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), "#FF0000", "#000000"),
            (CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), "#0000FF", "#FFFFFF"),
            (CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1), "#00FF00", "#000000"),
        ]
        for scale in [1, 2] {
            let fixture = try contrastFixture(colors: samples.map(\.color), scale: scale)
            for purpose in [OverlayController.Purpose.screenshot, .annotate, .color] {
                let view = OverlayView(display: fixture.display)
                defer { view.clear() }
                view.reset(pointer: fixture.points[0], mode: .area, windows: [], showsToolbar: false, purpose: purpose, captureLoupeStyle: .actualSize)
                view.show(fixture.frame, frozen: true)
                for (point, sample) in zip(fixture.points, samples) {
                    view.movePointer(to: point)
                    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                        view.appearance = NSAppearance(named: appearance)
                        // An appearance refresh must keep the target's contrast without another move.
                        view.viewDidChangeEffectiveAppearance()
                        let colors = view.debugLoupeCenterColors
                        #expect(colors.stroke.flatMap { ScreenColor($0) }?.hex == sample.stroke)
                        let opposite = sample.stroke == "#FFFFFF" ? "#000000" : "#FFFFFF"
                        #expect(colors.outline.flatMap { ScreenColor($0) }?.hex == opposite)
                        #expect(colors.outlineVisible)
                        #expect(view.color(at: point)?.hex == sample.pixel, "Styling must preserve the raw sampled color")
                    }
                }
            }
        }
    }

    @Test func reusedPickerSessionsResetContrastAndOtherModesRestoreTheirAccent() throws {
        let fixture = try contrastFixture(colors: [CGColor(gray: 0, alpha: 1), CGColor(gray: 1, alpha: 1)], scale: 2)
        let view = OverlayView(display: fixture.display)
        defer { view.clear() }
        for (index, purpose) in [
            OverlayController.Purpose.screenshot, .annotate, .color, .record, .scroll, .screenshot,
        ].enumerated() {
            let point = fixture.points[index % 2]
            let isPicker = purpose == .screenshot || purpose == .annotate || purpose == .color
            view.reset(pointer: point, mode: .area, windows: [], showsToolbar: false, purpose: purpose, captureLoupeStyle: .actualSize)
            if isPicker {
                #expect(view.debugLoupeCenterColors.stroke.flatMap { ScreenColor($0) }?.hex == "#FFFFFF",
                        "A fresh session has no sampled pixel until its new frame arrives")
            }
            view.show(fixture.frame, frozen: true)
            view.switchMode(to: .window, windows: [])
            view.switchMode(to: .area, windows: [])
            view.viewDidChangeEffectiveAppearance()
            let expected = isPicker
                ? (index % 2 == 0 ? "#FFFFFF" : "#000000")
                : ScreenColor(Theme.cgColor(.controlAccentColor, for: view.effectiveAppearance))?.hex
            #expect(view.debugLoupeCenterColors.stroke.flatMap { ScreenColor($0) }?.hex == expected)
            #expect(view.debugLoupeCenterColors.outlineVisible == isPicker)
            #expect(view.color(at: point)?.hex == (index % 2 == 0 ? "#000000" : "#FFFFFF"))
        }
    }

    @Test(arguments: [ColorFormat.hex, .displayP3])
    func resizingAtScreenEdgesKeepsTheColorReadingVisible(format: ColorFormat) throws {
        let fixture = try fixture(scale: 2)
        let view = OverlayView(display: fixture.display)
        defer { view.clear() }
        view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: .annotate, colorFormat: format)
        view.show(fixture.frame, frozen: true)
        for returningToSelection in [true, false] {
            view.enterAnnotation()
            for point in [CGPoint(x: 400, y: 0.25), CGPoint(x: 0.25, y: 300), CGPoint(x: 799.75, y: 300)] {
                view.showEdgeLoupe(at: point)
                let reading = try #require(view.debugPointerLayers.colorReading)
                let lens = try #require(view.debugPointerLayers.loupe)
                #expect(view.bounds.insetBy(dx: 6, dy: 6).contains(reading))
                #expect(!reading.intersects(lens))
                #expect(view.debugLensRaised)
            }
            if returningToSelection {
                view.leaveAnnotation(mode: .area, windows: [], showsToolbar: false, pointer: fixture.global)
                #expect(view.isFrozen)
            } else {
                view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false)
                #expect(!view.isFrozen)
            }
            #expect(!view.debugLensRaised && view.debugEdgeLayersShow.border && view.debugEdgeLayersShow.snapped)
        }
    }

    /// Once the selection is handed over, dragging its edge on a frozen screen brings the enlarged lens back over the
    /// frame, on the pixel just inside the edge, whatever lens Settings chose for aiming; a live screen has none, and
    /// the lens goes, lowered again, when the drag ends.
    @Test func anEdgeDraggedOnAFrozenScreenShowsTheLensOnItsPixelOverTheFrame() throws {
        let point = CGPoint(x: 400.25, y: 300.25)
        let fixture = try fixture(scale: 2, point: point)
        let view = OverlayView(display: fixture.display)
        defer { view.clear() }
        view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: .annotate, captureLoupeStyle: .actualSize)
        view.show(fixture.frame, frozen: true)
        view.enterAnnotation()
        let standardReticle = try #require(view.debugLoupeReticlePath)
        #expect(view.debugPointerLayers.loupe == nil)

        view.showEdgeLoupe(at: point)
        let lens = try #require(view.debugPointerLayers.loupe)
        #expect(!lens.contains(point), "The enlarged lens stands beside the edge, not over it")
        #expect(view.debugPointerLayers.colorReading != nil)
        #expect(view.debugLensRaised)
        let reticle = try #require(view.debugLoupeReticlePath)
        let center = lens.width / 2
        var arms: [CGPoint] = []
        reticle.applyWithBlock { element in
            if element.pointee.type == .moveToPoint || element.pointee.type == .addLineToPoint {
                arms.append(element.pointee.points[0])
            }
        }
        #expect(arms.count == 8)
        #expect(arms.allSatisfy { ($0.x == center) != ($0.y == center) })
        #expect(reticle.boundingBoxOfPath.midX == center && reticle.boundingBoxOfPath.midY == center)
        #expect(view.debugLoupeCenterColors.outlineVisible)
        // Enlarged on the marked pixel (800, 599 from the top-left), 15 pixels across, whatever the aiming lens was.
        let image = view.debugLoupeImageGeometry
        let width = CGFloat(fixture.frame.image.width), height = CGFloat(fixture.frame.image.height)
        let expected = CGRect(x: (800 - 7) / width, y: (height - 599 - 1 - 7) / height, width: 15 / width, height: 15 / height)
        #expect(abs(image.contentsRect.minX - expected.minX) < 1e-9 && abs(image.contentsRect.minY - expected.minY) < 1e-9)
        #expect(abs(image.contentsRect.width - expected.width) < 1e-9)

        view.showEdgeLoupe(at: nil)
        #expect(view.debugPointerLayers.loupe == nil && view.debugPointerLayers.colorReading == nil)
        #expect(!view.debugLensRaised)
        #expect(view.debugLoupeReticlePath == standardReticle)

        // A live screen has no pixels to enlarge.
        view.reset(pointer: fixture.global, mode: .area, windows: [], showsToolbar: false, purpose: .record)
        view.show(fixture.frame, frozen: false)
        view.enterAnnotation()
        view.showEdgeLoupe(at: point)
        #expect(view.debugPointerLayers.loupe == nil)
    }
}
#endif
