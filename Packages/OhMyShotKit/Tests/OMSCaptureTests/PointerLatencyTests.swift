#if DEBUG
import AppKit
import Foundation
import OMSCore
import QuartzCore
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

    /// Optional CPU replay of the picker. Uses generated frames and leaves the physical cursor alone.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_POINTER_BENCHMARK"] == "1"), .timeLimit(.minutes(3)))
    func dualRetinaPointerLatency() async throws {
        let displays = (0..<2).map { i in
            DisplayInfo(id: CGDirectDisplayID(101 + i), name: "Fixture", frame: CGRect(x: 100_000 + 1920 * i, y: 0, width: 1920, height: 1080),
                        pixelSize: CGSize(width: 3840, height: 2160), backingScale: 2, maximumPotentialEDR: 1)
        }
        let layout = DisplayLayout(displays: displays)
        let frames = try Dictionary(uniqueKeysWithValues: displays.map { display in
            let frame = try OverlayPanelTestFixtures.solidFrame(on: display, color: CGColor(srgbRed: 0.12, green: 0.32, blue: 0.64, alpha: 1))
            return (display.id, frame)
        })
        let controller = OverlayController(layoutProvider: { layout }, capturer: ScreenCapturer(content: ShareableContentCache()), spaceNotifications: NotificationCenter())
        controller.presentsPanels = false
        defer { controller.cancel() }
        controller.injectedCursorVisibility = OverlayCursorVisibility(hide: {}, unhide: {}, keepHidden: {})
        controller.injectedDisplayCapture = { _ in throw CancellationError() }
        controller.injectHoverWindows([])
        controller.shortcutHints = .always
        controller.freezesScreen = true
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
