#if DEBUG
import AppKit
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
@Suite(.serialized)
struct OverlayPickerTransitionTests: OverlayControllerTestSupport {
    private let area = CGRect(x: 100_120, y: 120, width: 300, height: 160)
    private var first: WindowTarget { WindowTarget(id: 71, frame: area, ownerName: "First", title: nil, pid: 71) }
    private var second: WindowTarget { WindowTarget(id: 72, frame: area.offsetBy(dx: 340, dy: 0), ownerName: "Second", title: nil) }

    private func fixture(notifications: NotificationCenter = NotificationCenter()) throws -> OverlayController {
        let controller = try makeController(spaceNotifications: notifications)
        // Picker restarts clear injectedFrames. Keep every later request on the same synthetic displays.
        let frames = try #require(controller.injectedFrames)
        controller.injectedDisplayCapture = { display in try #require(frames[display.id]) }
        controller.injectHoverWindows([first, second])
        return controller
    }

    @Test(arguments: [false, true], [false, true])
    func timerControlsFollowTheModeAcrossChooserReturns(selectsOnScreen: Bool, changesDelay: Bool) throws {
        let controller = try fixture()
        defer { controller.cancel() }
        controller.begin(options: .init(allInOne: .init(selfTimerDelay: 5))) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        view.keyDown(with: try key("d", code: 2))
        if changesDelay { view.keyDown(with: try key("4", code: 21)) }
        view.keyDown(with: try key("w", code: 13))
        let picker = try #require(controller.activeWindowPicker)
        let exit = try #require(selectsOnScreen ? picker.onSelectOnScreen : picker.onBack)
        exit()
        let left = try #require(controller.overlayView(for: Self.displayA.id))
        let right = try #require(controller.overlayView(for: Self.displayB.id))
        let expected = changesDelay ? 10 : 5
        #expect(controller.currentSelfTimerDelay == expected)
        #expect(left.debugSelfTimerBarFrame != nil && right.debugSelfTimerBarFrame == nil)
        #expect(left.debugSelfTimerDelay == expected && right.debugSelfTimerDelay == expected)
        #expect(left.mode == (selectsOnScreen ? .window : .area))
        left.keyDown(with: try key("4", code: 21))
        #expect(controller.currentSelfTimerDelay == 10)
        if selectsOnScreen { left.keyDown(with: try key("r", code: 15)) }
        else { left.keyDown(with: try key("d", code: 2)) }
        #expect(controller.currentSelfTimerDelay == nil)
        #expect(left.debugSelfTimerDelay == nil && right.debugSelfTimerDelay == nil)
        #expect(left.debugSelfTimerBarFrame == nil && right.debugSelfTimerBarFrame == nil)
        right.chooseSelfTimerDelay(2)
        left.keyDown(with: try key("d", code: 2))
        #expect(controller.currentSelfTimerDelay == 10)
        #expect(left.debugSelfTimerDelay == 10 && right.debugSelfTimerDelay == 10)
    }

    @Test func framedTimerUsesTheLastPresetWithoutLeavingItsControlsEnabled() throws {
        let controller = try fixture()
        defer { controller.cancel() }
        var result: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init())) { result = $0 }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        view.keyDown(with: try key("d", code: 2))
        view.keyDown(with: try key("4", code: 21))
        view.keyDown(with: try key("o", code: 31))
        #expect(controller.allInOneMode == .text && view.debugSelfTimerDelay == nil)
        view.keyDown(with: try key("o", code: 31))
        controller.simulateSelection(area)
        _ = try #require(controller.allInOneSetup).debugAct("d")
        guard case .allInOne(.selfTimer(10), let target, _, nil) = result else {
            Issue.record("Expected a 10-second countdown for the framed area")
            return
        }
        #expect(target == area)
    }

    @Test(arguments: [true, false])
    func previewReturnOnlyDeliversPixelsForImmediateScreenshots(timer: Bool) async throws {
        let controller = try fixture()
        defer { controller.cancel() }
        var result: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init())) { result = $0 }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let target = first
        let image = try Self.solidFrame(on: Self.displayA, red: 0, green: 1, blue: 0)
        let preview = try #require(image.cropped(to: area))
        controller.injectWindowSnapshotChoices { _ in [.init(target: target, processID: 71, isOnScreen: true)] }
        controller.injectWindowSnapshots { session, window in
            WindowSnapshot(sessionID: session, target: window, frame: preview, pictureFrame: window.frame,
                           pixelsPerPoint: 2, capturedAt: Date())
        }
        if timer {
            view.debugClickToolbar(.selfTimer)
            view.keyDown(with: try key("4", code: 21))
        }
        view.debugClickToolbar(.window)
        let picker = try #require(controller.activeWindowPicker)
        await picker.reload().value
        try #require(picker.confirmedSnapshot?.frame.image === preview.image)
        #expect(result == nil)
        picker.window?.contentView?.keyDown(with: try key("\r", code: 36))
        if timer {
            guard case .allInOneWindows(.selfTimer(10), let targets, _, _, nil) = result else {
                Issue.record("A preview can choose the timer target but cannot supply its final pixels")
                return
            }
            #expect(targets == [target])
        } else {
            guard case .allInOneWindowSnapshots(let snapshots, .screenshot(nil), _, _, _, _) = result else {
                Issue.record("Expected the confirmed screenshot preview")
                return
            }
            #expect(snapshots.first?.frame.image === preview.image)
        }
    }

    @Test(arguments: [true, false], [true, false])
    func directSelectionKeepsEveryWindowForTranslateAndTimer(timer: Bool, multiple: Bool) throws {
        let controller = try fixture()
        defer { controller.cancel() }
        var result: OverlayController.Outcome?
        var scrollingID: CGWindowID?
        controller.begin(options: .init(allInOne: .init())) { result = $0; scrollingID = $1 }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let covered = first
        let front = WindowTarget(id: 100, frame: covered.frame, ownerName: "Cover", title: nil)
        controller.injectHoverWindows([front, covered, second])
        view.keyDown(with: try key(timer ? "d" : "t", code: timer ? 2 : 17))
        view.keyDown(with: try key("w", code: 13))
        if timer {
            let onScreen = try #require(controller.activeWindowPicker?.onSelectOnScreen)
            onScreen()
        }
        let direct = try #require(controller.overlayView(for: Self.displayA.id))
        try #require(direct.mode == .window)
        let targets = multiple ? [covered, second] : [covered]
        if multiple { direct.setSelectedWindows(targets) } else { direct.setHoveredWindow(covered) }
        direct.keyDown(with: try key("\r", code: 36))
        guard case .allInOneWindows(let choice, let selected, _, _, let frozen) = result else {
            Issue.record("Expected isolated targets instead of the region covered by another window")
            return
        }
        #expect(choice == (timer ? .selfTimer(5) : .translate))
        #expect(selected == targets && frozen == nil && scrollingID == nil)
    }

    @Test func spaceFromAFramedAreaCanStillSelectAndTranslateADismissedPopup() throws {
        let controller = try fixture()
        defer { controller.cancel() }
        var result: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init()), choosing: area) { result = $0 }
        let setup = try #require(controller.allInOneSetup)
        var popup = first
        popup.isPopupMenu = true
        popup.isFocusSensitive = true
        popup.hasPaddedPopupBounds = true
        let visible = area.insetBy(dx: 8, dy: 8)
        let image = try Self.solidFrame(on: Self.displayA, red: 0, green: 1, blue: 0)
        let pixels = try #require(image.cropped(to: visible))
        let behind = WindowTarget(id: 80, frame: area, ownerName: "Behind", title: nil)
        controller.injectWindowCaptureScene([popup, behind])
        controller.injectHoverWindows([behind])
        controller.injectPregrabbedWindow(WindowSnapshot(
            sessionID: UUID(), target: popup, frame: pixels, pictureFrame: visible, pixelsPerPoint: 2, capturedAt: Date()
        ))
        _ = setup.debugAct("space")
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.overlayView(view, didMovePointerTo: CGPoint(x: visible.midX, y: visible.midY))
        #expect(view.hoveredWindow == popup.with(frame: visible))
        view.keyDown(with: try key("t", code: 17))
        view.keyDown(with: try key("\r", code: 36))
        guard case .allInOneWindows(.translate, let targets, _, _, let frozen) = result else {
            Issue.record("Expected the retained popup")
            return
        }
        #expect(targets == [popup.with(frame: visible)])
        let frame = try #require(frozen)
        #expect(frame.frame == visible)
        #expect(frame.color(atPixel: 10, 10)?.hex == "#00FF00")
    }

    @Test(arguments: [true, false], [true, false])
    func captureMethodMatchesTheRestoredSelection(remembers: Bool, selectsOnScreen: Bool) throws {
        let controller = try fixture()
        defer { controller.cancel() }
        var ended = 0
        controller.onDidEnd = { ended += 1 }
        var methods: [CaptureMethod] = []
        controller.onCaptureMethodChange = { methods.append($0) }
        controller.begin(options: .init(remembersMethod: remembers)) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        view.keyDown(with: try key("w", code: 13))
        let picker = try #require(controller.activeWindowPicker)
        let exit = try #require(selectsOnScreen ? picker.onSelectOnScreen : picker.onBack)
        exit()
        #expect(methods.last == (remembers ? (selectsOnScreen ? .window : .area) : nil))
        #expect(controller.isActive && controller.activeWindowPicker == nil)
        #expect(ended == 0, "The initiating shortcut still owns this selection")
        controller.cancel()
        #expect(ended == 1)
    }

    @Test(arguments: [true, false], [true, false])
    func pickerStopsItsPreviewBeforeSelectionResumes(selectsOnScreen: Bool, takesScreenshot: Bool) throws {
        let controller = try fixture()
        defer { controller.cancel() }
        var preview = false
        var stops = 0
        var result: OverlayController.Outcome?
        controller.onRecordingSetupChange = { _, _, choices in preview = choices.output == .studio && choices.camera }
        controller.onRecordingPickerDismissed = { stops += 1; preview = false }
        controller.onCaptureMethodChange = { _ in Issue.record("All-In-One cannot change Capture Area's saved method") }
        controller.begin(options: .init(allInOne: .init(), remembersMethod: true)) { result = $0 }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        view.keyDown(with: try key("r", code: 15))
        view.keyDown(with: try key("w", code: 13))
        let picker = try #require(controller.activeWindowPicker)
        let change = try #require(picker.onRecordingChange)
        change(first, .init(output: .studio, camera: true))
        try #require(preview)
        let exit = try #require(selectsOnScreen ? picker.onSelectOnScreen : picker.onBack)
        exit()
        #expect(controller.isActive && !controller.didSetUpRecording && result == nil)
        #expect(!preview && stops == 1)
        change(first, .init(output: .studio, camera: true))
        let restored = try #require(controller.overlayView(for: Self.displayA.id))
        if takesScreenshot {
            restored.debugClickToolbar(.area)
            controller.overlayViewDidRequestDisplayCapture(restored)
            guard case .allInOne(.screenshot(nil), _, _, _) = result else {
                Issue.record("Expected a screenshot")
                return
            }
        } else {
            controller.overlayViewDidCancel(restored)
            guard case .cancelled = result else {
                Issue.record("Expected cancellation")
                return
            }
        }
        #expect(!preview && stops == 1)
    }
}
#endif
