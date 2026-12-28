import AppKit
import Foundation
import Observation
import OMSCore
import OMSLive

/// The window is the only owner of live capture. No inputs, outputs, observers or timers are created at app launch.
@MainActor @Observable
final class LiveStudioModel {
    enum Work: Hashable { case video, computer, microphone, recording, streaming, camera, key }
    enum Notice: CaseIterable { case stream, recording, credential, desk }
    private(set) var desk: LiveDesk
    private(set) var titles: [UUID: String] = [:]
    private(set) var enabledAudio: Set<LiveAudioInput> = []
    private(set) var channels = Dictionary(uniqueKeysWithValues: LiveAudioInput.allCases.map { ($0, LiveChannel()) })
    private(set) var choices: [LiveInputChoice] = []
    private(set) var work: [Work: Task<Void, Never>] = [:]
    var closing = false
    var recording = false
    var streamSession: LiveStreamSession?
    var streamReport: LiveStreamReport? {
        didSet {
            let summary = streamReport.map(LiveStreamSummary.init)
            if streamSummary != summary { streamSummary = summary }
        }
    }
    private(set) var streamSummary: LiveStreamSummary?
    var sendingCamera = false
    var savedFile: URL?
    @ObservationIgnored private(set) var monitor = LiveMonitor()
    private(set) var videoStatus = LiveVideoStatus(LiveMonitor())
    private(set) var streamStatus = LiveStreamStatus(LiveMonitor())
    private(set) var renderedPreview: LiveFrame?
    private var renderedProgram: LiveFrame?
    private(set) var movieSeconds = 0
    private(set) var movieDrops = 0
    private(set) var master = LiveMeter()
    private(set) var levels: [LiveAudioInput: LiveMeter] = [:]
    var installedCamera = false
    private(set) var transitioning = false
    var selectedLayer: UUID?
    var seconds = 0.5
    var notices: [Notice: String] = [:]
    var notice: String? { Notice.allCases.lazy.compactMap { self.notices[$0] }.first }
    var showChoices = false
    private(set) var reconnectable: Set<LiveAudioInput> = []
    @ObservationIgnored var recordingFinish: Task<Bool, Never>?
    @ObservationIgnored var lastRecordingFailed = false
    @ObservationIgnored var failedMovieFolder: URL?

    @ObservationIgnored let hub: LiveInputHub
    @ObservationIgnored let camera: LiveVirtualCamera
    @ObservationIgnored let engine: LiveEngine
    @ObservationIgnored let secrets: any SecretStore
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored var polling: Task<Void, Never>?
    @ObservationIgnored private var unsavedLayerAdjustment = false
    @ObservationIgnored private(set) var libraryReadable = true
    @ObservationIgnored var movieURL: URL?
    @ObservationIgnored var shutdownTask: Task<Bool, Never>?
    @ObservationIgnored var keyWrites: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored var failedKeyProfile: UUID?

    static let defaultsKey = "LiveProductionLibrary.v1"
    static let credentialField = "live.stream"

    init(defaults: UserDefaults = .standard,
         secrets: any SecretStore = KeychainSecretStore(service: "OhMyShot Live (\(Bundle.main.bundleIdentifier ?? "local"))")) {
        self.defaults = defaults
        self.secrets = secrets
        let hub = LiveInputHub()
        let camera = LiveVirtualCamera()
        self.hub = hub
        self.camera = camera
        engine = LiveEngine(frames: { hub.frames(for: $0) }, sendToCamera: { camera.send($0) })
        installedCamera = camera.isInstalled
        let library = defaults.data(forKey: Self.defaultsKey)
        let restored = library.flatMap { try? JSONDecoder().decode(LiveLibrary.self, from: $0) }.flatMap(LiveDesk.init)
        let fallback = LiveLibrary(scene: LiveScene(name: String(localized: "Scene 1")),
                                   profile: LiveProfile(name: String(localized: "Local recording")))
        desk = restored ?? LiveDesk(library: fallback)!
        selectedLayer = desk.preview.layers.last?.id
        if library != nil && restored == nil {
            libraryReadable = false
            notices[.desk] = String(localized: "Saved layouts couldn’t be read. Changes in this window won’t replace them.")
        }
        hub.onFailure = { [weak self] id in
            guard let self else { return }
            titles.removeValue(forKey: id)
            if streamSession?.approval.sources.contains(id) == true { recheckPendingStream() }
            updateEngine()
            notices[.desk] = String(localized: "A source stopped. Select it again to restore its picture.")
        }
        hub.onAudioFailure = { [weak self] input in
            guard let self else { return }
            if audioLocked && !closing { reconnectable.insert(input) }
            disconnectAudio(input)
            recheckPendingStream()
            notices[.desk] = String(localized: "An audio source stopped. Check its permission and device.")
        }
    }

    var active: Bool { recording || streaming || sendingCamera }
    var isSendingStreamVideo: Bool {
        guard let session = streamSession, session.stage == .attached else { return false }
        return streamStatus.streamAttemptID == session.attempt.id && streamStatus.isSendingVideo
    }
    var hasActivePictureOutput: Bool { recording || sendingCamera || isSendingStreamVideo }
    var audioLocked: Bool { recording || streamSession != nil || work[.recording] != nil || closing }
    var locked: Bool { audioLocked || sendingCamera || work[.camera] != nil || work[.key] != nil }
    /// A new scene label must never appear on an old frame. Block the take until this exact preview has
    /// rendered and new inputs have delivered a first picture. Cutting to intentional black remains possible.
    private var previewIsCurrent: Bool {
        videoStatus.hasPreview && videoStatus.previewScene == desk.preview
            && videoStatus.format == desk.profile.format && pictureIsCurrent(desk.preview)
    }

    private var programIsCurrent: Bool {
        guard videoStatus.hasProgram, let current = desk.program.current, videoStatus.programScene == current,
              videoStatus.format == desk.profile.format, pictureIsCurrent(current) else { return false }
        // A direct Cut can interrupt a dissolve to the very same target. Its
        // last mixed frame is no longer the picture the operator selected.
        if let previous = videoStatus.programPreviousScene {
            guard previous == desk.program.previous, pictureIsCurrent(previous) else { return false }
        }
        return true
    }

    var previewFrame: LiveFrame? { previewIsCurrent ? renderedPreview : nil }
    var programFrame: LiveFrame? { programIsCurrent ? renderedProgram : nil }

    /// A failed lease can be reported before the next render. Do not show its old picture for approval.
    private func pictureIsCurrent(_ scene: LiveScene) -> Bool {
        scene.layers.allSatisfy {
            !$0.visible || $0.opacity <= 0 || !videoStatus.shownSources.contains($0.sourceID) || titles[$0.sourceID] != nil
        }
    }

    var canTake: Bool {
        guard !closing, !awaitingFirstVideo, work[.video] == nil else { return false }
        let visible = desk.preview.layers.lazy.filter { $0.visible && $0.opacity > 0 }
        guard !visible.isEmpty else { return true }
        guard previewIsCurrent else { return false }
        for layer in visible {
            if titles[layer.sourceID] != nil && !videoStatus.shownSources.contains(layer.sourceID) { return false }
        }
        return true
    }

    /// A local movie or camera can keep running while the operator adds a destination.
    /// The canvas and codec remain fixed until the last output stops.
    func acceptsProfile(_ profile: LiveProfile) -> Bool {
        guard desk.accepts(profile), canEditServer else { return false }
        return !locked || (profile.id == desk.profile.id && profile.name == desk.profile.name && profile.format == desk.profile.format)
    }

    var canEditServer: Bool { !closing && streamSession == nil && work[.key] == nil }

    func saveProfile(_ profile: LiveProfile) {
        guard acceptsProfile(profile) else { return }
        edit { $0.saveProfile(profile) }
    }

    var canStart: Bool {
        guard !closing, !transitioning, videoStatus.programPreviousScene == nil, work[.key] == nil, programIsCurrent,
              let scene = desk.program.current else { return false }
        return scene.layers.contains {
            $0.visible && $0.opacity > 0 && titles[$0.sourceID] != nil && videoStatus.shownSources.contains($0.sourceID)
        }
    }

    func perform(_ action: Work, _ body: @escaping @MainActor () async throws -> Void, failure: String) {
        guard work[action] == nil, !closing else { return }
        let scope: Notice = action == .recording ? .recording : (action == .key ? .credential : .desk)
        if scope != .desk { notices[scope] = nil }
        if scope == .credential { failedKeyProfile = nil }
        work[action] = Task { [self] in
            defer {
                work.removeValue(forKey: action)
                if !audioLocked { reconnectable.removeAll() }
            }
            do { try Task.checkCancellation(); try await body() }
            catch LiveCameraError.restartRequired {
                notices[scope] = String(localized: "Restart your Mac to finish changing the camera extension.")
            } catch { if !closing { notices[scope] = failure } }
        }
    }

    /// A canceled key read can finish after a newer streaming task has started.
    func setStreamWork(_ task: Task<Void, Never>?, for session: LiveStreamSession) {
        guard streamSession === session else { return }
        work[.streaming] = task
    }

    func edit(adjusting: Bool = false, _ change: (inout LiveDesk) -> Void) {
        guard !closing else { return }
        let prior = desk.library
        change(&desk)
        if prior != desk.library {
            if adjusting { unsavedLayerAdjustment = true }
            else { saveLibrary() }
        }
        if !desk.preview.layers.contains(where: { $0.id == selectedLayer }) {
            selectedLayer = desk.preview.layers.last?.id
        }
        updateEngine()
    }

    /// A slider updates the picture immediately. Serialize the library once when the
    /// gesture ends, including when the sheet or the entire desk closes mid-drag.
    func finishLayerAdjustments() {
        if unsavedLayerAdjustment { saveLibrary() }
    }

    private func saveLibrary() {
        unsavedLayerAdjustment = false
        guard libraryReadable else { return }
        do { defaults.set(try JSONEncoder().encode(desk.library), forKey: Self.defaultsKey) }
        catch {
            libraryReadable = false
            notices[.desk] = String(localized: "Couldn’t save the layouts on this Mac.")
        }
    }

    /// Keychain work can outlive a close request. Complete the requested deletion by identity.
    func removeProfileAfterKeyDeletion(_ id: UUID) {
        desk.removeProfile(id)
        saveLibrary()
        updateEngine()
    }

    private func releaseUnusedSources(_ candidates: Set<UUID>) {
        let unused = candidates.subtracting(desk.referencedSources)
        for id in unused {
            hub.stop(id)
            titles[id] = nil
        }
    }

    func updateEngine() {
        guard !closing else { return }
        let connected = Set(titles.keys)
        let candidates = connected.isEmpty ? [] : connected.subtracting(desk.referencedSources)
        hub.update(format: desk.profile.format)
        // Cut on the render queue before disconnecting the previous source. Recheck references
        // on main in case another edit reused an input while this update was pending.
        engine.update(preview: desk.preview, program: desk.program, format: desk.profile.format,
                      hasAudio: !enabledAudio.isEmpty, connected: connected) { [weak self] in
            guard !candidates.isEmpty else { return }
            Task { @MainActor in self?.releaseUnusedSources(candidates) }
        }
        let hasPicture = !desk.program.visibleSources(preview: desk.preview).isDisjoint(with: connected)
        let needsClock = active || !enabledAudio.isEmpty || hasPicture || desk.program.previous != nil
        if !audioLocked && !reconnectable.isEmpty { reconnectable.removeAll() }
        if needsClock && polling == nil {
            polling = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(85))
                    guard !Task.isCancelled, let self else { return }
                    refresh()
                }
            }
        } else if !needsClock {
            polling?.cancel()
            polling = nil
            applyMonitor(LiveMonitor())
            levels = [:]
            master = LiveMeter()
        }
    }

    func take(duration: Double) {
        guard canTake else { return }
        edit { $0.take(duration: duration, at: LiveEngine.now) }
        transitioning = desk.program.previous != nil
    }

    func layer(_ id: UUID, adjusting: Bool = false, change: (inout LiveLayer) -> Void) {
        var preview = desk.preview
        guard let index = preview.layers.firstIndex(where: { $0.id == id }) else { return }
        let original = preview.layers[index]
        change(&preview.layers[index])
        guard preview.layers[index] != original else { return }
        edit(adjusting: adjusting) { $0.saveScene(preview) }
    }

    func arrange(_ id: UUID, step: Int) {
        var scene = desk.preview
        guard let i = scene.layers.firstIndex(where: { $0.id == id }) else { return }
        if step == 0 { scene.layers.remove(at: i) }
        else if scene.layers.indices.contains(i + step) { scene.layers.swapAt(i, i + step) }
        edit { $0.saveScene(scene) }
    }

    func clearSensitivePreview() {
        applyMonitor(LiveMonitor())
        showChoices = false
        choices = []
        titles = [:]
        polling?.cancel()
        polling = nil
    }

    func setMonitorVisible(_ visible: Bool) {
        guard !closing else { return }
        engine.setMonitorVisible(visible)
        // A queued frame from before minimization must not appear on restore.
        applyMonitor(engine.snapshot)
    }

    func dismissChoices() { choices = [] }

    func requestChoices() {
        choices = []
        perform(.video, { [self] in
            let rows = try await hub.choices()
            guard !closing else { return }
            choices = rows
            showChoices = true
        }, failure: String(localized: "Couldn’t list sources. Check Screen Recording permission."))
    }

    func connect(title: String, replacing layer: UUID?, start: @escaping @MainActor (UUID) async throws -> Void) {
        let sceneID = desk.preview.id
        perform(.video, { [self] in
            // Never reconnect under a UUID that may still be part of the program or a dissolve.
            let id = UUID()
            do { try await start(id) } catch { hub.stop(id); throw error }
            var preview = desk.preview
            guard !closing, preview.id == sceneID else { hub.stop(id); return }
            if let layer {
                guard let index = preview.layers.firstIndex(where: { $0.id == layer }) else { hub.stop(id); return }
                preview.layers[index].sourceID = id
                selectedLayer = layer
            } else {
                var new = LiveLayer(sourceID: id)
                if !preview.layers.isEmpty { new.frame = CGRect(x: 0.64, y: 0.64, width: 0.32, height: 0.32) }
                preview.layers.append(new)
                selectedLayer = new.id
            }
            titles[id] = title
            edit { $0.saveScene(preview) }
        }, failure: String(localized: "Couldn’t open the source. Check its permission or select another source."))
    }

    func addExisting(_ id: UUID) {
        guard titles[id] != nil else { return }
        var preview = desk.preview
        let layer = LiveLayer(sourceID: id)
        preview.layers.append(layer)
        selectedLayer = layer.id
        edit { $0.saveScene(preview) }
    }

    func setAudio(_ input: LiveAudioInput, enabled: Bool) {
        guard !audioLocked || (enabled && reconnectable.contains(input) && active) else { return }
        if !enabled { disconnectAudio(input); return }
        perform(input == .computer ? .computer : .microphone, { [self] in
            try await hub.startAudio(input, mixer: engine.mixer)
            guard !closing else { hub.stopAudio(input); return }
            enabledAudio.insert(input)
            reconnectable.remove(input)
            recheckPendingStream()
            updateEngine()
        }, failure: String(localized: "Couldn’t start audio. Check the device and its privacy settings."))
    }

    private func disconnectAudio(_ input: LiveAudioInput) {
        hub.stopAudio(input)
        enabledAudio.remove(input)
        engine.mixer.reset(input)
        levels[input] = nil
        if enabledAudio.isEmpty { master = LiveMeter() }
        updateEngine()
    }

    func setChannel(_ channel: LiveChannel, for input: LiveAudioInput) {
        channels[input] = channel
        engine.mixer.set(channel, for: input)
    }

    private func applyMonitor(_ reading: LiveMonitor) {
        monitor = reading
        let video = LiveVideoStatus(reading)
        if video != videoStatus { videoStatus = video }
        let stream = LiveStreamStatus(reading)
        if stream != streamStatus { streamStatus = stream }
        if renderedPreview?.revision != reading.preview?.revision { renderedPreview = reading.preview }
        if renderedProgram?.revision != reading.program?.revision { renderedProgram = reading.program }
        let seconds = Int(max(0, reading.movieDuration))
        if movieSeconds != seconds { movieSeconds = seconds }
        if movieDrops != reading.movieDrops { movieDrops = reading.movieDrops }
    }

    private func refresh() {
        applyMonitor(engine.snapshot)
        if !enabledAudio.isEmpty {
            let mixed = engine.mixer.masterMeter
            if master != mixed { master = mixed }
            for input in enabledAudio {
                let level = engine.mixer.meter(input)
                if levels[input] != level { levels[input] = level }
            }
        }
        // The render queue can still be presenting the last mixed frame when
        // the wall clock expires. Keep its sources until the picture catches up.
        if transitioning && desk.program.progress(at: LiveEngine.now) >= 1
            && (videoStatus.programPreviousScene == nil || !videoStatus.hasProgram) {
            transitioning = false
            edit { $0.settle(at: LiveEngine.now) }
        }
        if monitor.renderingFailed && active {
            stopOutputs()
            notices[.desk] = String(localized: "Output stopped because the picture couldn’t be rendered.")
            return
        }
        if recording && monitor.movieFailed { endRecording() }
        refreshStream(monitor)
    }
}
