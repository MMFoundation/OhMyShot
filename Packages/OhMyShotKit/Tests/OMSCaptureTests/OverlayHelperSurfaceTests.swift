import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSCapture

#if DEBUG
/// A helper app's elevated window across the top of the display, clear but for the notch it draws, as NotchNook keeps
/// one (#137): pointing at windows never highlights it before its pixels show it drawn under the pointer, so nothing is
/// highlighted only to be let go a moment later, and once they do, the notch is highlighted where the pointer is.
@MainActor
struct OverlayHelperSurfaceTests: OverlayControllerTestSupport {
    private enum Failure: Error { case captureUnavailable }

    /// The strip's pixels at 2×, as the display has them, clear but for the notch, 160 × 20 points at the top middle;
    /// held back until `release()`, as a capture still on its way is. No other window's pixels can be read.
    @MainActor
    private final class StripPixels {
        private(set) var captured: [CGWindowID] = []
        private var held: CheckedContinuation<Void, Never>?
        private var isReleased = false
        private let image: CGImage

        init() throws {
            let context = try #require(CGContext(
                data: nil, width: 1600, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 640, y: 80, width: 320, height: 40))
            image = try #require(context.makeImage())
        }

        var isHolding: Bool { held != nil }

        func capture(_ sessionID: UUID, _ target: WindowTarget) async throws -> WindowSnapshot {
            captured.append(target.id)
            guard target.ownerName == "NotchNook" else { throw Failure.captureUnavailable }
            if !isReleased { await withCheckedContinuation { held = $0 } }
            return WindowSnapshot(
                sessionID: sessionID, target: target,
                frame: CapturedFrame(image: image, hdrImage: nil, displayID: OverlayHelperSurfaceTests.displayA.id, frame: target.frame),
                pictureFrame: target.frame, pixelsPerPoint: 2, capturedAt: Date()
            )
        }

        func release() {
            isReleased = true
            held?.resume()
            held = nil
        }
    }

    private var strip: WindowTarget {
        var strip = WindowTarget(
            id: 91, frame: CGRect(x: 100_000, y: 540, width: 800, height: 60), ownerName: "NotchNook", title: nil, pid: 10
        )
        strip.isElevatedHelperSurface = true
        return strip
    }

    /// Its top 20 points lie under the strip.
    private let finder = WindowTarget(
        id: 92, frame: CGRect(x: 100_100, y: 200, width: 400, height: 360), ownerName: "Finder", title: nil, pid: 11
    )
    /// In the strip: over the Finder window, over nothing, and on the notch, over nothing.
    private let overFinder = CGPoint(x: 100_200, y: 550)
    private let overDesktop = CGPoint(x: 100_700, y: 550)
    private let onNotch = CGPoint(x: 100_400, y: 590)

    @Test func allInOneHighlightsWhatIsBeneathTheStripUntilItsPixelsShowTheNotch() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.begin(options: .init(allInOne: .init())) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let pixels = try StripPixels()
        defer { pixels.release() }
        controller.injectPointerHitTesting { try await pixels.capture($0, $1) }
        controller.injectHoverWindows([strip, finder])

        // Listing the windows starts reading the strip's pixels, before the pointer goes near it.
        try await waitUntil(200, interval: .milliseconds(5)) { pixels.isHolding }
        #expect(pixels.captured == [strip.id])

        controller.overlayView(view, didMovePointerTo: overFinder)
        #expect(controller.hovered?.window == finder)
        controller.overlayView(view, didMovePointerTo: overDesktop)
        #expect(controller.hovered == nil)
        controller.overlayView(view, didMovePointerTo: onNotch)
        #expect(controller.hovered == nil)
        // A click there frames nothing, as a click on no window does.
        controller.overlayView(view, didPressAt: onNotch)
        controller.overlayView(view, didReleaseWith: [])
        #expect(controller.allInOneSetup == nil)

        pixels.release()
        try await waitUntil(200, interval: .milliseconds(5)) { controller.hovered?.window == strip }
        #expect(controller.hovered?.window == strip)
        controller.overlayView(view, didMovePointerTo: overFinder)
        #expect(controller.hovered?.window == finder)
    }

    @Test func windowModeHighlightsWhatIsBeneathTheStripUntilItsPixelsShowTheNotch() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.begin { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let pixels = try StripPixels()
        defer { pixels.release() }
        controller.injectPointerHitTesting { try await pixels.capture($0, $1) }
        controller.injectHoverWindows([strip, finder])
        view.keyDown(with: try key(" ", code: 49))
        try #require(view.mode == .window)
        try await waitUntil(200, interval: .milliseconds(5)) { pixels.isHolding }

        controller.overlayView(view, didMovePointerTo: overFinder)
        #expect(view.hoveredWindow == finder)
        controller.overlayView(view, didMovePointerTo: onNotch)
        #expect(view.hoveredWindow == nil)

        pixels.release()
        try await waitUntil(200, interval: .milliseconds(5)) { view.hoveredWindow == strip }
        #expect(view.hoveredWindow == strip)
        controller.overlayView(view, didMovePointerTo: overFinder)
        #expect(view.hoveredWindow == finder)
    }
}
#endif
