import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
struct OverlayPanelLifecycleTests {
    typealias Fixtures = OverlayPanelTestFixtures

    @Test func rapidSpaceChangesCoalesceIntoOneRefresh() async throws {
        let displays = Fixtures.displays()
        let notifications = NotificationCenter()
        let sleeper = Fixtures.ManualRefreshSleeper()
        let controller = makeController(displays: displays, notifications: notifications, sleeper: sleeper)
        controller.presentsPanels = false
        defer { controller.cancel(); sleeper.advance() }

        controller.prepare()
        let prepared = try Fixtures.panels(on: displays, in: controller)
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #expect(controller.debugHasScheduledPanelRefresh)
        await sleeper.waitForSleeps(1)
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        await sleeper.waitForSleeps(2)
        let beforeRefresh = try Fixtures.panels(on: displays, in: controller)
        #expect(Fixtures.haveSameInstances(prepared, beforeRefresh))

        sleeper.advance()
        await Fixtures.waitForScheduledRefresh(controller)
        let refreshed = try Fixtures.panels(on: displays, in: controller)
        #expect(Fixtures.haveDifferentInstances(prepared, refreshed))
        let afterRefresh = try Fixtures.panels(on: displays, in: controller)
        #expect(Fixtures.haveSameInstances(refreshed, afterRefresh))
        #expect(!controller.debugHasScheduledPanelRefresh)
    }

    @Test func idleSpaceChangeReplacesStalePanels() async throws {
        let displays = Fixtures.displays()
        let notifications = NotificationCenter()
        let sleeper = Fixtures.ManualRefreshSleeper()
        let controller = makeController(displays: displays, notifications: notifications, sleeper: sleeper)
        controller.presentsPanels = false
        defer { controller.cancel(); sleeper.advance() }

        controller.prepare()
        let prepared = try Fixtures.panels(on: displays, in: controller)
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        await sleeper.waitForSleeps(1)
        sleeper.advance()
        await Fixtures.waitForScheduledRefresh(controller)

        let refreshed = try Fixtures.panels(on: displays, in: controller)
        #expect(Fixtures.haveDifferentInstances(prepared, refreshed))
        #expect(!controller.debugHasScheduledPanelRefresh)
    }

    @Test func nextCaptureReusesRefreshedPanels() async throws {
        let displays = Fixtures.displays()
        let notifications = NotificationCenter()
        let sleeper = Fixtures.ManualRefreshSleeper()
        let controller = makeController(displays: displays, notifications: notifications, sleeper: sleeper)
        controller.presentsPanels = false
        controller.freezesScreen = false
        defer { controller.cancel(); sleeper.advance() }

        controller.prepare()
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        await sleeper.waitForSleeps(1)
        sleeper.advance()
        await Fixtures.waitForScheduledRefresh(controller)
        let refreshed = try Fixtures.panels(on: displays, in: controller)

        controller.injectedFrames = try Fixtures.frameDictionary(for: displays)
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let used = try Fixtures.panels(on: displays, in: controller)
        #expect(Fixtures.haveSameInstances(refreshed, used))
    }

    @Test func aSpaceChangeCancelsLiveWindowSelectionBeforeItCanUseOldTargets() throws {
        let notifications = NotificationCenter()
        let displays = Fixtures.displays()
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: displays) },
            capturer: ScreenCapturer(content: ShareableContentCache()),
            spaceNotifications: notifications
        )
        controller.presentsPanels = false
        controller.freezesScreen = false
        controller.injectedFrames = try Fixtures.frameDictionary(for: displays)
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?

        controller.begin(mode: .window, purpose: .screenshot) { outcome = $0 }
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        #expect(!controller.isActive)
        if case .cancelled = outcome {
            #expect(true)
        } else {
            Issue.record("A live window-selection session should be cancelled after changing Spaces")
        }
    }

    @Test(arguments: [OverlayController.Purpose.record, .scroll])
    func aSpaceChangePreservesFramedRecordingAndScrollingSetup(purpose: OverlayController.Purpose) throws {
        let notifications = NotificationCenter()
        let displays = Fixtures.displays()
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: displays) },
            capturer: ScreenCapturer(content: ShareableContentCache()),
            spaceNotifications: notifications
        )
        controller.presentsPanels = false
        controller.freezesScreen = false
        controller.injectedFrames = try Fixtures.frameDictionary(for: displays)
        let area = CGRect(x: 120, y: 120, width: 320, height: 200)
        controller.lastArea = area
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?

        controller.begin(mode: .area, purpose: purpose) { outcome = $0 }
        let view = try #require(controller.overlayView(for: displays[0].id))
        controller.overlayViewDidRequestLastArea(view)

        if purpose == .record {
            let setup = try #require(controller.recordingSetup)
            notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

            #expect(controller.isActive)
            #expect(controller.recordingSetup === setup)
            #expect(setup.target == .area(area))
        } else {
            let setup = try #require(controller.scrollingSetup)
            notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

            #expect(controller.isActive)
            #expect(controller.scrollingSetup === setup)
            #expect(setup.area == area)
            setup.debugStart(autoScrolls: false)
            if case .scroll = outcome {
                #expect(true)
            } else {
                Issue.record("An area-only scrolling setup should remain startable after changing Spaces")
            }
        }
    }

    @Test func aWindowBackedScrollingSetupDoesNotStartAfterItsWindowLeavesTheSpace() throws {
        let notifications = NotificationCenter()
        let display = Fixtures.displays()[0]
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: [display]) },
            capturer: ScreenCapturer(content: ShareableContentCache()),
            spaceNotifications: notifications
        )
        controller.presentsPanels = false
        controller.freezesScreen = false
        controller.injectedFrames = try Fixtures.frameDictionary(for: [display])
        let target = WindowTarget(
            id: 71, frame: CGRect(x: 120, y: 120, width: 320, height: 200), ownerName: "App", title: nil
        )
        controller.injectHoverWindows([target])
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?

        controller.begin(mode: .window, purpose: .scroll) { outcome = $0 }
        let view = try #require(controller.overlayView(for: display.id))
        controller.overlayView(view, didSelectWindow: target, modifiers: [])
        let setup = try #require(controller.scrollingSetup)
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #expect(controller.isActive)
        #expect(controller.scrollingSetup === setup)

        controller.injectHoverWindows([])
        setup.debugStart(autoScrolls: false)

        #expect(!controller.isActive)
        if case .cancelled = outcome {
            #expect(true)
        } else {
            Issue.record("A window-backed scrolling setup should cancel when its window is no longer visible")
        }
    }

    @Test func repeatedIdleSpaceChangesReleaseReplacedPanels() async throws {
        let displays = Fixtures.displays()
        let notifications = NotificationCenter()
        let sleeper = Fixtures.ManualRefreshSleeper()
        let controller = makeController(displays: displays, notifications: notifications, sleeper: sleeper)
        controller.presentsPanels = false
        defer { controller.cancel(); sleeper.advance() }
        controller.prepare()

        for _ in 0..<4 {
            let oldPanels = try Fixtures.panels(on: displays, in: controller).map(Fixtures.WeakPanelReference.init)
            notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
            await sleeper.waitForSleeps(sleeper.startedCount + 1)
            sleeper.advance()
            await Fixtures.waitForRelease(oldPanels)
            #expect(oldPanels.allSatisfy { $0.value == nil })
        }
        #expect(!controller.debugHasScheduledPanelRefresh)
    }

    @Test func aSpaceChangeDuringCaptureDefersPanelRefreshUntilTheSessionEnds() async throws {
        let displays = Fixtures.displays()
        let notifications = NotificationCenter()
        let sleeper = Fixtures.ManualRefreshSleeper()
        let controller = makeController(displays: displays, notifications: notifications, sleeper: sleeper)
        controller.presentsPanels = false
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
        await sleeper.waitForSleeps(1)
        sleeper.advance()
        await Fixtures.waitForScheduledRefresh(controller)
        let refreshed = try Fixtures.panels(on: displays, in: controller)
        #expect(Fixtures.haveDifferentInstances(duringCapture, refreshed))
    }

    @Test func pendingRefreshIsCancelledWhenTheHotkeyPreparesPanels() async throws {
        let displays = Fixtures.displays()
        let notifications = NotificationCenter()
        let sleeper = Fixtures.ManualRefreshSleeper()
        let controller = makeController(displays: displays, notifications: notifications, sleeper: sleeper)
        controller.presentsPanels = false
        controller.freezesScreen = false
        defer { controller.cancel(); sleeper.advance() }

        controller.prepare()
        let prepared = try Fixtures.panels(on: displays, in: controller)
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        await sleeper.waitForSleeps(1)
        controller.injectedFrames = try Fixtures.frameDictionary(for: displays)
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let refreshed = try Fixtures.panels(on: displays, in: controller)
        #expect(Fixtures.haveDifferentInstances(prepared, refreshed))

        sleeper.advance()
        await sleeper.waitForResumptions(1)
        await Fixtures.waitForRefreshTaskCompletion(controller, count: 1)
        #expect(controller.debugCompletedPanelRefreshTasks == 1)
        let afterCancelledRefresh = try Fixtures.panels(on: displays, in: controller)
        #expect(Fixtures.haveSameInstances(refreshed, afterCancelledRefresh))
    }

    @Test func aSpaceChangeDuringWindowPickerDoesNotCancelThePickerSession() throws {
        let notifications = NotificationCenter()
        let displays = Fixtures.displays()
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: displays) },
            capturer: ScreenCapturer(content: ShareableContentCache()),
            spaceNotifications: notifications
        )
        controller.presentsPanels = false
        controller.freezesScreen = false
        defer { controller.cancel() }

        controller.begin(mode: .windowPicker, purpose: .screenshot) { _ in }
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        #expect(controller.isActive)
        #expect(controller.activeWindowPicker != nil)
    }

    private func makeController(
        displays: [DisplayInfo],
        notifications: NotificationCenter,
        sleeper: Fixtures.ManualRefreshSleeper,
        delay: Duration = .milliseconds(500)
    ) -> OverlayController {
        OverlayController(
            layoutProvider: { DisplayLayout(displays: displays) },
            capturer: ScreenCapturer(content: ShareableContentCache()),
            spaceNotifications: notifications,
            panelRefreshDelay: delay,
            panelRefreshSleep: { duration in try await sleeper.sleep(for: duration) }
        )
    }
}
