#if DEBUG
import AppKit
import Foundation
import OMSCore
import QuartzCore
import ScreenCaptureKit
import Testing
@testable import OMSCapture

@MainActor
struct PointerLatencyTests {
    private static func ms(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }

    private static func summary(_ samples: [Double]) -> String {
        let sorted = samples.sorted()
        let at: (Double) -> Double = { sorted[min(Int(Double(samples.count) * $0), samples.count - 1)] }
        return String(format: "n %d, median %.3f p95 %.3f max %.3f (>8.33ms %d)", samples.count, at(0.5), at(0.95), at(1), samples.filter { $0 > 8.33 }.count)
    }

    private static var displays: [DisplayInfo] {
        (0..<2).map { i in
            DisplayInfo(id: CGDirectDisplayID(101 + i), name: "Fixture", frame: CGRect(x: 100_000 + 1920 * i, y: 0, width: 1920, height: 1080),
                        pixelSize: CGSize(width: 3840, height: 2160), backingScale: 2, maximumPotentialEDR: 1)
        }
    }

    private func picker(_ displays: [DisplayInfo]) -> OverlayController {
        let layout = DisplayLayout(displays: displays)
        let controller = OverlayController(layoutProvider: { layout }, capturer: ScreenCapturer(content: ShareableContentCache()), spaceNotifications: NotificationCenter())
        controller.presentsPanels = false
        controller.injectedCursorVisibility = OverlayCursorVisibility(hide: {}, unhide: {}, keepHidden: {})
        controller.injectedDisplayCapture = { _ in throw CancellationError() }
        controller.injectHoverWindows([])
        controller.shortcutHints = .always
        controller.freezesScreen = true
        return controller
    }

    /// Optional CPU replay of the picker. Uses generated frames and leaves the physical cursor alone.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_POINTER_BENCHMARK"] == "1"), .timeLimit(.minutes(3)))
    func dualRetinaPointerLatency() async throws {
        let displays = Self.displays
        let frames = try Dictionary(uniqueKeysWithValues: displays.map { display in
            let frame = try OverlayPanelTestFixtures.solidFrame(on: display, color: CGColor(srgbRed: 0.12, green: 0.32, blue: 0.64, alpha: 1))
            return (display.id, frame)
        })
        let controller = picker(displays)
        defer { controller.cancel() }
        let preparation = ContinuousClock.now
        controller.prepare()
        print("POINTER prepare", Self.ms(.now - preparation))
        var drawn = 0
        var begins = [Double](), ready = [Double](), moves = [Double](), crossings = [Double]()
        for round in 0..<10 {
            let timing = try await begin(controller, frames: frames)
            begins.append(timing.synchronous)
            ready.append(timing.frames)
            let run = try await move(controller, displayID: displays[0].id, round: round)
            moves += run.moves
            crossings += run.crossings
            drawn += run.drawn
            controller.cancel()
            try await Task.sleep(for: .milliseconds(30))
        }
        print("POINTER synchronous", Self.summary(begins))
        print("POINTER firstFrames", Self.summary(ready))
        print("POINTER moves", Self.summary(moves))
        print("POINTER crossings", Self.summary(crossings))
        #expect(drawn == 0, "WindowServer should own the default crosshair")
        print("POINTER startSamples", ready)
    }

    /// Exercise ScreenCaptureKit's real image backing without targeting the desktop. Begin moving
    /// as soon as the first frame arrives so the second capture competes with the live pointer.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_POINTER_WINDOW_BENCHMARK"] == "1"), .timeLimit(.minutes(1)))
    func pointerWhileCapturingTwoOwnWindows() async throws {
        _ = NSApplication.shared
        let displays = Self.displays
        let screen = try #require(NSScreen.screens.first).frame
        let windows = displays.map { display in
            // ScreenCaptureKit needs a display intersection even for an independent window.
            let rect = CGRect(x: screen.maxX - 40, y: screen.minY + 40, width: 1920, height: 1080)
            let window = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.ignoresMouseEvents = true
            window.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.backgroundColor = display.id == displays[0].id ? .red : .blue
            window.orderBack(nil)
            window.display()
            return window
        }
        defer { windows.forEach { $0.close() } }
        try await Task.sleep(for: .milliseconds(180))
        let content = try await SCShareableContent.currentProcess
        let controller = picker(displays)
        defer { controller.cancel() }
        let filters = try Dictionary(uniqueKeysWithValues: zip(displays, windows).map { display, window in
            let own = try #require(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
            return (display.id, SCContentFilter(desktopIndependentWindow: own))
        })
        controller.injectedDisplayCapture = { display in
            let filter = try #require(filters[display.id])
            let config = SCStreamConfiguration()
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            config.ignoreGlobalClipSingleWindow = true
            config.width = Int(display.pixelSize.width)
            config.height = Int(display.pixelSize.height)
            do {
                let image = try await ScreenshotRequest.capture(filter, config)
                return CapturedFrame(image: image, hdrImage: nil, displayID: display.id, frame: display.frame)
            } catch {
                if !Task.isCancelled { Issue.record(error, "ScreenCaptureKit did not return the test window") }
                throw error
            }
        }
        controller.prepare()
        for _ in 0..<5 {
            try await moveDuringCapture(controller, displays: displays)
            controller.cancel()
        }
    }

    private func moveDuringCapture(_ controller: OverlayController, displays: [DisplayInfo]) async throws {
        let start = ContinuousClock.now
        var ready: [Double] = []
        controller.injectedFramePresented = { _ in ready.append(Self.ms(.now - start)) }
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        while controller.isActive, ready.isEmpty, .now - start < .seconds(3) { try await Task.sleep(for: .milliseconds(1)) }
        try #require(!ready.isEmpty)
        let view = try #require(controller.overlayView(for: displays[0].id))
        var times: [Double] = [], lateness: [Double] = []
        let first = ContinuousClock.now
        for i in 0..<120 {
            let due = first + .seconds(Double(i) / 120)
            try await Task.sleep(until: due, tolerance: .zero)
            let tick = ContinuousClock.now
            lateness.append(Self.ms(tick - due))
            controller.overlayView(view, didMovePointerTo: CGPoint(x: displays[0].frame.minX + CGFloat(i * 29), y: 520))
            CATransaction.flush()
            times.append(Self.ms(.now - tick))
        }
        try #require(ready.count == 2)
        print("POINTER SCK frames", ready, "moves", Self.summary(times), "main actor lateness", Self.summary(lateness))
        for display in displays {
            let frame = try #require(controller.overlayView(for: display.id)?.frame())
            #expect(frame.image.width == 3840 && frame.image.height == 2160)
            let pixel = try #require(frame.color(atPixel: 1920, 1080))
            #expect(display.id == displays[0].id ? pixel.red > 0.9 : pixel.blue > 0.9)
        }
    }

    private func begin(
        _ controller: OverlayController, frames: [CGDirectDisplayID: CapturedFrame]
    ) async throws -> (synchronous: Double, frames: Double) {
        controller.injectedFrames = frames
        let start = ContinuousClock.now
        var visible = Set<CGDirectDisplayID>()
        controller.injectedFramePresented = { visible.insert($0) }
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let synchronous = Self.ms(.now - start)
        while controller.isActive, visible.count < 2, .now - start < .seconds(3) { await Task.yield() }
        try #require(visible.count == 2)
        return (synchronous, Self.ms(.now - start))
    }

    private func move(
        _ controller: OverlayController, displayID: CGDirectDisplayID, round: Int
    ) async throws -> (moves: [Double], crossings: [Double], drawn: Int) {
        var moves = [Double](), crossings = [Double](), drawn = 0
        let left = try #require(controller.overlayView(for: displayID))
        for i in 0..<120 {
            let x = (i * 31 + round * 17) % 3840
            let point = CGPoint(x: 100_000 + x, y: 200 + (i * 9) % 580)
            let tick = ContinuousClock.now
            controller.overlayView(left, didMovePointerTo: point)
            CATransaction.flush()
            let duration = Self.ms(.now - tick)
            if left.debugPointerLayers.crosshair { drawn += 1 }
            moves.append(duration)
            if x < 31 || (1920..<1951).contains(x) { crossings.append(duration) }
            if i % 15 == 0 { await Task.yield() }
        }
        return (moves, crossings, drawn)
    }
}
#endif
