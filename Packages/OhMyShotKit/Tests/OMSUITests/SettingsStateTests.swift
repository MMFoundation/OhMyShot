import Foundation
import OMSCore
import SwiftUI
import Testing
@testable import OMSUI

@MainActor
struct SettingsStateTests {
    @Test func settingsRequestApprovalBeforeReplacingOrShorteningReplay() throws {
        let suite = "ReplaySettingsUI-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dependencies = settingsDependencies(defaults: defaults)
        let settings = dependencies.settings
        var changes: [ReplaySettingsChange] = []
        let pane = RecordingSettingsView(
            settings: settings, destinations: dependencies.destinations, permissions: dependencies.permissions,
            approveReplayChange: { changes.append($0); return changes.count > 2 }
        )
        let target = pane.replayBinding(\.replayTargetMode, change: ReplaySettingsChange.target)
        let duration = pane.replayBinding(\.replayDuration, change: ReplaySettingsChange.duration)
        settings.replayTargetMode = .selectedDisplays
        target.wrappedValue = .selectedDisplays
        #expect(changes.isEmpty)
        target.wrappedValue = .primaryDisplay
        settings.replayDuration = .minutes5
        let previous = settings.replayDuration
        let shorter = ReplayDuration.seconds15
        duration.wrappedValue = shorter
        #expect(changes == [.target(.primaryDisplay), .duration(shorter)])
        #expect(target.wrappedValue == .selectedDisplays && duration.wrappedValue == previous)
        target.wrappedValue = .primaryDisplay
        duration.wrappedValue = shorter
        #expect(settings.replayTargetMode == .primaryDisplay && settings.replayDuration == shorter)
    }

    @Test func replayHintOnlyNamesAMissingSourceThatReplayNeeds() {
        let blocked: [Permission: PermissionStatus] = [.screenRecording: .notGranted, .microphone: .denied]
        let screen: [Permission: PermissionStatus] = [.screenRecording: .granted, .microphone: .denied]
        #expect(ReplayPermissionHint.blockedSource(blocked, sound: .all) == .screenRecording)
        #expect(ReplayPermissionHint.blockedSource(screen, sound: .all) == .microphone)
        #expect(ReplayPermissionHint.blockedSource(screen, sound: .microphone) == .microphone)
        #expect(ReplayPermissionHint.blockedSource(screen, sound: .system) == nil)
        #expect(ReplayPermissionHint.blockedSource(screen, sound: .none) == nil)
        #expect(ReplayPermissionHint.blockedSource([.screenRecording: .granted, .microphone: .granted], sound: .all) == nil)
    }

    @Test func permissionRecoveryIsScopedToThePermissionAndTheVisit() {
        for permission in Permission.allCases {
            func state(_ status: PermissionStatus, asked: Bool, returned: Bool) -> PermissionPresentation {
                PermissionPresentation(permission: permission, status: status, asked: asked, returned: returned)
            }
            let first = state(.notGranted, asked: false, returned: false)
            let previous = state(.notGranted, asked: true, returned: false)
            let denied = state(.denied, asked: false, returned: true)
            let back = state(.notGranted, asked: true, returned: true)
            let allowed = state(.granted, asked: true, returned: false)
            #expect(first.action == .request && !first.offersRelaunch)
            #expect(previous.action == .settings && !previous.offersRelaunch)
            #expect(denied.action == .settings && !denied.offersRelaunch)
            #expect(back.offersRelaunch == (permission == .screenRecording || permission == .inputMonitoring))
            #expect(allowed.action == .allowed && !allowed.offersRelaunch)
            for visit in [first, previous, denied, back, allowed] {
                #expect(visit.spokenAction.contains(permission.title))
                #expect(visit.spokenRelaunch.contains(permission.title))
            }
        }
    }

    @Test func aCustomLimitCommitsOrRevertsOnBlurAndTracksBarAndResetChanges() throws {
        let suite = "SettingsStateTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.recordingStopsAtTargetSize = true
        var input = RecordingSizeInput()
        input.select(-1, in: settings)
        #expect(settings.recordingTargetSizeMB == 15)
        for text in ["", " ", "0", "-1", "abc", String(repeating: "9", count: 45)] {
            input.edit(text, in: settings)
            #expect(input.text(for: settings.recordingTargetSizeMB) == text)
            input.finish()
            #expect(input.text(for: settings.recordingTargetSizeMB) == "15")
            #expect(settings.recordingTargetSizeMB == 15 && settings.recordingStopsAtTargetSize)
        }

        input.edit("20000", in: settings)
        input.reconcile(settings.recordingTargetSizeMB)
        #expect(settings.recordingTargetSizeMB == 10_000)
        #expect(input.text(for: settings.recordingTargetSizeMB) == "20000")
        input.finish()
        #expect(input.text(for: settings.recordingTargetSizeMB) == "10000")

        // The initial 10 of 102 must not make the editor disappear under the user's fingers.
        input.edit("10", in: settings)
        input.reconcile(settings.recordingTargetSizeMB)
        #expect(input.selection(for: settings.recordingTargetSizeMB) == -1)
        input.edit("102", in: settings)
        #expect(settings.recordingTargetSizeMB == 102)
        settings.recordingTargetSizeMB = 25
        #expect(input.selection(for: settings.recordingTargetSizeMB) == 25)
        input.reconcile(settings.recordingTargetSizeMB)
        #expect(!input.isEditing)
        input.select(-1, in: settings)
        #expect(input.text(for: 25) == "25" && input.selection(for: 25) == -1)
        input.finish()
        #expect(input.selection(for: 25) == 25)
        input.edit("020", in: settings)
        settings.recordingTargetSizeMB = 35
        input.reconcile(settings.recordingTargetSizeMB)
        #expect(input.text(for: settings.recordingTargetSizeMB) == "35")
        input.edit("01", in: settings)
        settings.resetToDefaults()
        input.reconcile(settings.recordingTargetSizeMB)
        #expect(input.selection(for: settings.recordingTargetSizeMB) == 0)
        #expect(!settings.recordingStopsAtTargetSize && !input.isEditing)
    }

    @Test func adjacentZoomAndDelayControlsHaveIndependentValuesAndChoices() throws {
        let suite = "SettingsStateTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.recordingClickZoomScale = 2.75
        settings.recordingFollowZoomScale = 4.25
        #expect(SettingsStore.recordingZoomPresets(including: settings.recordingClickZoomScale).contains(2.75))
        #expect(!SettingsStore.recordingZoomPresets(including: settings.recordingFollowZoomScale).contains(2.75))
        settings.recordingClickZoomScale = 3
        #expect(settings.recordingFollowZoomScale == 4.25)
        settings.recordingFollowZoomScale = 5
        #expect(settings.recordingClickZoomScale == 3)
        #expect(SettingsStore.textResultCloseDelays.contains(4))
        #expect(!SettingsStore.quickAccessCloseDelays.contains(4))
    }

    @Test func cancelledAndSupersededDragsCannotMoveOrRemoveABrickOnExternalDrop() {
        var drag = FileNameBrickDrag()
        let name = "A-{date}"
        let first = drag.begin(.tray(2), pattern: name)
        drag.gap = 1
        #expect(drag.source(for: first, pattern: name) == .tray(2))
        #expect(drag.source(for: nil, pattern: name) == nil)
        #expect(drag.source(for: first, pattern: "New") == nil)
        // Leaving the tray for the box keeps the same source. Escape ends it.
        drag.gap = nil
        drag.boxTargeted = true
        #expect(drag.source(for: first, pattern: name) == .tray(2))
        drag.end(first)
        #expect(drag.source == nil && drag.gap == nil && !drag.boxTargeted)
        #expect(drag.source(for: first, pattern: name) == nil)
        let second = drag.begin(.box(.token(.time)), pattern: name)
        drag.end(first)
        #expect(drag.source(for: second, pattern: name) == .box(.token(.time)))
        #expect(drag.source(for: first, pattern: name) == nil)
        drag.gap = 0
        drag.end(second)
        #expect(drag.source == nil && drag.gap == nil)
        #expect(drag.source(for: nil, pattern: name) == nil)
    }

    @Test func snippetsRoundTripLiteralPathsWithoutInvokingAnMCPClient() throws {
        for path in [
            "/Applications/OhMyShot.app/Contents/MacOS/ohmyshot-mcp",
            "/Users/Example/Two Words/OhMyShot.app/ohmyshot-mcp",
            "/tmp/one'\"two\\three/$HOME/$(printf changed)/新建\nFolder/ohmyshot-mcp",
        ] {
            let setup = MCPSetupSnippets(path: path)
            let json = try #require(setup.cursorConfigJSON)
            let decoded = try JSONDecoder().decode([String: [String: [String: String]]].self, from: Data(json.utf8))
            #expect(decoded["mcpServers"]?["ohmyshot"]?["command"] == path)
            for (client, command) in [("claude", setup.claudeCodeCommand), ("codex", setup.codexCommand)] {
                let prefix = "\(client) mcp add ohmyshot -- "
                try #require(command.hasPrefix(prefix))
                // Parse just the generated path as a shell argument. No client ever runs.
                let process = Process()
                process.executableURL = URL(filePath: "/bin/sh")
                process.environment = [:]
                process.arguments = ["-c", "set -- \(command.dropFirst(prefix.count))\n[ \"$#\" = 1 ] && printf '%s' \"$1\""]
                let output = Pipe()
                process.standardOutput = output
                try process.run()
                process.waitUntilExit()
                #expect(process.terminationStatus == 0)
                #expect(output.fileHandleForReading.readDataToEndOfFile() == Data(path.utf8))
            }
        }
    }

    @Test func onlyTheLatestSuccessfulCopyOwnsItsConfirmation() throws {
        var feedback = SetupCopyFeedback()
        func copy(_ button: String) throws -> UUID {
            let id = feedback.record(button, succeeded: true)
            return try #require(id)
        }
        let first = try copy("a")
        let repeated = try copy("a")
        feedback.expire(first)
        #expect(feedback.button == "a")
        let other = try copy("b")
        let latest = try copy("a")
        feedback.expire(repeated)
        feedback.expire(other)
        #expect(feedback.button == "a")
        feedback.expire(latest)
        #expect(feedback.button == nil)
        _ = feedback.record("b", succeeded: true)
        let failure = feedback.record("b", succeeded: false)
        #expect(failure == nil && feedback.button == nil)
    }

    @Test(arguments: [false, true])
    func returningFromLoginItemsClearsOnlyAResolvedFailure(requested: Bool) {
        var item = LoginItemSetting()
        item.failed(toEnable: requested, message: "Denied", actual: !requested)
        item.refresh(!requested)
        #expect(item.failure?.message == "Denied" && item.enabled == !requested)
        item.refresh(requested)
        #expect(item.failure == nil && item.enabled == requested)
        item.refresh(!requested)
        #expect(item.failure == nil)
    }

    @Test func repeatedSearchAndHistoryCannotReuseOrClearAnotherLanding() throws {
        let navigator = SettingsNavigator()
        navigator.open(.screenshots, searchedFor: "Dock")
        let first = try #require(navigator.target.request(for: .screenshots))
        #expect(first.row == "Hide")
        #expect(navigator.target.request(for: .recording) == nil)
        navigator.open(.screenshots, searchedFor: "Dock")
        let repeated = try #require(navigator.target.request(for: .screenshots))
        #expect(first != repeated)
        navigator.target.clear(first)
        #expect(navigator.target.request == repeated)
        navigator.query = ""
        navigator.go(to: .recording)
        #expect(navigator.target.request == nil)
        navigator.open(.recording, searchedFor: "Dock")
        let recording = try #require(navigator.target.request(for: .recording))
        #expect(recording.row == first.row && recording != first)
        navigator.target.clear(repeated)
        #expect(navigator.target.request == recording)
        navigator.goBack()
        #expect(navigator.tab == .screenshots && navigator.target.request == nil)
        navigator.open(.screenshots, searchedFor: "Dock")
        navigator.goForward()
        #expect(navigator.tab == .recording && navigator.target.request == nil)
        navigator.open(.recording, searchedFor: "Dock")
        let latest = try #require(navigator.target.request)
        navigator.target.clear(latest)
        #expect(navigator.target.request == nil)
    }

    @Test func missingToolbarProvidersRemoveOnlyTheirOwnControls() {
        let hidden: Set<String> = ["Customize Toolbar…", "Customize Menu Bar"]
        for query in ["Customize Toolbar", "Go straight to Mark Up", "reorder"] {
            #expect(SettingsTab.capture.row(matching: query, hiding: hidden) == nil)
            #expect(SettingsTab.capture.row(matching: query) == "All-In-One")
        }
        for query in ["Customize", "tiles", "rearrange"] {
            #expect(SettingsTab.general.row(matching: query, hiding: hidden) == nil)
            #expect(SettingsTab.general.row(matching: query) == "Menu bar")
        }
        #expect(SettingsTab.general.row(matching: "Show icon", hiding: hidden) == "Menu bar")
        #expect(SettingsTab.general.row(matching: "status bar", hiding: hidden) == "Menu bar")
        #expect(SettingsTab.shortcuts.row(matching: "All-In-One", hiding: hidden) == "All-In-One")
    }

    @Test func aDeletedBackgroundCannotReplaceTheCurrentOneFromAnOpenPicker() {
        let first = SettingsDependencies.Backgrounds.Choice(id: UUID(), name: "First")
        let second = SettingsDependencies.Backgrounds.Choice(id: UUID(), name: "Second")
        var choices = [first]
        var automatic: UUID? = first.id
        let backgrounds = SettingsDependencies.Backgrounds(
            presets: { choices }, automatic: { automatic }, setAutomatic: { automatic = $0 }
        )
        var shortcut = CustomCaptureShortcut(name: "Fixture")
        shortcut.output.background = .preset(first.id)
        #expect(backgrounds.snapshot.summary(for: shortcut).contains(first.name))
        choices.append(second)
        automatic = second.id
        #expect(backgrounds.snapshot.automatic == second.id)
        choices.removeFirst()
        backgrounds.setAutomatic(first.id)
        #expect(automatic == second.id && backgrounds.snapshot.choices == [second])
        #expect(!backgrounds.snapshot.summary(for: shortcut).contains(first.name))
        #expect(backgrounds.snapshot.resolved(shortcut.output.background) == .some(.none))
        #expect(backgrounds.snapshot.resolved(nil) == nil)
        backgrounds.setAutomatic(nil)
        #expect(automatic == nil)
    }
}
