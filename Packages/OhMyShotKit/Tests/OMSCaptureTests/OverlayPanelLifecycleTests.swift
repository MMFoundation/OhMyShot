import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
struct OverlayPanelLifecycleTests {
    typealias Fixtures = OverlayPanelTestFixtures

    @Test func rapidSpaceChangesCoalesceIntoOneRefresh() async throws {
        let (displays, notifications, sleeper, controller) = manualRefreshController()
        defer { controller.cancel(); sleeper.advance() }

        controller.prepare()
        let prepared = try Fixtures.panels(on: displays, in: controller)
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #if DEBUG
        #expect(controller.debugHasScheduledPanelRefresh)
        #endif
        try await sleeper.waitForSleeps(1)
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try await sleeper.waitForSleeps(2)
        let beforeRefresh = try Fixtures.panels(on: displays, in: controller)
        #expect(Fixtures.haveSameInstances(prepared, beforeRefresh))

        sleeper.advance()
        let refreshed = try await Fixtures.refreshedPanels(on: displays, in: controller, replacing: prepared)
        let afterRefresh = try Fixtures.panels(on: displays, in: controller)
        #expect(Fixtures.haveSameInstances(refreshed, afterRefresh))
    }

    @Test func idleSpaceChangeReplacesStalePanels() async throws {
        let (displays, notifications, sleeper, controller) = manualRefreshController()
        defer { controller.cancel(); sleeper.advance() }

        controller.prepare()
        let prepared = try Fixtures.panels(on: displays, in: controller)
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try await sleeper.waitForSleeps(1)
        sleeper.advance()
        _ = try await Fixtures.refreshedPanels(on: displays, in: controller, replacing: prepared)
    }

    #if DEBUG
    @Test func nextCaptureReusesRefreshedPanels() async throws {
        let (displays, notifications, sleeper, controller) = manualRefreshController()
        controller.freezesScreen = false
        defer { controller.cancel(); sleeper.advance() }

        controller.prepare()
        let prepared = try Fixtures.panels(on: displays, in: controller)
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try await sleeper.waitForSleeps(1)
        sleeper.advance()
        let refreshed = try await Fixtures.refreshedPanels(on: displays, in: controller, replacing: prepared)

        controller.injectedFrames = try Fixtures.frameDictionary(for: displays)
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let used = try Fixtures.panels(on: displays, in: controller)
        #expect(Fixtures.haveSameInstances(refreshed, used))
    }

    @Test func aSpaceChangeCancelsLiveWindowSelectionBeforeItCanUseOldTargets() throws {
        let (displays, notifications, controller) = liveController()
        controller.injectedFrames = try Fixtures.frameDictionary(for: displays)
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?

        let target = WindowTarget(id: 42, frame: displays[0].frame, ownerName: "Test", title: nil)
        controller.injectHoverWindows([target])
        controller.begin(mode: .window, purpose: .screenshot) { outcome = $0 }
        try #require(controller.overlayView(for: displays[0].id)?.windows == [target])
        try #require(controller.isActive)
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        #expect(!controller.isActive)
        if case .cancelled = outcome { return }
        Issue.record("A live window-selection session should be cancelled after changing Spaces")
    }

    @Test(arguments: [OverlayController.Purpose.record, .scroll])
    func aSpaceChangeCancelsFramedRecordingAndScrollingSetup(purpose: OverlayController.Purpose) throws {
        let (displays, notifications, controller) = liveController()
        controller.injectedFrames = try Fixtures.frameDictionary(for: displays)
        let area = CGRect(x: 120, y: 120, width: 320, height: 200)
        controller.lastArea = area
        defer { controller.cancel() }

        var outcome: OverlayController.Outcome?
        controller.begin(mode: .area, purpose: purpose) { outcome = $0 }
        let view = try #require(controller.overlayView(for: displays[0].id))
        controller.overlayViewDidRequestLastArea(view)

        if purpose == .record {
            _ = try #require(controller.recordingSetup)
        } else {
            _ = try #require(controller.scrollingSetup)
        }

        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        #expect(!controller.isActive)
        #expect(controller.recordingSetup == nil)
        #expect(controller.scrollingSetup == nil)
        if case .cancelled = outcome { return }
        Issue.record("A live recording or scrolling setup should be cancelled after changing Spaces")
    }
    #endif

    @Test func repeatedIdleSpaceChangesReleaseReplacedPanels() async throws {
        let (displays, notifications, sleeper, controller) = manualRefreshController()
        defer { controller.cancel(); sleeper.advance() }
        controller.prepare()

        for _ in 0..<4 {
            let oldPanels = try Fixtures.panels(on: displays, in: controller).map(Fixtures.WeakPanelReference.init)
            notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
            try await sleeper.waitForSleeps(sleeper.startedCount + 1)
            sleeper.advance()
            try await Fixtures.waitForRelease(oldPanels)
            #expect(oldPanels.allSatisfy { $0.value == nil })
        }
        #if DEBUG
        #expect(!controller.debugHasScheduledPanelRefresh)
        #endif
    }

    #if DEBUG
    @Test func aSpaceChangeDuringCaptureDefersPanelRefreshUntilTheSessionEnds() async throws {
        let (displays, notifications, sleeper, controller) = manualRefreshController()
        controller.freezesScreen = true
        defer { controller.cancel(); sleeper.advance() }

        controller.prepare()
        let prepared = try Fixtures.panels(on: displays, in: controller)
        controller.injectedFrames = try Fixtures.frameDictionary(for: displays)
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        #expect(controller.isActive)
        let duringCapture = try Fixtures.panels(on: displays, in: controller)
        #expect(Fixtures.haveSameInstances(prepared, duringCapture))

        controller.cancel()
        #expect(controller.debugHasScheduledPanelRefresh)
        try await sleeper.waitForSleeps(1)
        sleeper.advance()
        _ = try await Fixtures.refreshedPanels(on: displays, in: controller, replacing: duringCapture)
    }

    @Test func pendingRefreshIsCancelledWhenTheHotkeyPreparesPanels() async throws {
        let (displays, notifications, sleeper, controller) = manualRefreshController()
        controller.freezesScreen = false
        defer { controller.cancel(); sleeper.advance() }

        controller.prepare()
        let prepared = try Fixtures.panels(on: displays, in: controller)
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try await sleeper.waitForSleeps(1)
        controller.injectedFrames = try Fixtures.frameDictionary(for: displays)
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let refreshed = try Fixtures.panels(on: displays, in: controller)
        #expect(Fixtures.haveDifferentInstances(prepared, refreshed))

        sleeper.advance()
        try await sleeper.waitForResumptions(1)
        try await Fixtures.waitForRefreshTaskCompletion(controller, count: 1)
        #expect(controller.debugCompletedPanelRefreshTasks == 1)
        let afterCancelledRefresh = try Fixtures.panels(on: displays, in: controller)
        #expect(Fixtures.haveSameInstances(refreshed, afterCancelledRefresh))
    }
    #endif

    @Test func aSpaceChangeDuringWindowPickerDoesNotCancelThePickerSession() throws {
        let (_, notifications, controller) = liveController()
        defer { controller.cancel() }

        controller.begin(mode: .windowPicker, purpose: .screenshot) { _ in }
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        #expect(controller.isActive)
        #expect(controller.activeWindowPicker != nil)
    }

    private func manualRefreshController() -> ([DisplayInfo], NotificationCenter, Fixtures.ManualRefreshSleeper, OverlayController) {
        let displays = Fixtures.displays()
        let notifications = NotificationCenter()
        let sleeper = Fixtures.ManualRefreshSleeper()
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: displays) },
            capturer: ScreenCapturer(content: ShareableContentCache()),
            spaceNotifications: notifications,
            panelRefreshSleep: { duration in try await sleeper.sleep(for: duration) }
        )
        controller.presentsPanels = false
        return (displays, notifications, sleeper, controller)
    }

    private func liveController() -> ([DisplayInfo], NotificationCenter, OverlayController) {
        let notifications = NotificationCenter()
        let displays = Fixtures.displays()
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: displays) },
            capturer: ScreenCapturer(content: ShareableContentCache()),
            spaceNotifications: notifications
        )
        controller.presentsPanels = false
        controller.freezesScreen = false
        return (displays, notifications, controller)
    }
}
