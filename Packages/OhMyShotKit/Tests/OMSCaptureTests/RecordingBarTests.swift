import AppKit
import AVFoundation
import OMSCore
import Testing
@testable import OMSCapture

/// The recording bar's microphone and camera chips, which open menus: they name what they record.
@MainActor
struct RecordingBarTests {
    /// The chip VoiceOver calls `name`.
    private func chip(_ name: String, in bar: RecordingBar) -> NSButton? {
        func buttons(in view: NSView) -> [NSButton] {
            view.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? buttons(in: $0) }
        }
        return buttons(in: bar).first { $0.accessibilityLabel() == name }
    }

    /// The test runner may have been refused the microphone or camera, which steps their chips back instead.
    nonisolated private static var mayAsk: Bool {
        [AVMediaType.audio, .video].allSatisfy { [.authorized, .notDetermined].contains(AVCaptureDevice.authorizationStatus(for: $0)) }
    }

    @Test(.enabled(if: mayAsk)) func aChipThatIsOnNamesItsDevice() throws {
        var asked: [(RecordingBar.Toggle, String)] = []
        let bar = RecordingBar(choices: RecordingChoices(microphone: true, microphoneID: "usb-1", camera: true)) { toggle, id in
            asked.append((toggle, id))
            return toggle == .microphone ? "Studio Mic" : "FaceTime HD Camera"
        }
        let microphone = try #require(chip("Microphone", in: bar))
        let camera = try #require(chip("Camera", in: bar))
        #expect(microphone.toolTip == "Microphone: Studio Mic")
        #expect(microphone.accessibilityValue() as? String == "Studio Mic")
        #expect(camera.toolTip == "Camera: FaceTime HD Camera")
        #expect(camera.accessibilityValue() as? String == "FaceTime HD Camera")
        // Each device is asked for once, however often the bar updates.
        bar.update(RecordingChoices(microphone: true, microphoneID: "usb-1", camera: true))
        #expect(asked.count == 2)
        #expect(asked.contains { $0.0 == .microphone && $0.1 == "usb-1" })
    }

    @Test func aChipThatIsOffSaysSoAndAsksNothing() throws {
        var asked = 0
        let bar = RecordingBar(choices: RecordingChoices()) { _, _ in
            asked += 1
            return "Studio Mic"
        }
        let microphone = try #require(chip("Microphone", in: bar))
        let camera = try #require(chip("Camera", in: bar))
        #expect(microphone.toolTip == "Choose a microphone to record")
        #expect(microphone.accessibilityValue() as? String == "No Microphone")
        #expect(camera.accessibilityValue() as? String == "No Camera")
        #expect(chip("Show Clicks", in: bar)?.accessibilityValue() as? String == "Off")
        #expect(asked == 0)
    }

    /// Without a name (no access yet), the chip says what it does, and VoiceOver hears that it is on.
    @Test(.enabled(if: mayAsk)) func aChipWithoutANameSaysWhatItDoes() throws {
        let bar = RecordingBar(choices: RecordingChoices(microphone: true)) { _, _ in nil }
        let microphone = try #require(chip("Microphone", in: bar))
        #expect(microphone.toolTip == "Choose a microphone to record")
        #expect(microphone.accessibilityValue() as? String == "On")
    }

    /// `U-23` + Studio single-window camera: Updating `recordsWindow` from `true` to `false` re-enables Camera
    /// and Show Keystrokes for Video, while Studio allows both even for single-window recordings.
    @Test func updatingRecordsWindowFromTrueToFalseEnablesCameraAndKeystrokes() throws {
        let bar = RecordingBar(choices: RecordingChoices(output: .video), recordsWindow: true)
        let camera = try #require(chip("Camera", in: bar))
        let keystrokes = try #require(chip("Show Keystrokes", in: bar))
        #expect(bar.recordsWindow)
        #expect(!camera.isEnabled && !keystrokes.isEnabled)

        // Single-window Studio composites camera and keystrokes itself, so both chips stay enabled.
        bar.update(RecordingChoices(output: .studio), recordsWindow: true)
        #expect(bar.recordsWindow)
        #expect(camera.isEnabled && keystrokes.isEnabled)

        bar.update(RecordingChoices(output: .video), recordsWindow: false)
        #expect(!bar.recordsWindow)
        #expect(camera.isEnabled && keystrokes.isEnabled)
    }

    /// `U-21`: In Studio output mode, Show Clicks and Show Keystrokes tooltips explain they are recorded for
    /// Studio and remain editable after recording.
    @Test func studioTooltipsExplainClicksAndKeystrokesAreEditableAfterRecording() throws {
        let bar = RecordingBar(choices: RecordingChoices(output: .studio), recordsWindow: false)
        let clicks = try #require(chip("Show Clicks", in: bar))
        #expect(clicks.toolTip?.contains("Studio") == true)
        #expect(clicks.toolTip?.contains("after recording") == true)
        if CGPreflightListenEventAccess() {
            let keystrokes = try #require(chip("Show Keystrokes", in: bar))
            #expect(keystrokes.toolTip?.contains("Studio") == true)
            #expect(keystrokes.toolTip?.contains("after recording") == true)
        }
    }

    /// Deterministic fake monitor for `F-18` microphone level lifecycle tests (zero hardware access).
    private final class MockLevelMonitor: MicrophoneLevelMonitoring {
        var startedDeviceIDs: [String] = []
        var stopCount = 0
        var emit: ((CGFloat) -> Void)?

        func start(deviceID: String, onLevel: @escaping (CGFloat) -> Void) {
            startedDeviceIDs.append(deviceID)
            emit = onLevel
        }

        func stop() {
            stopCount += 1
            emit = nil
        }
    }

    /// `F-18`: Picking a microphone while access is `.notDetermined` requests permission immediately and only
    /// enables the microphone when granted; turning it off never prompts.
    @Test func choosingMicrophoneRequestsPermissionImmediatelyWhenNotDetermined() async throws {
        let bar = RecordingBar(choices: RecordingChoices())
        var status: AVAuthorizationStatus = .notDetermined
        var requestCount = 0
        var grantResult = true
        var selected: [String?] = []

        bar.microphoneAuthorizationStatus = { status }
        bar.requestMicrophoneAccess = {
            requestCount += 1
            if grantResult { status = .authorized }
            return grantResult
        }
        bar.onMicrophone = { selected.append($0) }

        // Turning microphone off does not prompt.
        bar.chooseMicrophone(nil)
        #expect(requestCount == 0 && selected == [nil])

        // Picking a mic when denied does not enable it.
        grantResult = false
        bar.chooseMicrophone("usb-1")
        for _ in 0..<40 where requestCount == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(10))
        #expect(requestCount == 1 && selected == [nil])

        // Picking a mic when granted calls onMicrophone with the chosen ID.
        grantResult = true
        bar.chooseMicrophone("usb-1")
        for _ in 0..<40 where selected.count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(requestCount == 2 && selected == [nil, "usb-1"])
    }

    /// `F-18`: Live input-level monitoring runs only while the setup bar is attached, visible, microphone is
    /// enabled with audio output, and audio permission is granted — with clean teardown on hide/GIF/detach/stop.
    @Test func microphoneLevelMonitorLifecycleTracksWindowVisibilityOutputAndPermission() throws {
        var status: AVAuthorizationStatus = .notDetermined
        var monitors: [MockLevelMonitor] = []

        let bar = RecordingBar(choices: RecordingChoices(microphone: true, microphoneID: "usb-1"))
        bar.microphoneAuthorizationStatus = { status }
        bar.makeLevelMonitor = {
            let monitor = MockLevelMonitor()
            monitors.append(monitor)
            return monitor
        }

        // Detached or ungranted: zero monitors created.
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 100))
        window.contentView = host
        host.addSubview(bar)
        #expect(monitors.isEmpty && !bar.isMonitoringMicrophoneLevel)

        // Authorized with mic on: monitor starts and feeds input level.
        status = .authorized
        bar.update(RecordingChoices(microphone: true, microphoneID: "usb-1"))
        #expect(monitors.count == 1 && bar.isMonitoringMicrophoneLevel)
        #expect(monitors[0].startedDeviceIDs == ["usb-1"])
        monitors[0].emit?(0.65)
        #expect(bar.microphoneInputLevel == 0.65)

        // Switching to a different microphone tears down the first monitor and starts a new one.
        bar.update(RecordingChoices(microphone: true, microphoneID: "usb-2"))
        #expect(monitors[0].stopCount == 1)
        #expect(monitors.count == 2 && monitors[1].startedDeviceIDs == ["usb-2"])

        // Switching to GIF (no audio) stops monitoring and clears level.
        bar.update(RecordingChoices(output: .gif, microphone: true, microphoneID: "usb-2"))
        #expect(monitors[1].stopCount == 1 && !bar.isMonitoringMicrophoneLevel && bar.microphoneInputLevel == 0)

        // Switching back to Video restarts monitoring; hiding the bar tears it down.
        bar.update(RecordingChoices(output: .video, microphone: true, microphoneID: "usb-2"))
        #expect(monitors.count == 3 && bar.isMonitoringMicrophoneLevel)
        bar.isHidden = true
        #expect(monitors[2].stopCount == 1 && !bar.isMonitoringMicrophoneLevel)
        bar.isHidden = false
        #expect(monitors.count == 4 && bar.isMonitoringMicrophoneLevel)

        // Explicit stopLevelMonitoring prevents further restarts before recording starts.
        bar.stopLevelMonitoring()
        #expect(monitors[3].stopCount == 1 && !bar.isMonitoringMicrophoneLevel)
        bar.update(RecordingChoices(output: .video, microphone: true, microphoneID: "usb-2"))
        #expect(monitors.count == 4 && !bar.isMonitoringMicrophoneLevel)

        bar.removeFromSuperview()
    }

    @Test func resolutionChipShowsForWindowAndDisplayAndFiltersUpscaleOptions() throws {
        let bar = RecordingBar(
            choices: RecordingChoices(resolution: .p1080),
            recordsWindow: false,
            showsResolution: true,
            sourcePixelSize: CGSize(width: 3024, height: 1964)
        )
        let resolutionChip = try #require(chip("Resolution", in: bar))
        #expect(!resolutionChip.isHidden)
        #expect(resolutionChip.accessibilityValue() as? String == "1080p")

        let menu = bar.makeResolutionMenu()
        let options = menu.items.compactMap { $0.representedObject as? String }
        // 3024×1964 is smaller than 4K (3840×2160), so 4K is omitted while 1440p, 1080p, 720p are shown.
        #expect(options == [
            RecordingResolution.native.rawValue,
            RecordingResolution.p1440.rawValue,
            RecordingResolution.p1080.rawValue,
            RecordingResolution.p720.rawValue,
        ])

        var chosen: RecordingResolution?
        bar.onResolution = { chosen = $0 }
        let p720 = try #require(menu.items.first { ($0.representedObject as? String) == RecordingResolution.p720.rawValue })
        _ = p720.target?.perform(p720.action, with: p720)
        #expect(chosen == .p720)

        // Switching to a custom area hides the resolution chip.
        bar.update(RecordingChoices(resolution: .p1080), showsResolution: false)
        #expect(resolutionChip.isHidden)
    }

    @Test func targetSizeChipDisplaysActiveLimitAndTogglesAutoStop() throws {
        let bar = RecordingBar(choices: RecordingChoices(targetSizeMB: 0, stopsAtTargetSize: false))
        let sizeChip = try #require(chip("Target File Size", in: bar))
        #expect(sizeChip.accessibilityValue() as? String == "Off")

        bar.update(RecordingChoices(targetSizeMB: 25, stopsAtTargetSize: true))
        #expect(sizeChip.accessibilityValue() as? String == RecordingSizeTarget.formatTargetMB(25))

        var reported: (Int, Bool)?
        bar.onTargetSize = { reported = ($0, $1) }
        let menu = bar.makeTargetSizeMenu()
        let tenMB = try #require(menu.items.first { $0.tag == 10 })
        _ = tenMB.target?.perform(tenMB.action, with: tenMB)
        #expect(reported?.0 == 10 && reported?.1 == true)

        let autoStop = try #require(menu.items.last)
        #expect(autoStop.isEnabled && autoStop.state == .on)
        _ = autoStop.target?.perform(autoStop.action, with: autoStop)
        #expect(reported?.0 == 25 && reported?.1 == false)
    }

    @Test func cursorCameraChipConfiguresClickToZoomUpTo10xAndFollowMouse() throws {
        let bar = RecordingBar(choices: RecordingChoices())
        let cursorChip = try #require(chip("Cursor Zoom & Follow", in: bar))
        #expect(cursorChip.isEnabled)
        #expect(cursorChip.accessibilityValue() as? String == "Off")

        var callback: (Bool, Double, Bool, Double)?
        bar.onCursorCamera = { callback = ($0, $1, $2, $3) }

        let menu = bar.makeCursorCameraMenu()
        // Toggle Click to Zoom on.
        let clickItem = try #require(menu.items.first { $0.title.contains("Zoom on Clicks") })
        _ = clickItem.target?.perform(clickItem.action, with: clickItem)
        #expect(callback?.0 == true && callback?.1 == 2.5)

        // Pick 10× zoom level from submenu.
        let levelSubmenu = try #require(menu.items.first { $0.title.contains("Click Zoom Level") }?.submenu)
        let tenX = try #require(levelSubmenu.items.first { ($0.representedObject as? Double) == 10.0 })
        _ = tenX.target?.perform(tenX.action, with: tenX)
        #expect(callback?.0 == true && callback?.1 == 10.0)

        // Toggle Follow Mouse on.
        let followItem = try #require(menu.items.first { $0.title.contains("Follow Mouse Pointer") })
        _ = followItem.target?.perform(followItem.action, with: followItem)
        #expect(callback?.2 == true)

        // Active state reflects both modes, and GIF mode disables the chip.
        bar.update(RecordingChoices(output: .video, clickToZoom: true, clickZoomScale: 10.0, followMouse: true, followZoomScale: 3.0))
        #expect((cursorChip.accessibilityValue() as? String)?.contains("10×") == true)
        #expect((cursorChip.accessibilityValue() as? String)?.contains("3×") == true)

        bar.update(RecordingChoices(output: .gif, clickToZoom: true, clickZoomScale: 10.0))
        #expect(!cursorChip.isEnabled)
    }
}
