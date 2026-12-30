import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import OMSAnnotate
import OMSCapture
import OMSCore
import OMSDesign
import OMSRecording
import OMSStudio
import OMSStudioUI
import OMSUI
import OSLog
import ScreenCaptureKit

/// Turns Record Screen into a recording kept in the history, and Record Audio into one of sound alone.
///
/// The overlay chooses what to record (an area, a window, or a display), what it is kept as, and what it
/// takes along (on the recording bar); a countdown gives a moment to get ready; while recording, the area
/// is outlined, the control bar sits beside it, and the menu bar shows the time. Stopped, the movie is
/// finished into an MP4 or made into a GIF (the menu bar showing how far along), kept in the history,
/// copied, and given a Quick Access card. The movie is written in fragments in the drafts folder while it
/// records, so a recording cut short by a crash is finished at the next launch. Record Audio skips the overlay:
/// it records the sound the bar last chose, with the control bar at the foot of the pointer's display, and keeps an M4A.
final class RecordingCoordinator {
    let settings: SettingsStore
    let displays: DisplayTopology
    private let capturer: ScreenCapturer
    private let overlay: OverlayController
    let history: HistoryStore
    private let requestMicrophone: () async -> Bool
    var confirmReplayMicrophoneChange: ((String, @escaping (Bool) -> Void) -> Void)?
    var cancelReplayMicrophoneChange: (() -> Void)?
    /// Saves and copies kept recordings, as their cards do.
    let files: ScreenshotFiles
    let drafts: RecordingDrafts
    private let countdown = SelfTimerCountdown()
    private let outline = AreaOutline()
    private weak var windowTrackingRecorder: ScreenRecorder?
    private lazy var controls = RecordingControlBar(actions: .init(
        pause: { [weak self] in self?.pause() },
        resume: { [weak self] in self?.resume() },
        restart: { [weak self] in self?.restart() },
        delete: { [weak self] in self?.delete() },
        stop: { [weak self] in self?.stop() },
        toggleMicrophoneMute: { [weak self] in self?.toggleMicrophoneMute() }
    ))

    /// What the menu bar shows of recordings.
    enum Status: Equatable {
        /// The time recorded, each second, and whether it is paused.
        case recording(time: String, paused: Bool)
        /// A stopped recording being made into a GIF, from 0 to 1.
        case makingGIF(progress: Double)
        /// A Studio movie being exported after its window closed, from 0 to 1.
        case exportingStudio(progress: Double)
        case idle
    }

    /// Receives every finished recording, already in the history; the composition root shows its card.
    var onRecorded: ((QuickAccessItem) -> Void)?
    var onRecordingSaveRecovery: ((QuickAccessItem) -> Void)?
    var acquireDeliveryLease: ((UUID) -> (() -> Void))?
    var onStudioDiscarded: ((UUID) -> Void)?
    /// Every recording kept in the history, a Studio recording too, which has no card yet.
    var onKept: ((HistoryItem) -> Void)?
    var onRecordingCompleted: (() -> Void)?
    /// A recording was kept and Settings says to upload it.
    var uploadKept: ((HistoryItem, Int, @escaping @MainActor () -> Bool) -> Void)?
    /// Explicit, revision-checked action on the failed-effects notice.
    var originalUploadDestination: (() -> UploadDestination?)?
    var uploadOriginal: ((HistoryItem, UUID) -> Void)?
    let effectNotices = RecordingEffectNotices()
    var renderCursorMovie: @MainActor (StudioComposition, URL, @escaping @Sendable (Double) -> Void) async throws -> StudioExporter.Movie = {
        try await StudioExporter.export($0, to: $1, progress: $2)
    }
    var renderGIF: @MainActor (URL, URL, GIFMaker.Options, (@Sendable (Double) -> Void)?) async throws -> GIFMaker.GIF = {
        try await GIFMaker.make(from: $0, to: $1, options: $2, progress: $3)
    }
    var isolateRecordingVoice: @MainActor (URL, URL) async throws -> VoiceIsolation.Outcome = {
        try await VoiceIsolation.isolate(movieAt: $0, using: $1)
    }
    var uploadGeneration: CaptureUploadGeneration?
    /// Saving a copy of a recording failed: why, and the recording, to say it on its card when it has one.
    var saveFailed: ((ExportFailure, UUID?) -> Void)?
    /// The composition root shows it in the menu bar.
    var onStatus: ((Status) -> Void)?
    /// The keys of Record Screen, or of Record Audio for sound alone, told to VoiceOver as the way to stop; nil when it has none.
    var shortcutKeys: ((RecordingOutput) -> String?)?
    /// Toggles Draw on Screen mid-recording when the control bar's Draw chip is pressed.
    var onDrawOnScreen: (() -> Void)?
    /// Optional extra window IDs owned by OhMyShot (e.g. Live Translate overlay) to include in area/display recordings.
    var extraIncludedWindowIDs: (() -> Set<CGWindowID>)?
    /// Ephemeral desktop icon cover used when "Hide desktop icons while capturing" is turned on.
    var desktopIcons: DesktopCover?
    private var hidesDesktopForRecording = false

    /// Recovery and scripted demos can save locally, but must not upload or replace the clipboard.
    enum Delivery {
        case ordinary, local, quiet

        /// A requested size stop is a successful recording. A salvaged file,
        /// an unprocessed microphone or an interruption needs explicit review.
        func finishing(voiceFailed: Bool, interruption: Interruption?, salvaged: Bool) -> Self {
            guard self == .ordinary else { return self }
            guard !voiceFailed, !salvaged else { return .local }
            switch interruption {
            case .streamStopped, .writerFailed, .lowDiskSpace: return .local
            case .reachedSizeLimit, nil: return .ordinary
            }
        }
    }

    /// What one recording is of, kept so Restart can record it again.
    struct Plan {
        let target: RecordingTarget
        let display: DisplayInfo
        var choices: RecordingChoices
        private let requestedInputs: (microphone: Bool, keystrokes: Bool)
        let appName: String?
        let showsCursor: Bool
        var uploadPermit: RecordingUploadPermit?
        var continuation: MovieSource?
        var captionSettings: RecordingCaptionSettings?
        var inputInterrupted = false
        #if DEBUG
        var demoWindow: DebugRecordingDemo.FlowWindow?
        #endif

        var delivery: Delivery {
            #if DEBUG
            if demoWindow != nil { return .quiet }
            #endif
            return inputInterrupted || continuation != nil ? .local : .ordinary
        }

        /// Silent samples still count. Missing buffers on a requested track
        /// indicate a failed input even if the remaining movie is playable.
        func delivery(with statistics: RecordingWriter.Statistics?) -> Delivery {
            guard delivery == .ordinary, let statistics else { return delivery }
            if statistics.hadAudioInterruption { return .local }
            if choices.recordsMicrophone && statistics.microphoneBuffersWritten == 0 { return .local }
            if choices.recordsSystemAudio && statistics.audioBuffersWritten == 0 { return .local }
            return .ordinary
        }

        /// Repair may restore the camera for editing or rebuild the pointer
        /// track. Only the original take can authorize an automatic upload.
        func hasCompleteEffects(for output: RecordingOutput, live: StudioTelemetry?, checkpoint: StudioDraftTelemetry?) -> Bool {
            guard checkpoint == nil, live?.cameraFailed != true else { return false }
            if output == .studio {
                if choices.camera && live?.camera == nil { return false }
                if choices.showsKeystrokes && live?.keystrokeMode == nil { return false }
                return live != nil
            }
            return !choices.usesCursorCamera || live != nil
        }

        init(target: RecordingTarget, display: DisplayInfo, choices: RecordingChoices, appName: String?, showsCursor: Bool) {
            self.target = target
            self.display = display
            self.choices = choices
            self.showsCursor = showsCursor
            if case .window(let window) = target {
                // The single-window picker disables keys outside Studio. Never pass a remembered
                // area or Studio choice to Video's pointer recorder or its draft checkpoints.
                if choices.output != .studio { self.choices.showsKeystrokes = false }
                self.appName = window.ownerName
            } else {
                self.appName = appName
            }
            // Preserve the picker's choices after applying the single-window restriction.
            requestedInputs = (self.choices.microphone, self.choices.showsKeystrokes)
        }

        /// Permission fallbacks belong to the previous take. Restart checks the same inputs again.
        mutating func beginTake() {
            inputInterrupted = false
            choices.microphone = requestedInputs.microphone
            choices.showsKeystrokes = requestedInputs.keystrokes
        }

        var showsKeystrokeOverlay: Bool {
            // Studio draws the keys itself, from what it wrote down.
            choices.showsKeystrokes && choices.output != .studio && window == nil
        }

        func wantsStudioKeys(keepForStudio: Bool) -> Bool {
            choices.output == .studio && (choices.showsKeystrokes || (keepForStudio && window == nil))
        }

        mutating func applyInputPermissions(microphoneAllowed: Bool, monitoringAllowed: @autoclosure () -> Bool) {
            if choices.recordsMicrophone, !microphoneAllowed {
                inputInterrupted = true
                choices.microphone = false
            }
            if choices.output.recordsScreen, choices.showsKeystrokes, !monitoringAllowed() {
                inputInterrupted = true
                choices.showsKeystrokes = false
            }
        }

        var window: WindowTarget? {
            if case .window(let window) = target { window } else { nil }
        }
    }

    struct Session {
        var plan: Plan
        let draft: RecordingDrafts.Draft
        let recorder: ScreenRecorder
        let source: ScreenCapturer.RecordingSource
        /// For a Studio recording: what the pointer and the keyboard do meanwhile.
        let telemetry: TelemetryRecorder?
        /// Writes periodic Studio telemetry checkpoints off the main actor.
        let checkpointer: StudioDraftCheckpointer?
        /// For a Studio recording with the camera: the camera, in a movie of its own.
        let camera: CameraRecorder?
        /// The camera's bubble showed when a Studio recording began: if no movie of it comes, Studio says so.
        let cameraWanted: Bool
        var cameraWatch: RecordingCameraWatch?
        var wantsStudioKeys = false
        var startupStopClipboard: Int?
        var captions: RecordingCaptionSession?
    }

    /// Why a recording stopped early on its own.
    enum Interruption {
        case streamStopped(stoppedAt: Duration, reason: String)
        case writerFailed(stoppedAt: Duration, writtenDuration: Duration)
        case lowDiskSpace(stoppedAt: Duration)
        case reachedSizeLimit(stoppedAt: Duration, targetBytes: Int)
    }

    /// The keys pressed, shown over what is recorded while it records.
    private var keyMonitor: KeyMonitor?
    private var keystrokes: KeystrokeDisplay?
    /// Clicks drawn as accent rings over what is recorded, when Settings says so.
    private var clickRings: ClickHighlights?
    /// The camera in its bubble, from the moment it is chosen on the bar until the recording ends.
    let camera = CameraBubble()
    /// While a Studio recording records the camera: each change between filling what is recorded and the
    /// bubble (host seconds), the first the state it began in, and the bubble's look then.
    var cameraFills: [(time: Double, fills: Bool)] = []
    var cameraBubble = StudioProject.Camera()
    /// Host-clock timestamps captured while recording so incremental telemetry checkpoints stay aligned to
    /// the movie and its pauses even if the app crashes before stopping.
    var movieStartHostTime: Double?
    var cameraStartHostTime: Double?
    var recordingPauses: [StudioDraftTelemetry.Pause] = []
    /// Counts one-second ticks of the active recording for periodic telemetry checkpoints and disk checks.
    private var tickCount = 0

    /// Where Record Screen is: nothing under way, a countdown, a recording starting, or one recording.
    enum Phase {
        case idle
        /// Asking for the microphone, then counting down: Record Screen again cancels it.
        case countingDown(Plan, id: UUID)
        /// Stop before the stream starts cancels setup. During startCapture
        /// the writer keeps only samples from before the first Stop.
        case starting(Plan, stops: Bool)
        case recording(Session)
    }

    var phase = Phase.idle
    var stopStartingStream: (() -> Void)?
    private var stoppedDuringStartup: Bool {
        if case .starting(_, stops: true) = phase { return true }
        return false
    }
    /// The recording under way, once it has started.
    var session: Session? {
        if case .recording(let session) = phase { session } else { nil }
    }
    /// The microphone was asked for and left out, access to it being off: the control bar says so.
    private var microphoneDenied = false
    /// What could not be done, by the pointer: the recording that couldn't start.
    let notice = CopiedHUD()
    private var ticker: Task<Void, Never>?
    private var tickerLease: ActiveResources.Lease?
    /// Ten times a second while the control bar shows a live microphone meter.
    private var meter: Task<Void, Never>?
    private var meterLease: ActiveResources.Lease?
    /// Which sound sources the clock found stalled when it last looked.
    private var microphoneStalled = false
    private var systemAudioStalled = false
    /// Recordings starting or being finished; the app waits for them before quitting.
    var finishing = 0
    private var finishingDone: [CheckedContinuation<Void, Never>] = []
    /// Recordings being made into GIFs, and how far along the newest is: the menu bar shows it.
    var makingGIFs = 0
    private var gifProgress = 0.0

    init(
        settings: SettingsStore, displays: DisplayTopology, capturer: ScreenCapturer, overlay: OverlayController, history: HistoryStore,
        permissions: PermissionCenter, files: ScreenshotFiles, drafts: RecordingDrafts = .standard(),
        requestMicrophone: (() async -> Bool)? = nil
    ) {
        self.settings = settings
        self.displays = displays
        self.capturer = capturer
        self.overlay = overlay
        self.history = history
        self.requestMicrophone = requestMicrophone ?? { await permissions.requestIfNeeded(.microphone) }
        self.drafts = drafts
        self.files = files
        // All-In-One sets up a recording in its own session: the bar starts with the choices it has here.
        overlay.onWillSetUpRecording = { [weak self] in self?.configureOverlayForRecording() }
        overlay.onRecordingPickerDismissed = { [weak self] in self?.recordingSetupCancelled() }
    }

    /// Whether a recording is under way or starting: Record Screen stops it.
    var isRecording: Bool {
        switch phase {
        case .starting, .recording: true
        case .idle, .countingDown: false
        }
    }

    var isCountingDown: Bool {
        if case .countingDown = phase { true } else { false }
    }

    #if DEBUG
    /// The recorder running now, for scripted checks.
    var debugRecorder: ScreenRecorder? { session?.recorder }
    private var debugStatusKind: String?

    func debugRecord(_ demo: DebugRecordingDemo.FlowWindow, on display: DisplayInfo, output: RecordingOutput) -> UUID? {
        guard case .idle = phase, !overlay.isActive else { return nil }
        var plan = Plan(
            target: .window(demo.target), display: display, choices: RecordingChoices(output: output),
            appName: "Demo", showsCursor: settings.recordingShowsCursor
        )
        plan.demoWindow = demo
        prepare(plan)
        guard case .countingDown(let admitted, let id) = phase, admitted.demoWindow === demo else { return nil }
        return id
    }

    /// A restart keeps the window and gets a fresh countdown ID. The old timer has no say in it.
    func debugStopFlow(_ id: UUID) -> Bool {
        switch phase {
        case .countingDown(let plan, let current) where current == id && plan.demoWindow != nil:
            cancelCountdown()
            return false
        case .starting(let plan, _) where plan.demoWindow?.countdownID == id:
            stop()
        case .recording(let session) where session.plan.demoWindow?.countdownID == id:
            stop()
        default:
            return false
        }
        return true
    }
    #endif

    // MARK: Starting

    /// Record Screen: choose what to record; while recording, stop; while counting down, cancel.
    /// - Parameter area: chosen already, in global points (the URL API's `record-screen` with an area): framed with
    ///   the recording bar at once.
    func recordScreen(area: CGRect? = nil, continuing continuation: MovieSource? = nil) {
        if let continuation {
            guard case .idle = phase, sourceIsCurrent(continuation) else { return }
        }
        switch phase {
        case .starting, .recording: return stop()
        case .countingDown: return cancelCountdown()
        case .idle: break
        }
        guard !overlay.isActive else { return }
        let app = NSWorkspace.shared.frontmostApplication?.localizedName
        overlay.freezesScreen = false
        overlay.lastArea = overlay.lastArea ?? settings.allInOneArea?.area(in: displays.layout)
        configureOverlayForRecording()
        if continuation != nil { overlay.recordingChoices.continueMovie() }
        overlay.begin(mode: .area, purpose: .record, choosing: area) { [weak self] outcome in
            guard case .record(let target, let display, let choices) = outcome else {
                self?.camera.hide()
                return
            }
            guard let self else { return }
            if let continuation, !sourceIsCurrent(continuation) {
                camera.hide()
                notice.show(String(localized: "The original recording changed. Choose it again to continue."),
                            near: NSEvent.mouseLocation)
                return
            }
            record(target, on: display, choices: choices, appName: app, continuing: continuation)
        }
    }

    /// Record Audio reuses the recording bar when it has sound enabled. With both
    /// sources off, ask for this recording only. Permission alone never selects a source.
    func recordAudio() {
        switch phase {
        case .starting, .recording: return stop()
        case .countingDown: return cancelCountdown()
        case .idle: break
        }
        guard !overlay.isActive, !choosingAudio else { return }
        let pointer = NSEvent.mouseLocation
        let appName = NSWorkspace.shared.frontmostApplication?.localizedName
        guard let choices = audioChoices(), !overlay.isActive, case .idle = phase,
              let display = displays.layout.displays.first(where: { $0.frame.contains(pointer) }) ?? displays.layout.primary
        else { return }
        record(.display, on: display, choices: choices, appName: appName)
    }

    private var choosingAudio = false

    func audioChoices(choose: ((NSAlert) -> NSApplication.ModalResponse)? = nil) -> RecordingChoices? {
        var choices = RecordingChoices(
            output: .audio, systemAudio: settings.recordingSystemAudio, microphone: settings.recordingMicrophone,
            microphoneID: settings.recordingMicrophoneID
        )
        guard !choices.recordsAnything else { return choices }
        choosingAudio = true
        defer { choosingAudio = false }
        let previous = NSWorkspace.shared.frontmostApplication.flatMap { $0 == .current ? nil : $0 }
        let alert = NSAlert()
        alert.messageText = String(localized: "Record Audio")
        alert.informativeText = String(localized: "Choose what to record this time. Your recording bar settings will stay the same.")
        alert.addButton(withTitle: String(localized: "Microphone")).keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "Computer Audio"))
        alert.addButton(withTitle: String(localized: "Both"))
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        let response: NSApplication.ModalResponse
        if let choose { response = choose(alert) }
        else {
            NSApp.activate(ignoringOtherApps: true)
            response = alert.runModal()
        }
        if choose == nil, let previous, NSApp.isActive {
            NSApp.yieldActivation(to: previous)
            previous.activate(from: .current, options: [])
        }
        switch response {
        case .alertFirstButtonReturn: choices.microphone = true
        case .alertSecondButtonReturn: choices.systemAudio = true
        case .alertThirdButtonReturn:
            choices.microphone = true
            choices.systemAudio = true
        default: return nil
        }
        return choices
    }

    /// The recording bar's choices as Settings have them, and what remembers a change to them and shows the camera:
    /// for Record Screen, and for a recording All-In-One sets up.
    private func configureOverlayForRecording() {
        overlay.recordingChoices = RecordingChoices(
            output: settings.recordingOutput, systemAudio: settings.recordingSystemAudio, microphone: settings.recordingMicrophone,
            microphoneID: settings.recordingMicrophoneID, showsClicks: settings.recordingShowsClicks,
            showsKeystrokes: settings.recordingShowsKeystrokes, camera: settings.recordingCamera, cameraID: settings.recordingCameraID,
            cameraStyle: settings.recordingCameraStyle, resolution: settings.recordingResolution,
            targetSizeMB: settings.recordingTargetSizeMB, stopsAtTargetSize: settings.recordingStopsAtTargetSize,
            clickToZoom: settings.recordingClickToZoom, clickZoomScale: settings.recordingClickZoomScale,
            followMouse: settings.recordingFollowMouse, followZoomScale: settings.recordingFollowZoomScale
        )
        overlay.onRecordingSetupChange = { [weak self] target, display, choices in
            guard let self else { return }
            showCamera(for: Plan(target: target, display: display, choices: choices, appName: nil, showsCursor: settings.recordingShowsCursor))
            if !choices.continuesMovie { settings.recordingOutput = choices.output }
            settings.recordingSystemAudio = choices.systemAudio
            // Keep the microphone switch and device together in the picker.
            // The next Record Audio must never see a half-applied selection.
            settings.recordingShowsKeystrokes = choices.showsKeystrokes
            settings.recordingCamera = choices.camera
            settings.recordingCameraID = choices.cameraID
            settings.recordingCameraStyle = choices.cameraStyle
            settings.recordingShowsClicks = choices.showsClicks
            settings.recordingResolution = choices.resolution
            settings.recordingTargetSizeMB = choices.targetSizeMB
            settings.recordingStopsAtTargetSize = choices.stopsAtTargetSize
            settings.recordingClickToZoom = choices.clickToZoom
            settings.recordingClickZoomScale = choices.clickZoomScale
            settings.recordingFollowMouse = choices.followMouse
            settings.recordingFollowZoomScale = choices.followZoomScale
        }
        overlay.onRecordingCameraCommand = { [weak self] command in self?.camera.perform(command) }
        overlay.recordingCameraFills = { [weak self] in self?.camera.isFilling ?? false }
    }

    /// A recording All-In-One set up was cancelled: the camera's preview goes.
    func recordingSetupCancelled() {
        camera.hide()
    }

    /// Records `target` on `display` without the overlay: for scripted checks, and for Restart.
    func record(
        _ target: RecordingTarget, on display: DisplayInfo, choices: RecordingChoices, appName: String?, continuing source: MovieSource? = nil
    ) {
        guard case .idle = phase else { return }
        var plan = Plan(target: target, display: display, choices: choices, appName: appName, showsCursor: settings.recordingShowsCursor)
        plan.continuation = source
        prepare(plan)
    }

    /// Asks for the microphone if it is wanted, then counts down (or not) and starts.
    private func prepare(_ plan: Plan) {
        guard ensureDiskSpaceToStart() else {
            camera.hide()
            showStatusAfterRecording()
            return
        }
        var plan = plan
        plan.beginTake()
        plan.captionSettings = settings.recordingCaptions.enabled && plan.delivery != .quiet ? settings.recordingCaptions : nil
        plan.uploadPermit = plan.delivery == .ordinary ? makeUploadPermit() : nil
        let id = UUID()
        #if DEBUG
        plan.demoWindow?.countdownID = id
        #endif
        phase = .countingDown(plan, id: id)
        microphoneDenied = false
        Task { [weak self] in
            guard let self, case .countingDown(_, id) = phase else { return }
            var plan = plan
            // Reading the microphone's access starts the system's capture machinery: only when the recording wants it.
            let allowed = plan.choices.recordsMicrophone ? await requestMicrophone() : true
            guard case .countingDown(_, id) = phase else { return }
            let requestedKeys = plan.choices.showsKeystrokes
            // Only check Input Monitoring for requested keys. Never prompt during capture.
            plan.applyInputPermissions(microphoneAllowed: allowed, monitoringAllowed: KeyMonitor.isAllowed)
            if !allowed {
                Log.recording.notice("Recording without the microphone: access is off")
                microphoneDenied = true
            }
            if requestedKeys, !plan.choices.showsKeystrokes {
                Log.recording.notice("Recording without keystrokes: Input Monitoring is off")
            }
            guard plan.choices.recordsAnything else { return refuseSoundWithoutMicrophone() }
            phase = .countingDown(plan, id: id)
            // Restarting brings the camera back; choosing on the bar showed it already.
            showCamera(for: plan)
            let seconds = settings.recordingCountdown
            let area = Self.area(of: plan)
            if case .area = plan.target { outline.show(area, layout: displays.layout, style: settings.recordingHighlight) }
            guard seconds > 0 else { return await start(countdown: id) }
            let keys = shortcutKeys?(plan.choices.output)
            VoiceOver.announce(keys.map { String(localized: "Recording in \(seconds) seconds. Press \($0) to cancel.") }
                ?? String(localized: "Recording in \(seconds) seconds."))
            countdown.start(
                seconds: seconds, area: area, layout: displays.layout, outlinesArea: false, allowsClickToSkip: true,
                onCancel: { [weak self] in
                    guard let self, case .countingDown(_, id) = phase else { return }
                    cancelCountdown()
                }
            ) { [weak self] in
                Task { await self?.start(countdown: id) }
            }
        }
    }

    /// Sound alone whose only sound was the microphone, refused once its access turned out to be off: nothing is left to
    /// record.
    private func refuseSoundWithoutMicrophone() {
        phase = .idle
        showStatusAfterRecording()
        NSSound.beep()
        VoiceOver.announce(String(localized: "Microphone access is off, so there is no sound to record. Turn on OhMyShot in System Settings, Privacy and Security, Microphone."))
        notice.show(
            String(localized: "Microphone access is off, so there is no sound to record. Turn on OhMyShot in System Settings › Privacy & Security › Microphone."),
            near: NSEvent.mouseLocation
        )
    }

    func cancelCountdown() {
        guard case .countingDown = phase else { return }
        phase = .idle
        cancelReplayMicrophoneChange?()
        countdown.cancel()
        outline.hide()
        camera.hide()
        showStatusAfterRecording()
        VoiceOver.announce(String(localized: "Recording cancelled."))
    }

    func commitMicrophoneSelection(_ choices: RecordingChoices, countdown id: UUID) async -> Bool {
        guard case .countingDown(_, id) = phase else { return false }
        // Record Audio's chooser is for one take. A GIF carries no audio. Neither
        // changes the last accepted microphone, nor does a denied permission.
        guard choices.output.recordsScreen, choices.output.hasAudio, !microphoneDenied else { return true }
        // Canceling setup or the countdown leaves the running buffer intact. Ask
        // as late as possible so even a first frame during the countdown counts.
        if choices.recordsMicrophone, choices.microphoneID != settings.recordingMicrophoneID {
            let selected = choices.microphoneID
            let previous = settings.recordingMicrophoneID
            return await withCheckedContinuation { continuation in
                let commit: (Bool) -> Void = { [weak self] approved in
                    // Replay rechecks the exact buffers just before this callback.
                    // Apply the choice here, before a resumed task can see a new session.
                    guard let self, approved, case .countingDown(_, id) = phase,
                          settings.recordingMicrophoneID == previous else { return continuation.resume(returning: false) }
                    settings.recordingMicrophoneID = selected
                    settings.recordingMicrophone = true
                    continuation.resume(returning: true)
                }
                if let confirmReplayMicrophoneChange { confirmReplayMicrophoneChange(selected, commit) }
                else { commit(true) }
            }
        }
        // No Microphone keeps only the last accepted identifier for Replay.
        settings.recordingMicrophone = choices.recordsMicrophone
        return true
    }

    private func start(countdown id: UUID) async {
        guard case .countingDown(let plan, id) = phase else { return }
        let approved = await commitMicrophoneSelection(plan.choices, countdown: id)
        guard case .countingDown(_, id) = phase else { return }
        guard approved else { return cancelCountdown() }
        phase = .starting(plan, stops: false)
        // Quitting meanwhile waits for it to start, and then for it to be kept.
        finishing += 1
        defer { finished() }
        let probe = LatencyProbe("recording.start")
        guard plan.choices.output.recordsScreen else { return await startSound(plan, probe: probe) }
        var draft: RecordingDrafts.Draft?
        do {
            let (keys, rings) = showInputOverlays(for: plan)
            // Studio films the camera from a movie of its own, so its bubble stays out of the picture.
            // Video recordings with Click to Zoom or Follow Mouse also capture pointer telemetry so the
            // cursor and sharp zoom are rendered cleanly without double cursors.
            let studio = plan.choices.output == .studio
            let capturesTelemetry = studio || plan.choices.usesCursorCamera
            await hideDesktopForStartup()
            if cancelStoppedStartup() { return }
            var shown = Set([keys?.windowID, rings?.windowID, studio ? nil : camera.windowID].compactMap(\.self))
            if plan.window == nil, let extra = extraIncludedWindowIDs?() {
                shown.formUnion(extra)
            }
            let source = try await capturer.recordingSource(
                for: plan.target, on: plan.display, including: shown, hiding: settings.recordingHiddenChrome
            )
            if cancelStoppedStartup() { return }
            let appliesResolution: Bool = switch plan.target {
            case .window, .display: true
            case .area: false
            }
            let resolvedSize = appliesResolution
                ? plan.choices.resolution.resolvedSize(sourceWidth: source.pixelWidth, sourceHeight: source.pixelHeight)
                : (width: source.pixelWidth, height: source.pixelHeight)
            let format = RecordingFormat.choose(
                width: resolvedSize.width, height: resolvedSize.height,
                framesPerSecond: settings.recordingFramesPerSecond, prefersHEVC: settings.recordingPrefersHEVC
            )
            let outputPixelsPerPoint: Double? = source.frame.width > 0 ? Double(format.width) / Double(source.frame.width) : nil
            guard ensureDiskSpaceToStart() else {
                phase = .idle
                dismissStartupChrome()
                return
            }
            let created = try drafts.create(.init(
                startedAt: .now, appName: plan.appName, output: plan.choices.output,
                pixelsPerPoint: outputPixelsPerPoint, isolatesVoice: isolatesVoice(plan)
            ))
            draft = created
            resetRecordingTimeline()
            // Studio (and Video with cursor camera) draws the cursor and clicks from telemetry, so neither is baked into raw frames.
            let resolvedMic = plan.choices.recordsMicrophone ? RecordingAudio.Microphone.resolve(plan.choices.microphoneID) : nil
            let recorder = try ScreenRecorder(ScreenRecorder.Request(
                filter: source.filter, sourceRect: source.sourceRect, format: format,
                audio: RecordingAudio(system: plan.choices.recordsSystemAudio, microphone: resolvedMic?.microphone),
                // Rings in place of the system's circles, never both.
                showsCursor: plan.showsCursor && !capturesTelemetry, showsClicks: plan.choices.showsClicks && rings == nil && !capturesTelemetry,
                movieURL: created.movieURL, usesDisplayBoundWindowFilter: source.usesDisplayBoundWindowFilter
            ))
            try await startSession(recorder, plan: plan, draft: created, source: source, pixelsPerPoint: outputPixelsPerPoint ?? 1,
                                   keys: keys, studio: studio, capturesTelemetry: capturesTelemetry,
                                   microphoneFellBack: resolvedMic?.fellBack == true, probe: probe)
        } catch {
            reportStartFailure(error, draft: draft)
        }
    }

    /// Starts recording sound alone: a stream of the display the plan names, whose pictures are thrown away.
    private func startSound(_ plan: Plan, probe: LatencyProbe) async {
        var draft: RecordingDrafts.Draft?
        do {
            let source = try await capturer.recordingSource(for: .display, on: plan.display)
            if cancelStoppedStartup() { return }
            guard ensureDiskSpaceToStart() else {
                phase = .idle
                dismissStartupChrome()
                return
            }
            let created = try drafts.create(.init(
                startedAt: .now, appName: plan.appName, output: .audio, isolatesVoice: isolatesVoice(plan)
            ))
            draft = created
            resetRecordingTimeline()
            let resolvedMic = plan.choices.recordsMicrophone ? RecordingAudio.Microphone.resolve(plan.choices.microphoneID) : nil
            let recorder = try ScreenRecorder(
                soundOf: RecordingAudio(system: plan.choices.recordsSystemAudio, microphone: resolvedMic?.microphone),
                filter: source.filter, movieURL: created.movieURL
            )
            try await startSession(recorder, plan: plan, draft: created, source: source, pixelsPerPoint: 1,
                                   keys: nil, studio: false, capturesTelemetry: false,
                                   microphoneFellBack: resolvedMic?.fellBack == true, probe: probe)
        } catch {
            reportStartFailure(error, draft: draft)
        }
    }

    /// Whether the plan's microphone is to have its voice isolated once recorded: Settings says so, and it records one.
    private func isolatesVoice(_ plan: Plan) -> Bool? {
        settings.recordingIsolatesVoice && plan.choices.recordsMicrophone ? true : nil
    }

    func cancelStoppedStartup() -> Bool {
        guard stoppedDuringStartup else { return false }
        phase = .idle
        dismissStartupChrome()
        VoiceOver.announce(String(localized: "Recording cancelled."))
        return true
    }

    private func reportStartFailure(_ error: any Error, draft: RecordingDrafts.Draft?) {
        if let draft { drafts.remove(draft) }
        if cancelStoppedStartup() { return }
        Log.recording.error("Recording could not start: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
        phase = .idle
        dismissStartupChrome()
        NSSound.beep()
        VoiceOver.announce(String(localized: "The recording couldn’t start."))
        // Said where the person is looking too: a beep alone says nothing of what went wrong.
        notice.show(String(localized: "The recording couldn’t start."), near: NSEvent.mouseLocation)
    }

    private func showInputOverlays(for plan: Plan) -> (KeystrokeDisplay?, ClickHighlights?) {
        // The keystrokes' and the click rings' windows are on screen before the filter is made, so the
        // filter takes them in.
        let keys = plan.showsKeystrokeOverlay ? KeystrokeDisplay(mode: settings.recordingKeystrokeMode) : nil
        keys?.show(in: Self.area(of: plan))
        // A region too small for a caption must not start an invisible key monitor.
        keystrokes = keys?.windowID == nil ? nil : keys
        let rings = drawsClickRings(plan) ? ClickHighlights() : nil
        rings?.show(over: Self.area(of: plan))
        clickRings = rings
        return (keystrokes, rings)
    }

    private func hideDesktopForStartup() async {
        guard settings.hidesDesktopIconsWhileCapturing, let desktopIcons, !hidesDesktopForRecording else { return }
        desktopIcons.beginTemporaryHide()
        hidesDesktopForRecording = true
        await desktopIcons.waitForRefresh()
    }

    private func dismissStartupChrome() {
        outline.hide()
        dismissInputOverlays()
    }

    private func dismissInputOverlays() {
        keystrokes?.hide()
        keystrokes = nil
        clickRings?.hide()
        clickRings = nil
        camera.hide()
        endTemporaryDesktopHide()
        showStatusAfterRecording()
    }

    private func resetRecordingTimeline() {
        movieStartHostTime = nil
        cameraStartHostTime = nil
        recordingPauses = []
        cameraFills = []
        cameraBubble = StudioProject.Camera()
        tickCount = 0
    }

    private func startSession(
        _ recorder: ScreenRecorder, plan: Plan, draft created: RecordingDrafts.Draft, source: ScreenCapturer.RecordingSource,
        pixelsPerPoint: Double, keys: KeystrokeDisplay?, studio: Bool, capturesTelemetry: Bool, microphoneFellBack: Bool, probe: LatencyProbe
    ) async throws {
        var startupInterruption: (any Error)?
        var startupFailure: RecordingWriter.Failure?
        var firstFrame: CMTime?
        recorder.onStreamStopped = { startupInterruption = $0 }
        recorder.onWriterFailed = { startupFailure = $0 }
        recorder.onFirstFrame = { firstFrame = $0 }
        // The pointer is written down from before the first frame, so the movie begins with its place.
        let telemetry = capturesTelemetry ? TelemetryRecorder() : nil
        let checkpointer = capturesTelemetry ? StudioDraftCheckpointer() : nil
        let wantsStudioKeys = plan.wantsStudioKeys(keepForStudio: settings.recordingKeepsKeysForStudio)
        startTelemetry(telemetry, plan: plan, source: source, pixelsPerPoint: pixelsPerPoint)
        // The camera's frames are taken before the screen's begin, so its movie covers the first frame.
        let cameraWanted = studio && plan.choices.camera
        let cameraRecorder = cameraWanted ? await recordCamera(for: plan, into: created) : nil
        let wantsCamera = plan.choices.output.recordsScreen && plan.choices.camera && (studio || plan.window == nil)
        let cameraWatch = wantsCamera ? await camera.watchRecordingCamera(plan.choices.cameraID) : nil
        trackWindow(for: recorder, plan: plan, source: source)
        var startupClipboard: Int?
        stopStartingStream = { [files] in
            let cutoff = recorder.requestStop()
            cameraRecorder?.requestStop(at: cutoff)
            startupClipboard = files.pasteboard.changeCount
            telemetry?.stop()
        }
        defer { stopStartingStream = nil }
        let captions = await startCaptions(on: recorder, plan: plan, source: source)
        do {
            try await startStream(recorder, telemetry: telemetry, checkpointer: checkpointer, camera: cameraRecorder)
        } catch {
            captions?.cancel()
            throw error
        }
        probe.end()
        let stops = stoppedDuringStartup
        var plan = plan
        if stops || microphoneFellBack || (wantsCamera && cameraWatch == nil) || (plan.showsKeystrokeOverlay && keys == nil)
            || (wantsStudioKeys && telemetry?.isCapturingKeystrokes != true) {
            plan.inputInterrupted = true
        }
        phase = .recording(Session(
            plan: plan, draft: created, recorder: recorder, source: source, telemetry: telemetry,
            checkpointer: checkpointer, camera: cameraRecorder, cameraWanted: cameraWanted,
            cameraWatch: cameraWatch, wantsStudioKeys: wantsStudioKeys, startupStopClipboard: startupClipboard, captions: captions
        ))
        movieStartHostTime = firstFrame?.seconds
        watchRecorder(recorder, draftID: created.id)
        guard !handleStartupInterruption(of: recorder, startupInterruption: startupInterruption, startupFailure: startupFailure) else { return }
        checkpointTelemetry()
        // The first Stop already fixed the cutoff. Finish any pre-stop content locally.
        if stops { return stop() }
        showChrome(for: plan, source: source)
        finishStarting(plan.choices.output, keys: keys, microphoneFellBack: microphoneFellBack)
    }

    private func startStream(
        _ recorder: ScreenRecorder, telemetry: TelemetryRecorder?, checkpointer: StudioDraftCheckpointer?, camera: CameraRecorder?
    ) async throws {
        do {
            guard !stoppedDuringStartup else {
                await recorder.cancel()
                throw CancellationError()
            }
            try await recorder.start()
        } catch {
            stopTrackingWindow(for: recorder)
            telemetry?.stop()
            await checkpointer?.cancel()
            await endCameraRecording(camera)
            throw error
        }
    }

    private func handleStartupInterruption(
        of recorder: ScreenRecorder, startupInterruption: (any Error)?, startupFailure: RecordingWriter.Failure?
    ) -> Bool {
        let interruption = recorder.takePendingStreamInterruption() ?? startupInterruption
        if let failure = recorder.takePendingWriterFailure() ?? startupFailure {
            writerFailed(failure)
            return true
        }
        guard let interruption else { return false }
        streamStopped(interruption)
        return true
    }

    private func startTelemetry(
        _ telemetry: TelemetryRecorder?, plan: Plan, source: ScreenCapturer.RecordingSource, pixelsPerPoint: Double
    ) {
        // Keys as Settings › Recording › Keystrokes chose: under Shortcuts only, no typing is written down. They
        // are written down with Show Keystrokes off too, for Studio to show afterwards, unless Settings says not
        // or a window is recorded on its own.
        let window = plan.window
        telemetry?.start(
            area: source.frame, pixelsPerPoint: pixelsPerPoint,
            keys: TelemetryRecorder.keystrokeMode(
                showsKeystrokes: plan.choices.showsKeystrokes, keepsForStudio: settings.recordingKeepsKeysForStudio,
                recordsWindow: window != nil, inputMonitoringAllowed: KeyMonitor.isAllowed, mode: settings.recordingKeystrokeMode
            ),
            targetWindowID: window?.id, targetPID: window.flatMap { target in
                if let pid = target.pid { return pid }
                if let pid = source.windowOwnerPID { return pid }
                if #available(macOS 15.2, *) {
                    return source.filter.includedWindows.first { $0.windowID == target.id }?.owningApplication?.processID
                }
                return nil
            }
        )
    }

    private func watchRecorder(_ recorder: ScreenRecorder, draftID: UUID) {
        recorder.onFirstFrame = { [weak self] time in
            guard let self, session?.draft.id == draftID else { return }
            movieStartHostTime = time.seconds
            checkpointTelemetry()
        }
        recorder.onStreamStopped = { [weak self] error in
            guard let self, session?.draft.id == draftID else { return }
            streamStopped(error)
        }
        recorder.onWriterFailed = { [weak self] failure in
            guard let self, session?.draft.id == draftID else { return }
            writerFailed(failure)
        }
    }

    private func trackWindow(for recorder: ScreenRecorder, plan: Plan, source: ScreenCapturer.RecordingSource) {
        guard let window = plan.window else { return }
        windowTrackingRecorder = recorder
        recorder.startWindowTracking(
            windowID: window.id, pid: source.windowOwnerPID ?? window.pid,
            applied: source.trackingSource,
            independentFilter: source.isolatedWindowFilter,
            isCurrent: { [weak self, weak recorder] in
                guard let self, let recorder else { return false }
                return windowTrackingRecorder === recorder
            },
            refresh: { [weak self, weak recorder] isCurrent in
                guard let self, let recorder, isCurrent() else { throw CancellationError() }
                let source = try await capturer.recordingSource(
                    for: plan.target, on: plan.display, hiding: settings.recordingHiddenChrome
                )
                guard isCurrent() else { throw CancellationError() }
                try await recorder.updateWindowCapture(
                    filter: source.filter, sourceRect: source.sourceRect,
                    usesDisplayBoundWindowFilter: source.usesDisplayBoundWindowFilter, isCurrent: isCurrent
                )
                guard isCurrent() else { throw CancellationError() }
                return source.trackingSource
            }
        )
    }

    private func stopTrackingWindow(for recorder: ScreenRecorder) {
        recorder.stopWindowTracking()
        if windowTrackingRecorder === recorder { windowTrackingRecorder = nil }
    }

    private func finishStarting(_ output: RecordingOutput, keys: KeystrokeDisplay?, microphoneFellBack: Bool) {
        if microphoneFellBack {
            notice.show(String(localized: "Selected microphone unavailable. Using default microphone."), near: NSEvent.mouseLocation)
        }
        camera.setRecording(true)
        if let keys {
            let monitor = KeyMonitor()
            monitor.onPress = { [weak keys] key in keys?.take(key) }
            if !monitor.start() {
                noteInterruptedInput()
                Log.recording.error("The keystroke monitor could not start")
            }
            keyMonitor = monitor
        }
        let stopKeys = shortcutKeys?(output)
        let stopHint = stopKeys.map { String(localized: "Recording. Press \($0) again to stop.") }
            ?? String(localized: "Recording. Click the time in the menu bar to stop.")
        if microphoneDenied, let audioStatus {
            notice.show(audioStatus, near: NSEvent.mouseLocation, duration: .seconds(4), announcement: "\(audioStatus). \(stopHint)")
        } else {
            VoiceOver.announce(stopHint)
        }
    }

    /// Takes the windows put on screen since the recording began (Draw on Screen's canvases) into it, as the ones there
    /// when it began were: the stream is given the filter it would be given now. Single-window recordings stay on their
    /// window; non-window Studio recordings also pick up Draw on Screen canvases while keeping camera/keystrokes/click
    /// rings excluded.
    func includeWindowsShownSince() async {
        guard let session, session.plan.choices.output.recordsScreen else { return }
        if case .window = session.plan.target { return }
        let studio = session.plan.choices.output == .studio
        var shown: Set<CGWindowID> = studio ? [] : Set([keystrokes?.windowID, clickRings?.windowID, camera.windowID].compactMap(\.self))
        if let extra = extraIncludedWindowIDs?() {
            shown.formUnion(extra)
        }
        do {
            let source = try await capturer.recordingSource(
                for: session.plan.target, on: session.plan.display, including: shown, hiding: settings.recordingHiddenChrome
            )
            try await session.recorder.updateFilter(source.filter)
            Log.capture.notice("Recording takes in the windows shown since it began")
        } catch {
            Log.capture.error("Recording could not take in new windows: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Whether clicks are drawn as rings: shown, rings chosen in Settings, and not of a window, which is
    /// recorded alone and so keeps the system's circles.
    private func drawsClickRings(_ plan: Plan) -> Bool {
        guard plan.choices.showsClicks, settings.recordingClickStyle == .ring,
              plan.choices.output != .studio, !plan.choices.usesCursorCamera else { return false }
        if case .window = plan.target { return false }
        return true
    }

    // MARK: While recording

    var isPaused: Bool {
        session?.recorder.state == .paused
    }

    var isMicrophoneMuted: Bool {
        session?.recorder.isMicrophoneMuted ?? false
    }

    var recordsMicrophone: Bool {
        session?.plan.choices.recordsMicrophone ?? false
    }

    var audioStatus: String? {
        guard let choices = session?.plan.choices, choices.output.hasAudio else { return nil }
        return RecordingControlBar.audioStatus(
            computer: choices.recordsSystemAudio,
            microphone: choices.recordsMicrophone ? .metered : microphoneDenied ? .denied : .none,
            muted: isMicrophoneMuted, microphoneStalled: microphoneStalled, systemStalled: systemAudioStalled
        )
    }

    private var isDrawing = false

    var canDrawOnScreen: Bool {
        switch phase {
        case .idle: true
        case .countingDown(let plan, _), .starting(let plan, _): plan.window == nil
        case .recording(let session): session.plan.window == nil
        }
    }

    func warnDrawingUnavailable() {
        notice.show(
            String(localized: "Draw on Screen isn’t included in single-window recordings. Record an area or display to include your drawing."),
            near: NSEvent.mouseLocation
        )
    }

    /// Updates the Draw on Screen button's active appearance in the floating recording control bar and status menu.
    func setDrawing(_ active: Bool) {
        if active, !isDrawing, !canDrawOnScreen { warnDrawingUnavailable() }
        isDrawing = active
        controls.update(drawing: active)
        if let session {
            report(.recording(time: RecordingControlBar.format(session.recorder.elapsed), paused: session.recorder.state == .paused))
        }
    }

    /// Pauses or resumes the active recording.
    func togglePause() {
        guard let session else { return }
        switch session.recorder.state {
        case .recording: pause()
        case .paused: resume()
        default: break
        }
    }

    /// Toggles live microphone mute during an active recording without stopping the capture stream.
    func toggleMicrophoneMute() {
        guard let session, session.plan.choices.recordsMicrophone else {
            NSSound.beep()
            return
        }
        let muted = !session.recorder.isMicrophoneMuted
        session.recorder.isMicrophoneMuted = muted
        session.captions?.muteMicrophone(muted)
        controls.update(microphoneMuted: muted)
        report(.recording(time: RecordingControlBar.format(session.recorder.elapsed), paused: session.recorder.state == .paused))
        notice.show(muted ? String(localized: "Microphone muted") : String(localized: "Microphone unmuted"), near: NSEvent.mouseLocation)
    }

    func pause() {
        guard let session, session.recorder.state == .recording else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        session.recorder.pause()
        session.captions?.pause(true)
        session.cameraWatch?.setPaused(true)
        session.camera?.pause(at: now)
        keystrokes?.pause()
        clickRings?.pause()
        keyMonitor?.stop()
        session.telemetry?.pause()
        stopMeter()
        recordingPauses.append(.init(start: now.seconds))
        checkpointTelemetry()
        tick()
        VoiceOver.announce(String(localized: "Recording paused."))
    }

    func resume() {
        guard let session, session.recorder.state == .paused else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        session.recorder.resume()
        session.captions?.pause(false)
        session.cameraWatch?.setPaused(false)
        session.camera?.resume(at: now)
        keystrokes?.resume()
        clickRings?.resume()
        if let keyMonitor, !KeyMonitor.isAllowed || !keyMonitor.start() {
            noteInterruptedInput()
            Log.recording.error("The keystroke monitor could not resume")
        }
        session.telemetry?.resume()
        if session.wantsStudioKeys, session.telemetry?.isCapturingKeystrokes != true { noteInterruptedInput() }
        startMeter()
        if !recordingPauses.isEmpty {
            let last = recordingPauses.count - 1
            recordingPauses[last].end = max(now.seconds, recordingPauses[last].start)
        }
        checkpointTelemetry()
        tick()
        VoiceOver.announce(String(localized: "Recording resumed."))
    }

    /// Throws the recording so far away and records the same thing again, after the countdown.
    /// Checks startup disk space before discarding so a refused replacement never loses the current recording.
    func restart() {
        guard let session else { return }
        switch drafts.restartDecision() {
        case .restart:
            discard(session)
            prepare(session.plan)
        case .keepCurrent(let available, let required):
            presentInsufficientDiskSpaceToStart(available: available, required: required)
        }
    }

    /// Writes a non-blocking Studio telemetry checkpoint to the active draft off the main actor.
    func checkpointTelemetry() {
        guard let session, let telemetry = session.telemetry, let checkpointer = session.checkpointer else { return }
        let snapshot = StudioDraftTelemetry(
            telemetry: telemetry.snapshot(), isRetimed: false,
            movieStart: movieStartHostTime, pauses: recordingPauses,
            cameraStart: cameraStartHostTime,
            cameraFills: cameraFills.map { .init(time: $0.time, fills: $0.fills) },
            cameraBubble: cameraBubble, cameraWanted: session.cameraWanted,
            showsClicks: session.plan.choices.showsClicks, showsKeystrokes: session.plan.choices.showsKeystrokes, showsCursor: session.plan.showsCursor
        )
        let url = session.draft.telemetryURL
        Task { await checkpointer.checkpoint(snapshot, to: url) }
    }

    struct KeptFile {
        let url: URL
        let pixelWidth: Int
        let pixelHeight: Int
        let duration: TimeInterval
        let byteCount: Int
    }

    func waitForFinishing() async {
        while finishing > 0 {
            await withCheckedContinuation { finishingDone.append($0) }
        }
    }

    func finished() {
        finishing -= 1
        guard finishing == 0 else { return }
        let done = finishingDone
        finishingDone = []
        done.forEach { $0.resume() }
    }

    // MARK: Editing

    /// Open recording windows, by the recording's place in the history.
    var windows: [UUID: RecordingWindowController] = [:]
    /// Open standalone video player windows for external files opened directly from disk (never copied to history).
    var playerWindows: [URL: RecordingWindowController] = [:]
    /// The recordings with a window open (a recording window, or a Studio window that is open or still exporting
    /// after it closed): they hold their files, which the windows keep edits in.
    var openCaptureIDs: Set<UUID> {
        Set(windows.keys).union(studioWindows.keys).union(preparingStudio).union(openingStudio.keys).union(studioDeliveries.keys)
    }
    var openRecordingIDs: Set<UUID> { openCaptureIDs }
    var windowOpened: ((UUID) -> Void)?
    /// A recording's window closed for good, and no longer holds the recording.
    var windowClosed: ((UUID) -> Void)?
    /// A kept recording changed (edited, or put back as it was made): the composition root refreshes its
    /// card and Capture History.
    var onChanged: ((HistoryItem) -> Void)?
    var onSaved: ((UUID, URL, Bool) -> Void)?

    // MARK: Studio

    /// Open Studio windows, by the recording's place in the history.
    var studioWindows: [UUID: StudioWindowController] = [:]
    var preparingStudio: Set<UUID> = []
    /// Studio recordings currently loading assets asynchronously, preventing duplicate competing windows on double-click.
    var openingStudio: [UUID: (task: Task<Void, Never>, shows: Bool)] = [:]
    var studioDeliveries: [UUID: Task<Void, Never>] = [:]
    /// Only a fresh Studio capture may send its first export through automatic
    /// delivery. Opening or repairing a project never creates this permission.
    var studioFirstDeliveries: [UUID: (revision: UUID, upload: RecordingUploadPermit?, clipboard: Int)] = [:]
    var recoveryVersions: [UUID: (revision: UUID, movie: RegularFileStamp)] = [:]
    /// Drafts awaiting a recovery card's save or dismissal, or repair of a partial Studio project.
    var pendingRecoveries: [UUID: RecordingDrafts.Draft] = [:]
    var recoveryLeases: [UUID: () -> Void] = [:]
    /// The display each Studio recording was made on, for the card its first movie brings.
    var studioDisplays: [UUID: CGDirectDisplayID] = [:]

    #if DEBUG
    /// The demo recording in the history while the recording window is checked.
    var debugDemoID: UUID?

    /// The Studio demo in the history while the Studio window is checked.
    var debugStudioDemoID: UUID?

    #endif

    // MARK: Chrome

    /// The area's highlight (areas only: a window moves, a display needs none), the control bar, and the clock.
    private func showChrome(for plan: Plan, source: ScreenCapturer.RecordingSource) {
        let area = Self.area(of: plan, recorded: source.frame)
        // The countdown's outline stays up; it is shown here only when there was no countdown.
        if case .area = plan.target {
            if !outline.isShowing { outline.show(area, layout: displays.layout, style: settings.recordingHighlight) }
        } else {
            outline.hide()
        }
        if settings.recordingShowsControls {
            // Inside a whole display, the bar keeps clear of the keys shown at its foot. Sound alone takes no drawing.
            controls.onDrawOnScreen = canDrawOnScreen && plan.choices.output.recordsScreen ? onDrawOnScreen : nil
            controls.show(
                by: area, displays: displays.layout.displays.map(\.frame), clearing: keystrokes == nil ? 0 : KeystrokeDisplay.reservedHeight,
                microphone: plan.choices.recordsMicrophone ? .metered : microphoneDenied ? .denied : .none,
                targetBytes: plan.choices.targetSizeBytes
            )
            controls.update(drawing: isDrawing)
        }
        if isDrawing, !canDrawOnScreen { warnDrawingUnavailable() }
        microphoneStalled = false
        systemAudioStalled = false
        startMeter()
        startTicking()
    }

    func endChrome(for recorder: ScreenRecorder) {
        stopTrackingWindow(for: recorder)
        ticker?.cancel()
        ticker = nil
        tickerLease = nil
        stopMeter()
        outline.hide()
        controls.hide()
        keyMonitor?.stop()
        keyMonitor = nil
        dismissInputOverlays()
    }

    private func endTemporaryDesktopHide() {
        guard hidesDesktopForRecording else { return }
        hidesDesktopForRecording = false
        desktopIcons?.endTemporaryHide()
    }

    /// The menu bar once nothing is recording: how far along a GIF is, or the icon. A recording counting
    /// down or running has the menu bar to itself.
    func showStatusAfterRecording() {
        guard case .idle = phase else { return }
        report(makingGIFs > 0 ? .makingGIF(progress: gifProgress) : .idle)
    }

    func report(_ status: Status) {
        #if DEBUG
        // What the menu bar is shown, each time it turns to another kind, for scripted checks.
        let kind = switch status {
        case .recording: "recording"
        case .makingGIF: "making a GIF"
        case .exportingStudio: "exporting a Studio movie"
        case .idle: "idle"
        }
        if kind != debugStatusKind {
            debugStatusKind = kind
            Log.recording.notice("Menu bar: \(kind, privacy: .public)")
        }
        #endif
        onStatus?(status)
    }

    func showMaking(_ fraction: Double) {
        guard makingGIFs > 0 else { return }
        gifProgress = fraction
        showStatusAfterRecording()
    }

    func madeGIF() {
        makingGIFs -= 1
        if makingGIFs == 0 { gifProgress = 0 }
        showStatusAfterRecording()
    }

    /// Once a second, on whole seconds of the recording: the control bar's time and the menu bar's.
    private func startTicking() {
        ticker?.cancel()
        tickerLease = ActiveResources.shared.acquire(.timer)
        tick()
        ticker = Task { [weak self] in
            let clock = ContinuousClock()
            var next = clock.now
            while !Task.isCancelled {
                next = next.advanced(by: .seconds(1))
                do {
                    try await clock.sleep(until: next, tolerance: .milliseconds(100))
                } catch {
                    return
                }
                self?.tick()
            }
        }
    }

    /// The visible microphone meter is read ten times a second while recording. The slower clock watches for audio stalls.
    private func startMeter() {
        guard meter == nil, controls.isShowing, let session, session.plan.choices.recordsMicrophone, session.recorder.state == .recording else { return }
        _ = session.recorder.takeMicrophoneLevel()
        meterLease = ActiveResources.shared.acquire(.timer)
        meter = Task { [weak self, recorder = session.recorder] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(100), tolerance: .milliseconds(20))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                controls.update(microphoneLevel: recorder.takeMicrophoneLevel() ?? 0)
            }
        }
    }

    private func stopMeter() {
        meter?.cancel()
        meter = nil
        meterLease = nil
        controls.update(microphoneLevel: 0)
    }

    /// Shows a visible notice, logs, and announces when the microphone or system audio stops arriving, once per stall,
    /// and clears the warning when sound resumes. Pausing clears both, and resuming counts the seconds again.
    private func watchSound(of recorder: ScreenRecorder) {
        let microphone = recorder.isMicrophoneStalled
        if microphone != microphoneStalled { updateMicrophoneStall(microphone, recording: recorder.state == .recording) }
        let system = recorder.isSystemAudioStalled
        guard system != systemAudioStalled else { return }
        systemAudioStalled = system
        if system {
            noteInterruptedInput()
            Log.recording.notice("The Mac's sound stopped arriving")
            notice.show(String(localized: "System audio stopped arriving."), near: NSEvent.mouseLocation)
        } else if recorder.state == .recording {
            Log.recording.notice("The Mac's sound is arriving again")
        }
    }

    private func updateMicrophoneStall(_ stalled: Bool, recording: Bool) {
        microphoneStalled = stalled
        controls.update(microphoneStalled: stalled)
        if stalled {
            noteInterruptedInput()
            Log.recording.error("The microphone stopped sending sound")
            notice.show(String(localized: "The microphone stopped sending sound. It may have been disconnected."), near: NSEvent.mouseLocation)
        } else if recording {
            Log.recording.notice("The microphone is sending sound again")
        }
    }

    private func noteInterruptedInput() {
        guard var current = session, !current.plan.inputInterrupted else { return }
        current.plan.inputInterrupted = true
        phase = .recording(current)
    }

    private func tick() {
        guard let session else { return }
        if session.camera != nil, syncCameraBubbleCorner(for: session.plan, recorded: session.source.frame) {
            checkpointTelemetry()
        }
        let elapsed = session.recorder.elapsed
        let paused = session.recorder.state == .paused
        watchSoundIfNeeded(in: session, paused: paused)
        controls.update(elapsed: elapsed, paused: paused)
        let targetBytes = session.plan.choices.targetSizeBytes
        if targetBytes > 0 {
            let fileBytes = (try? session.draft.movieURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            controls.update(fileBytes: fileBytes, targetBytes: targetBytes)
            if !paused, session.plan.choices.stopsAtTargetSize,
               fileBytes >= RecordingSizeTarget.autoStopThresholdBytes(forTargetBytes: targetBytes) {
                Log.recording.notice("Recording reached target size limit at \(RecordingControlBar.format(elapsed), privacy: .public): \(fileBytes, privacy: .public) / \(targetBytes, privacy: .public) bytes")
                stop(interruption: .reachedSizeLimit(stoppedAt: elapsed, targetBytes: targetBytes))
                return
            }
        }
        report(.recording(time: RecordingControlBar.format(elapsed), paused: paused))
        tickCount += 1
        let recorder = session.recorder
        Task { await recorder.checkWriterHealth() }
        if !paused, tickCount.isMultiple(of: 2) {
            checkpointTelemetry()
        }
        if !paused, tickCount.isMultiple(of: 5),
           case .insufficient(let available, let required) = drafts.checkDiskSpace(requiring: RecordingDrafts.minimumFreeBytesWhileRecording) {
            Log.recording.error("Disk space ran low during recording at \(RecordingControlBar.format(elapsed), privacy: .public): \(available, privacy: .public) bytes available, \(required, privacy: .public) required")
            stop(interruption: .lowDiskSpace(stoppedAt: elapsed))
        }
    }

    private func watchSoundIfNeeded(in session: Session, paused: Bool) {
        let shouldWatch = !paused || microphoneStalled || systemAudioStalled
        guard shouldWatch else { return }
        if session.plan.choices.recordsMicrophone || session.plan.choices.recordsSystemAudio { watchSound(of: session.recorder) }
    }

    /// The part of the screen a plan records, in global points: the area, the window's frame, the display.
    static func area(of plan: Plan, recorded: CGRect? = nil) -> CGRect {
        switch plan.target {
        case .area(let rect): recorded ?? rect
        case .window(let window): window.frame
        case .display: plan.display.frame
        }
    }

    static let blankThumbnail: CGImage = {
        let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        return context.makeImage()!
    }()
}

private extension ScreenCapturer.RecordingSource {
    var trackingSource: WindowTrackingSource {
        .init(windowFrame: windowFrame, displayFrame: windowDisplayFrame)
    }
}

extension SettingsStore {
    var recordingFramesPerSecond: Int {
        ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : recordingFrameRate
    }
}
