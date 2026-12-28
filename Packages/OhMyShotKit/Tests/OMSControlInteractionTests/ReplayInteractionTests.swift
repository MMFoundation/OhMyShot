import AppKit
import KeyboardShortcuts
import OMSCore
import SwiftUI
import Testing
@testable import OMSUI

@MainActor
struct ReplayInteractionTests {
    @Test func aDisconnectedSelectionCannotStartOrSaveUntilAnOriginalDisplayReturns() {
        let model = ReplayOverlayModel()
        model.isEnabled = true
        model.hasDisconnectedDisplays = true
        model.displayPause = "Waiting for the chosen display"
        var power: [Bool] = []
        var saves = 0
        model.onSetEnabled = { power.append($0) }
        model.onSave = { _ in saves += 1 }
        #expect(model.phase == .paused)
        model.performPrimaryAction()
        #expect(saves == 0 && power.isEmpty)
        model.isSaving = true
        #expect(model.phase == .saving)
        model.isSaving = false
        model.displayPause = nil
        model.isRunning = true
        model.hasVideo = true
        #expect(model.phase == .ready)
        model.performPrimaryAction()
        #expect(saves == 1)
        model.isRunning = false
        model.accessWarning = "Needs permission"
        #expect(model.phase == .unavailable)
        model.performPrimaryAction()
        #expect(power == [true])
        model.isEnabled = false
        #expect(model.phase == .off)
    }

    @Test func choosingALengthNeverSavesOrChangesTheBufferLimit() {
        let model = ReplayOverlayModel()
        model.duration = .minutes5
        model.isRunning = true
        model.hasVideo = true
        model.bufferedSeconds = 83
        var requests: [TimeInterval?] = []
        model.onSave = { requests.append($0) }
        #expect(model.clipLengths == [.seconds15, .seconds30, .minute1])
        model.clipLength = .seconds30
        #expect(requests.isEmpty)
        #expect(model.duration == .minutes5)
        model.performPrimaryAction()
        #expect(requests == [30])
        model.isSaving = true
        model.performPrimaryAction()
        #expect(requests == [30])
        model.isSaving = false
        model.bufferedSeconds = 4
        #expect(model.clipLength == nil)
        model.bufferedSeconds = 83
        #expect(model.clipLength == nil)
        model.performPrimaryAction()
        #expect(requests == [30, nil])
    }

    @Test func powerAndSaveHaveSeparateStatesAndCallbacks() {
        let model = ReplayOverlayModel()
        var starts: [Bool] = []
        var saves = 0
        model.onSetEnabled = { starts.append($0) }
        model.onSave = { _ in saves += 1 }
        #expect(model.phase == .off)
        model.performPrimaryAction()
        model.isEnabled = true
        model.isStarting = true
        #expect(model.phase == .starting)
        model.performPrimaryAction()
        model.isStarting = false
        model.isRunning = true
        #expect(model.phase == .waiting)
        model.performPrimaryAction()
        model.hasVideo = true
        #expect(model.phase == .ready)
        model.performPrimaryAction()
        model.isRunning = false
        model.isPausedLowPower = true
        #expect(model.phase == .paused)
        model.performPrimaryAction()
        model.isPausedLowPower = false
        #expect(model.phase == .unavailable)
        model.performPrimaryAction()
        #expect(starts == [true, true])
        #expect(saves == 1)
    }

    @Test func reopeningStartsWithAllAvailableAndNoStaleConfirmation() {
        let model = ReplayOverlayModel()
        model.duration = .minutes5
        model.bufferedSeconds = 83
        model.clipLength = .seconds30
        model.feedback = .success("Saved")
        model.beginPresentation()
        #expect(model.clipLength == nil)
        #expect(model.feedback == nil)
        #expect(model.duration == .minutes5)
    }

    @Test func replaySettingsLandOnThePowerBufferAndQualityRows() {
        #expect(SettingsTab.recording.row(matching: "Instant Replay") == SettingsWindowController.instantReplayRow)
        #expect(SettingsTab.recording.row(matching: "replay duration") == "Buffer length")
        #expect(SettingsTab.recording.row(matching: "replay codec") == "Replay quality")
        #expect(SettingsTab.recording.row(matching: "quick save shortcut") == "Quick save length")
    }

    @Test func quickLengthDoesNotReplaceThePanelSliceOrExportAnything() {
        let model = ReplayOverlayModel()
        model.duration = .minutes5
        model.bufferedSeconds = 83
        model.isRunning = true
        model.hasVideo = true
        var saved: [TimeInterval?] = []
        var preferences: [ReplayDuration] = []
        model.onSave = { saved.append($0) }
        model.onSetQuickSaveDuration = { preferences.append($0) }
        model.clipLength = .minute1
        model.chooseQuickSaveDuration(.seconds15)
        #expect(preferences == [.seconds15] && saved.isEmpty)
        #expect(model.duration == .minutes5 && model.clipLength == .minute1)
        model.performPrimaryAction()
        model.beginPresentation()
        model.performPrimaryAction()
        #expect(saved == [60, nil] && model.quickSaveDuration == .seconds15)
        model.duration = .seconds30
        model.chooseQuickSaveDuration(.minutes2)
        #expect(preferences == [.seconds15])
    }

    @Test func inlineShortcutRecorderAssignsCancelsAndProtectsOtherCommands() async throws {
        _ = NSApplication.shared
        let name = KeyboardShortcuts.Name("ReplayTest-\(UUID())")
        let owner = CustomCaptureShortcut(name: "Test capture", mode: .area)
        let flags: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
        let taken = AssignedShortcut.keys(.init(.k, modifiers: flags))
        let free = AssignedShortcut.keys(.init(.j, modifiers: flags))
        HotkeyCenter.setAssignedShortcut(taken, for: owner.keyboardShortcutName)
        defer {
            HotkeyCenter.setAssignedShortcut(nil, for: owner.keyboardShortcutName)
            HotkeyCenter.setAssignedShortcut(nil, for: name)
        }
        let model = ReplayOverlayModel()
        model.customShortcuts = { [owner] }
        let host = NSHostingView(rootView: ReplayOverlayView(model: model, shortcutName: name))
        let panel = ReplayControlPanel(contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        panel.contentView = host
        panel.orderFront(nil)
        defer { panel.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        let recorder = try #require(firstRecorder(in: host))
        recorder.conflictPolicy = .init(menuItem: .allow, systemShortcut: .allow)
        var ownerName = ""
        recorder.confirmReassignment = { ownerName = $0; return false }
        #expect(HotkeyCenter.assignedShortcut(for: name) == nil)
        #expect(panel.makeFirstResponder(recorder))
        _ = recorder.processRecordingEvent(try key("j", code: 38, modifiers: flags, in: panel))
        #expect(HotkeyCenter.assignedShortcut(for: name) == free)
        #expect(panel.makeFirstResponder(recorder))
        _ = recorder.processRecordingEvent(try key("k", code: 40, modifiers: flags, in: panel))
        #expect(ownerName == owner.displayTitle)
        #expect(HotkeyCenter.assignedShortcut(for: name) == free)
        #expect(HotkeyCenter.assignedShortcut(for: owner.keyboardShortcutName) == taken)
        #expect(panel.makeFirstResponder(recorder))
        _ = recorder.processRecordingEvent(try key("\u{1B}", code: 53, in: panel))
        #expect(HotkeyCenter.assignedShortcut(for: name) == free)
        recorder.confirmReassignment = { _ in true }
        #expect(panel.makeFirstResponder(recorder))
        _ = recorder.processRecordingEvent(try key("k", code: 40, modifiers: flags, in: panel))
        #expect(HotkeyCenter.assignedShortcut(for: name) == taken)
        #expect(HotkeyCenter.assignedShortcut(for: owner.keyboardShortcutName) == nil)
        #expect(model.phase == .off)
    }

    @Test func replacingBufferedDisplaysRequiresAnotherActionButAddingOneDoesNot() throws {
        let model = ReplayOverlayModel()
        var changes = 0
        model.changeDisplays(losesBufferedVideo: true) { changes += 1 }
        #expect(changes == 0)
        model.pendingDisplayChange = nil
        #expect(changes == 0)
        model.changeDisplays(losesBufferedVideo: true) { changes += 1 }
        let confirm = try #require(model.pendingDisplayChange)
        model.pendingDisplayChange = nil
        confirm()
        #expect(changes == 1)
        model.changeDisplays(losesBufferedVideo: false) { changes += 1 }
        #expect(changes == 2)
        #expect(model.pendingDisplayChange == nil)
        #expect(model.phase == .off)
    }

    private func interactiveModel() -> ReplayOverlayModel {
        let model = ReplayOverlayModel()
        model.duration = .minutes5
        model.onSetEnabled = { [weak model] enabled in
            guard let model else { return }
            model.isEnabled = enabled
            model.isRunning = enabled
            model.hasVideo = enabled
            model.bufferedSeconds = enabled ? 83 : 0
        }
        return model
    }

    @Test func replayPowerCallbackDoesNotKeepItsModelAlive() throws {
        weak var observed: ReplayOverlayModel?
        let setEnabled: (Bool) -> Void
        do {
            let model = interactiveModel()
            observed = model
            setEnabled = try #require(model.onSetEnabled)
            setEnabled(true)
            #expect(model.phase == .ready)
        }
        #expect(observed == nil)
        setEnabled(false)
    }

    @Test func nativeButtonsStartSaveAndStopWithoutOpeningSettings() async throws {
        _ = NSApplication.shared
        let model = interactiveModel()
        var saves: [TimeInterval?] = []
        model.onSave = { saves.append($0) }
        var dismissals = 0
        model.onDismiss = { dismissals += 1 }
        var settingsOpened = false
        model.onOpenSettings = { settingsOpened = true }
        let host = NSHostingView(rootView: ReplayOverlayView(model: model).environment(\.locale, Locale(identifier: "en")))
        let panel = ReplayControlPanel(contentRect: CGRect(x: 0, y: 0, width: 400, height: 220), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.onDismiss = model.onDismiss
        panel.isReleasedWhenClosed = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        panel.contentView = host
        panel.orderFront(nil)
        defer { panel.close() }

        panel.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        let enter = try key("\r", code: 36, in: panel)
        #expect(panel.performKeyEquivalent(with: enter))
        try await Task.sleep(for: .milliseconds(100))
        try #require(model.phase == .ready)
        host.layoutSubtreeIfNeeded()
        model.clipLength = .seconds15
        #expect(saves.isEmpty)
        #expect(panel.performKeyEquivalent(with: enter))
        try await Task.sleep(for: .milliseconds(100))
        #expect(saves == [15])
        let escape = try key("\u{1B}", code: 53, in: panel)
        panel.sendEvent(escape)
        #expect(dismissals == 1)
        #expect(model.phase == .ready)
        // A previous Quick Look test may have relinquished key status and changed the
        // fitted panel height. Deliver the click to this panel after laying out the ready state.
        panel.makeKey()
        panel.setContentSize(host.fittingSize)
        panel.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        let stopPoint = host.convert(CGPoint(x: host.bounds.maxX - 54, y: 61), to: nil)
        try click(stopPoint, in: panel)
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.phase == .off)
        #expect(saves == [15])
        #expect(dismissals == 1)
        #expect(!settingsOpened)
    }

    private func key(_ text: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in panel: NSPanel) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }

    private func click(_ point: CGPoint, in panel: NSPanel) throws {
        let events = try [NSEvent.EventType.leftMouseDown, .leftMouseUp].map { type in
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        }
        panel.sendEvent(events[0])
        panel.sendEvent(events[1])
    }
}
