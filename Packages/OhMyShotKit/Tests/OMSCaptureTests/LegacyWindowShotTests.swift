import CoreGraphics
import Foundation
import OMSCore
import ScreenCaptureKit
import Testing
@testable import OMSCapture

/// A window screenshot as macOS 15 takes it: a stream's picture, 1920 × 1080 unless asked otherwise, with the window
/// anchored at its top-left corner. Asked for the window with room around it and cut back to what the window drew, it
/// comes out as macOS 26's screenshot does: the window centered in its own shadow, at its own pixels.
struct LegacyWindowShotTests {
    @Test func theShotIsTheContentWithItsRoomInWholePixels() {
        // A 1000 × 700 pt window at 2×, 64 pt of room all round.
        #expect(ScreenCapturer.legacyShotSize(content: CGRect(x: 30, y: 40, width: 1000, height: 700), pixelsPerPoint: 2, room: 64)
            == CGSize(width: 2256, height: 1656))
        // Odd sizes and fractions round up, so the window is never scaled down to fit.
        #expect(ScreenCapturer.legacyShotSize(content: CGRect(x: 0, y: 0, width: 601, height: 399.5), pixelsPerPoint: 1, room: 0)
            == CGSize(width: 601, height: 400))
        #expect(ScreenCapturer.legacyShotSize(content: CGRect(x: 0, y: 0, width: 333.3, height: 200.25), pixelsPerPoint: 2, room: 0)
            == CGSize(width: 667, height: 401))
        #expect(ScreenCapturer.legacyShotSize(content: CGRect(x: 0, y: 0, width: 300, height: 200), pixelsPerPoint: 1.5, room: 64)
            == CGSize(width: 642, height: 492))
        // A scale ScreenCaptureKit could not give is taken as 1×.
        #expect(ScreenCapturer.legacyShotSize(content: CGRect(x: 0, y: 0, width: 300, height: 200), pixelsPerPoint: 0, room: 0)
            == CGSize(width: 300, height: 200))
        #expect(ScreenCapturer.legacyShotSize(content: CGRect(x: 0, y: 0, width: 300, height: 200), pixelsPerPoint: .nan, room: 0)
            == CGSize(width: 300, height: 200))
        #expect(ScreenCapturer.legacyShotSize(content: .zero, pixelsPerPoint: 2, room: 0) == CGSize(width: 1, height: 1))
    }

    @Test func anIndependentWindowIsAskedForWithRoomForItsShadow() {
        let window = CGRect(x: 120, y: 80, width: 800, height: 500)
        let shadowed = SCStreamConfiguration()
        ScreenCapturer.configureLegacyWindowShot(shadowed, shadow: true, sourceRect: nil, size: nil, content: window, pixelsPerPoint: 2)
        #expect(!shadowed.ignoreShadowsSingleWindow)
        #expect(shadowed.width == 2 * (800 + 2 * 64) && shadowed.height == 2 * (500 + 2 * 64))
        // Without its shadow it still has the room: an independent window comes with its child windows.
        let plain = SCStreamConfiguration()
        ScreenCapturer.configureLegacyWindowShot(plain, shadow: false, sourceRect: nil, size: nil, content: window, pixelsPerPoint: 1)
        #expect(plain.ignoreShadowsSingleWindow)
        #expect(plain.width == 800 + 2 * 64 && plain.height == 500 + 2 * 64)
    }

    @Test func theScrollProbeReadsAllFourCornersAtTheWindowsNativeScale() async throws {
        for scale: CGFloat in [1, 2] {
            for size in [CGSize(width: 320, height: 200), CGSize(width: 2048, height: 1200)] {
                let window = CGRect(x: 0, y: 0, width: size.width / scale, height: size.height / scale)
                let canvasSize = ScreenCapturer.legacyShotSize(
                    content: window, pixelsPerPoint: scale, room: ScreenCapturer.legacyWindowRoom
                )
                let context = try Shot.context(canvasSize)
                let radius = 12 * scale
                let topLeft = CGRect(x: 0, y: canvasSize.height - size.height, width: size.width, height: size.height)
                context.addPath(CGPath(roundedRect: topLeft, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fillPath()
                let canvas = try #require(context.makeImage())
                #expect(ViewCorners(alphaOf: canvas, most: Int(64 * scale))?.bottomRight.isEmpty == true)
                let image = await WindowPicture.cornered(canvas, size: size)
                #expect(image.width == Int(size.width) && image.height == Int(size.height))
                let corners = try #require(ViewCorners(alphaOf: image, most: Int(64 * scale)))
                for insets in [corners.topLeft, corners.topRight, corners.bottomLeft, corners.bottomRight] {
                    #expect(abs(insets.count - Int(radius)) <= 1)
                }
            }
        }
    }

    @Test func aDisplayBoundWindowIsItsPartOfTheDisplayAtItsOwnPixels() {
        let part = CGRect(x: 200, y: 140, width: 600, height: 400)
        let configuration = SCStreamConfiguration()
        ScreenCapturer.configureLegacyWindowShot(
            configuration, shadow: false, sourceRect: part, size: nil, content: CGRect(x: 0, y: 0, width: 1512, height: 982), pixelsPerPoint: 2
        )
        #expect(configuration.sourceRect == part)
        #expect(configuration.ignoreShadowsSingleWindow && configuration.ignoreGlobalClipSingleWindow)
        #expect(!configuration.includeChildWindows)
        #expect(configuration.width == 1200 && configuration.height == 800)
    }

    @Test func aSizeAskedForIsKept() {
        let configuration = SCStreamConfiguration()
        ScreenCapturer.configureLegacyWindowShot(
            configuration, shadow: false, sourceRect: nil, size: CGSize(width: 560, height: 350),
            content: CGRect(x: 0, y: 0, width: 800, height: 500), pixelsPerPoint: 2
        )
        #expect(configuration.width == 560 && configuration.height == 350)
    }

    @Test(arguments: [
        // A 300 × 200 pt window at 2×, its shadow as macOS 15 draws it: 34 pt at the sides, 26 above, 42 below.
        Shot(window: CGSize(width: 600, height: 400), shadow: Margins(left: 68, top: 52, right: 68, bottom: 84), at: .zero),
        // Odd sizes at 1×, wherever ScreenCaptureKit puts it.
        Shot(window: CGSize(width: 301, height: 199), shadow: Margins(left: 17, top: 13, right: 17, bottom: 21), at: CGPoint(x: 501, y: 303)),
    ])
    func theRoomIsCutAwayLeavingTheWindowCenteredInItsShadow(_ shot: Shot) async throws {
        let canvas = try shot.canvas(drawingShadow: true)
        let trimmed = await WindowPicture.trimmed(canvas)
        #expect(trimmed.width == Int(shot.picture.width) && trimmed.height == Int(shot.picture.height))
        // The window is where its shadow leaves it: centered across, and as far down as macOS's shadow puts it.
        let matte = await WindowPicture.trimmed(try shot.canvas(drawingShadow: false))
        #expect(matte.width == Int(shot.window.width) && matte.height == Int(shot.window.height))
        let backdrop = try Shot.opaque(shot.window)
        let picture = await WindowPicture.render(base: trimmed, matte: matte, backdrop: backdrop, shadow: true)
        let windowPixels = try #require(picture.windowPixels)
        #expect(windowPixels == CGRect(origin: CGPoint(x: shot.shadow.left, y: shot.shadow.top), size: shot.window))
        #expect(windowPixels.minX == CGFloat(trimmed.width) - windowPixels.maxX)
        // On screen, the picture lies around the window, its middle across on the window's.
        let window = CGRect(x: 400, y: 300, width: shot.window.width / 2, height: shot.window.height / 2)
        let placed = try #require(picture.frame(around: window))
        #expect(abs(placed.midX - window.midX) < 0.001)
        #expect(abs(placed.maxY - window.maxY - shot.shadow.top / 2) < 0.001)
    }

    @Test func aPictureThatShowsToItsEdgesOrNothingIsKeptAsItIs() async throws {
        let tight = try Shot(window: CGSize(width: 40, height: 30), shadow: Margins(left: 4, top: 3, right: 4, bottom: 5), at: .zero)
            .canvas(drawingShadow: true, size: CGSize(width: 48, height: 38))
        #expect(await WindowPicture.trimmed(tight) === tight)
        let opaque = try Shot.opaque(CGSize(width: 64, height: 48))
        #expect(await WindowPicture.trimmed(opaque) === opaque)
        let empty = try #require(try Shot.context(CGSize(width: 64, height: 48)).makeImage())
        #expect(await WindowPicture.trimmed(empty) === empty)
    }

    /// Taken without its shadow, a window that draws only a little of itself keeps its clear parts, as macOS 26's
    /// screenshot does, so what it draws stays in its place (#137): a notch app's 800 × 60 pt strip at 2×, clear but for
    /// a 160 × 20 pt notch at its top middle, anchored at the top-left corner of the stream's picture.
    @Test func aWindowTakenWithoutItsShadowKeepsItsClearPartsInPlace() async throws {
        let size = ScreenCapturer.legacyShotSize(
            content: CGRect(x: 0, y: 0, width: 800, height: 60), pixelsPerPoint: 2, room: ScreenCapturer.legacyWindowRoom
        )
        let context = try Shot.context(size)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        // From the picture's top-left: 640 to 960 pixels across, the top 40 down.
        context.fill(CGRect(x: 640, y: size.height - 40, width: 320, height: 40))
        let canvas = try #require(context.makeImage())
        let window = CGRect(x: 100, y: 540, width: 800, height: 60)

        let strip = await WindowPicture.cornered(canvas, size: CGSize(width: 1600, height: 120))
        #expect(strip.width == 1600 && strip.height == 120)
        let picture = WallpaperCrop.pictureFrame(of: strip, window: window, pixelsPerPoint: 2)
        #expect(picture == window)
        let alpha = try #require(WindowAlphaMask(image: strip, frame: picture, scale: 2))
        #expect(alpha.contains(CGPoint(x: 500, y: 590), in: picture))
        #expect(!alpha.contains(CGPoint(x: 500, y: 560), in: picture))
        // Cut to what it shows, the notch would be put in the middle of the window, over nothing it draws.
        let trimmed = await WindowPicture.trimmed(canvas)
        #expect(WallpaperCrop.pictureFrame(of: trimmed, window: window, pixelsPerPoint: 2) == CGRect(x: 420, y: 560, width: 160, height: 20))
    }

    /// A window that shows to its edges comes out as `trimmed` cuts it, at the corner or, where the stream put it
    /// elsewhere, found as `trimmed` finds it; one clear all over is the corner, the window's size.
    @Test(arguments: [CGPoint.zero, CGPoint(x: 501, y: 303)])
    func aWindowThatShowsToItsEdgesIsCutAsTrimmedCutsIt(_ at: CGPoint) async throws {
        let shot = Shot(window: CGSize(width: 600, height: 400), shadow: Margins(left: 0, top: 0, right: 0, bottom: 0), at: at)
        let canvas = try shot.canvas(drawingShadow: false)
        let cornered = await WindowPicture.cornered(canvas, size: shot.window)
        let trimmed = await WindowPicture.trimmed(canvas)
        #expect(cornered.width == trimmed.width && cornered.height == trimmed.height)
        #expect(cornered.width == 600 && cornered.height == 400)
        let bounds = CGRect(origin: .zero, size: shot.window)
        let alpha = try #require(WindowAlphaMask(image: cornered, frame: bounds, scale: 1))
        for point in [CGPoint(x: 1, y: 1), CGPoint(x: 300, y: 200), CGPoint(x: 599, y: 399), CGPoint(x: 1, y: 399), CGPoint(x: 599, y: 1)] {
            #expect(alpha.contains(point, in: bounds))
        }

        let empty = try #require(try Shot.context(CGSize(width: 728, height: 528)).makeImage())
        let clear = await WindowPicture.cornered(empty, size: shot.window)
        #expect(clear.width == 600 && clear.height == 400)
    }

    nonisolated struct Margins: Sendable {
        let left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat
    }

    /// A window with its shadow drawn into a stream's picture: its top-left corner at `at` (pixels from the top-left).
    nonisolated struct Shot: Sendable, CustomTestStringConvertible {
        let window: CGSize
        let shadow: Margins
        let at: CGPoint

        var testDescription: String { "\(Int(window.width)) × \(Int(window.height)) at \(Int(at.x)), \(Int(at.y))" }

        /// The window with its shadow: what macOS 26's screenshot gives.
        var picture: CGSize {
            CGSize(width: shadow.left + window.width + shadow.right, height: shadow.top + window.height + shadow.bottom)
        }

        static func context(_ size: CGSize) throws -> CGContext {
            try #require(CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
        }

        static func opaque(_ size: CGSize) throws -> CGImage {
            let context = try context(size)
            context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.9, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            return try #require(context.makeImage())
        }

        /// The stream's picture, 1920 × 1080 unless `size` says otherwise: clear but for the window, and its shadow when
        /// `drawingShadow`, the shadow's outermost pixels the faintest.
        func canvas(drawingShadow: Bool, size: CGSize = CGSize(width: 1920, height: 1080)) throws -> CGImage {
            let context = try Self.context(size)
            // Pixels from the top-left, to the context's, from the bottom-left.
            func flipped(_ rect: CGRect) -> CGRect {
                CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
            }
            let windowRect = CGRect(x: at.x + shadow.left, y: at.y + shadow.top, width: window.width, height: window.height)
            if drawingShadow {
                context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.02))
                context.fill(flipped(CGRect(origin: at, size: picture)))
                context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.2))
                context.fill(flipped(CGRect(origin: at, size: picture).insetBy(dx: 2, dy: 2)))
            }
            context.setBlendMode(.copy)
            context.setFillColor(CGColor(srgbRed: 0.95, green: 0.95, blue: 0.95, alpha: 1))
            context.fill(flipped(windowRect))
            return try #require(context.makeImage())
        }
    }
}
