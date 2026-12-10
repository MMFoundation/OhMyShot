import AppKit
import AVFoundation
import Foundation
import Observation
import OMSCapture
import OMSCore
import OMSDesign
import OMSRecording
import OMSUI
import OSLog
import ScreenCaptureKit

/// Coordinates NVIDIA ShadowPlay-style Instant Replay on macOS 15+:
/// continuous hardware-encoded rolling buffers (15s–5m), persisted armed state across launches,
/// active/primary/selected display targeting, live microphone mute & duration updates without
/// stream restarts, an unobtrusive corner status HUD, a non-activating save toast with quick
/// trim/copy/reveal actions, and an Alt+Z-style quick command overlay.
@MainActor
final class ReplayCoordinator {
    private let settings: SettingsStore
    private let displays: DisplayTopology
    private let capturer: ScreenCapturer
    private let permissions: PermissionCenter
    private let recordings: RecordingCoordinator
    private let history: HistoryStore

    /// Called whenever Replay transitions active state or duration label (for the menu bar icon).
    var onStateChange: ((Bool, String?) -> Void)?
    /// Called when the user attempts to enable Replay without Screen Recording permission.
    var onNeedsScreenRecording: (() -> Void)?
    /// Opens Settings › Recording scrolled to the Instant Replay section.
    var onOpenSettings: (() -> Void)?
    /// Opens Capture History window.
    var onOpenHistory: (() -> Void)?

    /// Running replay buffers keyed by display ID.
    private var buffers: [CGDirectDisplayID: ReplayBuffer] = [:]
    /// Displays whose buffer is currently starting.
    private var starting: Set<CGDirectDisplayID> = []
    /// Displays whose buffer is restarting to reflect a settings change.
    private var restarting: Set<CGDirectDisplayID> = []
    /// Displays cancelled mid-start/restart.
    private var cancelled: Set<CGDirectDisplayID> = []

    /// Permanent observation of Instant Replay settings, sleep/wake, low-power, and active-app changes.
    private var observations: [Task<Void, Never>] = []
    private var activeSwitchTask: Task<Void, Never>?
    private var wakeResumeTask: Task<Void, Never>?

    private var lastReportedState: (active: Bool, label: String?) = (false, nil)
    private var extractions: [ObjectIdentifier: Task<ReplayRingBuffer.ExportOutcome, any Error>] = [:]
    private var saving = false
    private var stopping = 0
    private var isSleeping = false
    private var isPausedLowPower = false
    private var quitDone: [() -> Void] = []

    /// Recently saved Instant Replay clips for the Overlay's quick gallery and Toast actions.
    private var recentEntries: [UUID: HistoryItem] = [:]
    private var recentClips: [ReplayRecentClip] = []
    private var recentThumbnails: [UUID: NSImage] = [:]
    private static let maxRecentClips = 6

    private let statusHUD = ReplayStatusHUD()
    private let saveToast = ReplaySaveToast()
    private let overlayPanel = ReplayOverlayPanel()
    private lazy var notice = CopiedHUD()

    init(
        settings: SettingsStore,
        displays: DisplayTopology,
        capturer: ScreenCapturer,
        permissions: PermissionCenter,
        recordings: RecordingCoordinator,
        history: HistoryStore,
        customShortcuts: CustomCaptureShortcutStore
    ) {
        self.settings = settings
        self.displays = displays
        self.capturer = capturer
        self.permissions = permissions
        self.recordings = recordings
        self.history = history
        overlayPanel.model.customShortcuts = { customShortcuts.shortcuts }
        wireUI()
        startObservations()
    }

    isolated deinit {
        observations.forEach { $0.cancel() }
        activeSwitchTask?.cancel()
        wakeResumeTask?.cancel()
    }

    // MARK: - Public State

    /// Whether Instant Replay is actively buffering (or restarting) at least one display.
    var isOn: Bool {
        !buffers.isEmpty || restarting.contains { !cancelled.contains($0) }
    }

    /// Whether Instant Replay is armed (either running or paused for low power / sleep).
    var isArmed: Bool {
        settings.replayEnabled
    }

    /// Whether Save can run right now.
    var canSave: Bool {
        !saving && buffers.values.contains { $0.stats.hasVideo }
    }

    // MARK: - Lifecycle & Launch Resume

    /// Resumes Instant Replay automatically at launch when the user left it enabled and Screen Recording is granted.
    func startIfPersisted() {
        guard settings.replayEnabled else { return }
        guard permissions.status(of: .screenRecording) == .granted else {
            Log.recording.notice("Instant Replay remained armed from last launch, waiting for Screen Recording permission")
            return
        }
        reconcileDesiredBuffers(announce: false)
    }

    /// Reconciles active buffers and HUD placement after display connect/disconnect/rearrangement.
    func displaysChanged(to layout: DisplayLayout) {
        if settings.replayEnabled {
            reconcileDesiredBuffers(announce: false)
        }
        updateStatusHUD()
        syncOverlayModel()
    }

    // MARK: - User Actions

    /// Master ON/OFF toggle (hotkey, Overlay switch, menu bar).
    func toggleEnabled() {
        setEnabled(!settings.replayEnabled, showToast: true)
    }

    /// Explicitly turns Instant Replay on or off, persisting the choice across launches.
    func setEnabled(_ enabled: Bool, showToast: Bool = false) {
        guard quitDone.isEmpty else { return }
        if enabled {
            permissions.refresh([.screenRecording])
            guard permissions.status(of: .screenRecording) == .granted else {
                settings.replayEnabled = false
                overlayPanel.hide()
                onNeedsScreenRecording?()
                return
            }
            settings.replayEnabled = true
            if settings.replayTargetMode == .selectedDisplays, settings.replayDisplayIDs.isEmpty,
               let primary = displays.layout.primary {
                settings.replayDisplayIDs = [primary.id]
            }
            reconcileDesiredBuffers(announce: true)
            if showToast {
                let title = isPausedLowPower ? String(localized: "Instant Replay Paused")
                    : buffers.isEmpty ? String(localized: "Starting Instant Replay…") : String(localized: "Instant Replay On")
                let subtitle = isPausedLowPower
                    ? String(localized: "Paused while Low Power Mode is active")
                    : String(localized: "Buffer limit: \(settings.replayDuration.localizedTitle)")
                saveToast.show(
                    ReplaySaveToast.Content(title: title, subtitle: subtitle, showsActions: false),
                    position: settings.replayHUDPosition,
                    hudVisible: statusHUD.isVisible,
                    screenFrame: activeScreenVisibleFrame(),
                    hold: .milliseconds(2200)
                )
            }
        } else {
            settings.replayEnabled = false
            isPausedLowPower = false
            _ = stopBuffers()
            updateStatusHUD()
            syncOverlayModel()
            if showToast {
                saveToast.show(
                    ReplaySaveToast.Content(
                        title: String(localized: "Instant Replay Off"),
                        subtitle: String(localized: "Background replay buffer stopped"),
                        showsActions: false
                    ),
                    position: settings.replayHUDPosition,
                    hudVisible: false,
                    screenFrame: activeScreenVisibleFrame(),
                    hold: .milliseconds(1800)
                )
            }
        }
    }

    /// Changes the capture source without arming or disarming replay.
    private func chooseDisplay(_ display: DisplayInfo) {
        guard quitDone.isEmpty else { return }
        var selected = settings.replayTargetMode == .selectedDisplays ? selectedDisplayIDs : []
        if selected.contains(display.id) {
            guard selected.count > 1 else { return }
            selected.remove(display.id)
        } else {
            selected.insert(display.id)
        }
        changeSource(to: .selectedDisplays, selected: selected)
    }

    private func changeSource(to mode: ReplayTargetMode, selected: Set<CGDirectDisplayID>) {
        let targets = Set(targetDisplays(mode, selected: selected).map(\.id))
        let losesVideo = buffers.contains { !targets.contains($0.key) && $0.value.stats.hasVideo }
        overlayPanel.model.changeDisplays(losesBufferedVideo: losesVideo) { [weak self] in
            guard let self else { return }
            if mode == .selectedDisplays { settings.replayDisplayIDs = selected.sorted() }
            settings.replayTargetMode = mode
            reconcileDesiredBuffers(announce: false)
        }
    }

    private var selectedDisplayIDs: Set<CGDirectDisplayID> {
        let connected = displays.layout.displays
        let selected = Set(settings.replayDisplayIDs).intersection(connected.map(\.id))
        if selected.isEmpty, let fallback = displays.layout.primary ?? connected.first { return [fallback.id] }
        return selected
    }

    /// Toggles live microphone mute without interrupting any active Instant Replay stream.
    func toggleMicrophoneMute() {
        settings.replayMicrophoneMuted.toggle()
        let muted = settings.replayMicrophoneMuted
        for buffer in buffers.values {
            buffer.isMicrophoneMuted = muted
        }
        updateStatusHUD()
        syncOverlayModel()
        VoiceOver.announce(muted ? String(localized: "Instant Replay microphone muted.") : String(localized: "Instant Replay microphone unmuted."))
    }

    /// Toggles the NVIDIA Alt+Z style Instant Replay quick command overlay.
    func toggleOverlay() {
        overlayPanel.toggle()
    }

    /// Hides the Instant Replay overlay if currently visible.
    func hideOverlay() {
        overlayPanel.hide()
    }

    // MARK: - Saving Clips

    func quickSave() {
        save(duration: settings.effectiveReplayQuickSaveDuration.seconds)
    }

    /// Saves the recent rolling buffer (or a custom shorter `duration` slice from the Overlay) as MP4 clip(s).
    func save(duration requestedDuration: TimeInterval? = nil) {
        guard !saving else {
            NSSound.beep()
            showWarning(String(localized: "Already saving Instant Replay."))
            return
        }
        guard !buffers.isEmpty else {
            NSSound.beep()
            let message = if isPausedLowPower {
                String(localized: "Instant Replay is paused in Low Power Mode.")
            } else if !starting.isEmpty || !restarting.isEmpty {
                String(localized: "Replay is starting. Try saving again in a moment.")
            } else if isArmed {
                String(localized: "Replay isn’t buffering. Open the replay panel to try again.")
            } else {
                String(localized: "Turn on Instant Replay before saving a clip.")
            }
            showWarning(message)
            return
        }

        let savedAt = Date.now
        let sound = settings.replaySound
        let effectiveDuration = requestedDuration ?? settings.replayDuration.seconds
        overlayPanel.model.feedback = nil
        saving = true
        updateStatusHUD()
        syncOverlayModel()

        let snapshots = buffers.sorted { $0.key < $1.key }.map { id, buffer in
            let clip = FileManager.default.temporaryDirectory.appending(path: "Replay \(UUID().uuidString).mov")
            let extraction = Task<ReplayRingBuffer.ExportOutcome, any Error> { @MainActor in
                try await buffer.save(to: clip, duration: effectiveDuration, sound: sound)
            }
            extractions[ObjectIdentifier(buffer)] = extraction
            let snapshot = Snapshot(
                displayID: id,
                display: displays.layout.displays.first { $0.id == id },
                clip: clip,
                extraction: extraction
            )
            #if DEBUG
            var debug = snapshot
            let name = buffers.count == 1 ? "replay-saved.mp4" : "replay-saved-\(id).mp4"
            debug.debugDestination = debugSaveFolder?.appending(path: name)
            return debug
            #else
            return snapshot
            #endif
        }

        Task {
            var outcomes: [Saved] = []
            for snapshot in snapshots {
                outcomes.append(await keep(snapshot, at: savedAt, sound: sound, duration: effectiveDuration))
            }
            extractions.removeAll()
            saving = false
            updateStatusHUD()
            syncOverlayModel()
            report(outcomes)
            finishQuitIfReady()
        }
    }

    // MARK: - Buffer Reconciliation & Stream Management

    private func desiredDisplays() -> [DisplayInfo] {
        guard settings.replayEnabled, !isSleeping, quitDone.isEmpty else { return [] }
        let lowPowerPaused = settings.replayPauseInLowPowerMode && ProcessInfo.processInfo.isLowPowerModeEnabled
        isPausedLowPower = lowPowerPaused
        guard !lowPowerPaused else { return [] }

        return targetDisplays(settings.replayTargetMode, selected: selectedDisplayIDs)
    }

    private func targetDisplays(_ mode: ReplayTargetMode, selected: Set<CGDirectDisplayID>) -> [DisplayInfo] {
        let all = displays.layout.displays
        switch mode {
        case .activeDisplay:
            if let focused = focusedDisplay(in: all) {
                return [focused]
            }
            return all.first.map { [$0] } ?? []
        case .primaryDisplay:
            return (displays.layout.primary ?? all.first).map { [$0] } ?? []
        case .selectedDisplays:
            return all.filter { selected.contains($0.id) }
        }
    }

    private func focusedDisplay(in all: [DisplayInfo]) -> DisplayInfo? {
        if all.count == 1 { return all[0] }
        let pointer = NSEvent.mouseLocation
        if let underPointer = all.first(where: { $0.frame.contains(pointer) }) {
            return underPointer
        }
        if let mainFrame = NSScreen.main?.frame,
           let mainMatch = all.first(where: { $0.frame.equalTo(mainFrame) }) {
            return mainMatch
        }
        return displays.layout.primary ?? all.first
    }

    private func reconcileDesiredBuffers(announce: Bool) {
        let targets = desiredDisplays()
        let targetIDs = Set(targets.map(\.id))

        // Stop buffers no longer targeted.
        let staleIDs = Set(buffers.keys).subtracting(targetIDs)
        for id in staleIDs.sorted() {
            if let existing = buffers.removeValue(forKey: id) {
                stopAfterSnapshot(existing)
            }
        }
        // Cancel any in-flight start/restart for displays no longer desired.
        for id in starting.union(restarting) where !targetIDs.contains(id) {
            cancelled.insert(id)
        }

        // Start newly desired displays.
        for display in targets {
            if buffers[display.id] != nil {
                continue
            }
            if starting.contains(display.id) || restarting.contains(display.id) {
                cancelled.remove(display.id)
                continue
            }
            starting.insert(display.id)
            Task {
                await start(display, announce: announce)
                starting.remove(display.id)
                notifyStateChange()
            }
        }
        notifyStateChange()
    }

    private func startWasCancelled(_ display: DisplayInfo, announce: Bool) -> Bool {
        guard cancelled.remove(display.id) != nil else { return false }
        if announce, quitDone.isEmpty {
            VoiceOver.announce(String(localized: "Stopped Instant Replay on \(display.name)."))
        }
        return true
    }

    private func start(_ display: DisplayInfo, announce: Bool = true) async {
        do {
            if startWasCancelled(display, announce: announce) { return }
            let microphone = await microphone()
            if startWasCancelled(display, announce: announce) { return }
            let source = try await capturer.recordingSource(for: .display, on: display, hiding: settings.recordingHiddenChrome)
            if startWasCancelled(display, announce: announce) { return }
            let size = ReplayBuffer.size(
                fitting: source.pixelWidth,
                source.pixelHeight,
                resolution: settings.replayResolution,
                prefersHEVC: settings.replayPrefersHEVC
            )
            let buffer = ReplayBuffer(.init(
                filter: source.filter,
                width: size.width,
                height: size.height,
                framesPerSecond: settings.replayFramesPerSecond,
                duration: settings.replayDuration.seconds,
                prefersHEVC: settings.replayPrefersHEVC,
                showsCursor: settings.recordingShowsCursor,
                capturesSystemAudio: settings.replaySound.keepsSystem,
                microphone: microphone,
                isMicrophoneMuted: settings.replayMicrophoneMuted
            ))
            buffer.onStopped = { [weak self, weak buffer] ending in
                guard let self, let buffer, buffers[display.id] === buffer else { return }
                stopped(display, ending)
            }
            try await buffer.start { !self.cancelled.contains(display.id) }
            if startWasCancelled(display, announce: announce) {
                stopAfterSnapshot(buffer)
                return
            }
            publish(buffer, on: display, announce: announce)
        } catch {
            if startWasCancelled(display, announce: announce) { return }
            Log.recording.error("Instant Replay couldn't start on a display: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
            NSSound.beep()
            showWarning(String(localized: "Couldn’t start Instant Replay on \(display.name)."))
        }
    }

    private func publish(_ buffer: ReplayBuffer, on display: DisplayInfo, announce: Bool) {
        guard buffer.isRunning else { return }
        buffers[display.id] = buffer
        notifyStateChange()
        if announce {
            VoiceOver.announce(String(localized: "Instant Replay started on \(display.name), keeping the last \(settings.replayDuration.localizedTitle)."))
        }
    }

    private func microphone() async -> RecordingAudio.Microphone? {
        guard settings.replaySound.keepsMicrophone else { return nil }
        guard await permissions.requestIfNeeded(.microphone) else { return nil }
        return .chosen(settings.recordingMicrophoneID)
    }

    private func restartAllActiveBuffers() async {
        guard settings.replayEnabled, !isSleeping, !isPausedLowPower else {
            reconcileDesiredBuffers(announce: false)
            return
        }
        guard !buffers.isEmpty else {
            reconcileDesiredBuffers(announce: false)
            return
        }
        let running = buffers.sorted { $0.key < $1.key }
        let stops: [(CGDirectDisplayID, Task<Void, Never>)] = running.map { id, existing in
            buffers.removeValue(forKey: id)
            restarting.insert(id)
            return (id, stopAfterSnapshot(existing))
        }
        notifyStateChange()
        for (id, stop) in stops {
            await stop.value
            restarting.remove(id)
            if cancelled.remove(id) != nil {
                notifyStateChange()
                continue
            }
            guard settings.replayEnabled, !isSleeping, !isPausedLowPower else {
                notifyStateChange()
                continue
            }
            guard let display = displays.layout.displays.first(where: { $0.id == id }) else {
                notifyStateChange()
                continue
            }
            starting.insert(id)
            await start(display, announce: false)
            starting.remove(id)
            notifyStateChange()
        }
    }

    private func stopped(_ display: DisplayInfo, _ ending: ReplayBuffer.Ending) {
        guard buffers.removeValue(forKey: display.id) != nil else { return }
        notifyStateChange()
        if ending == .bufferFailed {
            NSSound.beep()
            showWarning(String(localized: "Instant Replay stopped on \(display.name)."))
        } else {
            VoiceOver.announce(String(localized: "Instant Replay stopped on \(display.name)."))
        }
    }

    // MARK: - Observations (Settings, Sleep/Wake, Power, Active Display)

    private struct StreamConfigSignature: Equatable {
        let resolution: RecordingResolution
        let fps: Int
        let prefersHEVC: Bool
        let keepsSystemAudio: Bool
        let keepsMicrophone: Bool
        let showsCursor: Bool
        let hiddenChrome: HiddenChrome
        let targetMode: ReplayTargetMode
        let pauseLowPower: Bool
    }

    private func currentStreamSignature() -> StreamConfigSignature {
        StreamConfigSignature(
            resolution: settings.replayResolution,
            fps: settings.replayFramesPerSecond,
            prefersHEVC: settings.replayPrefersHEVC,
            keepsSystemAudio: settings.replaySound.keepsSystem,
            keepsMicrophone: settings.replaySound.keepsMicrophone,
            showsCursor: settings.recordingShowsCursor,
            hiddenChrome: settings.recordingHiddenChrome,
            targetMode: settings.replayTargetMode,
            pauseLowPower: settings.replayPauseInLowPowerMode
        )
    }

    private func startObservations() {
        let settings = settings

        // 1. Persisted master ON/OFF switch (e.g. toggled from Settings › Recording).
        observations.append(Task { [weak self] in
            var initial = true
            for await enabled in observeValues({ settings.replayEnabled }) {
                guard !Task.isCancelled, let self else { return }
                if initial {
                    initial = false
                    continue
                }
                if enabled {
                    self.permissions.refresh([.screenRecording])
                    if self.permissions.status(of: .screenRecording) == .granted {
                        self.reconcileDesiredBuffers(announce: false)
                    } else {
                        self.settings.replayEnabled = false
                        self.overlayPanel.hide()
                        self.onNeedsScreenRecording?()
                    }
                } else {
                    self.isPausedLowPower = false
                    _ = self.stopBuffers()
                    self.updateStatusHUD()
                    self.syncOverlayModel()
                }
            }
        })

        // 2. Live rolling duration update (no stream restart!).
        observations.append(Task { [weak self] in
            var initial = true
            for await duration in observeValues({ settings.replayDuration }) {
                guard !Task.isCancelled, let self else { return }
                if initial {
                    initial = false
                    continue
                }
                for buffer in self.buffers.values {
                    buffer.maxDuration = duration.seconds
                }
                self.notifyStateChange()
            }
        })

        observations.append(Task { [weak self] in
            for await length in observeValues({ settings.replayQuickSaveDuration }) {
                guard !Task.isCancelled, let self else { return }
                if self.overlayPanel.isVisible { self.overlayPanel.model.quickSaveDuration = length }
            }
        })

        // 3. Live microphone mute (no stream restart!).
        observations.append(Task { [weak self] in
            var initial = true
            for await muted in observeValues({ settings.replayMicrophoneMuted }) {
                guard !Task.isCancelled, let self else { return }
                if initial {
                    initial = false
                    continue
                }
                for buffer in self.buffers.values {
                    buffer.isMicrophoneMuted = muted
                }
                self.updateStatusHUD()
                self.syncOverlayModel()
            }
        })

        // 4. Live HUD corner placement (no stream restart!).
        observations.append(Task { [weak self] in
            var initial = true
            for await _ in observeValues({ settings.replayHUDPosition }) {
                guard !Task.isCancelled, let self else { return }
                if initial {
                    initial = false
                    continue
                }
                self.updateStatusHUD()
                self.syncOverlayModel()
            }
        })

        // 5. Stream-level configuration changes (resolution, fps, HEVC, audio tracks, cursor, target mode).
        observations.append(Task { [weak self] in
            guard let self else { return }
            var last = self.currentStreamSignature()
            for await next in observeValues({ self.currentStreamSignature() }) {
                guard !Task.isCancelled else { return }
                guard next != last else { continue }
                let targetChanged = next.targetMode != last.targetMode || next.pauseLowPower != last.pauseLowPower
                last = next
                guard self.settings.replayEnabled else {
                    self.syncOverlayModel()
                    continue
                }
                if targetChanged {
                    self.reconcileDesiredBuffers(announce: false)
                } else {
                    await self.restartAllActiveBuffers()
                }
            }
        })

        // 6. Sleep & screen lock: pause cleanly on sleep, resume seamlessly on wake.
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            observations.append(Task { [weak self] in
                for await _ in NSWorkspace.shared.notificationCenter.notifications(named: name) {
                    guard !Task.isCancelled, let self else { return }
                    self.wakeResumeTask?.cancel()
                    self.isSleeping = true
                    _ = self.stopBuffers()
                    self.updateStatusHUD()
                    self.syncOverlayModel()
                }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observations.append(Task { [weak self] in
                for await _ in NSWorkspace.shared.notificationCenter.notifications(named: name) {
                    guard !Task.isCancelled, let self else { return }
                    self.isSleeping = false
                    guard self.settings.replayEnabled else { continue }
                    self.wakeResumeTask?.cancel()
                    self.wakeResumeTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(800))
                        guard !Task.isCancelled, let self, !self.isSleeping, self.settings.replayEnabled else { return }
                        self.reconcileDesiredBuffers(announce: false)
                    }
                }
            })
        }

        // 7. Low Power Mode changes.
        observations.append(Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .NSProcessInfoPowerStateDidChange) {
                guard !Task.isCancelled, let self, self.settings.replayEnabled else { continue }
                if self.settings.replayPauseInLowPowerMode {
                    self.reconcileDesiredBuffers(announce: false)
                } else {
                    await self.restartAllActiveBuffers()
                }
            }
        })

        // 8. Active display tracking on multi-monitor setups (debounced so brief cursor trips don't flush buffer).
        observations.append(Task { [weak self] in
            for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didActivateApplicationNotification) {
                guard !Task.isCancelled, let self else { return }
                guard self.settings.replayEnabled,
                      self.settings.replayTargetMode == .activeDisplay,
                      self.displays.layout.displays.count > 1,
                      !self.saving
                else { continue }
                self.scheduleActiveDisplayCheck()
            }
        })
    }

    private func scheduleActiveDisplayCheck() {
        activeSwitchTask?.cancel()
        activeSwitchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, let self else { return }
            guard self.settings.replayEnabled,
                  self.settings.replayTargetMode == .activeDisplay,
                  !self.saving
            else { return }
            guard let target = self.focusedDisplay(in: self.displays.layout.displays) else { return }
            if self.buffers[target.id] == nil {
                self.reconcileDesiredBuffers(announce: false)
            } else {
                self.updateStatusHUD()
            }
        }
    }

    // MARK: - State, HUD & Overlay Synchronization

    private func notifyStateChange() {
        defer { finishQuitIfReady() }
        let active = isOn
        let label = active ? settings.replayDuration.shortLabel : nil
        updateStatusHUD()
        syncOverlayModel()
        guard active != lastReportedState.active || label != lastReportedState.label else { return }
        lastReportedState = (active, label)
        onStateChange?(active, label)
    }

    private func updateStatusHUD() {
        let showArmed = isOn || isPausedLowPower
        let micState: ReplayStatusHUD.MicrophoneState = if !settings.replaySound.keepsMicrophone {
            .hidden
        } else if settings.replayMicrophoneMuted || permissions.status(of: .microphone) == .denied {
            .muted
        } else {
            .active
        }
        statusHUD.update(
            ReplayStatusHUD.State(
                isActive: showArmed && settings.replayEnabled,
                isSaving: saving,
                isPaused: isPausedLowPower,
                position: settings.replayHUDPosition,
                durationLabel: settings.replayDuration.shortLabel,
                microphoneState: micState
            ),
            screenFrame: activeScreenVisibleFrame()
        )
    }

    private func syncOverlayModel(opening: Bool = false) {
        guard opening || overlayPanel.isVisible else { return }
        let model = overlayPanel.model
        model.isEnabled = settings.replayEnabled
        model.isRunning = !buffers.isEmpty
        model.isStarting = (!starting.isEmpty || !restarting.isEmpty) && buffers.isEmpty
        model.isSaving = saving
        model.isPausedLowPower = isPausedLowPower
        model.duration = settings.replayDuration
        model.quickSaveDuration = settings.replayQuickSaveDuration
        model.sound = settings.replaySound
        model.targetMode = settings.replayTargetMode
        model.microphoneMuted = settings.replayMicrophoneMuted
        model.microphoneAvailable = permissions.status(of: .microphone) != .denied
        model.captureDisplayCount = buffers.count
        let selected = settings.replayTargetMode == .selectedDisplays ? selectedDisplayIDs : []
        model.displays = displays.layout.displays.map { info in
            ReplayDisplayChoice(id: info.id, name: info.name, isSelected: selected.contains(info.id))
        }
        model.recentClips = recentClips
        model.thumbnails = recentThumbnails
        refreshOverlayTelemetry()
        overlayPanel.updateTelemetryRefresh()
    }

    private func refreshOverlayTelemetry() {
        let available = buffers.values.lazy.map(\.stats).filter(\.hasVideo).map(\.bufferedSeconds).max()
        overlayPanel.model.hasVideo = available != nil
        overlayPanel.model.bufferedSeconds = available?.rounded(.down) ?? 0
    }

    private func wireUI() {
        saveToast.onOpen = { [weak self] id in self?.openSavedClip(id: id) }
        saveToast.onCopy = { [weak self] id in self?.copySavedClip(id: id) ?? false }
        saveToast.onReveal = { [weak self] id in self?.revealSavedClip(id: id) }

        let model = overlayPanel.model
        model.onSetEnabled = { [weak self] enabled in self?.setEnabled(enabled) }
        model.onSave = { [weak self] slice in self?.save(duration: slice) }
        model.onSetQuickSaveDuration = { [weak self] length in self?.settings.replayQuickSaveDuration = length }
        model.onToggleMicrophoneMute = { [weak self] in self?.toggleMicrophoneMute() }
        model.onSelectTargetMode = { [weak self] mode in
            guard let self, self.settings.replayTargetMode != mode else { return }
            self.changeSource(to: mode, selected: self.selectedDisplayIDs)
        }
        model.onToggleDisplay = { [weak self] displayID in
            guard let self, let info = self.displays.layout.displays.first(where: { $0.id == displayID }) else { return }
            self.chooseDisplay(info)
        }
        model.onOpenClip = { [weak self] id in self?.openSavedClip(id: id) }
        model.onCopyClip = { [weak self] id in self?.copySavedClip(id: id) ?? false }
        model.onRevealClip = { [weak self] id in self?.revealSavedClip(id: id) }
        model.onOpenSettings = { [weak self] in self?.onOpenSettings?() }
        model.onOpenHistory = { [weak self] in self?.onOpenHistory?() }
        model.onWillShow = { [weak self] in self?.syncOverlayModel(opening: true) }
        model.onRefreshTelemetry = { [weak self] in self?.refreshOverlayTelemetry() }
    }

    private func openSavedClip(id: UUID) {
        if let entry = recentEntries[id] ?? history.item(id: id) {
            recordings.open(entry)
        }
    }

    private func copySavedClip(id: UUID) -> Bool {
        guard let url = urlForRecentClip(id: id), FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false)) else { return false }
        return PasteboardWriter.write(fileURL: url)
    }

    private func revealSavedClip(id: UUID) {
        guard let url = urlForRecentClip(id: id) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func urlForRecentClip(id: UUID) -> URL? {
        if let clip = recentClips.first(where: { $0.id == id }) {
            return clip.fileURL
        }
        if let entry = recentEntries[id] ?? history.item(id: id) {
            return history.fileURL(for: entry)
        }
        return nil
    }

    private func activeScreenVisibleFrame() -> CGRect? {
        if let firstDisplayID = buffers.keys.sorted().first,
           let display = displays.layout.displays.first(where: { $0.id == firstDisplayID }),
           let screen = NSScreen.screens.first(where: { $0.frame.equalTo(display.frame) }) {
            return screen.visibleFrame
        }
        return NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame
    }

    // MARK: - Saving Pipeline & Reporting

    private enum Saved {
        case saved(entry: HistoryItem?, thumbnail: NSImage?, duration: TimeInterval, width: Int, height: Int, appName: String?)
        case savedToFolder(URL)
        case nothingChanged(String?)
        case failed
    }

    private struct Snapshot {
        let displayID: CGDirectDisplayID
        let display: DisplayInfo?
        let clip: URL
        let extraction: Task<ReplayRingBuffer.ExportOutcome, any Error>
        #if DEBUG
        var debugDestination: URL?
        #endif
    }

    private func keep(_ snapshot: Snapshot, at savedAt: Date, sound: ReplaySound, duration: TimeInterval) async -> Saved {
        let clip = snapshot.clip
        let movie = clip.deletingPathExtension().appendingPathExtension("mp4")
        defer { try? FileManager.default.removeItem(at: clip) }
        let probe = LatencyProbe("replay.save")
        let finished: RecordingFinisher.Movie
        do {
            let exported = try await snapshot.extraction.value
            // Export already included only the tracks matching `sound`, so `.all` remuxes/mixes them cleanly.
            let audioPlan: RecordingFinisher.AudioTracks = exported.audioTracks.isEmpty ? .none : .all
            finished = try await RecordingFinisher.finish(clip, to: movie, audio: audioPlan, keepingLast: duration)
            #if DEBUG
            if let kept = snapshot.debugDestination {
                try? FileManager.default.removeItem(at: kept)
                try FileManager.default.moveItem(at: finished.url, to: kept)
                let audio = try await AVURLAsset(url: kept).loadTracks(withMediaType: .audio).count
                probe.end()
                Log.app.notice("debug.replay saved \(finished.duration, format: .fixed(precision: 2), privacy: .public) s, \(finished.pixelWidth, privacy: .public)x\(finished.pixelHeight, privacy: .public), \(audio, privacy: .public) audio track(s) for sound \(sound.rawValue, privacy: .public), to \(kept.lastPathComponent, privacy: .public)")
                return .saved(entry: nil, thumbnail: nil, duration: finished.duration, width: finished.pixelWidth, height: finished.pixelHeight, appName: nil)
            }
            #endif
        } catch ReplayBuffer.ReplayError.nothingChanged {
            try? FileManager.default.removeItem(at: movie)
            Log.recording.notice("No video frames were buffered on a display for Instant Replay")
            return .nothingChanged(snapshot.display?.name)
        } catch {
            try? FileManager.default.removeItem(at: movie)
            Log.recording.error("Saving Instant Replay failed: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
            return .failed
        }

        do {
            let pixelsPerPoint = snapshot.display.flatMap { $0.frame.width > 0 ? Double(finished.pixelWidth) / Double($0.frame.width) : nil }
            switch try await recordings.keepReplay(finished, savedAt: savedAt, displayID: snapshot.displayID, pixelsPerPoint: pixelsPerPoint) {
            case .history(let entry):
                probe.end()
                let fileURL = history.fileURL(for: entry)
                let thumbnail = await HistoryStore.thumbnail(of: fileURL, maxPixels: 320).map { NSImage(cgImage: $0, size: .zero) }
                recordRecentClip(entry: entry, fileURL: fileURL, thumbnail: thumbnail)
                Log.recording.notice("Saved Instant Replay clip: \(finished.duration, format: .fixed(precision: 2), privacy: .public) s, \(finished.pixelWidth, privacy: .public)x\(finished.pixelHeight, privacy: .public), sound \(sound.rawValue, privacy: .public), as \(entry.fileName, privacy: .private)")
                return .saved(entry: entry, thumbnail: thumbnail, duration: finished.duration, width: finished.pixelWidth, height: finished.pixelHeight, appName: entry.appName)
            case .folder(let file):
                Log.recording.error("Saved Instant Replay clip to export folder as \(file.lastPathComponent, privacy: .private): History couldn't take it")
                return .savedToFolder(file.deletingLastPathComponent())
            }
        } catch {
            Log.recording.error("Keeping Instant Replay clip failed, and its file was not deleted: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
            return .failed
        }
    }

    private func recordRecentClip(entry: HistoryItem, fileURL: URL, thumbnail: NSImage?) {
        let clip = ReplayRecentClip(
            id: entry.id,
            title: entry.appName ?? String(localized: "Replay"),
            durationText: ReplayOverlayModel.clockText(entry.duration ?? 0),
            resolutionText: "\(entry.pixelHeight)p",
            createdAt: entry.createdAt,
            fileURL: fileURL
        )
        recentEntries[entry.id] = entry
        recentClips.removeAll { $0.id == entry.id }
        recentClips.insert(clip, at: 0)
        if let thumbnail {
            recentThumbnails[entry.id] = thumbnail
        }
        if recentClips.count > Self.maxRecentClips {
            let evicted = recentClips.removeLast()
            recentEntries.removeValue(forKey: evicted.id)
            recentThumbnails.removeValue(forKey: evicted.id)
        }
    }

    private func showWarning(_ message: String) {
        if overlayPanel.isVisible {
            overlayPanel.model.feedback = .warning(message)
            VoiceOver.announce(message)
        } else {
            notice.show(message, near: NSEvent.mouseLocation)
        }
    }

    private func report(_ outcomes: [Saved]) {
        var clips: [(entry: HistoryItem?, thumbnail: NSImage?, duration: TimeInterval, height: Int, appName: String?)] = []
        var folders: [URL] = []
        var failed = false
        for outcome in outcomes {
            switch outcome {
            case .saved(let entry, let thumbnail, let duration, _, let height, let appName):
                clips.append((entry, thumbnail, duration, height, appName))
            case .savedToFolder(let url): folders.append(url)
            case .failed: failed = true
            case .nothingChanged: break
            }
        }

        let kept = clips.count + folders.count
        if kept > 0, kept == outcomes.count, settings.replayPlaysSaveSound, settings.playSounds {
            ReplaySaveToast.playSaveChime()
        }
        let warning: String?
        if kept > 0, kept < outcomes.count {
            warning = String(localized: "Saved \(kept) of \(outcomes.count) replay clips.")
        } else if let folder = folders.first {
            let name = FileManager.default.displayName(atPath: folder.path(percentEncoded: false))
            warning = folders.count == 1
                ? String(localized: "The replay was saved to \(name) but couldn’t be added to History.")
                : String(localized: "The replays of \(folders.count) displays were saved to \(name) but couldn’t be added to History.")
        } else if failed {
            warning = String(localized: "Instant Replay couldn’t be saved.")
        } else if clips.isEmpty {
            warning = String(localized: "Nothing was buffered yet for Instant Replay.")
        } else {
            warning = nil
        }
        if let warning {
            if kept < outcomes.count { NSSound.beep() }
            if !overlayPanel.isVisible, failed, kept == 0, settings.replayShowsSaveToast {
                saveToast.show(
                    ReplaySaveToast.Content(title: warning, subtitle: String(localized: "Try saving again in a moment."), isError: true, showsActions: false),
                    position: settings.replayHUDPosition, hudVisible: statusHUD.isVisible,
                    screenFrame: activeScreenVisibleFrame(), hold: .milliseconds(3000)
                )
            } else {
                showWarning(warning)
            }
            return
        }

        guard let primary = clips.first else { return }
        let time = ReplayOverlayModel.clockText(primary.duration)
        let message = clips.count == 1 ? String(localized: "Replay saved (\(time)).") : String(localized: "Saved \(clips.count) Replay Clips")
        if overlayPanel.isVisible {
            overlayPanel.model.feedback = .success(message)
            VoiceOver.announce(message)
        } else if settings.replayShowsSaveToast {
            let title = clips.count == 1 ? String(localized: "Instant Replay Saved") : message
            let parts = [time, "\(primary.height)p", primary.appName].compactMap { $0 }.filter { !$0.isEmpty }
            saveToast.show(
                ReplaySaveToast.Content(
                    id: primary.entry?.id ?? UUID(), title: title, subtitle: parts.joined(separator: " · "),
                    durationText: time, thumbnail: primary.thumbnail, showsActions: primary.entry != nil
                ),
                position: settings.replayHUDPosition,
                hudVisible: statusHUD.isVisible,
                screenFrame: activeScreenVisibleFrame()
            )
        } else {
            VoiceOver.announce(message)
        }
    }

    // MARK: - Quitting & Teardown

    /// Stops every buffer before the app quits; `done` runs once in-flight saves finish.
    /// Does not modify `settings.replayEnabled`, so Instant Replay resumes automatically on next launch.
    func finishBeforeQuitting(_ done: @escaping () -> Void) -> Bool {
        overlayPanel.hide()
        statusHUD.hide()
        saveToast.dismiss(animated: false)
        _ = stopBuffers()
        guard saving || stopping > 0 || !starting.isEmpty || !restarting.isEmpty else { return false }
        quitDone.append(done)
        return true
    }

    private func stopBuffers() -> [Task<Void, Never>] {
        cancelled.formUnion(starting)
        cancelled.formUnion(restarting)
        let running = Array(buffers.values)
        buffers.removeAll()
        let stops = running.map(stopAfterSnapshot)
        notifyStateChange()
        return stops
    }

    @discardableResult
    private func stopAfterSnapshot(_ buffer: ReplayBuffer) -> Task<Void, Never> {
        let extraction = extractions.removeValue(forKey: ObjectIdentifier(buffer))
        stopping += 1
        return Task {
            _ = await extraction?.result
            await buffer.stop()
            stopping -= 1
            finishQuitIfReady()
        }
    }

    private func finishQuitIfReady() {
        guard !quitDone.isEmpty, !saving, stopping == 0, buffers.isEmpty, starting.isEmpty, restarting.isEmpty else { return }
        let done = quitDone
        quitDone = []
        done.forEach { $0() }
    }

    #if DEBUG
    /// Where saved clips go instead of History during scripted checks; nil keeps them normally.
    var debugSaveFolder: URL?

    /// Keeps a debug window's filter as if it were display `id`.
    func debugKeep(filter: SCContentFilter, width: Int, height: Int, as id: CGDirectDisplayID) async throws {
        let size = ReplayBuffer.size(fitting: width, height, resolution: .native, prefersHEVC: settings.replayPrefersHEVC)
        let buffer = ReplayBuffer(.init(
            filter: filter,
            width: size.width,
            height: size.height,
            framesPerSecond: settings.replayFramesPerSecond,
            duration: settings.replayDuration.seconds,
            prefersHEVC: settings.replayPrefersHEVC,
            showsCursor: false,
            capturesSystemAudio: settings.replaySound.keepsSystem,
            microphone: nil,
            excludesOwnSound: false
        ))
        try await buffer.start()
        buffers[id] = buffer
        notifyStateChange()
    }

    func debugStopAll() async {
        let stops = stopBuffers()
        for stop in stops { await stop.value }
    }

    var debugState: String {
        buffers.isEmpty ? "off" : buffers.keys.sorted().map { id in
            let request = buffers[id]?.request
            return "\(id): \(request?.width ?? 0)x\(request?.height ?? 0) at \(request?.framesPerSecond ?? 0) fps, \(Int(request?.duration ?? 0))s, mic \(request?.microphone != nil)"
        }.joined(separator: "; ")
    }
    #endif
}
