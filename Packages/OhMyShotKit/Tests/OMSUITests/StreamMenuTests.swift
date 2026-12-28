import AppKit
import Testing
@testable import OMSUI

@MainActor
struct StreamMenuTests {
    /// Real menu validation asks again at presentation time. Start and stop for the
    /// two independent output types in both orders to guard the hidden-item preference.
    @Test(arguments: [true, false])
    func simultaneousRecordingKeepsBothStopRoutes(recordingFirst: Bool) throws {
        _ = NSApplication.shared
        var preparing = true
        var streaming = false
        var ordinaryStops = 0
        var streamStops = 0
        let stop = StatusItemController.Entry(
            title: "End broadcast", systemImage: "stop.circle",
            currentTitle: { preparing ? "Cancel broadcast" : "End broadcast" },
            isHidden: { !streaming },
            isActiveStatus: { streaming },
            immediate: true
        ) { streamStops += 1 }
        let controller = StatusItemController(captureEntries: [stop], openSettings: {}, editShortcut: { _ in }, quit: {})
        controller.streamControl = stop
        defer {
            controller.setStreamStatus(nil)
            controller.endRecording()
            controller.setVisible(false)
        }
        let actions = StatusItemController.RecordingActions(togglePause: {}, stop: { ordinaryStops += 1 })
        controller.setVisible(false)
        #expect(controller.statusBarButton == nil)
        if recordingFirst { controller.showRecording(elapsed: "00:05", paused: false, actions: actions) }
        streaming = true
        controller.setStreamStatus("Preparing")
        let button = try #require(controller.statusBarButton)
        #expect(button.title.contains("Preparing"))
        #expect(button.accessibilityLabel()?.contains("Preparing") == true)
        #expect(button.toolTip == nil)
        if !recordingFirst { controller.showRecording(elapsed: "00:05", paused: false, actions: actions) }
        let initial = controller.makeRecordingMenu(actions: actions, paused: false)
        let cancel = try #require(initial.items.first)
        #expect(cancel.title == "Cancel broadcast")
        let command = try #require(cancel.action)
        #expect(NSApplication.shared.sendAction(command, to: cancel.target, from: cancel))
        #expect(streamStops == 1 && ordinaryStops == 0)
        preparing = false
        controller.setStreamStatus("Live")
        #expect(button.title.contains("00:05") && button.title.contains("Live"))
        controller.showRecording(elapsed: "00:06", paused: true, actions: actions)
        let paused = controller.makeRecordingMenu(actions: actions, paused: true)
        #expect(paused.items.first?.title == "End broadcast")
        #expect(paused.items.filter { !$0.isSeparatorItem }.count == 3)
        #expect(button.accessibilityLabel()?.contains("Live") == true)
        #expect(button.accessibilityLabel()?.contains("00:06") == true)
        controller.setVisible(false)
        if recordingFirst {
            streaming = false
            controller.setStreamStatus(nil)
            #expect(!button.title.contains("Live") && button.title.contains("00:06"))
            #expect(!controller.makeRecordingMenu(actions: actions, paused: false).items.contains { $0.title == "End broadcast" })
            controller.endRecording()
        } else {
            controller.showProgress(.makingGIF(0.5))
            #expect(button.title.contains("50%") && button.title.contains("Live"))
            controller.endRecording()
            #expect(controller.statusBarButton === button && button.title == "Live")
            #expect(controller.makeMenu().items.filter { $0.title == "End broadcast" }.count == 1)
            streaming = false
            controller.setStreamStatus(nil)
        }
        #expect(controller.statusBarButton == nil)
        #expect(ordinaryStops == 0)
    }

    @Test func streamStopRestoresReplayAndUpdateAppearance() throws {
        _ = NSApplication.shared
        let controller = StatusItemController(captureEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {})
        defer { controller.setStreamStatus(nil); controller.setVisible(false) }
        controller.setVisible(true)
        controller.setReplayActive(true, durationLabel: "30s")
        controller.setUpdateVersion("2.0")
        let button = try #require(controller.statusBarButton)
        let original = (button.title, button.accessibilityLabel(), button.accessibilityHelp())
        controller.setStreamStatus("Live")
        #expect(button.title == "Live" && button.accessibilityLabel()?.contains("30s") == true)
        controller.setStreamStatus(nil)
        #expect(button.title == original.0)
        #expect(button.accessibilityLabel() == original.1)
        #expect(button.accessibilityHelp() == original.2)
    }
}
