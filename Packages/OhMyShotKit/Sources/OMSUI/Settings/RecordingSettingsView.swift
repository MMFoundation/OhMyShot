import AppKit
import CoreGraphics
import Foundation
import OMSCore
import SwiftUI

struct RecordingSettingsView: View {
    @Bindable var settings: SettingsStore
    let destinations: UploadDestinationStore
    var permissions: PermissionCenter? = nil
    @State private var permissionTick = 0
    @State private var customSizeText = ""
    @State private var isEditingCustomSize = false
    private var hasDestination: Bool { destinations.defaultDestination != nil }

    private var targetSizeSelection: Binding<Int> {
        Binding(
            get: {
                if isEditingCustomSize { return -1 }
                let value = settings.recordingTargetSizeMB
                return RecordingSizeTarget.presetsMB.contains(value) ? value : -1
            },
            set: { chosen in
                if chosen == -1 {
                    isEditingCustomSize = true
                    let current = settings.recordingTargetSizeMB > 0 ? settings.recordingTargetSizeMB : 15
                    customSizeText = "\(current)"
                    settings.recordingTargetSizeMB = current
                } else {
                    isEditingCustomSize = false
                    settings.recordingTargetSizeMB = chosen
                }
            }
        )
    }

    private func commitCustomSize() {
        let digits = customSizeText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Int(digits), parsed > 0 {
            let clamped = RecordingSizeTarget.clampedMB(parsed)
            settings.recordingTargetSizeMB = clamped
            customSizeText = "\(clamped)"
        } else if settings.recordingTargetSizeMB > 0 {
            customSizeText = "\(settings.recordingTargetSizeMB)"
        }
    }

    private var hasInputMonitoring: Bool {
        _ = permissionTick
        if let permissions {
            return permissions.status(of: .inputMonitoring) == .granted
        }
        return CGPreflightListenEventAccess()
    }

    var body: some View {
        SettingsPane {
            SettingsRow(String(localized: "Countdown", bundle: .module), help: [
                HelpTopic(String(localized: "Show controls", bundle: .module), Text("A small bar by the recording with the time, Pause, Restart, Delete, and Stop. It stays out of the recording. The menu bar shows the time too; click it to stop.", bundle: .module)),
                HelpTopic(String(localized: "Hide", bundle: .module), Text("Recordings of an area or a display leave out the menu bar or the Dock, with the wallpaper in their place. They stay on your screen, and a window’s recording never has them.", bundle: .module)),
                HelpTopic(String(localized: "Recorded area", bundle: .module), Text("How an area you record shows on screen, from the countdown to the end: a white outline, the rest of the display dimmed, or a red frame just outside it. None of it is in the recording. A window or a whole display is not marked.", bundle: .module)),
                HelpTopic(String(localized: "Audio", bundle: .module), Text("Video or GIF, computer audio, the microphone, clicks, and keystrokes are chosen on the bar under what you are about to record.", bundle: .module)),
                HelpTopic(String(localized: "Record Audio", bundle: .module), Text("Record Audio, in the menu bar menu or with its shortcut, records the computer audio and the microphone chosen on the bar, with nothing on screen, and keeps them as an M4A sound file. Its shortcut, or the time in the menu bar, stops it.", bundle: .module)),
                HelpTopic(String(localized: "Voice Isolation", bundle: .module), Text("When a recording stops, Apple’s voice isolation keeps your voice in the microphone and takes out the sounds around it, such as a fan, typing, or a room’s hum. It can change how your voice sounds. The computer audio is left as it was. Finishing a long recording takes a little longer.", bundle: .module)),
            ]) {
                Picker(selection: $settings.recordingCountdown) {
                    ForEach(SettingsStore.recordingCountdowns, id: \.self) { seconds in
                        if seconds == 0 {
                            Text("None", bundle: .module).tag(seconds)
                        } else {
                            Text("\(seconds) seconds", bundle: .module).tag(seconds)
                        }
                    }
                } label: {
                    Text("Countdown", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "While recording", bundle: .module)) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: $settings.recordingShowsControls) {
                        Text("Show controls", bundle: .module)
                    }
                    Toggle(isOn: $settings.recordingShowsCursor) {
                        Text("Show the pointer", bundle: .module)
                    }
                }
            }
            SettingsRow(String(localized: "Hide", bundle: .module)) {
                HStack(spacing: 12) {
                    Toggle(isOn: $settings.recordingsHideMenuBar) {
                        Text("Menu bar", bundle: .module)
                    }
                    Toggle(isOn: $settings.recordingsHideDock) {
                        Text("Dock", bundle: .module)
                    }
                }
            }
            SettingsRow(String(localized: "Recorded area", bundle: .module)) {
                Picker(selection: $settings.recordingHighlight) {
                    Text("Outline", bundle: .module).tag(RecordingHighlight.outline)
                    Text("Dim the rest of the screen", bundle: .module).tag(RecordingHighlight.dim)
                    Text("Red frame", bundle: .module).tag(RecordingHighlight.redFrame)
                } label: {
                    Text("Recorded area", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "Audio", bundle: .module)) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Chosen on the bar before you record.", bundle: .module)
                        .foregroundStyle(.secondary)
                    Toggle(isOn: $settings.recordingIsolatesVoice) {
                        Text("Voice Isolation", bundle: .module)
                    }
                }
            }

            SettingsDivider()

            SettingsRow(String(localized: "Clicks", bundle: .module), help: [
                HelpTopic(String(localized: "Clicks", bundle: .module), Text("With Show Clicks on the recording bar, each click shows in the recording: as the system’s dark circles, or as a ring in your accent color that widens and fades. A window recorded on its own always gets the system’s circles.", bundle: .module)),
                HelpTopic(String(localized: "Keystrokes", bundle: .module), Text("With Show Keystrokes on the recording bar, the keys you press appear near the bottom of the recording. Shortcuts are keys held with Command, Control, or Option, and the function keys. Keys typed into password fields never appear. A window recorded on its own shows none. Needs Input Monitoring.", bundle: .module)),
                HelpTopic(String(localized: "Keep the keys pressed", bundle: .module), Text("A Studio recording writes down the keys you press, even with Show Keystrokes off, so Studio can show them afterwards. Which keys is the Keystrokes choice above: under All keys, what you type is kept as typed, in the recording’s project on this Mac; under Shortcuts only, typing is never written down. Keys typed into password fields are never kept. A window recorded on its own keeps none unless Show Keystrokes is on. Needs Input Monitoring.", bundle: .module)),
            ]) {
                Picker(selection: $settings.recordingClickStyle) {
                    Text("As the system shows them", bundle: .module).tag(ClickStyle.system)
                    Text("Accent rings", bundle: .module).tag(ClickStyle.ring)
                } label: {
                    Text("Clicks", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "Keystrokes", bundle: .module)) {
                Picker(selection: $settings.recordingKeystrokeMode) {
                    Text("All keys", bundle: .module).tag(KeystrokeMode.all)
                    Text("Shortcuts only", bundle: .module).tag(KeystrokeMode.shortcuts)
                } label: {
                    Text("Keystrokes", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "Studio", bundle: .module)) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: $settings.recordingKeepsKeysForStudio) {
                        Text("Keep the keys pressed", bundle: .module)
                    }
                    if settings.recordingKeepsKeysForStudio, !hasInputMonitoring {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            SettingsWarning(Text("Needs Input Monitoring to keep pressed keys.", bundle: .module))
                            Button(action: allowInputMonitoring) {
                                (permissions?.hasAsked(.inputMonitoring) ?? false)
                                    ? Text("Open System Settings", bundle: .module)
                                    : Text("Allow…", bundle: .module)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
            SettingsRow(String(localized: "Cursor camera", bundle: .module), help: [
                HelpTopic(String(localized: "Click to zoom", bundle: .module), Text("Automatically zooms in up to 10× around clicks during recording, using sharp bicubic scaling and luminance sharpening so UI text stays crisp.", bundle: .module)),
                HelpTopic(String(localized: "Follow mouse", bundle: .module), Text("Smoothly tracks the pointer throughout the recording at the chosen zoom level. You can also toggle both options on the recording bar or refine them afterward in the Studio timeline editor.", bundle: .module)),
            ]) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Toggle(isOn: $settings.recordingClickToZoom) {
                            Text("Click to zoom", bundle: .module)
                        }
                        if settings.recordingClickToZoom {
                            Picker(selection: $settings.recordingClickZoomScale) {
                                ForEach(SettingsStore.recordingZoomPresets, id: \.self) { scale in
                                    Text(verbatim: Self.zoomLabel(scale)).tag(scale)
                                }
                            } label: {
                                Text("Click zoom level", bundle: .module)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                    HStack(spacing: 10) {
                        Toggle(isOn: $settings.recordingFollowMouse) {
                            Text("Follow mouse", bundle: .module)
                        }
                        if settings.recordingFollowMouse {
                            Picker(selection: $settings.recordingFollowZoomScale) {
                                ForEach(SettingsStore.recordingZoomPresets, id: \.self) { scale in
                                    Text(verbatim: Self.zoomLabel(scale)).tag(scale)
                                }
                            } label: {
                                Text("Follow zoom level", bundle: .module)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                    Toggle(isOn: $settings.recordingSharpZoom) {
                        Text("Keep text sharp when zoomed", bundle: .module)
                    }
                }
            }

            SettingsDivider()

            SettingsRow(String(localized: "Frame rate", bundle: .module), help: [
                HelpTopic(String(localized: "Frame rate", bundle: .module), Text("Low Power Mode records at 30.", bundle: .module)),
                HelpTopic(String(localized: "Resolution", bundle: .module), Text("Caps the pixel size of window and full-screen recordings without ever upscaling. You can also change this on the recording bar before starting.", bundle: .module)),
                HelpTopic(String(localized: "Target file size", bundle: .module), Text("Tracks the live file size while recording and reports whether the finished recording met your target size. Turn on automatic stop to end the recording before exceeding the limit.", bundle: .module)),
                HelpTopic(String(localized: "Video format", bundle: .module), Text("Recordings are MP4 files. H.264 plays everywhere; recordings wider or taller than 4096 pixels use HEVC, which H.264 can’t encode in hardware. HEVC makes smaller files, but some players, browsers, and upload forms can’t play it.", bundle: .module)),
                HelpTopic(String(localized: "GIF", bundle: .module), Text("Choose GIF on the recording bar to keep a recording as an animated GIF, which shows wherever pictures do. GIFs have no sound and are made as large as things were on screen, at most 1920 pixels on their longer side. More frames move more smoothly and make larger files.", bundle: .module)),
            ]) {
                Picker(selection: $settings.recordingFrameRate) {
                    ForEach(SettingsStore.recordingFrameRates, id: \.self) { rate in
                        Text("\(rate) frames per second", bundle: .module).tag(rate)
                    }
                } label: {
                    Text("Frame rate", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "Resolution", bundle: .module)) {
                Picker(selection: $settings.recordingResolution) {
                    Text("Original", bundle: .module).tag(RecordingResolution.native)
                    Text("4K (2160p)", bundle: .module).tag(RecordingResolution.p2160)
                    Text("1440p", bundle: .module).tag(RecordingResolution.p1440)
                    Text("1080p", bundle: .module).tag(RecordingResolution.p1080)
                    Text("720p", bundle: .module).tag(RecordingResolution.p720)
                } label: {
                    Text("Resolution", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "Target file size", bundle: .module)) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Picker(selection: targetSizeSelection) {
                            Text("Off", bundle: .module).tag(0)
                            ForEach(RecordingSizeTarget.presetsMB.filter { $0 > 0 }, id: \.self) { megabytes in
                                Text(RecordingSizeTarget.formatTargetMB(megabytes)).tag(megabytes)
                            }
                            Text("Custom…", bundle: .module).tag(-1)
                        } label: {
                            Text("Target file size", bundle: .module)
                        }
                        .labelsHidden()
                        .fixedSize()

                        if targetSizeSelection.wrappedValue == -1 {
                            TextField(text: $customSizeText) {
                                Text("Custom target file size", bundle: .module)
                            }
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 68)
                                .onSubmit { commitCustomSize() }
                                .onChange(of: customSizeText) { _, newValue in
                                    if let parsed = Int(newValue.trimmingCharacters(in: .whitespaces)), parsed > 0 {
                                        settings.recordingTargetSizeMB = RecordingSizeTarget.clampedMB(parsed)
                                    }
                                }
                            Text("MB", bundle: .module)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if settings.recordingTargetSizeMB > 0 {
                        Toggle(isOn: $settings.recordingStopsAtTargetSize) {
                            Text("Stop recording automatically when limit is reached", bundle: .module)
                        }
                    }
                }
            }
            SettingsRow(String(localized: "Video format", bundle: .module)) {
                Picker(selection: $settings.recordingPrefersHEVC) {
                    Text("H.264 when it fits", bundle: .module).tag(false)
                    Text("HEVC", bundle: .module).tag(true)
                } label: {
                    Text("Video format", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "GIF", bundle: .module)) {
                Picker(selection: $settings.recordingGIFFrameRate) {
                    ForEach(SettingsStore.recordingGIFFrameRates, id: \.self) { rate in
                        Text("\(rate) frames per second", bundle: .module).tag(rate)
                    }
                } label: {
                    Text("GIF frame rate", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }

            SettingsDivider()

            SettingsRow(String(localized: "Instant Replay", bundle: .module), help: [
                HelpTopic(String(localized: "Buffer length", bundle: .module), Text("This is how far back you can save. Choose a shorter clip in the replay panel without changing this limit.", bundle: .module)),
                HelpTopic(String(localized: "Replay quality", bundle: .module), Text("Changing resolution, frame rate, codec, or audio sources restarts buffering. Clips already saved are kept.", bundle: .module)),
                HelpTopic(String(localized: "Replay display", bundle: .module), Text("Choose specific displays in the replay panel. Each display saves a separate clip.", bundle: .module)),
            ]) {
                Toggle(isOn: $settings.replayEnabled) {
                    Text("Keep Instant Replay on", bundle: .module)
                }
            }
            SettingsRow(String(localized: "Buffer length", bundle: .module)) {
                Picker(selection: $settings.replayDuration) {
                    ForEach(ReplayDuration.allCases) { duration in
                        Text(verbatim: duration.localizedTitle).tag(duration)
                    }
                } label: {
                    Text("Buffer length", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "Quick save length", bundle: .module), help: [
                HelpTopic(String(localized: "Quick save shortcut", bundle: .module), Text("Used by the shortcut and the Quick Save Replay menu command. If less is buffered, only the available time is saved. Set the shortcut in the replay panel.", bundle: .module)),
            ]) {
                Picker(selection: Binding(get: { settings.effectiveReplayQuickSaveDuration }, set: { settings.replayQuickSaveDuration = $0 })) {
                    ForEach(settings.replayDuration.quickSliceOptions) { duration in
                        Text(verbatim: duration.localizedTitle).tag(duration)
                    }
                } label: {
                    Text("Quick save length", bundle: .module)
                }
                .labelsHidden().fixedSize()
            }
            SettingsRow(String(localized: "Replay quality", bundle: .module)) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Picker(selection: $settings.replayResolution) {
                            Text("Original", bundle: .module).tag(RecordingResolution.native)
                            Text("4K (2160p)", bundle: .module).tag(RecordingResolution.p2160)
                            Text("1440p", bundle: .module).tag(RecordingResolution.p1440)
                            Text("1080p", bundle: .module).tag(RecordingResolution.p1080)
                            Text("720p", bundle: .module).tag(RecordingResolution.p720)
                        } label: {
                            Text("Replay resolution", bundle: .module)
                        }
                        .labelsHidden()
                        .fixedSize()

                        Picker(selection: $settings.replayFrameRate) {
                            ForEach(SettingsStore.replayFrameRates, id: \.self) { rate in
                                Text("\(rate) fps", bundle: .module).tag(rate)
                            }
                        } label: {
                            Text("Replay frame rate", bundle: .module)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    Toggle(isOn: $settings.replayPrefersHEVC) {
                        Text("Use HEVC (smaller memory buffer)", bundle: .module)
                    }
                }
            }
            SettingsRow(String(localized: "Replay audio", bundle: .module)) {
                Picker(selection: $settings.replaySound) {
                    Text("System and Microphone", bundle: .module).tag(ReplaySound.all)
                    Text("System Only", bundle: .module).tag(ReplaySound.system)
                    Text("Microphone Only", bundle: .module).tag(ReplaySound.microphone)
                    Text("No Sound", bundle: .module).tag(ReplaySound.none)
                } label: {
                    Text("Replay audio", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "Replay display", bundle: .module)) {
                Picker(selection: $settings.replayTargetMode) {
                    ForEach(ReplayTargetMode.allCases) { mode in
                        Text(verbatim: mode.localizedTitle).tag(mode)
                    }
                } label: {
                    Text("Replay display", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "Replay HUD", bundle: .module)) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker(selection: $settings.replayHUDPosition) {
                        ForEach(ReplayHUDPosition.allCases) { position in
                            Text(verbatim: position.localizedTitle).tag(position)
                        }
                    } label: {
                        Text("Status indicator", bundle: .module)
                    }
                    .labelsHidden()
                    .fixedSize()

                    Toggle(isOn: $settings.replayShowsSaveToast) {
                        Text("Show toast notification after saving", bundle: .module)
                    }
                    Toggle(isOn: $settings.replayPlaysSaveSound) {
                        Text("Play confirmation sound after saving", bundle: .module)
                    }
                    Toggle(isOn: $settings.replayPauseInLowPowerMode) {
                        Text("Pause in Low Power Mode", bundle: .module)
                    }
                }
            }

            SettingsDivider()

            SettingsRow(String(localized: "After recording", bundle: .module), help: [
                HelpTopic(String(localized: "After recording", bundle: .module), hasDestination
                    ? Text("Copy puts the recording on the clipboard. Quick Access shows it as a card in the corner of the screen, to copy, save, or drag into another app. Save puts it in the folder chosen in General. Upload sends it to your default destination.", bundle: .module)
                    : Text("Copy puts the recording on the clipboard. Quick Access shows it as a card in the corner of the screen, to copy, save, or drag into another app. Save puts it in the folder chosen in General.", bundle: .module)),
            ]) {
                AfterCaptureChoices(
                    settings: settings, kind: .recording, hasDestination: hasDestination,
                    keptNowhere: Text("Recordings won’t be kept anywhere.", bundle: .module),
                    keptInHistoryOnly: Text("Recordings go only to History.", bundle: .module)
                )
            }
        }
        .onAppear {
            refreshInputMonitoring()
            if settings.recordingTargetSizeMB > 0, !RecordingSizeTarget.presetsMB.contains(settings.recordingTargetSizeMB) {
                isEditingCustomSize = true
                customSizeText = "\(settings.recordingTargetSizeMB)"
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshInputMonitoring()
        }
    }

    private func refreshInputMonitoring() {
        permissions?.refresh([.inputMonitoring])
        permissionTick += 1
    }

    private static func zoomLabel(_ scale: Double) -> String {
        scale.formatted(.number.precision(.fractionLength(0...1))) + "×"
    }

    private func allowInputMonitoring() {
        if let permissions {
            permissions.refresh([.inputMonitoring])
            guard permissions.status(of: .inputMonitoring) != .granted else {
                permissionTick += 1
                return
            }
            if permissions.hasAsked(.inputMonitoring) {
                permissions.openSystemSettings(for: .inputMonitoring)
            } else {
                Task {
                    await permissions.request(.inputMonitoring)
                    permissionTick += 1
                }
            }
        } else {
            _ = CGRequestListenEventAccess()
            permissionTick += 1
        }
    }
}
