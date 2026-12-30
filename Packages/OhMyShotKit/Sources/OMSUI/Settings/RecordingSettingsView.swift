import AppKit
import Foundation
import OMSCore
import SwiftUI

/// Keep partial input only while it still describes the active limit. Valid edits take effect immediately,
/// including when automatic stop is enabled. Ending the edit shows the actual clamped value or preset.
struct RecordingSizeInput {
    private var draft: (text: String, limit: Int)?
    var isEditing: Bool { draft != nil }

    func selection(for limit: Int) -> Int {
        draft?.limit == limit || !RecordingSizeTarget.presetsMB.contains(limit) ? -1 : limit
    }

    func text(for limit: Int) -> String {
        if let draft, draft.limit == limit { return draft.text }
        return String(limit)
    }

    mutating func select(_ choice: Int, in settings: SettingsStore) {
        guard choice == -1 else {
            finish()
            settings.recordingTargetSizeMB = choice
            return
        }
        let limit = settings.recordingTargetSizeMB > 0 ? settings.recordingTargetSizeMB : 15
        draft = (String(limit), limit)
        settings.recordingTargetSizeMB = limit
    }

    mutating func edit(_ text: String, in settings: SettingsStore) {
        let current = settings.recordingTargetSizeMB
        guard current > 0 else { return finish() }
        let parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let limit = parsed > 0 ? RecordingSizeTarget.clampedMB(parsed) : current
        draft = (text, limit)
        if current != limit { settings.recordingTargetSizeMB = limit }
    }

    mutating func reconcile(_ limit: Int) {
        if let draft, draft.limit != limit { finish() }
    }

    mutating func finish() {
        draft = nil
    }
}

struct RecordingSettingsView: View {
    @Bindable var settings: SettingsStore
    let destinations: UploadDestinationStore
    let permissions: PermissionCenter
    var approveReplayChange: @MainActor (ReplaySettingsChange) -> Bool = { _ in true }
    @State private var permissionTick = 0
    @State private var sizeInput = RecordingSizeInput()
    @FocusState private var sizeFocused: Bool
    private var hasDestination: Bool { destinations.defaultDestination != nil }

    /// The running replay owns unsaved frames. Leave the stored selection alone during confirmation.
    func replayBinding<Value>(
        _ path: KeyPath<SettingsStore, Value>, change: @escaping (Value) -> ReplaySettingsChange
    ) -> Binding<Value> {
        Binding(get: { settings[keyPath: path] }, set: { value in
            let proposed = change(value)
            guard proposed != proposed.current(in: settings), approveReplayChange(proposed) else { return }
            proposed.apply(to: settings)
        })
    }

    private var targetSizeSelection: Binding<Int> {
        Binding(
            get: { sizeInput.selection(for: settings.recordingTargetSizeMB) },
            set: { sizeInput.select($0, in: settings) }
        )
    }

    private var hasInputMonitoring: Bool {
        _ = permissionTick
        return permissions.status(of: .inputMonitoring) == .granted
    }

    var body: some View {
        SettingsPane {
            SettingsHeading(title: SettingsSections.recordingControls, first: true)
            SettingsRow(String(localized: "Countdown", bundle: .module), help: [
                HelpTopic(String(localized: "Show controls", bundle: .module), Text("The control bar stays out of the video. Right-click the timer for recording controls. Option-click it to open the OhMyShot menu without stopping.", bundle: .module)),
                HelpTopic(String(localized: "Hide", bundle: .module), Text("Recordings of an area or a display leave out the menu bar or the Dock, with the wallpaper in their place. They stay on your screen, and a window’s recording never has them.", bundle: .module)),
                HelpTopic(String(localized: "Recorded area", bundle: .module), Text("How an area you record shows on screen, from the countdown to the end: a white outline, the rest of the display dimmed, or a red frame just outside it. None of it is in the recording. A window or a whole display is not marked.", bundle: .module)),
                HelpTopic(String(localized: "Audio", bundle: .module), Text("Video or GIF, computer audio, the microphone, clicks, and keystrokes are chosen on the bar under what you are about to record.", bundle: .module)),
                HelpTopic(String(localized: "Record Audio", bundle: .module), Text("Record Audio saves an M4A using the sources selected on the recording bar. If both are off, choose a source for this recording. Press its shortcut again to stop.", bundle: .module)),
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
                    Toggle(isOn: $settings.recordingTimerOpensMenu) {
                        Text("Click the timer to open the OhMyShot menu", bundle: .module)
                    }
                    Toggle(isOn: replayBinding(\.recordingShowsCursor, change: ReplaySettingsChange.cursor)) {
                        Text("Show the pointer", bundle: .module)
                    }
                }
            }
            SettingsRow(String(localized: "Hide", bundle: .module)) {
                HStack(spacing: 12) {
                    Toggle(isOn: replayBinding(\.recordingsHideMenuBar, change: ReplaySettingsChange.hideMenuBar)) {
                        Text("Menu bar", bundle: .module)
                    }
                    Toggle(isOn: replayBinding(\.recordingsHideDock, change: ReplaySettingsChange.hideDock)) {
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

            RecordingCaptionOptionsRow(options: $settings.recordingCaptions)

            SettingsHeading(title: SettingsSections.pointer)

            SettingsRow(String(localized: "Clicks", bundle: .module), help: [
                HelpTopic(String(localized: "Clicks", bundle: .module), Text("Show Clicks marks clicks with system circles or accent rings. A standard single-window recording uses system circles. Studio and cursor-camera recordings draw their own effects. You can edit them in Studio.", bundle: .module)),
                HelpTopic(String(localized: "Keystrokes", bundle: .module), Text("Show Keystrokes needs Input Monitoring. It can show shortcuts or typed keys near the bottom of the recording. Password fields are excluded. For a single window, only Studio can show captions, and only for keys sent to that window while it has focus.", bundle: .module)),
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
                                permissions.hasAsked(.inputMonitoring)
                                    ? Text("Open System Settings", bundle: .module)
                                    : Text("Allow…", bundle: .module)
                            }
                            .accessibilityLabel(Text(verbatim: permissions.hasAsked(.inputMonitoring)
                                ? Permission.inputMonitoring.openSettingsLabel : Permission.inputMonitoring.allowLabel))
                            .controlSize(.small)
                        }
                    }
                }
            }
            SettingsRow(String(localized: "Cursor camera", bundle: .module), help: [
                HelpTopic(String(localized: "Click to zoom", bundle: .module), Text("Automatically zooms in up to 10× around clicks. Turn on Keep text sharp when zoomed to apply bicubic scaling and luminance sharpening.", bundle: .module)),
                HelpTopic(String(localized: "Follow mouse", bundle: .module), Text("Smoothly tracks the pointer throughout the recording at the chosen zoom level. You can also toggle both options on the recording bar or refine them afterward in the Studio timeline editor.", bundle: .module)),
            ]) {
                VStack(alignment: .leading, spacing: 8) {
                    zoomControl(
                        $settings.recordingClickToZoom, scale: $settings.recordingClickZoomScale,
                        title: Text("Click to zoom", bundle: .module), level: Text("Click zoom level", bundle: .module)
                    )
                    zoomControl(
                        $settings.recordingFollowMouse, scale: $settings.recordingFollowZoomScale,
                        title: Text("Follow mouse", bundle: .module), level: Text("Follow zoom level", bundle: .module)
                    )
                    Toggle(isOn: $settings.recordingSharpZoom) {
                        Text("Keep text sharp when zoomed", bundle: .module)
                    }
                }
            }

            SettingsHeading(title: SettingsSections.videoQuality)

            SettingsRow(String(localized: "Frame rate", bundle: .module), help: [
                HelpTopic(String(localized: "Frame rate", bundle: .module), Text("Low Power Mode records at 30.", bundle: .module)),
                HelpTopic(String(localized: "Resolution", bundle: .module), Text("Caps the pixel size of window and full-screen recordings without ever upscaling. You can also change this on the recording bar before starting.", bundle: .module)),
                HelpTopic(String(localized: "Target file size", bundle: .module), Text("Shows the current file size and checks the final size against your target. Automatic stop tries to end recording near the target. Finishing or converting the recording can produce a larger file.", bundle: .module)),
                HelpTopic(String(localized: "Video format", bundle: .module), Text("Recordings are MP4 files. H.264 plays everywhere; recordings wider or taller than 4096 pixels use HEVC, which H.264 can’t encode in hardware. HEVC makes smaller files, but some players, browsers, and upload forms can’t play it.", bundle: .module)),
                HelpTopic(String(localized: "GIF", bundle: .module), Text("Choose GIF on the recording bar to keep a recording as an animated GIF, which shows wherever pictures do. GIFs have no sound and are made as large as things were on screen, at most 1920 pixels on their longer side. More frames move more smoothly and make larger files.", bundle: .module)),
            ]) {
                frameRatePicker(SettingsStore.recordingFrameRates, $settings.recordingFrameRate, label: Text("Frame rate", bundle: .module))
            }
            SettingsRow(String(localized: "Resolution", bundle: .module)) {
                resolutionPicker($settings.recordingResolution, label: Text("Resolution", bundle: .module))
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
                            TextField(text: Binding(
                                get: { sizeInput.text(for: settings.recordingTargetSizeMB) },
                                set: { sizeInput.edit($0, in: settings) }
                            )) {
                                Text("Custom target file size", bundle: .module)
                            }
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 68)
                            .focused($sizeFocused)
                            .onAppear { if sizeInput.isEditing { sizeFocused = true } }
                            .onSubmit { finishSizeEdit() }
                            .onChange(of: sizeFocused) { _, focused in
                                if !focused { sizeInput.finish() }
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
                frameRatePicker(SettingsStore.recordingGIFFrameRates, $settings.recordingGIFFrameRate, label: Text("GIF frame rate", bundle: .module))
            }

            SettingsHeading(title: SettingsSections.replay)

            SettingsRow(String(localized: "Instant Replay", bundle: .module), help: [
                HelpTopic(String(localized: "Buffer length", bundle: .module), Text("This is how far back you can save. Choose a shorter clip in the replay panel without changing this limit.", bundle: .module)),
                HelpTopic(String(localized: "Replay quality", bundle: .module), Text("Changing resolution, frame rate, codec, or audio sources restarts buffering. Clips already saved are kept.", bundle: .module)),
                HelpTopic(String(localized: "Replay display", bundle: .module), Text("Choose specific displays in the replay panel. Each display saves a separate clip.", bundle: .module)),
            ]) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: $settings.replayEnabled) {
                        Text("Keep Instant Replay on", bundle: .module)
                    }
                    if settings.replayEnabled,
                       let blocked = ReplayPermissionHint.blockedSource(permissions.statuses, sound: settings.replaySound) {
                        ReplayPermissionHint(permission: blocked, permissions: permissions,
                                             sound: replayBinding(\.replaySound, change: ReplaySettingsChange.sound))
                    }
                }
            }
            SettingsRow(String(localized: "Buffer length", bundle: .module)) {
                Picker(selection: replayBinding(\.replayDuration, change: ReplaySettingsChange.duration)) {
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
                        resolutionPicker(replayBinding(\.replayResolution, change: ReplaySettingsChange.resolution), label: Text("Replay resolution", bundle: .module))

                        Picker(selection: replayBinding(\.replayFrameRate, change: ReplaySettingsChange.frameRate)) {
                            ForEach(SettingsStore.replayFrameRates, id: \.self) { rate in
                                Text("\(rate) fps", bundle: .module).tag(rate)
                            }
                        } label: {
                            Text("Replay frame rate", bundle: .module)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    Toggle(isOn: replayBinding(\.replayPrefersHEVC, change: ReplaySettingsChange.hevc)) {
                        Text("Use HEVC (smaller memory buffer)", bundle: .module)
                    }
                }
            }
            SettingsRow(String(localized: "Replay audio", bundle: .module)) {
                Picker(selection: replayBinding(\.replaySound, change: ReplaySettingsChange.sound)) {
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
                Picker(selection: replayBinding(\.replayTargetMode, change: ReplaySettingsChange.target)) {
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
                    Toggle(isOn: replayBinding(\.replayPauseInLowPowerMode, change: ReplaySettingsChange.pauseForLowPower)) {
                        Text("Pause in Low Power Mode", bundle: .module)
                    }
                }
            }

            SettingsHeading(title: SettingsSections.afterRecording)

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
        .onAppear { refreshInputMonitoring() }
        .onChange(of: settings.replayEnabled, initial: true) { _, _ in refreshReplayAccess() }
        .onChange(of: settings.replaySound) { _, _ in refreshReplayAccess() }
        .onDisappear { finishSizeEdit() }
        .onChange(of: settings.recordingTargetSizeMB) { _, limit in sizeInput.reconcile(limit) }
        .onChange(of: settings.recordingStopsAtTargetSize) { finishSizeEdit() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if (note.object as? NSWindow)?.frameAutosaveName == "Settings" { finishSizeEdit() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshInputMonitoring()
            refreshReplayAccess()
        }
    }

    /// Observe an external revocation even when the warning itself is absent.
    private func refreshReplayAccess() {
        guard settings.replayEnabled else { return }
        permissions.refresh(settings.replaySound.keepsMicrophone ? [.screenRecording, .microphone] : [.screenRecording])
    }

    private func finishSizeEdit() {
        sizeFocused = false
        sizeInput.finish()
    }

    private func zoomControl(_ enabled: Binding<Bool>, scale: Binding<Double>, title: Text, level: Text) -> some View {
        HStack(spacing: 10) {
            Toggle(isOn: enabled) { title }
            if enabled.wrappedValue {
                Picker(selection: scale) {
                    ForEach(SettingsStore.recordingZoomPresets(including: scale.wrappedValue), id: \.self) { value in
                        Text(verbatim: SettingsStore.recordingZoomLabel(value)).tag(value)
                    }
                } label: { level }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private func resolutionPicker(_ selection: Binding<RecordingResolution>, label: Text) -> some View {
        Picker(selection: selection) {
            Text("Original", bundle: .module).tag(RecordingResolution.native)
            Text("4K (2160p)", bundle: .module).tag(RecordingResolution.p2160)
            Text("1440p", bundle: .module).tag(RecordingResolution.p1440)
            Text("1080p", bundle: .module).tag(RecordingResolution.p1080)
            Text("720p", bundle: .module).tag(RecordingResolution.p720)
        } label: { label }
        .labelsHidden()
        .fixedSize()
    }

    private func frameRatePicker(_ rates: [Int], _ selection: Binding<Int>, label: Text) -> some View {
        Picker(selection: selection) {
            ForEach(rates, id: \.self) { rate in
                Text("\(rate) frames per second", bundle: .module).tag(rate)
            }
        } label: { label }
        .labelsHidden()
        .fixedSize()
    }

    private func refreshInputMonitoring() {
        permissions.refresh([.inputMonitoring])
        permissionTick += 1
    }

    private func allowInputMonitoring() {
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
    }
}

/// A persisted request to keep Replay on does not imply that any frames are being buffered.
/// Mounted only while armed. The coordinator owns first-time prompts for newly enabled sources.
struct ReplayPermissionHint: View {
    let permission: Permission
    let permissions: PermissionCenter
    @Binding var sound: ReplaySound

    static func blockedSource(_ statuses: [Permission: PermissionStatus], sound: ReplaySound) -> Permission? {
        if let screen = statuses[.screenRecording], screen != .granted { return .screenRecording }
        if sound.keepsMicrophone, let mic = statuses[.microphone], mic != .granted { return .microphone }
        return nil
    }

    var body: some View {
        SettingsWarning(permission == .screenRecording
            ? Text("Replay isn’t buffering. Allow Screen Recording in System Settings.", bundle: .module)
            : Text("Replay isn’t buffering. Microphone access is required for the selected audio.", bundle: .module))
            .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 4) {
            if permission == .screenRecording || permissions.status(of: permission) == .denied {
                Button {
                    permissions.openSystemSettings(for: permission)
                } label: {
                    Text("Open System Settings", bundle: .module)
                }
                .accessibilityLabel(Text(verbatim: permission.openSettingsLabel))
            }
            if permission == .microphone {
                Button { sound = .system } label: {
                    Text("Use Computer Audio Only", bundle: .module)
                }
            }
        }
        .buttonStyle(.link)
    }
}
