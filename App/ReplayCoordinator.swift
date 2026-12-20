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
    /// Keep the device behind each running or pending stream. A new screen may receive the same number.
    private var sources: [CGDirectDisplayID: DisplayInfo] = [:]
    private var waitingForDisplay: Set<DisplayIdentity> = []

    /// Permanent observation of Instant Replay settings, sleep/wake, low-power, and active-app changes.
    private var observations: [Task<Void, Never>] = []
    private var activeSwitchTask: Task<Void, Never>?
    private var wakeResumeTask: Task<Void, Never>?

    private var lastReportedState: (active: Bool, label: String?) = (false, nil)
    private var saving = false
    private var stopping = 0
    private var isSleeping = false
    private var pause: ReplayCapturePlan.Pause?
    private var isQuitting = false
    private var requestingMicrophone = false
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

    /// Whether the user wants replay, even if a display or permission is currently missing.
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
        reconcileDesiredBuffers(announce: false)
    }

    /// Reconciles active buffers and HUD placement after display connect/disconnect/rearrangement.
    func displaysChanged(to layout: DisplayLayout) {
        validateDisplayChoice(in: layout)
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
        guard !isQuitting else { return }
        if enabled {
            permissions.refresh([.screenRecording])
            guard permissions.status(of: .screenRecording) == .granted else {
                settings.replayEnabled = false
                disarm()
                overlayPanel.hide()
                onNeedsScreenRecording?()
                return
            }
            settings.replayEnabled = true
            reconcileDesiredBuffers(announce: true)
            if showToast {
                let title = pause != nil ? String(localized: "Instant Replay Paused")
                    : buffers.isEmpty ? String(localized: "Starting Instant Replay…") : String(localized: "Instant Replay On")
                let subtitle = pauseMessage ?? String(localized: "Buffer limit: \(settings.replayDuration.localizedTitle)")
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
            disarm()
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

    private func disarm() {
        pause = nil
        waitingForDisplay.removeAll()
        if settings.replayDisplays.hasTemporaryChoice { settings.replayDisplays.clearTemporaryChoices() }
        _ = stopBuffers()
    }

    /// A menu or its confirmation may outlive the display arrangement that presented it.
    private func chooseDisplay(_ choice: ReplayDisplayChoice) {
        guard !isQuitting, choice.revision == displays.revision,
              let display = displays.layout.display(id: choice.id) else { return }
        var selected = settings.replayTargetMode == .selectedDisplays ? settings.replayDisplays : ReplayDisplaySelection()
        selected.toggle(display, in: displays.layout, revision: displays.revision)
        guard selected.count > 0 else { return }
        changeSource(to: .selectedDisplays, selected: selected)
    }

    private func changeSource(to mode: ReplayTargetMode, selected: ReplayDisplaySelection) {
        let revision = displays.revision
        let targets = Set(capturePlan(mode: mode, selection: selected).displays.map(\.id))
        let losesVideo = buffers.contains { !targets.contains($0.key) && $0.value.stats.hasVideo }
        overlayPanel.model.changeDisplays(losesBufferedVideo: losesVideo) { [weak self] in
            guard let self, !isQuitting, displays.revision == revision else { return }
            if mode == .selectedDisplays { settings.replayDisplays = selected }
            settings.replayTargetMode = mode
            reconcileDesiredBuffers(announce: true)
        }
    }

    private func validateDisplayChoice(in layout: DisplayLayout) {
        var selected = settings.replayDisplays
        selected.validate(in: layout, revision: displays.revision)
        if selected != settings.replayDisplays { settings.replayDisplays = selected }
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
            let message = if let pauseMessage {
                pauseMessage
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
            let extraction = buffer.beginSaving(to: clip, duration: effectiveDuration, sound: sound)
            let snapshot = Snapshot(
                displayID: id,
                display: sources[id] ?? displays.layout.display(id: id),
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
            saving = false
            updateStatusHUD()
            syncOverlayModel()
            report(outcomes)
            finishQuitIfReady()
        }
    }

    // MARK: - Buffer Reconciliation & Stream Management

    private func capturePlan(
        mode: ReplayTargetMode? = nil, selection: ReplayDisplaySelection? = nil, preparing displayID: CGDirectDisplayID? = nil
    ) -> ReplayCapturePlan {
        let target = mode ?? settings.replayTargetMode
        return ReplayCapturePlan(
            layout: displays.layout, revision: displays.revision, mode: target, selection: selection ?? settings.replayDisplays,
            focused: target == .activeDisplay ? (displayID ?? focusedDisplay(in: displays.layout.displays)?.id) : nil,
            armed: settings.replayEnabled && !isQuitting, sleeping: isSleeping,
            pausedForPower: settings.replayPauseInLowPowerMode && ProcessInfo.processInfo.isLowPowerModeEnabled,
            hasPermission: permissions.status(of: .screenRecording) == .granted
        )
    }

    private var pauseMessage: String? {
        switch pause {
        case .chooseDisplay: String(localized: "Choose a display in the replay panel to start buffering.")
        case .disconnected: String(localized: "Replay will resume when a selected display reconnects.")
        case .lowPower: String(localized: "Paused while Low Power Mode is active")
        case .permission: String(localized: "Check Screen Recording and microphone access for Instant Replay.")
        case nil: nil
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

    private func reconcileDesiredBuffers(announce: Bool, restart: Bool = false) {
        guard !isQuitting else { return }
        validateDisplayChoice(in: displays.layout)
        if isArmed { permissions.refresh([.screenRecording]) }
        let plan = capturePlan()
        let previousPause = pause
        let previousMessage = pauseMessage
        pause = plan.pause
        if !plan.displays.isEmpty, settings.replaySound.keepsMicrophone {
            permissions.refresh([.microphone])
            if permissions.status(of: .microphone) != .granted {
                pause = .permission
                if announce, !requestingMicrophone, permissions.status(of: .microphone) == .notGranted {
                    requestingMicrophone = true
                    Task {
                        if settings.replaySound.keepsMicrophone, !capturePlan().displays.isEmpty {
                            await permissions.request(.microphone)
                        }
                        requestingMicrophone = false
                        if isArmed { reconcileDesiredBuffers(announce: false) }
                    }
                }
            }
        }
        if isArmed, settings.replayTargetMode == .selectedDisplays {
            let selected = settings.replayDisplays.remembered
            let connected = displays.layout.displays.compactMap(\.identity)
            waitingForDisplay.formIntersection(selected)
            waitingForDisplay.formUnion(selected.subtracting(connected))
        } else {
            waitingForDisplay.removeAll()
        }
        let targets = pause == nil ? plan.displays : []
        func wanted(_ id: CGDirectDisplayID) -> Bool {
            guard let source = sources[id] else { return false }
            return pause == nil && plan.stillWants(source)
        }

        // A number is insufficient, even for a stream already running when a monitor is replaced.
        let staleIDs = buffers.keys.filter { restart || !wanted($0) || buffers[$0]?.isRunning != true }
        for id in staleIDs.sorted() {
            if let existing = buffers.removeValue(forKey: id) {
                let stop = stopBuffer(existing)
                if restart, wanted(id) {
                    restarting.insert(id)
                    Task {
                        await stop.value
                        restarting.remove(id)
                        cancelled.remove(id)
                        sources[id] = nil
                        if isArmed { reconcileDesiredBuffers(announce: false) }
                        notifyStateChange()
                    }
                } else {
                    sources[id] = nil
                }
            }
        }
        // A withdrawn request stays withdrawn, even if its number comes back before its await returns.
        for id in starting.union(restarting) where (restart && starting.contains(id)) || !wanted(id) {
            cancelled.insert(id)
        }

        for display in targets {
            guard buffers[display.id] == nil, !starting.contains(display.id), !restarting.contains(display.id) else { continue }
            sources[display.id] = display
            starting.insert(display.id)
            Task {
                await start(display, announce: announce)
                starting.remove(display.id)
                if buffers[display.id] == nil { sources[display.id] = nil }
                if cancelled.remove(display.id) != nil, isArmed { reconcileDesiredBuffers(announce: false) }
                notifyStateChange()
            }
        }
        if previousPause != pause, let previousMessage, overlayPanel.model.feedback == .warning(previousMessage) {
            overlayPanel.model.feedback = nil
        }
        notifyStateChange()
        if previousPause != pause, !announce, !requestingMicrophone, let pauseMessage, pause != .lowPower {
            if overlayPanel.isVisible { VoiceOver.announce(pauseMessage) }
            else { showWarning(pauseMessage) }
        }
    }

    private func stillWanted(_ display: DisplayInfo) -> Bool {
        // Active-display switching is debounced separately. Never retarget a pending start on pointer movement.
        guard !cancelled.contains(display.id), pause == nil, capturePlan(preparing: display.id).stillWants(display),
              CGDisplayIsActive(display.id) != 0,
              DisplayIdentity.current(for: display.id) == display.identity else { return false }
        return !settings.replaySound.keepsMicrophone || permissions.status(of: .microphone) == .granted
    }

    private func start(_ display: DisplayInfo, announce: Bool = true) async {
        do {
            guard stillWanted(display) else { return }
            let configuration = currentStreamSignature()
            let source = try await capturer.recordingSource(for: .display, on: display, hiding: settings.recordingHiddenChrome)
            if isArmed { permissions.refresh(settings.replaySound.keepsMicrophone ? [.screenRecording, .microphone] : [.screenRecording]) }
            guard stillWanted(display), source.displayID == display.id else { return }
            let microphone: RecordingAudio.Microphone?
            if settings.replaySound.keepsMicrophone {
                let id = settings.recordingMicrophoneID
                microphone = id.isEmpty ? .systemDefault : .device(id)
            } else {
                microphone = nil
            }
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
            try await buffer.start {
                self.stillWanted(display) && self.currentStreamSignature() == configuration
                    && self.settings.replayMicrophoneMuted == buffer.request.isMicrophoneMuted
            }
            guard stillWanted(display), configuration == currentStreamSignature(),
                  settings.replayMicrophoneMuted == buffer.request.isMicrophoneMuted else {
                if configuration != currentStreamSignature() || settings.replayMicrophoneMuted != buffer.request.isMicrophoneMuted {
                    cancelled.insert(display.id)
                }
                stopBuffer(buffer)
                return
            }
            buffer.maxDuration = settings.replayDuration.seconds
            publish(buffer, on: display, announce: announce)
        } catch {
            guard stillWanted(display) else { return }
            Log.recording.error("Instant Replay couldn't start on a display: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
            NSSound.beep()
            showWarning(String(localized: "Couldn’t start Instant Replay on \(display.name)."))
        }
    }

    private func publish(_ buffer: ReplayBuffer, on display: DisplayInfo, announce: Bool) {
        guard buffer.isRunning else { return }
        buffers[display.id] = buffer
        notifyStateChange()
        if let identity = display.identity, waitingForDisplay.remove(identity) != nil {
            let message = String(localized: "Instant Replay resumed on \(display.name).")
            saveToast.show(.init(title: message, subtitle: settings.replayDuration.localizedTitle, showsActions: false),
                           position: settings.replayHUDPosition, hudVisible: statusHUD.isVisible,
                           screenFrame: activeScreenVisibleFrame(), hold: .milliseconds(2200))
            VoiceOver.announce(message)
        } else if announce {
            VoiceOver.announce(String(localized: "Instant Replay started on \(display.name), keeping the last \(settings.replayDuration.localizedTitle)."))
        }
    }

    private func stopped(_ display: DisplayInfo, _ ending: ReplayBuffer.Ending) {
        guard buffers.removeValue(forKey: display.id) != nil else { return }
        sources[display.id] = nil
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
        let microphoneID: String
        let showsCursor: Bool
        let hiddenChrome: HiddenChrome
    }

    private func currentStreamSignature() -> StreamConfigSignature {
        StreamConfigSignature(
            resolution: settings.replayResolution,
            fps: settings.replayFramesPerSecond,
            prefersHEVC: settings.replayPrefersHEVC,
            keepsSystemAudio: settings.replaySound.keepsSystem,
            keepsMicrophone: settings.replaySound.keepsMicrophone,
            microphoneID: settings.replaySound.keepsMicrophone ? settings.recordingMicrophoneID : "",
            showsCursor: settings.recordingShowsCursor,
            hiddenChrome: settings.recordingHiddenChrome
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
                        self.reconcileDesiredBuffers(announce: true)
                    } else {
                        self.settings.replayEnabled = false
                        self.disarm()
                        self.overlayPanel.hide()
                        self.onNeedsScreenRecording?()
                    }
                } else {
                    self.disarm()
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

        // 5. Source changes preserve other selected buffers. A new stream configuration requires a restart.
        observations.append(Task { [weak self, displays, permissions] in
            var initial = true
            for await _ in observeValues({
                (settings.replayTargetMode, settings.replayPauseInLowPowerMode, settings.replayDisplays,
                 displays.revision, permissions.status(of: .screenRecording), permissions.status(of: .microphone))
            }) {
                guard !Task.isCancelled, let self else { return }
                if initial { initial = false; continue }
                if self.isArmed { self.reconcileDesiredBuffers(announce: false) }
                else { self.syncOverlayModel() }
            }
        })
        observations.append(Task { [weak self] in
            guard let self else { return }
            var last = self.currentStreamSignature()
            for await next in observeValues({ self.currentStreamSignature() }) {
                guard !Task.isCancelled else { return }
                guard next != last else { continue }
                let asksForMicrophone = next.keepsMicrophone && !last.keepsMicrophone
                last = next
                guard self.settings.replayEnabled else {
                    self.syncOverlayModel()
                    continue
                }
                self.reconcileDesiredBuffers(announce: asksForMicrophone, restart: true)
            }
        })

        // 6. Sleep & screen lock: pause cleanly on sleep, resume seamlessly on wake.
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            observations.append(Task { [weak self] in
                for await _ in NSWorkspace.shared.notificationCenter.notifications(named: name) {
                    guard !Task.isCancelled, let self else { return }
                    self.wakeResumeTask?.cancel()
                    self.isSleeping = true
                    if self.settings.replayDisplays.hasTemporaryChoice { self.settings.replayDisplays.clearTemporaryChoices() }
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
                    self.wakeResumeTask?.cancel()
                    self.wakeResumeTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(800))
                        guard !Task.isCancelled, let self else { return }
                        self.isSleeping = false
                        guard self.isArmed else { return }
                        self.displays.rebuild()
                        self.reconcileDesiredBuffers(announce: false)
                    }
                }
            })
        }

        // 7. Low Power Mode changes.
        observations.append(Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .NSProcessInfoPowerStateDidChange) {
                guard !Task.isCancelled, let self, self.settings.replayEnabled else { continue }
                self.reconcileDesiredBuffers(announce: false)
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
        let showArmed = !isSleeping && !isQuitting && (isOn || pause != nil)
        let micState: ReplayStatusHUD.MicrophoneState = if !settings.replaySound.keepsMicrophone || pause != nil {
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
                isPaused: pause != nil,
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
        model.isStarting = !starting.union(restarting).subtracting(cancelled).isEmpty && buffers.isEmpty
        model.isSaving = saving
        model.isPausedLowPower = pause == .lowPower
        model.displayPause = (pause == .chooseDisplay || pause == .disconnected) ? pauseMessage : nil
        model.accessWarning = pause == .permission ? pauseMessage : nil
        model.duration = settings.replayDuration
        model.quickSaveDuration = settings.replayQuickSaveDuration
        model.sound = settings.replaySound
        model.targetMode = settings.replayTargetMode
        model.microphoneMuted = settings.replayMicrophoneMuted
        model.microphoneAvailable = permissions.status(of: .microphone) != .denied
        model.captureDisplayCount = buffers.count
        let selected = settings.replayTargetMode == .selectedDisplays ? settings.replayDisplays : ReplayDisplaySelection()
        let connected = selected.connected(in: displays.layout, revision: displays.revision)
        model.hasDisconnectedDisplays = selected.count > connected.count
        model.hasTemporaryDisplay = selected.hasTemporaryChoice
        model.displays = displays.layout.displays.enumerated().map { index, info in
            let sameName = displays.layout.displays.contains { $0.id != info.id && $0.name == info.name }
            return ReplayDisplayChoice(id: info.id, name: sameName ? "\(index + 1) · \(info.name)" : info.name,
                                       isSelected: connected.contains(info), revision: displays.revision)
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
            self.changeSource(to: mode, selected: self.settings.replayDisplays)
        }
        model.onToggleDisplay = { [weak self] choice in self?.chooseDisplay(choice) }
        model.onForgetDisconnected = { [weak self] in
            guard let self else { return }
            settings.replayDisplays.forgetDisconnected(in: displays.layout, revision: displays.revision)
            reconcileDesiredBuffers(announce: false)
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
        guard let entry = history.item(id: id), entry.kind == .recording else { return nil }
        let url = history.fileURL(for: entry)
        return recordings.canDeliverRecording(id: id, at: url) ? url : nil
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
        isQuitting = true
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
        sources.removeAll()
        let stops = running.map(stopBuffer)
        notifyStateChange()
        return stops
    }

    @discardableResult
    private func stopBuffer(_ buffer: ReplayBuffer) -> Task<Void, Never> {
        stopping += 1
        return Task {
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
