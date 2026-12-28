import AppKit
import CoreGraphics
import Foundation
import OMSCore
import SwiftUI
import Testing
@testable import OMSUI

@MainActor
struct ReplayUITests {
    @Test func preflightProtectsOnlyAffectedFootageAndDoesNotWriteBeforeApproval() throws {
        let suite = "ReplayPreflight-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.replayTargetMode = .selectedDisplays
        settings.replayDuration = .minute1
        settings.recordingMicrophoneID = "A"
        settings.replaySound = .all
        settings.replayFrameRate = 60
        let footage: [UInt32: TimeInterval] = [1: 0, 2: 37]
        func affected(_ change: ReplaySettingsChange, keeping targets: Set<UInt32> = [], lowPower: Bool = false) -> Set<UInt32> {
            change.affectedDisplays(in: settings, footage: footage, keeping: targets, lowPower: lowPower)
        }
        let primary = ReplaySettingsChange.target(.primaryDisplay)
        #expect(affected(primary, keeping: [1]) == [2])
        #expect(affected(.target(.selectedDisplays), keeping: [1, 2, 3]).isEmpty)
        #expect(affected(.target(.selectedDisplays), keeping: [2]) == [1])
        #expect(primary.affectedDisplays(in: settings, footage: [:], lowPower: false).isEmpty)
        #expect(affected(.duration(.seconds30)) == [2])
        #expect(affected(.duration(.minutes2)).isEmpty)
        #expect(affected(.frameRate(30), lowPower: true).isEmpty)
        #expect(affected(.frameRate(30)) == [1, 2])
        #expect(affected(.microphone("A")).isEmpty)
        #expect(affected(.microphone("B")) == [1, 2])
        #expect(settings.recordingMicrophoneID == "A" && settings.replayTargetMode == .selectedDisplays)
        settings.replaySound = .system
        #expect(affected(.microphone("B")).isEmpty)
        primary.apply(to: settings)
        #expect(settings.replayTargetMode == .primaryDisplay)
    }

    @Test func blockedSourceDirectsToThatPermissionAndWaitsForFirstFrame() {
        let model = ReplayOverlayModel()
        let view = ReplayOverlayView(model: model)
        var opened: [Permission] = [], saves = 0, requests = 0
        model.isEnabled = true
        model.accessWarning = "Blocked"
        model.onOpenPermission = { opened.append($0) }
        model.onSetEnabled = { if $0 { requests += 1 } }
        model.onSave = { _ in saves += 1 }
        for action in [ReplayOverlayModel.PermissionAction.screenSettings, .microphoneSettings, .requestingMicrophone] {
            model.permissionAction = action
            #expect(model.phase == .unavailable)
            #expect(view.permissionDetail != nil && view.permissionDetail != Text(verbatim: "Blocked"))
            model.feedback = .warning("Blocked")
            #expect(model.visibleFeedback == nil)
            model.feedback = .warning("Separate file failure")
            #expect(model.visibleFeedback == .warning("Separate file failure"))
            model.performPrimaryAction()
        }
        #expect(opened == [.screenRecording, .microphone] && requests == 0 && saves == 0)
        model.permissionAction = .requestMicrophone
        model.performPrimaryAction()
        #expect(requests == 1)
        model.permissionAction = .microphoneUnavailable
        #expect(view.permissionDetail == Text("Microphone unavailable", bundle: .module))
        model.performPrimaryAction()
        #expect(requests == 2 && opened == [.screenRecording, .microphone] && saves == 0)
        model.permissionAction = nil
        model.accessWarning = nil
        #expect(view.permissionDetail == nil)
        model.isRunning = true
        model.performPrimaryAction()
        #expect(model.phase == .waiting && saves == 0)
        model.hasVideo = true
        model.performPrimaryAction()
        #expect(model.phase == .ready && saves == 1)
    }

    @Test func statusHUDOriginsRespectAllCorners() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 90, height: 28)

        #expect(ReplayStatusHUD.origin(for: size, in: visible, position: .topRight) == CGPoint(x: 1440 - 16 - 90, y: 900 - 16 - 28))
        #expect(ReplayStatusHUD.origin(for: size, in: visible, position: .topLeft) == CGPoint(x: 16, y: 900 - 16 - 28))
        #expect(ReplayStatusHUD.origin(for: size, in: visible, position: .bottomLeft) == CGPoint(x: 16, y: 16))
        #expect(ReplayStatusHUD.origin(for: size, in: visible, position: .bottomRight) == CGPoint(x: 1440 - 16 - 90, y: 16))
    }

    @Test func saveToastClearsStatusHUDAndFallsBackToTopRightWhenHUDOff() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 392, height: 68)

        let topRightNoHUD = ReplaySaveToast.origin(for: size, in: visible, position: .topRight, hudVisibleInSameCorner: false)
        let topRightWithHUD = ReplaySaveToast.origin(for: size, in: visible, position: .topRight, hudVisibleInSameCorner: true)
        #expect(topRightWithHUD.x == topRightNoHUD.x)
        #expect(topRightWithHUD.y == topRightNoHUD.y - ReplayStatusHUD.toastClearance)

        let bottomLeftNoHUD = ReplaySaveToast.origin(for: size, in: visible, position: .bottomLeft, hudVisibleInSameCorner: false)
        let bottomLeftWithHUD = ReplaySaveToast.origin(for: size, in: visible, position: .bottomLeft, hudVisibleInSameCorner: true)
        #expect(bottomLeftWithHUD.y == bottomLeftNoHUD.y + ReplayStatusHUD.toastClearance)

        let whenOff = ReplaySaveToast.origin(for: size, in: visible, position: .off, hudVisibleInSameCorner: false)
        #expect(whenOff == topRightNoHUD)
    }

    @Test func overlayModelFormatsTelemetryAndQuickSlices() {
        let model = ReplayOverlayModel()
        model.isRunning = true
        model.duration = .minutes2
        model.bufferedSeconds = 45

        #expect(model.bufferProgress == 45.0 / 120.0)
        #expect(model.formattedBuffered == "0:45")
        #expect(model.formattedMaxDuration == "2:00")
        #expect(ReplayDuration.minutes2.quickSliceOptions == [.seconds15, .seconds30, .minute1, .minutes2])
        #expect(ReplayDuration.formatCompact(seconds: 75) == "1m 15s")
        #expect(ReplayDuration.formatCompact(seconds: 120) == "2m")
    }

    @Test func statusItemControllerShowsDynamicReplayDurationAccessibility() throws {
        _ = NSApplication.shared
        let controller = StatusItemController(captureEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {})
        defer { controller.setVisible(false) }
        controller.setVisible(true)
        let button = try #require(controller.statusBarButton)
        let appName = AppIdentity.displayName

        for duration in ["30s", "2m"] {
            controller.setReplayActive(true, durationLabel: duration)
            #expect(button.accessibilityLabel() == String(localized: "\(appName), Instant Replay on (\(duration))", bundle: .module))
        }

        controller.setReplayActive(false)
        #expect(button.accessibilityLabel() == appName)
    }
}
