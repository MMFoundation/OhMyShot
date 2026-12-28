import AppKit
import OMSCore
import Testing
@testable import OMSUI

/// The control bar while recording is paused: the dot gives way to a pause symbol, the time pulses, and Resume is lit.
@MainActor
struct RecordingControlBarTests {
    @Test func menuReportsSurvivingSourcesEvenWithoutShowingTheFloatingBar() {
        let none = String(localized: "No Sound", bundle: .module)
        let system = String(localized: "Computer Audio", bundle: .module)
        let mic = String(localized: "Microphone", bundle: .module)
        let denied = String(localized: "Microphone access is off", bundle: .module)
        #expect(RecordingControlBar.audioStatus(computer: false, microphone: .none) == none)
        #expect(RecordingControlBar.audioStatus(computer: true, microphone: .none) == system)
        #expect(RecordingControlBar.audioStatus(computer: false, microphone: .metered) == mic)
        #expect(RecordingControlBar.audioStatus(computer: true, microphone: .metered) == "\(system) · \(mic)")
        #expect(RecordingControlBar.audioStatus(computer: true, microphone: .denied) == "\(system) · \(denied)")
        #expect(RecordingControlBar.audioStatus(computer: false, microphone: .denied) == "\(none) · \(denied)")
        #expect(RecordingControlBar.audioStatus(computer: false, microphone: .metered, muted: true).hasPrefix(none))
        #expect(RecordingControlBar.audioStatus(computer: false, microphone: .metered, microphoneStalled: true).hasPrefix(none))
        #expect(RecordingControlBar.audioStatus(computer: true, microphone: .metered, systemStalled: true).hasPrefix(mic))
    }

    private func bar() -> ControlBarView {
        ControlBarView(actions: RecordingControlBar.Actions(pause: {}, resume: {}, restart: {}, delete: {}, stop: {}))
    }

    private func controls(in bar: ControlBarView) throws -> NSStackView {
        func find(in view: NSView) -> NSStackView? {
            if let stack = view as? NSStackView, stack.arrangedSubviews.contains(where: { $0 is CardButton }) { return stack }
            return view.subviews.lazy.compactMap { find(in: $0) }.first
        }
        return try #require(find(in: bar))
    }

    private func pausedLook(in bar: ControlBarView) throws -> (pulses: Bool, resumeLit: Bool, markShown: Bool) {
        let views = try controls(in: bar).arrangedSubviews
        let time = try #require(views.compactMap { $0 as? NSTextField }.first)
        let mark = try #require(views.flatMap(\.subviews).compactMap { $0 as? NSImageView }.first)
        let button = try #require(views.compactMap { $0 as? CardButton }.first { ["pause.fill", "play.fill"].contains($0.symbolName) })
        return (time.layer?.animation(forKey: "paused") != nil, button.isSelected, !mark.isHidden)
    }

    @Test func recordingLooksAsItDid() throws {
        let view = bar()
        view.update(elapsed: .seconds(42), paused: false)
        #expect(try pausedLook(in: view) == (false, false, false))
    }

    @Test func pausedLightsResumeAndPulsesTheTime() throws {
        let view = bar()
        view.update(elapsed: .seconds(42), paused: true)
        let look = try pausedLook(in: view)
        #expect(look.resumeLit)
        #expect(look.markShown)
        // Never under Reduce Motion.
        #expect(look.pulses == !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        view.update(elapsed: .seconds(43), paused: false)
        #expect(try pausedLook(in: view) == (false, false, false))
    }

    @Test func changingReduceMotionWhilePausedRemovesAndReinstallsThePulse() throws {
        let view = bar()
        view.update(elapsed: .seconds(42), paused: true)
        for reduceMotion in [false, true, true, false] {
            view.updateTimePulse(reduceMotion: reduceMotion)
            #expect(try pausedLook(in: view) == (!reduceMotion, true, true))
        }
        view.update(elapsed: .seconds(43), paused: false)
        view.updateTimePulse(reduceMotion: false)
        #expect(try pausedLook(in: view) == (false, false, false))
    }

    /// Delete's question stands still in the time's place, and the pulse comes back when the question goes.
    @Test func aQuestionStopsThePulse() throws {
        let view = bar()
        view.update(elapsed: .seconds(42), paused: true)
        let buttons = try controls(in: view).arrangedSubviews.compactMap { $0 as? CardButton }
        let delete = try #require(buttons.first { $0.symbolName == "trash" })
        try #require(delete.accessibilityPerformPress())
        let look = try pausedLook(in: view)
        #expect(!look.pulses)
        #expect(look.resumeLit)
    }

    @Test func microphoneChipTogglesMuteAndDrawChipTracksCallback() throws {
        var muteClicks = 0
        let withMicAndDraw = ControlBarView(
            actions: RecordingControlBar.Actions(
                pause: {}, resume: {}, restart: {}, delete: {}, stop: {},
                toggleMicrophoneMute: { muteClicks += 1 },
                drawOnScreen: {}
            ),
            showsMicrophone: true
        )
        let views = try controls(in: withMicAndDraw).arrangedSubviews
        #expect(views.contains { ($0 as? CardButton)?.symbolName == "hand.draw" })
        let mute = String(localized: "Mute Microphone", bundle: .module)
        let mic = try #require(views.compactMap { $0 as? NSControl }.first { $0.accessibilityLabel() == mute })
        #expect(mic.accessibilityValue() as? String == String(localized: "On", bundle: .module))
        try #require(mic.accessibilityPerformPress())
        #expect(muteClicks == 1)
        withMicAndDraw.updateMicrophone(muted: true)
        #expect(mic.accessibilityValue() as? String == String(localized: "Muted", bundle: .module))
        withMicAndDraw.updateMicrophone(muted: false)
        #expect(mic.accessibilityValue() as? String == String(localized: "On", bundle: .module))

        let withoutDraw = try controls(in: bar()).arrangedSubviews
        #expect(!withoutDraw.contains { ($0 as? CardButton)?.symbolName == "hand.draw" })
    }

    @Test func stalledMicrophoneCanRecoverWhileDeniedMicrophoneStaysDisabled() throws {
        let view = ControlBarView(
            actions: .init(pause: {}, resume: {}, restart: {}, delete: {}, stop: {}, toggleMicrophoneMute: {}),
            showsMicrophone: true
        )
        let controls = try controls(in: view).arrangedSubviews.compactMap { $0 as? NSControl }
        let mute = String(localized: "Mute Microphone", bundle: .module)
        let mic = try #require(controls.first { $0.accessibilityLabel() == mute })
        view.updateMicrophone(muted: true)
        view.updateMicrophone(stalled: true)
        let stalled = String(localized: "The microphone stopped sending sound. It may have been disconnected.", bundle: .module)
        #expect(mic.accessibilityLabel() == stalled)
        #expect(mic.accessibilityValue() == nil)
        #expect(mic.accessibilityRole() == .button)
        view.updateMicrophone(stalled: false)
        #expect(mic.accessibilityValue() as? String == String(localized: "Muted", bundle: .module))
        view.showMicrophoneDenied()
        view.updateMicrophone(stalled: false)
        view.updateMicrophone(muted: false)
        let denied = String(localized: "Microphone access is off, so this recording has no microphone sound. Turn on OhMyShot in System Settings › Privacy & Security › Microphone.", bundle: .module)
        #expect(mic.accessibilityLabel() == denied)
        #expect(mic.accessibilityRole() == .image)
        #expect(mic.accessibilityValue() == nil)
        #expect(!mic.accessibilityPerformPress())
    }

    @Test func liveSizeReadoutShowsAndHidesWithTargetBytes() throws {
        let view = bar()
        let stack = try controls(in: view)
        func visibleLabels() -> [String] {
            stack.arrangedSubviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.map(\.stringValue)
        }
        let initial = visibleLabels()
        try #require(initial.count == 1)
        view.update(fileBytes: 4_200_000, targetBytes: 10_000_000)
        let size = "\(RecordingSizeTarget.formatBytes(4_200_000)) / \(RecordingSizeTarget.formatBytes(10_000_000))"
        #expect(visibleLabels() == initial + [size])
        view.update(fileBytes: 0, targetBytes: 0)
        #expect(visibleLabels() == initial)
    }

    @Test func liveSizeAndTargetStayAccessibleThroughPauseAndThresholdChanges() throws {
        let view = bar()
        let stack = try controls(in: view)
        let target = 10_000_000
        let limit = RecordingSizeTarget.formatBytes(target)
        let cases: [(Int, NSColor)] = [(-1, .secondaryLabelColor), (8_000_000, .systemOrange), (target, .systemRed)]
        for (bytes, color) in cases {
            view.update(fileBytes: bytes, targetBytes: target)
            let current = RecordingSizeTarget.formatBytes(max(0, bytes))
            let value = String(localized: "Recording size: \(current) of \(limit) target", bundle: .module)
            let size = try #require(stack.arrangedSubviews.compactMap { $0 as? NSTextField }.first { $0.toolTip == value })
            #expect(size.textColor == color)
            #expect((view.accessibilityValue() as? String)?.contains(value) == true)
            view.update(elapsed: .seconds(5), paused: true)
            #expect((view.accessibilityValue() as? String)?.contains(value) == true)
        }
        for hidden in [nil, 0, -1] {
            view.update(fileBytes: 100, targetBytes: target)
            view.update(fileBytes: 100, targetBytes: hidden)
            let time = RecordingControlBar.format(.seconds(5))
            #expect(view.accessibilityValue() as? String == String(localized: "Paused at \(time)", bundle: .module))
        }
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
        for _ in 0..<2 {
            card.setHovering(true)
            #expect(card.notice == nil)
            card.setHovering(false)
            #expect(card.notice == report.badgeText)
        }
    }
}
