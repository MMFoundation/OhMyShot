import AppKit
import OMSCore
import Testing
@testable import OMSUI

/// The control bar while recording is paused: the dot gives way to a pause symbol, the time pulses, and Resume is lit.
@MainActor
struct RecordingControlBarTests {
    private func bar() -> ControlBarView {
        ControlBarView(actions: RecordingControlBar.Actions(pause: {}, resume: {}, restart: {}, delete: {}, stop: {}))
    }

    @Test func recordingLooksAsItDid() {
        let view = bar()
        view.update(elapsed: .seconds(42), paused: false)
        #expect(view.debugPausedLook == (false, false, false))
    }

    @Test func pausedLightsResumeAndPulsesTheTime() {
        let view = bar()
        view.update(elapsed: .seconds(42), paused: true)
        let look = view.debugPausedLook
        #expect(look.resumeLit)
        #expect(look.markShown)
        // Never under Reduce Motion.
        #expect(look.pulses == !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        view.update(elapsed: .seconds(43), paused: false)
        #expect(view.debugPausedLook == (false, false, false))
    }

    /// Delete's question stands still in the time's place, and the pulse comes back when the question goes.
    @Test func aQuestionStopsThePulse() {
        let view = bar()
        view.update(elapsed: .seconds(42), paused: true)
        view.debugPressDelete()
        #expect(!view.debugPausedLook.pulses)
        #expect(view.debugPausedLook.resumeLit)
    }

    @Test func microphoneChipTogglesMuteAndDrawChipTracksCallback() {
        var muteClicks = 0
        let withMicAndDraw = ControlBarView(
            actions: RecordingControlBar.Actions(
                pause: {}, resume: {}, restart: {}, delete: {}, stop: {},
                toggleMicrophoneMute: { muteClicks += 1 },
                drawOnScreen: {}
            ),
            showsMicrophone: true
        )
        #expect(withMicAndDraw.debugHasDrawButton)
        #expect(!withMicAndDraw.debugMicrophoneMuted)
        withMicAndDraw.debugClickMicrophone()
        #expect(muteClicks == 1)
        withMicAndDraw.updateMicrophone(muted: true)
        #expect(withMicAndDraw.debugMicrophoneMuted)
        withMicAndDraw.updateMicrophone(muted: false)
        #expect(!withMicAndDraw.debugMicrophoneMuted)

        let withoutDraw = bar()
        #expect(!withoutDraw.debugHasDrawButton)
    }

    @Test func liveSizeReadoutShowsAndHidesWithTargetBytes() {
        let view = bar()
        #expect(view.debugSizeText == nil)
        view.update(fileBytes: 4_200_000, targetBytes: 10_000_000)
        #expect(view.debugSizeText?.contains("/") == true)
        view.update(fileBytes: 0, targetBytes: 0)
        #expect(view.debugSizeText == nil)
    }

    @Test(arguments: [6_500_000, 10_000_000, 12_300_000])
    func quickAccessCardDisplaysRecordingSizeReportWhenResting(actualBytes: Int) {
        let context = CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let image = context.makeImage()!
        let report = RecordingSizeReport(actualBytes: actualBytes, targetBytes: 10_000_000)
        let item = QuickAccessItem(
            id: UUID(),
            kind: .recording,
            fileURL: URL(filePath: "/tmp/test.mp4"),
            thumbnail: image,
            pixelWidth: 1920,
            pixelHeight: 1080,
            displayID: 1,
            duration: 12,
            recordingSizeReport: report
        )
        let card = CaptureCardView(item: item, size: .medium)
        #expect(card.notice == report.badgeText)
        #expect((card.accessibilityValue() as? String)?.contains(report.summary) == true)
        card.setHovering(true)
        #expect(card.notice == nil)
        card.setHovering(false)
        #expect(card.notice == report.badgeText)
        card.setHovering(true)
        #expect(card.notice == nil)
        card.setHovering(false)
        #expect(card.notice == report.badgeText)
    }
}
