import AppKit
import Carbon.HIToolbox
import Testing
@testable import OMSCore
@testable import OMSRecording
@testable import OMSStudio

struct StudioInputTimingRegressionTests {
    @Test func delayedDeliveryKeepsEventTimesThroughTrimming() throws {
        let recorder = TelemetryRecorder()
        recorder.begin(area: CGRect(x: 10, y: 20, width: 100, height: 80), pixelsPerPoint: 2)
        recorder.keyMode = .shortcuts
        var secure = false
        recorder.isSecureInputOn = { secure }
        // Never start the tap. Hand it synthetic events together, after they would have happened.
        let monitor = recorder.makeKeyMonitor()
        var overlay: [Keystroke] = []
        monitor.onPress = { overlay.append($0) }
        func deliver(_ time: Double, _ modifiers: NSEvent.ModifierFlags = .command) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: time, windowNumber: 0, context: nil,
                characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: UInt16(kVK_ANSI_A)
            ))
            monitor.handle(.keyDown, try #require(event.cgEvent))
        }
        try deliver(100.125)
        try deliver(100.250, [])
        #expect(!monitor.isRunning && overlay.count == 2)
        monitor.onPress = nil
        secure = true
        try deliver(100.375)
        secure = false
        try deliver(100.625)
        let telemetry = recorder.stop()
        #expect(telemetry.keys.map(\.time) == [100.125, 100.25, 100.625])
        #expect(telemetry.keys.map(\.characters) == ["a", "", "a"])
        let movie = telemetry.retimed(start: 100, pauses: [100.375...100.5], movieDuration: 1)
        let captions = StudioRenderer.captions(for: movie.keys, mode: .shortcuts)
        #expect(captions.map(\.start) == [0.125, 0.5])
        #expect(captions.map(\.text) == ["⌘A", "⌘A"])
    }

    @Test func sameGeometryCursorsChangeAndFailedConversionsRetry() {
        func image(_ color: NSColor) -> NSImage {
            NSImage(size: CGSize(width: 16, height: 16), flipped: false) { rect in
                color.setFill()
                rect.fill()
                return true
            }
        }
        let a = image(.red), b = image(.blue)
        let recorder = TelemetryRecorder()
        recorder.begin(area: CGRect(x: 0, y: 0, width: 100, height: 80), pixelsPerPoint: 2)
        let first = recorder.cursorIndex(image: a, hotSpot: .zero, at: 0)
        recorder.sample(at: 0, location: .zero, cursor: first)
        let failed = recorder.cursorIndex(image: b, hotSpot: .zero, at: 0.01) { _, _ in nil }
        #expect(failed == first && recorder.snapshot().cursors.count == 1)
        let second = recorder.cursorIndex(image: b, hotSpot: .zero, at: 0.02)
        #expect(second != first)
        recorder.sample(at: 0.02, location: .zero, cursor: second)
        #expect(recorder.cursorIndex(image: a, hotSpot: .zero, at: 0.03) == first)
        let saved = recorder.stop()
        #expect(saved.samples.map(\.cursor) == [0, 1])
        #expect(Set(saved.cursors.map(\.png)).count == 2)
    }

    @Test func aSteadyCursorRechecksForInPlaceChangesWithoutEncodingEveryTick() {
        let recorder = TelemetryRecorder()
        let image = NSImage(size: CGSize(width: 16, height: 16))
        var encodings = 0
        for frame in 0..<60 {
            let time = Double(frame) / 60
            _ = recorder.cursorIndex(image: image, hotSpot: .zero, at: time) { _, _ in
                encodings += 1
                return Data([frame < 30 ? 1 : 2])
            }
        }
        #expect((8...11).contains(encodings))
        #expect(recorder.stop().cursors.map(\.png) == [Data([1]), Data([2])])
    }
}
