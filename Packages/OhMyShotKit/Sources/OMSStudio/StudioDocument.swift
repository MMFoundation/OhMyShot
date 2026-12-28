import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import Darwin
import Foundation
import Observation
import OMSProcessSupport
import OSLog

/// A Studio recording open in the Studio window: the recording, what the pointer did, and the project being
/// set, with the composition the preview plays, made again shortly after each change.
@Observable
public final class StudioDocument {
    public enum SaveState: Equatable, Sendable {
        case saved, pending, saving
        case failed(String)
    }

    public enum PreviewState: Equatable, Sendable {
        case preparing, ready, updating
        case failed(String)
    }

    public let source: URL
    public let telemetry: StudioTelemetry
    /// The recording's length in seconds, and its size in pixels.
    public let duration: Double
    public let recordingSize: CGSize
    /// The recording's file size in bytes; 0 when it can't be read.
    public let sourceByteCount: Int
    /// Where the project is kept: its settings are saved here after each change.
    public let folder: URL
    /// The camera's movie, recorded beside the recording; nil when none was.
    public let cameraMovie: URL?
    /// The recording's sounds kept apart, each in a file of its own; empty when they weren't, and the recording's own
    /// sound plays as one.
    let soundFiles: [(sound: StudioSound, url: URL)]

    public var project: StudioProject {
        didSet {
            guard project != oldValue else { return }
            registerUndo(back: oldValue)
            projectChanged(from: oldValue)
        }
    }

    /// Gives the undo manager every change to the project is registered with: the window's, asked each
    /// time, since a hosted window's can be put in place after the window is made.
    @ObservationIgnored public var undoManagerProvider: (() -> UndoManager?)?

    @_spi(StudioUI) public var undoManager: UndoManager? {
        undoManagerProvider?()
    }

    /// What is chosen on the timeline. One thing is chosen at a time, a zoom, a cut, a stretch of the camera's
    /// layout, or a stretch to cut: choosing one lets go of the others, so Delete takes away what is shown as
    /// chosen. The properties below only read it: written through them, letting go of a zoom (nil) right after
    /// choosing a cut did nothing, which read as though it did.
    public var selection: StudioSelection = .none {
        didSet {
            if selectionUnavailableInClipMode { selection = .none }
        }
    }

    private var selectionUnavailableInClipMode: Bool {
        switch selection {
        case .range, .speed, .cut, .freezeFrame: isMultiClip
        default: false
        }
    }

    /// The zoom chosen on the timeline, by its identifier.
    public var selectedZoom: UUID? {
        if case .zoom(let id) = selection { id } else { nil }
    }
    public var selectedRedaction: UUID? {
        if case .redaction(let id) = selection { id } else { nil }
    }
    /// The text overlay / title chosen on the timeline, by its identifier.
    public var selectedTextOverlay: UUID? {
        if case .textOverlay(let id) = selection { id } else { nil }
    }
    /// The explicit timeline clip chosen in multi-clip mode, by its identifier.
    public var selectedClip: UUID? {
        if case .clip(let id) = selection { id } else { nil }
    }
    /// The freeze frame chosen on the timeline, by its identifier.
    public var selectedFreezeFrame: UUID? {
        if case .freezeFrame(let id) = selection { id } else { nil }
    }
    /// The cut chosen on the timeline, by its start.
    public var selectedCut: Double? {
        if case .cut(let start) = selection { start } else { nil }
    }
    /// The stretch of the camera's layout chosen on the timeline, by its identifier.
    public var selectedSegment: UUID? {
        if case .cameraSegment(let id) = selection { id } else { nil }
    }
    /// The stretch of the recording chosen to cut.
    public var selectedRange: ClosedRange<Double>? {
        if case .range(let range) = selection { range } else { nil }
    }
    /// The stretch played faster or slower chosen on the timeline, by its start.
    public var selectedSpeed: Double? {
        if case .speed(let start) = selection { start } else { nil }
    }
    /// The movie the preview plays now; nil until it is first made.
    public private(set) var composition: StudioComposition?
    public private(set) var previewState: PreviewState = .preparing
    public var compositionFailed: Bool {
        if case .failed = previewState { true } else { false }
    }
    public private(set) var saveState: SaveState = .saved
    public var hasPendingSave: Bool { savedRevision < projectRevision }
    /// Counts the compositions made, so the window knows to play the newest.
    public private(set) var compositionGeneration = 0
    /// Normalized peak amplitude bins (`0...1`) for the timeline audio waveform silhouette.
    public private(set) var waveform: [Float] = []
    /// Playhead in recording seconds, or movie seconds for an explicit clip timeline.
    public var time: Double = 0
    public var isPlaying = false
    /// Whether the project changed since it was last exported.
    public private(set) var hasUnexportedChanges = true
    /// The picture last chosen for the background, while the project is open: offered again after another
    /// background was chosen.
    public private(set) var lastPicture: String?

    /// Headless callers own the save transaction and must leave other editors' assets alone.
    @ObservationIgnored private let managesProjectFiles: Bool
    @ObservationIgnored private let background: @Sendable (String, CGSize) -> CGImage?
    @ObservationIgnored private var rebuild: Task<Void, Never>?
    @ObservationIgnored private var waveformTask: Task<Void, Never>?
    /// How many times the composition was made, so a slower, older one never replaces a newer one.
    @ObservationIgnored private var generation = 0
    /// While a slider or a zoom is dragged (non-nil), its changes are taken back as one: only the first
    /// registers, and this says whether it has.
    @ObservationIgnored private var continuousRegistered: Bool?
    /// When a change without a name was last registered: quick ones in a row (a color picked in the
    /// picker, a slider nudged with the keyboard) are taken back together.
    @ObservationIgnored private var lastUnnamedChange: Date?
    @ObservationIgnored private var namingChange = false
    /// The preview's size in pixels, once it is known, and the longest side the newest preview was asked to
    /// be filmed at.
    @ObservationIgnored private var previewPixels: CGSize?
    @ObservationIgnored private var previewSide: Double?
    @ObservationIgnored private var projectWriter = StudioProjectWriter()
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var projectRevision = 0
    /// A round trip through Undo is a new revision even if the values match.
    @_spi(StudioUI) public var editRevision: Int { projectRevision }
    @ObservationIgnored private var savedRevision = -1
    @ObservationIgnored private var previewBuild: Task<StudioComposition, Error>?
    @ObservationIgnored private var cachedMotion: (key: StudioMotionKey, track: StudioTrack)?
    /// Where the person is in the camera's frames, for the preview's Blur and Cutout backgrounds: one for every
    /// composition the preview makes, as it depends only on the camera's frames; made when first needed.
    @ObservationIgnored private var previewMatte: StudioCameraMatte?
    public private(set) var hadCameraMatteFallback = false
    /// The background pictures' tiles for the inspector, read once each, and the Blurred recording's.
    @ObservationIgnored private var pictureThumbnails: [String: CGImage] = [:]
    @ObservationIgnored private var blurredThumbnail: CGImage?
    @ObservationIgnored private(set) var motionBuildCount = 0
    /// Tests can control completion order without requiring a media decoder or wall-clock delays.
    @ObservationIgnored var compositionLoader: (@Sendable (StudioProject, Double) async throws -> StudioComposition)?
    @ObservationIgnored var videoClipImporter: (@Sendable (URL, URL) async throws -> Double)?

    /// - Parameter background: paints a built-in gradient, by name, at a size in pixels.
    public init(
        source: URL, telemetry: StudioTelemetry, project: StudioProject, duration: Double, recordingSize: CGSize, folder: URL,
        hasBeenExported: Bool, managesProjectFiles: Bool = true, background: @escaping @Sendable (String, CGSize) -> CGImage?
    ) {
        self.source = source
        self.managesProjectFiles = managesProjectFiles
        self.telemetry = telemetry
        var opened = project.opened(for: telemetry, duration: duration)
        // A background picture gone from the folder gives way to the default gradient in the project itself, so the
        // movie made with the picture is made again, and choosing the picture again is a change.
        var pictureGone = false
        if case .picture(let name) = opened.background,
           !FileManager.default.fileExists(atPath: StudioBackgroundPicture.url(named: name, in: folder).path(percentEncoded: false)) {
            opened.background = .gradient(Self.missingPictureGradient)
            pictureGone = true
        }
        self.project = opened
        self.duration = duration
        self.recordingSize = recordingSize
        sourceByteCount = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        self.folder = folder
        self.background = background
        let camera = folder.appending(path: StudioFiles.camera)
        cameraMovie = telemetry.camera != nil && FileManager.default.fileExists(atPath: camera.path(percentEncoded: false)) ? camera : nil
        soundFiles = StudioSound.files(in: folder)
        hasUnexportedChanges = !hasBeenExported || pictureGone || opened.requiresRedactionReview
            || project.redactions.contains { $0.binding == nil }
        // Pictures chosen for the background the last time it was open and since put aside can't be taken back
        // with Undo any more: only the one in use stays, with any the project as saved names, in a form this
        // version may not read. Opened on defaults because the project couldn't be read, every picture stays.
        if case .picture(let name) = self.project.background { lastPicture = name }
        if managesProjectFiles, let saved = try? Data(contentsOf: folder.appending(path: StudioFiles.project)) {
            let text = String(decoding: saved, as: UTF8.self)
            let kept = lastPicture
            StudioBackgroundPicture.removeUnused(in: folder) { $0 == kept || text.contains($0) }
        }
        if self.project == project, FileManager.default.fileExists(atPath: folder.appending(path: StudioFiles.project).path) {
            savedRevision = 0
        } else {
            saveState = .pending
        }
    }

    deinit {
        pendingSave?.cancel()
        rebuild?.cancel()
        previewBuild?.cancel()
        waveformTask?.cancel()
    }

    /// Extracts normalized peak amplitude bins for the timeline waveform silhouette off the main actor.
    public func loadWaveform() {
        waveformTask?.cancel()
        let urls = soundFiles.isEmpty ? [source] : soundFiles.map(\.url)
        let totalDuration = duration
        waveformTask = Task { [weak self] in
            let peaks = await StudioWaveform.extract(from: urls, binCount: 200, duration: totalDuration)
            guard !Task.isCancelled, let self else { return }
            self.waveform = peaks
        }
    }

    /// Whether a camera was recorded beside the recording, so it can be shown.
    public var hasCamera: Bool {
        cameraMovie != nil
    }

    /// The telemetry the movie is drawn from: the camera's too, only while its movie is there. Without it the
    /// movie holds the recording alone, however the project lays the camera out (a Side by side movie
    /// wouldn't leave an empty picture beside the recording). The telemetry itself keeps the camera, for
    /// `cameraFailed` to say so.
    var drawnTelemetry: StudioTelemetry {
        var drawn = telemetry
        if cameraMovie == nil { drawn.camera = nil }
        return drawn
    }

    /// Where everything goes in the movie as the project is now, no larger than `largestSide` (or the project's
    /// export limit when nil).
    @_spi(StudioUI) public func movieLayout(largestSide: Double? = nil) -> StudioRenderer.Layout {
        StudioRenderer.layout(
            recordingSize: recordingSize, project: project, hasCamera: hasCamera,
            largestSide: largestSide ?? project.resolvedOutputMaxSide
        )
    }

    /// Whether the camera showed while recording but couldn't be recorded, or its movie is gone since.
    public var cameraFailed: Bool {
        !hasCamera && (telemetry.cameraFailed == true || telemetry.camera != nil)
    }

    /// The sounds the movie can play, each set on its own; empty for a recording without sound, or before the
    /// preview is first made.
    public var sounds: [StudioSound] {
        composition?.sounds ?? []
    }

    /// Mutes `sound`, or plays it again, as one step that Undo names.
    public func setMuted(_ muted: Bool, _ sound: StudioSound) {
        change(named: muted ? String(localized: "Mute", bundle: .module) : String(localized: "Unmute", bundle: .module)) {
            project.audio[sound].isMuted = muted
        }
    }

    /// Mutes or unmutes all audio via the master level as one named Undo step.
    public func setMasterMuted(_ muted: Bool) {
        guard project.audio.master.isMuted != muted else { return }
        change(named: muted ? String(localized: "Mute Audio", bundle: .module) : String(localized: "Unmute Audio", bundle: .module)) {
            project.audio.master.isMuted = muted
        }
    }

    public func setAudioFadeIn(_ seconds: Double) {
        let clamped = StudioProject.Audio.clampedFade(seconds)
        guard project.audio.fadeIn != clamped else { return }
        project.audio.fadeIn = clamped
    }

    public func setAudioFadeOut(_ seconds: Double) {
        let clamped = StudioProject.Audio.clampedFade(seconds)
        guard project.audio.fadeOut != clamped else { return }
        project.audio.fadeOut = clamped
    }

    /// Whether displayable keys (excluding unrecorded typing placeholders under Shortcuts only) were written down
    /// while recording, so they can be shown.
    public var hasKeys: Bool {
        telemetry.keys.contains { $0.keyCode != StudioTelemetry.Key.unrecordedKeyCode }
    }

    /// Makes the preview's composition again from the project as it is now; the newest one asked for wins.
    /// The preview is filmed no larger than it shows, which keeps the frames played ahead small: at the
    /// export's 4K, a full-screen recording held some 400 MB of them while it played.
    public func makeComposition() async {
        rebuild?.cancel()
        rebuild = nil
        await buildPreview()
    }

    private func buildPreview() async {
        generation += 1
        let mine = generation
        previewBuild?.cancel()
        let side = previewLargestSide()
        previewSide = side
        previewState = composition == nil ? .preparing : .updating
        let snapshot = project
        if snapshot.camera.background != .original, previewMatte == nil { previewMatte = makeMatte(.preview) }
        let matte = snapshot.camera.background == .original ? nil : previewMatte
        let task = Task { try await composition(project: snapshot, largestSide: side, cameraMatte: matte) }
        previewBuild = task
        do {
            let made = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard mine == generation, !Task.isCancelled else { return }
            composition = made
            previewState = .ready
            compositionGeneration += 1
        } catch {
            guard mine == generation, !(error is CancellationError), !Task.isCancelled else { return }
            Log.studio.error("Making the Studio composition failed: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
            previewState = .failed(error.localizedDescription)
        }
        if mine == generation { previewBuild = nil }
    }

    /// The composition the export writes: the project as it is now, at the movie's export resolution, the person in the
    /// camera found with Vision's accurate matte.
    public func makeExportComposition(project snapshot: StudioProject? = nil) async throws -> StudioComposition {
        try Task.checkCancellation()
        let exported = snapshot ?? project
        guard !exported.requiresRedactionReview, !project.requiresRedactionReview else { throw StudioRedactionReviewRequired() }
        if managesProjectFiles, exported.migratedRedactions == true, hasPendingSave { try await flushSave() }
        guard !project.requiresRedactionReview else { throw StudioRedactionReviewRequired() }
        let matte = exported.camera.background == .original ? nil : makeMatte(.export)
        return try await composition(project: exported, largestSide: exported.resolvedOutputMaxSide, cameraMatte: matte)
    }

    private func makeMatte(_ quality: StudioCameraMatte.Quality) -> StudioCameraMatte {
        StudioCameraMatte(quality: quality, onFallback: { [weak self] in
            Task { @MainActor in self?.hadCameraMatteFallback = true }
        })
    }

    @_spi(StudioUI) public func previewFailed(_ message: String) {
        isPlaying = false
        previewState = .failed(message)
    }

    /// Releases preview work on close. An export has its own snapshot and task and is not cancelled here.
    @_spi(StudioUI) public func releasePreview() {
        generation += 1
        rebuild?.cancel()
        previewBuild?.cancel()
        waveformTask?.cancel()
        rebuild = nil
        previewBuild = nil
        waveformTask = nil
        composition = nil
        cachedMotion = nil
        previewMatte = nil
    }

    #if DEBUG
    public func releaseDiagnosticPreview() { releasePreview() }
    #endif

    /// Tells the document how large the preview is, in pixels; the preview is filmed again when that asks
    /// for a different size.
    public func setPreviewSize(_ pixels: CGSize) {
        guard pixels.width > 0, pixels.height > 0, pixels != previewPixels else { return }
        previewPixels = pixels
        // Before the first composition is asked for, it is made at this size anyway.
        guard let previewSide, previewLargestSide() != previewSide else { return }
        scheduleComposition()
    }

    private func composition(project: StudioProject, largestSide: Double, cameraMatte: StudioCameraMatte?) async throws -> StudioComposition {
        try Task.checkCancellation()
        guard StudioProject.normalizedClips(project.clips, primaryDuration: duration) != nil else { throw StudioError.noVideo }
        if let compositionLoader { return try await compositionLoader(project, largestSide) }
        let telemetry = drawnTelemetry
        let track = try await preparedMotion(for: project)
        try Task.checkCancellation()
        // The user's accent, as the rings shown while recording take it.
        let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB)
        let ringColor = accent.map { StudioRenderer.RingColor(red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent) } ?? .systemBlue
        return try await Self.assemble(
            project: project, telemetry: telemetry, duration: duration, recordingSize: recordingSize,
            largestSide: largestSide, track: track, source: source, cameraMovie: cameraMovie, folder: folder, soundFiles: soundFiles,
            background: background, ringColor: ringColor, cameraMatte: cameraMatte
        )
    }

    /// A single completed motion track per document. Export and preview share its immutable frame storage;
    /// a cancelled preview never owns or cancels the export's work.
    func preparedMotion(for project: StudioProject) async throws -> StudioTrack {
        try Task.checkCancellation()
        let key = StudioMotionKey(project)
        if let cachedMotion, cachedMotion.key == key { return cachedMotion.track }
        let track = try await StudioTrack.make(telemetry: telemetry, project: project, duration: duration)
        try Task.checkCancellation()
        motionBuildCount += 1
        if key == StudioMotionKey(self.project) { cachedMotion = (key, track) }
        return track
    }

    @concurrent
    private static func assemble(
        project: StudioProject, telemetry: StudioTelemetry, duration: Double, recordingSize: CGSize,
        largestSide: Double, track: StudioTrack, source: URL, cameraMovie: URL?, folder: URL, soundFiles: [(sound: StudioSound, url: URL)],
        background: @Sendable (String, CGSize) -> CGImage?, ringColor: StudioRenderer.RingColor, cameraMatte: StudioCameraMatte?
    ) async throws -> StudioComposition {
        try Task.checkCancellation()
        // Worked out once, for the background painted at the movie's size and for the renderer. `telemetry` is the
        // drawn one, with a camera exactly where there is a camera's movie, as the layout has to agree.
        let layout = StudioRenderer.layout(recordingSize: recordingSize, project: project, hasCamera: cameraMovie != nil, largestSide: largestSide)
        let picture: CGImage? = switch project.background {
        case .gradient(let name): background(name, layout.canvas)
        // Read no larger than the movie shows it; gone from the folder, the default gradient stands in.
        case .picture(let name):
            StudioBackgroundPicture.image(named: name, in: folder, covering: layout.canvas) ?? background(Self.missingPictureGradient, layout.canvas)
        case .color, .blur: nil
        }
        try Task.checkCancellation()
        let renderer = StudioRenderer(
            telemetry: telemetry, project: project, duration: duration, recordingSize: recordingSize, background: picture,
            layout: layout, ringColor: ringColor, preparedTrack: track, cameraMatte: cameraMatte
        )
        try Task.checkCancellation()
        let camera = cameraMovie.map { StudioComposition.CameraSource(asset: AVURLAsset(url: $0), start: telemetry.camera?.start ?? 0) }
        let sounds = soundFiles.map { StudioComposition.SoundSource(sound: $0.sound, asset: AVURLAsset(url: $0.url)) }
        return try await StudioComposition.make(
            source: AVURLAsset(url: source), renderer: renderer, cuts: project.cuts, speeds: project.speeds,
            camera: camera, sounds: sounds, clips: project.clips, freezeFrames: project.freezeFrames, mediaFolder: folder
        )
    }

    /// The gradient a background picture that has gone from the project's folder gives way to: the default one.
    nonisolated static let missingPictureGradient = "sky"

    /// The longest side the preview needs: the movie fitted in the preview's pixels, in steps of 128 so a
    /// small change of the window's size films nothing again, between 640 and the export's.
    private func previewLargestSide() -> Double {
        let cap = max(640, project.resolvedOutputMaxSide)
        guard let pixels = previewPixels else { return min(1920, cap) }
        let full = movieLayout().canvas
        guard full.width > 0, full.height > 0 else { return min(1920, cap) }
        let fit = min(pixels.width / full.width, pixels.height / full.height)
        let side = max(full.width, full.height) * fit
        return min(max((side / 128).rounded(.up) * 128, 640), cap)
    }

    // MARK: Editing

    func refreshAutomaticZooms(in changed: inout StudioProject) {
        // Hand-placed zooms take priority and keep automatic spans on either side apart.
        let hand = changed.zooms.filter { !$0.isAutomatic }
        var zooms = hand
        if changed.automaticZooms {
            zooms += AutoZoom.zooms(for: telemetry, duration: duration, around: hand, crop: changed.crop, options: changed.autoZoomOptions)
                .filter { auto in !hand.contains { $0.start < auto.end && auto.start < $0.end } }
        }
        changed.zooms = zooms.sorted { $0.start < $1.start }
    }

    /// Zooms on the clicks and the typing, or none of them: placed again from what happened, keeping the
    /// zooms placed or changed by hand.
    public func setAutomaticZooms(_ on: Bool) {
        var changed = project
        changed.automaticZooms = on
        refreshAutomaticZooms(in: &changed)
        change(named: on ? String(localized: "Zoom on Clicks", bundle: .module) : String(localized: "No Zoom on Clicks", bundle: .module)) {
            project = changed
        }
    }

    /// Updates automatic click-to-zoom target scale (`1.2...10.0`) and refreshes automatic zooms when enabled.
    public func setClickZoomScale(_ scale: Double) {
        let clamped = StudioProject.clampedZoomScale(scale)
        guard abs(project.clickZoomScale - clamped) > 1e-6 else { return }
        var changed = project
        changed.clickZoomScale = clamped
        if changed.automaticZooms { refreshAutomaticZooms(in: &changed) }
        change(named: String(localized: "Click Zoom Level", bundle: .module)) {
            project = changed
        }
    }

    /// Toggles whether single clicks (in addition to multi-click bursts) trigger automatic click-to-zoom.
    public func setZoomsOnSingleClick(_ on: Bool) {
        guard project.zoomsOnSingleClick != on else { return }
        var changed = project
        changed.zoomsOnSingleClick = on
        if changed.automaticZooms { refreshAutomaticZooms(in: &changed) }
        change(named: String(localized: "Single-Click Zoom", bundle: .module)) {
            project = changed
        }
    }

    /// Enables or disables smooth camera mouse-following across the recording.
    public func setFollowMouse(_ on: Bool) {
        guard project.followMouse != on else { return }
        change(named: on ? String(localized: "Follow Mouse", bundle: .module) : String(localized: "Stop Following Mouse", bundle: .module)) {
            project.followMouse = on
        }
    }

    /// Sets the baseline zoom level (`1.2...10.0`) used when Follow Mouse is active.
    public func setFollowZoomScale(_ scale: Double) {
        let clamped = StudioProject.clampedZoomScale(scale)
        guard abs(project.followZoomScale - clamped) > 1e-6 else { return }
        project.followZoomScale = clamped
    }

    /// Enables or disables high-clarity bicubic + luminance text sharpening when zoomed in up to 10×.
    public func setSharpTextZoom(_ on: Bool) {
        guard project.sharpTextZoom != on else { return }
        change(named: String(localized: "Sharp Text Zoom", bundle: .module)) {
            project.sharpTextZoom = on
        }
    }

    /// Whether the project's zooms already match the recording's automatic zooms.
    public var matchesAutomaticZooms: Bool {
        guard project.automaticZooms else { return false }
        let expected = automaticZooms
        guard project.zooms.count == expected.count else { return false }
        return zip(project.zooms, expected).allSatisfy { a, b in
            a.isAutomatic && a.start == b.start && a.end == b.end && a.scale == b.scale && a.target == b.target
        }
    }

    /// Replaces all zooms (manual and automatic) with the recording's automatic zooms in one undoable step.
    public func resetToAutomaticZooms() {
        var changed = project
        changed.automaticZooms = true
        changed.zooms = automaticZooms
        change(named: String(localized: "Reset to Automatic", bundle: .module)) {
            project = changed
        }
    }

    /// Removes all zooms and turns automatic zooms off in one undoable step.
    public func clearAllZooms() {
        var changed = project
        changed.automaticZooms = false
        changed.zooms = []
        change(named: String(localized: "Clear All Zooms", bundle: .module)) {
            project = changed
        }
    }

    /// Sets the video crop rectangle (normalized `0...1`, top-left origin, or `nil` for full frame) as a named
    /// Undo step (coalescing when wrapped in `beginContinuousChange()` / `endContinuousChange()`).
    public func setCrop(_ rect: CGRect?) {
        applyCrop(StudioProject.normalizedCrop(rect), named: String(localized: "Crop Video", bundle: .module))
    }

    /// Clears any active video crop back to the full recording.
    public func resetCrop() {
        applyCrop(nil, named: String(localized: "Reset Crop", bundle: .module))
    }

    private func applyCrop(_ crop: CGRect?, named name: String) {
        guard project.crop != crop else { return }
        var changed = project
        changed.crop = crop
        if changed.automaticZooms { refreshAutomaticZooms(in: &changed) }
        change(named: name) { project = changed }
    }

    /// Makes the picture at `url` the background, kept in the project's folder (read and, when it is larger than
    /// a background needs, made smaller off the main actor). Throws when it isn't a picture that can be read.
    public func choosePicture(at url: URL) async throws {
        try Task.checkCancellation()
        let files = FileManager.default
        // A content-based name may already belong to an earlier edit. Publish only after cancellation is checked.
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        defer { try? files.removeItem(at: staging) }
        let name = try await Self.keepPicture(url, in: staging)
        try Task.checkCancellation()
        let destination = StudioBackgroundPicture.url(named: name, in: folder)
        if !files.fileExists(atPath: destination.path(percentEncoded: false)) {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try files.moveItem(at: staging.appending(component: name), to: destination)
        }
        lastPicture = name
        project.background = .picture(name)
    }

    @concurrent
    private static func keepPicture(_ url: URL, in folder: URL) async throws -> String {
        try StudioBackgroundPicture.keep(url, in: folder)
    }

    /// The tile of the background picture named `name`, for the inspector; nil when it can't be read.
    public func pictureThumbnail(_ name: String) -> CGImage? {
        if let cached = pictureThumbnails[name] { return cached }
        let made = StudioBackgroundPicture.thumbnail(named: name, in: folder, longest: Self.tileSide)
        if let made { pictureThumbnails[name] = made }
        return made
    }

    /// A frame from the middle of the recording, blurred as the Blurred recording background blurs it, for its
    /// tile in the inspector, read once; nil when the recording can't be read.
    public func blurredRecordingThumbnail() async -> CGImage? {
        if let blurredThumbnail { return blurredThumbnail }
        blurredThumbnail = await Self.blurredFrame(of: source, at: duration / 2)
        return blurredThumbnail
    }

    @concurrent
    private static func blurredFrame(of source: URL, at time: Double) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.maximumSize = CGSize(width: tileSide, height: tileSide)
        generator.appliesPreferredTrackTransform = true
        guard let frame = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image else { return nil }
        let image = CIImage(cgImage: frame)
        let side = max(image.extent.width, image.extent.height)
        let blurred = image.clampedToExtent()
            .applyingGaussianBlur(sigma: side * StudioRenderer.blurStrength)
            .cropped(to: image.extent)
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(blurred, from: image.extent)
    }

    /// The longer side of a background tile's picture, in pixels: the 44 pt tile at two pixels a point.
    nonisolated static let tileSide = 88

    /// Sets how closely the movie is encoded, as one step that Undo names.
    public func setQuality(_ quality: StudioProject.Quality) {
        change(named: String(localized: "Change Quality", bundle: .module)) {
            project.quality = quality
        }
    }

    /// Sets the export's maximum side in pixels (nil for Original up to 4K), as one step that Undo names.
    public func setOutputMaxSide(_ maxSide: Int?) {
        change(named: String(localized: "Change Resolution", bundle: .module)) {
            project.outputMaxSide = maxSide
        }
    }

    /// Sets the export's frame rate in frames per second (nil for 60 fps), as one step that Undo names.
    public func setFramesPerSecond(_ framesPerSecond: Int?) {
        change(named: String(localized: "Change Frame Rate", bundle: .module)) {
            project.framesPerSecond = framesPerSecond
        }
    }

    /// About how many bytes the movie will be as the project is now: its canvas at the export's size, the
    /// recording's cuts left out. Nil when the recording's size isn't known.
    public var estimatedMovieByteCount: Int? {
        return StudioExporter.estimatedByteCount(
            sourceByteCount: sourceByteCount, sourceSize: recordingSize, sourceDuration: duration,
            canvas: movieLayout().canvas, keptDuration: movieDuration, quality: project.quality
        )
    }

    /// The zooms the clicks and the typing place; empty when the recording holds no clicks or keys matching the options.
    public var automaticZooms: [StudioProject.Zoom] {
        AutoZoom.zooms(for: telemetry, duration: duration, crop: project.crop, options: project.autoZoomOptions)
    }

    /// Whether the recording holds a click or a key to follow at all: when it places no zoom, it held too few, or
    /// too spread out.
    public var hasEventsToFollow: Bool {
        AutoZoom.hasEvents(in: telemetry, crop: project.crop)
    }

    /// Whether keys were written down, so typing can place zooms as clicks do.
    public var hasKeyPresses: Bool {
        telemetry.keystrokeMode != nil
    }

    /// Zooms and layouts belong to the primary recording even when the ruler is in movie seconds.
    private var primaryPlacement: (time: Double, start: Double, end: Double)? {
        guard time.isFinite else { return nil }
        guard isMultiClip else { return (time, 0, duration) }
        let segments = keptSegments
        guard let segment = segments.last(where: { $0.movieStart <= time }), segment.isPrimarySource,
              time <= segment.movieStart + segment.duration else { return nil }
        return (segment.sourceTime(at: time), segment.sourceStart, segment.sourceStart + segment.sourceDuration)
    }

    private func freeSpan<Item>(
        among items: [Item], length: Double, minimum: Double, interval: (Item) -> (start: Double, end: Double)
    ) -> (start: Double, end: Double)? {
        guard let spot = primaryPlacement else { return nil }
        let spans = items.map(interval)
        var start = min(max(spot.time, spot.start), max(spot.end - minimum, spot.start))
        // Skip touching intervals too, even if a drag changed their order.
        while let blocker = spans.first(where: { $0.start <= start && start < $0.end }) { start = blocker.end }
        let next = spans.filter { $0.start >= start }.map(\.start).min() ?? spot.end
        let end = min(start + length, next, spot.end)
        return end - start >= minimum ? (start, end) : nil
    }

    /// Where Add Zoom puts a zoom: at the playhead, past every zoom that holds its place, up to 2 seconds long and at
    /// least half a second; nil when there is no such room.
    private var roomForZoom: (start: Double, end: Double)? {
        freeSpan(among: project.zooms, length: 2, minimum: 0.5) { ($0.start, $0.end) }
    }

    /// Whether Add Zoom has room at the playhead.
    public var canAddZoom: Bool { roomForZoom != nil }

    public func addZoom() {
        guard let (start, end) = roomForZoom else { return }
        let zoom = StudioProject.Zoom(start: start, end: end, scale: project.clickZoomScale, isAutomatic: false)
        change(named: String(localized: "Add Zoom", bundle: .module)) {
            project.zooms = (project.zooms + [zoom]).sorted { $0.start < $1.start }
        }
        selection = .zoom(zoom.id)
    }

    /// Changes a zoom, kept inside the recording and at least `StudioProject.shortestZoom` long: its start no later
    /// than that before the recording's end, its end pushed out to that past its start.
    public func updateZoom(_ id: UUID, _ change: (inout StudioProject.Zoom) -> Void) {
        guard let index = project.zooms.firstIndex(where: { $0.id == id }) else { return }
        var zoom = project.zooms[index]
        change(&zoom)
        // Changed by hand, it is no longer placed again with the automatic ones.
        zoom.isAutomatic = false
        zoom.scale = StudioProject.clampedZoomScale(zoom.scale)
        zoom.start = max(0, min(zoom.start, duration - StudioProject.shortestZoom))
        zoom.end = min(duration, max(zoom.end, zoom.start + StudioProject.shortestZoom))
        project.zooms[index] = zoom
    }

    /// Moves one end of a zoom to `time`, the other staying where it is: an end taken past the other stops
    /// `StudioProject.shortestZoom` short of it. `updateZoom` alone pushes the end out from the start, which
    /// would move the end a start was dragged against. Returns where the zoom is then, for a field to show
    /// what the time typed became; nil when there is no such zoom.
    @discardableResult
    public func setZoomEdge(_ id: UUID, start: Bool, to time: Double) -> ClosedRange<Double>? {
        updateZoom(id) { zoom in
            if start { zoom.start = min(time, zoom.end - StudioProject.shortestZoom) } else { zoom.end = max(time, zoom.start + StudioProject.shortestZoom) }
        }
        return project.zooms.first { $0.id == id }.map { $0.start...$0.end }
    }

    /// Holds a zoom on `target`, kept inside the recording, or has it follow the pointer again (nil). Aimed by hand,
    /// an automatic zoom is no longer placed again with the others, as with any other change to it.
    public func setZoomTarget(_ id: UUID, _ target: StudioProject.Zoom.Spot?) {
        updateZoom(id) { $0.target = target?.clamped }
    }

    /// Where a zoom looks as the movie is now: its spot, or, following the pointer, where the camera looks in the
    /// frame the preview shows while the zoom is fully in there, else halfway through it, which is fully in; the
    /// middle of the recording until a movie is made.
    public func aim(of id: UUID) -> StudioProject.Zoom.Spot {
        let crop = project.effectiveCrop
        let fallback = StudioProject.Zoom.Spot(x: Double(crop.midX), y: Double(crop.midY))
        guard let zoom = project.zooms.first(where: { $0.id == id }) else { return fallback }
        if let target = zoom.target { return target }
        guard let track = composition?.renderer.track, track.width > 0, track.height > 0 else { return fallback }
        let middle = (zoom.start + zoom.end) / 2
        let frame = track.frame(at: isFullyIn(zoom) ? shownPrimaryTime ?? middle : middle)
        return StudioProject.Zoom.Spot(x: frame.centerX / track.width, y: frame.centerY / track.height).clamped
    }

    /// The preview frame on the current ruler. Inside a recording cut, this is the cut's end.
    public var shownTime: Double {
        recordingTime(movieTime(time))
    }

    /// Source time for the primary recording's camera and motion track, absent on imported clips.
    @_spi(StudioUI) public var shownPrimaryTime: Double? {
        isMultiClip ? primaryPlacement?.time : shownTime
    }

    /// Whether `zoom` is fully in in the frame the preview shows: there, done coming in, and not under a stronger one.
    @_spi(StudioUI) public func isFullyIn(_ zoom: StudioProject.Zoom) -> Bool {
        guard let track = composition?.renderer.track, let time = shownPrimaryTime else { return false }
        return time >= zoom.start && time <= zoom.end && abs(track.frame(at: time).zoom - zoom.scale) < 0.01
    }

    /// Removes the chosen zoom, title, clip, freeze frame, redaction, or camera layout, takes back the chosen cut,
    /// or cuts the chosen stretch.
    public func deleteSelection() {
        switch selection {
        case .redaction(let id): deleteRedaction(id)
        case .textOverlay(let id): removeTextOverlay(id)
        case .clip(let id): deleteClip(id)
        case .freezeFrame(let id): removeFreezeFrame(id)
        case .zoom(let id): removeZoom(id)
        case .cameraSegment(let id): removeCameraSegment(id)
        case .cut(let start): restoreCut(at: start)
        case .speed(let start): removeSpeed(at: start)
        case .range(let range): cut(range)
        case .none: break
        }
    }

    // MARK: Multi-Clip Editing, Splitting, Trimming, Titles, Freeze Frames & Pauses

    /// Whether this project uses explicit multi-clip editing (`project.clips` non-empty).
    public var isMultiClip: Bool { !project.clips.isEmpty }

    /// The ruler shows the original recording until the first split or import.
    public var timelineDuration: Double { isMultiClip ? movieDuration : duration }

    /// The current edit, including holds, speed changes and overlapping dissolves, even before preview rebuilds.
    public var movieDuration: Double {
        keptSegments.last.map { $0.movieStart + $0.duration } ?? 0
    }

    nonisolated private enum ClipConversionError: LocalizedError {
        case freeze, shortSlice, invalidClip, splitEdge

        var errorDescription: String? {
            switch self {
            case .freeze:
                String(localized: "Remove freeze frames before splitting or adding video clips.", bundle: .module)
            case .shortSlice:
                String(localized: "Adjust cuts or speed changes to leave at least 0.05 seconds in each clip.", bundle: .module)
            case .invalidClip:
                String(localized: "A timeline clip has an invalid source or time range.", bundle: .module)
            case .splitEdge:
                String(localized: "Move the playhead so each side has at least 0.05 seconds of source footage.", bundle: .module)
            }
        }
    }

    /// The editor and automation must refuse the whole conversion if it would discard footage or a hold.
    private func clipsForEditing() throws(ClipConversionError) -> [StudioProject.TimelineClip] {
        if isMultiClip {
            guard let clips = StudioProject.normalizedClips(project.clips, primaryDuration: duration) else {
                throw .invalidClip
            }
            return clips
        }
        guard project.freezeFrames.isEmpty else { throw .freeze }
        let segments = keptSegments
        guard !segments.isEmpty else { throw .shortSlice }
        var clips: [StudioProject.TimelineClip] = []
        for segment in segments {
            let clip = StudioProject.TimelineClip(
                sourceStart: segment.sourceStart, sourceEnd: segment.sourceStart + segment.sourceDuration, speed: segment.speed
            )
            guard let valid = clip.normalized(primaryDuration: duration) else { throw .shortSlice }
            clips.append(valid)
        }
        return clips
    }

    @_spi(StudioUI) public var clipConversionIssue: String? {
        if case .failure(let error) = splitLayout { return error.errorDescription }
        return nil
    }

    /// The toolbar asks on every tick. Build normalized clips and their clock
    /// only when an edit changes the project, not once per frame or control.
    private struct SplitLayout {
        let clips: [StudioProject.TimelineClip]
        let segments: [StudioComposition.Segment]
        let original: [StudioComposition.Segment]?
    }
    @ObservationIgnored private var cachedSplitLayout: Result<SplitLayout, ClipConversionError>?

    private var splitLayout: Result<SplitLayout, ClipConversionError> {
        let explicit = isMultiClip // Observe project changes even when the cache is warm.
        if let cachedSplitLayout { return cachedSplitLayout }
        let result: Result<SplitLayout, ClipConversionError>
        do {
            let clips = try clipsForEditing()
            let segments = StudioComposition.clipSegments(clips: clips, primaryDuration: duration)
            guard segments.count == clips.count else { throw ClipConversionError.invalidClip }
            result = .success(SplitLayout(clips: clips, segments: segments, original: explicit ? nil : keptSegments))
        } catch let error as ClipConversionError {
            result = .failure(error)
        } catch {
            result = .failure(.invalidClip)
        }
        cachedSplitLayout = result
        return result
    }

    private func splitLocation(at target: Double) throws(ClipConversionError) -> (SplitLayout, Int, Double) {
        guard target.isFinite else { throw .splitEdge }
        let layout = try splitLayout.get()
        let lookup = layout.original.map { StudioComposition.movieTime(forSource: target, in: $0) } ?? target
        guard let index = layout.segments.lastIndex(where: { $0.movieStart <= lookup }) else { throw .splitEdge }
        let first = layout.clips[index]
        let split = layout.segments[index].sourceTime(at: lookup)
        guard StudioProject.TimelineClip.hasMinimumDuration(from: first.sourceStart, to: split),
              StudioProject.TimelineClip.hasMinimumDuration(from: split, to: first.sourceEnd) else { throw .splitEdge }
        return (layout, index, split)
    }

    @_spi(StudioUI) public var splitIssue: String? {
        do {
            _ = try splitLocation(at: time)
            return nil
        } catch {
            return error.errorDescription
        }
    }

    /// Returns no clips when converting would be lossy. See `clipConversionIssue` for the reason.
    public func materializeClips() -> [StudioProject.TimelineClip] {
        (try? clipsForEditing()) ?? []
    }

    private func commitClips(_ clips: [StudioProject.TimelineClip], named name: String) {
        var changed = project
        if !isMultiClip {
            // Titles use the ruler's clock. Zooms, layouts and masks stay attached to their source.
            let segments = keptSegments
            changed.textOverlays = project.textOverlays.compactMap { title in
                var converted = title
                converted.start = StudioComposition.movieTime(forSource: title.start, in: segments)
                converted.end = StudioComposition.movieTime(forSource: title.end, in: segments)
                return converted.start < converted.end ? converted : nil
            }
            changed.cuts = []
            changed.speeds = []
        }
        changed.clips = clips
        change(named: name) { project = changed }
    }

    private func copyClip(_ clip: StudioProject.TimelineClip, startingAt start: Double) -> StudioProject.TimelineClip {
        StudioProject.TimelineClip(
            mediaAsset: clip.mediaAsset, sourceStart: start, sourceEnd: clip.sourceEnd, speed: clip.speed,
            isMuted: clip.isMuted, volume: clip.volume, transitionIn: .none, transitionDuration: clip.transitionDuration
        )
    }

    /// Splits the clip at `splitTime` (recording seconds in single-clip mode; movie seconds in multi-clip mode)
    /// into two independently editable, reorderable clips in one undoable step.
    @discardableResult
    public func splitAt(_ splitTime: Double? = nil) -> UUID? {
        guard let (layout, index, splitSource) = try? splitLocation(at: splitTime ?? time) else { return nil }
        var clips = layout.clips
        var first = clips[index]
        let second = copyClip(first, startingAt: splitSource)
        first.sourceEnd = splitSource
        clips.replaceSubrange(index...index, with: [first, second])
        commitClips(clips, named: String(localized: "Split Clip", bundle: .module))
        selection = .clip(second.id)
        return second.id
    }

    /// Moves clip `id` earlier (`offset < 0`) or later (`offset > 0`) in the clip sequence.
    public func moveClip(_ id: UUID, by offset: Int) {
        guard var clips = StudioProject.normalizedClips(project.clips, primaryDuration: duration),
              let index = clips.firstIndex(where: { $0.id == id }) else { return }
        let target = index + min(max(offset, -index), clips.count - 1 - index)
        guard target != index else { return }
        let moved = clips.remove(at: index)
        clips.insert(moved, at: target)
        if !clips.isEmpty { clips[0].transitionIn = .none }
        change(named: String(localized: "Reorder Clips", bundle: .module)) {
            project.clips = clips
        }
        selection = .clip(id)
    }

    /// Duplicates clip `id` right after itself.
    @discardableResult
    public func duplicateClip(_ id: UUID) -> UUID? {
        guard var clips = StudioProject.normalizedClips(project.clips, primaryDuration: duration),
              let index = clips.firstIndex(where: { $0.id == id }) else { return nil }
        let original = clips[index]
        let copy = copyClip(original, startingAt: original.sourceStart)
        clips.insert(copy, at: index + 1)
        change(named: String(localized: "Duplicate Clip", bundle: .module)) {
            project.clips = clips
        }
        selection = .clip(copy.id)
        return copy.id
    }

    /// Deletes clip `id`, refusing to remove the last remaining clip in the movie.
    public func deleteClip(_ id: UUID) {
        guard project.clips.count > 1, project.clips.contains(where: { $0.id == id }) else { return }
        var clips = project.clips
        clips.removeAll { $0.id == id }
        guard !clips.isEmpty, StudioProject.normalizedClips(clips, primaryDuration: duration) != nil else { return }
        clips[0].transitionIn = .none
        change(named: String(localized: "Delete Clip", bundle: .module)) {
            project.clips = clips
        }
    }

    /// Updates properties of clip `id` (trim edges, speed, mute, volume, transition) as a single undoable edit.
    public func updateClip(_ id: UUID, named actionName: String? = nil, _ mutate: (inout StudioProject.TimelineClip) -> Void) {
        guard let index = project.clips.firstIndex(where: { $0.id == id }) else { return }
        var updated = project.clips[index]
        mutate(&updated)
        guard updated.id == id, updated.mediaAsset == project.clips[index].mediaAsset,
              updated.sourceStart.isFinite, updated.sourceEnd.isFinite else { return }
        if index == 0 { updated.transitionIn = .none }
        let limit = updated.isPrimarySource ? duration : Double.greatestFiniteMagnitude
        updated.sourceStart = max(0, updated.sourceStart)
        if !StudioProject.TimelineClip.hasMinimumDuration(from: updated.sourceStart, to: min(limit, updated.sourceEnd)) {
            let minimum = StudioProject.TimelineClip.minimumDuration
            let upper = updated.sourceEnd == project.clips[index].sourceEnd ? min(limit, updated.sourceEnd) : limit
            updated.sourceStart = max(0, min(updated.sourceStart, upper - minimum))
            updated.sourceEnd = max(updated.sourceEnd, updated.sourceStart + minimum)
        }
        guard let updated = updated.normalized(primaryDuration: duration), updated != project.clips[index] else { return }
        if let actionName {
            change(named: actionName) { project.clips[index] = updated }
        } else {
            project.clips[index] = updated
        }
    }

    /// Imports an external video file into the project folder and appends it to the multi-clip timeline.
    @discardableResult
    public func appendVideoClip(from url: URL) async throws -> UUID {
        try Task.checkCancellation()
        _ = try clipsForEditing()
        let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension.lowercased()
        let assetName = "clip-\(UUID().uuidString.lowercased()).\(ext)"
        guard StudioFiles.isValidAssetName(assetName) else { throw StudioError.noVideo }
        let destination = folder.appending(path: assetName)
        let clipDuration = if let videoClipImporter {
            try await videoClipImporter(url, destination)
        } else {
            try await Self.importVideo(url, to: destination)
        }
        do {
            try Task.checkCancellation()
            // A cut, freeze or split may have changed the timeline while the copy was in flight.
            var clips = try clipsForEditing()
            guard StudioProject.TimelineClip.hasMinimumDuration(from: 0, to: clipDuration) else { throw StudioError.noVideo }
            let appended = StudioProject.TimelineClip(
                mediaAsset: assetName, sourceStart: 0, sourceEnd: clipDuration, transitionIn: .crossfade
            )
            clips.append(appended)
            commitClips(clips, named: String(localized: "Add Video Clip", bundle: .module))
            selection = .clip(appended.id)
            return appended.id
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    @concurrent
    private static func importVideo(_ url: URL, to destination: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let clipDuration = try await asset.load(.duration).seconds
        try Task.checkCancellation()
        let hasVideo = !(try await asset.loadTracks(withMediaType: .video).isEmpty)
        try Task.checkCancellation()
        guard hasVideo, StudioProject.TimelineClip.hasMinimumDuration(from: 0, to: clipDuration) else {
            throw StudioError.noVideo
        }
        let files = FileManager.default
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: staging) }
        let copy = staging.appending(path: destination.lastPathComponent)
        try files.copyItem(at: url, to: copy)
        try Task.checkCancellation()
        try files.moveItem(at: copy, to: destination)
        return clipDuration
    }

    /// Trims the start of the recording up to `trimTime` (or trims the first clip in multi-clip mode).
    public func trimStart(to trimTime: Double? = nil) {
        guard (trimTime ?? time).isFinite else { return }
        let target = min(max(trimTime ?? time, 0), timelineDuration)
        if isMultiClip, let first = project.clips.first {
            updateClip(first.id, named: String(localized: "Trim Start", bundle: .module)) { clip in
                let offset = target * clip.speed
                clip.sourceStart = min(clip.sourceStart + offset, clip.sourceEnd - StudioProject.TimelineClip.minimumDuration)
            }
            return
        }
        guard target >= Self.shortestCut else { return }
        cut(0...target)
    }

    /// Trims the end of the recording starting from `trimTime` (or trims the last clip in multi-clip mode).
    public func trimEnd(to trimTime: Double? = nil) {
        guard (trimTime ?? time).isFinite else { return }
        let total = timelineDuration
        let target = min(max(trimTime ?? time, 0), total)
        if isMultiClip, let last = project.clips.last {
            let trimTail = total - target
            updateClip(last.id, named: String(localized: "Trim End", bundle: .module)) { clip in
                clip.sourceEnd = max(clip.sourceStart + StudioProject.TimelineClip.minimumDuration, clip.sourceEnd - trimTail * clip.speed)
            }
            return
        }
        guard duration - target >= Self.shortestCut else { return }
        cut(target...duration)
    }

    /// Adds a title / text overlay at `atTime` (defaults to playhead) lasting up to 3 seconds.
    @discardableResult
    public func addTextOverlay(at atTime: Double? = nil, text: String? = nil) -> UUID? {
        let limit = timelineDuration
        guard limit > 0 else { return nil }
        let rawStart = atTime ?? time
        let start = min(max(0, rawStart), max(0, limit - StudioProject.TextOverlay.shortest))
        let end = min(limit, start + 3.0)
        guard end - start >= StudioProject.minimumKeptDuration else { return nil }
        let resolvedText = text ?? String(localized: "Title", bundle: .module)
        let overlay = StudioProject.TextOverlay(start: start, end: end, text: resolvedText)
        change(named: String(localized: "Add Title", bundle: .module)) {
            project.textOverlays = (project.textOverlays + [overlay]).sorted { $0.start < $1.start }
        }
        selection = .textOverlay(overlay.id)
        return overlay.id
    }

    /// Updates an existing title / text overlay clamped to timeline bounds.
    public func updateTextOverlay(_ overlay: StudioProject.TextOverlay) {
        guard let index = project.textOverlays.firstIndex(where: { $0.id == overlay.id }),
              let normalized = overlay.normalized(duration: timelineDuration),
              normalized != project.textOverlays[index] else { return }
        project.textOverlays[index] = normalized
    }

    /// Removes a title / text overlay in one named undo step.
    public func removeTextOverlay(_ id: UUID) {
        guard project.textOverlays.contains(where: { $0.id == id }) else { return }
        change(named: String(localized: "Remove Title", bundle: .module)) {
            project.textOverlays.removeAll { $0.id == id }
        }
    }

    /// Adds a freeze-frame hold at `atTime` (defaults to playhead) lasting `holdDuration` seconds.
    @discardableResult
    public func addFreezeFrame(at atTime: Double? = nil, duration holdDuration: Double = 2.0) -> UUID? {
        guard !isMultiClip, duration > 0 else { return nil }
        let target = min(max(0, atTime ?? time), duration)
        let freeze = StudioProject.FreezeFrame(at: target, duration: holdDuration)
        change(named: String(localized: "Add Freeze Frame", bundle: .module)) {
            project.freezeFrames = (project.freezeFrames + [freeze]).sorted { $0.at < $1.at }
        }
        selection = .freezeFrame(freeze.id)
        return freeze.id
    }

    /// Updates a freeze frame's timestamp or hold duration.
    public func updateFreezeFrame(_ freeze: StudioProject.FreezeFrame) {
        guard !isMultiClip, let index = project.freezeFrames.firstIndex(where: { $0.id == freeze.id }),
              let normalized = freeze.normalized(recordingDuration: duration),
              normalized != project.freezeFrames[index] else { return }
        project.freezeFrames[index] = normalized
    }

    /// Removes a freeze frame in one named undo step.
    public func removeFreezeFrame(_ id: UUID) {
        guard !isMultiClip, project.freezeFrames.contains(where: { $0.id == id }) else { return }
        change(named: String(localized: "Remove Freeze Frame", bundle: .module)) {
            project.freezeFrames.removeAll { $0.id == id }
        }
    }

    /// Detects silent pause intervals across the recording's audio tracks off the main actor.
    public func detectPauses(
        thresholdDB: Double = -40, minimumDuration: Double = 0.8, padding: Double = 0.15
    ) async -> [ClosedRange<Double>] {
        let urls = soundFiles.isEmpty ? [source] : soundFiles.map(\.url)
        return await StudioSilenceDetector.detectSilences(
            in: urls, duration: duration, thresholdDB: thresholdDB, minimumDuration: minimumDuration, padding: padding
        )
    }

    /// Detects silent pauses and cuts them from the timeline in a single undoable step. Returns the number of pauses cut.
    @discardableResult
    public func removePauses(
        thresholdDB: Double = -40, minimumDuration: Double = 0.8, padding: Double = 0.15
    ) async -> Int {
        guard !isMultiClip, !Task.isCancelled else { return 0 }
        let pauses = await detectPauses(thresholdDB: thresholdDB, minimumDuration: minimumDuration, padding: padding)
        guard !Task.isCancelled else { return 0 }
        return applyDetectedPauses(pauses)
    }

    /// Recheck the current mode and cuts after detection. Never spend a cut budget by shortening an earlier edit.
    func applyDetectedPauses(_ pauses: [ClosedRange<Double>]) -> Int {
        guard !isMultiClip else { return 0 }
        let new = StudioProject.mergedRanges(pauses, from: 0, to: duration).filter { pause in
            !project.cuts.contains { $0.lowerBound <= pause.lowerBound && pause.upperBound <= $0.upperBound }
        }
        guard !new.isEmpty, let merged = cutsIncluding(new) else { return 0 }
        change(named: String(localized: "Remove Pauses", bundle: .module)) {
            project.cuts = merged
        }
        selection = .none
        return new.count
    }

    /// Executes a batch of mutations against this document inside a single named Undo step (ideal for AI/MCP workflows).
    public func performBatchEdit(named actionName: String, _ mutations: () -> Void) {
        beginContinuousChange()
        let before = project
        mutations()
        endContinuousChange()
        if project != before {
            undoManager?.setActionName(actionName)
        }
    }

    @discardableResult
    public func addRedaction(at time: Double) -> UUID? {
        let target = isMultiClip ? StudioComposition.clipSegments(clips: project.clips, primaryDuration: duration)
            .last(where: { $0.movieStart <= time }) : nil
        return addRedaction(at: time, segment: target)
    }

    @discardableResult
    @_spi(StudioUI) public func addRedaction(at time: Double, segment: StudioComposition.Segment?) -> UUID? {
        guard time.isFinite, duration > 0, !isMultiClip || segment != nil else { return nil }
        let limit = segment.map { $0.sourceStart + $0.sourceDuration } ?? duration
        let lower = segment?.sourceStart ?? 0
        let start = min(max(lower, segment?.sourceTime(at: time) ?? time), max(lower, limit - StudioProject.minimumKeptDuration))
        let timelineStart = segment.map { $0.movieStart + (start - $0.sourceStart) / $0.speed } ?? start
        let rect: CGRect
        if let frame = composition?.renderer.layout.frame,
           let bounds = redactionBounds(for: segment, at: timelineStart), bounds.width > 0, bounds.height > 0 {
            rect = CGRect(x: (frame.minX - bounds.minX) / bounds.width, y: (bounds.maxY - frame.maxY) / bounds.height,
                          width: frame.width / bounds.width, height: frame.height / bounds.height)
        } else {
            rect = segment?.mediaAsset == nil ? project.effectiveCrop : CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let displayed = rect.insetBy(dx: rect.width * 0.3, dy: rect.height * 0.35)
        let mask = StudioProject.RedactionMask(
            start: start, end: min(limit, start + 2 * (segment?.speed ?? 1)),
            rect: composition?.sourceRedactionRect(displayed, mediaAsset: segment?.mediaAsset) ?? displayed,
            mediaAsset: segment?.mediaAsset
        )
        guard let mask = mask.normalized(duration: duration) else { return nil }
        change(named: String(localized: "Add Redaction", bundle: .module)) { project.redactions.append(mask) }
        selection = .redaction(mask.id)
        return mask.id
    }

    public func updateRedaction(_ mask: StudioProject.RedactionMask) {
        guard let index = project.redactions.firstIndex(where: { $0.id == mask.id }),
              var edited = mask.normalized(duration: duration), mask.mediaAsset == project.redactions[index].mediaAsset else { return }
        edited.binding = project.redactions[index].binding
        guard edited != project.redactions[index] else { return }
        change(named: String(localized: "Edit Redaction", bundle: .module)) { project.redactions[index] = edited }
    }

    /// Legacy suggestions must be resolved individually. A drag or an incidental Delete key cannot approve one.
    @_spi(StudioUI) public func reviewRedaction(_ id: UUID, keep: Bool) {
        guard let index = project.redactions.firstIndex(where: { $0.id == id && $0.binding == .review }) else { return }
        change(named: String(localized: "Review Redaction", bundle: .module)) {
            if keep { project.redactions[index].binding = .source }
            else { project.redactions.remove(at: index) }
        }
        save()
    }

    /// Takes the redaction away, named as removing a zoom, a speed, or a layout is, and leaves nothing chosen in its place.
    public func deleteRedaction(_ id: UUID) {
        guard project.redactions.contains(where: { $0.id == id && $0.binding != .review }) else { return }
        change(named: String(localized: "Remove Redaction", bundle: .module)) { project.redactions.removeAll { $0.id == id } }
    }

    // MARK: Speed

    /// Whether Speed has a stretch to set: one chosen on the clip, or a speed chosen on the timeline.
    public var canSetSpeed: Bool {
        !isMultiClip && (selectedRange != nil || selectedSpeed != nil)
    }

    /// The speed the chosen stretch plays at: the chosen speed's, or 1 for a stretch chosen on the clip.
    public var chosenRate: Double? {
        if let start = selectedSpeed { return project.speeds.first { $0.start == start }?.rate }
        return selectedRange == nil ? nil : 1
    }

    /// Plays what is chosen, a stretch of the clip or a speed on the timeline, at `rate` (1 as recorded), as one
    /// step that Undo names. A stretch takes the speeds it overlaps out of where it is; the speed it becomes is chosen.
    public func setSpeed(_ rate: Double) {
        guard !isMultiClip else { return }
        let range: ClosedRange<Double>
        if let start = selectedSpeed, let speed = project.speeds.first(where: { $0.start == start }) {
            range = speed.start...speed.end
        } else if let chosen = selectedRange {
            range = chosen
        } else {
            return
        }
        let lower = max(0, range.lowerBound), upper = min(duration, range.upperBound)
        // A new stretch is at least a twentieth of a second; a speed already set changes, or goes, however short it was left.
        guard upper > lower, selectedSpeed != nil || upper - lower >= 0.05 else { return }
        // What the others keep outside the stretch, then the stretch itself.
        var speeds = project.speeds.flatMap { speed -> [StudioProject.Speed] in
            guard speed.end > lower, speed.start < upper else { return [speed] }
            return [
                StudioProject.Speed(start: speed.start, end: lower, rate: speed.rate),
                StudioProject.Speed(start: upper, end: speed.end, rate: speed.rate),
            ]
        }
        speeds.append(StudioProject.Speed(start: lower, end: upper, rate: rate))
        change(named: rate == 1 ? String(localized: "Remove Speed", bundle: .module) : String(localized: "Change Speed", bundle: .module)) {
            project.speeds = StudioProject.normalizedSpeeds(speeds, duration: duration)
        }
        selection = rate == 1 ? .none : .speed(lower)
    }

    /// Plays the stretch that starts at `start` as recorded again.
    public func removeSpeed(at start: Double) {
        guard !isMultiClip else { return }
        change(named: String(localized: "Remove Speed", bundle: .module)) {
            project.speeds.removeAll { $0.start == start }
        }
        if selection == .speed(start) { selection = .none }
    }

    /// Where Add Speed places a speed stretch: at the playhead, past any speed occupying that place, up to
    /// 2 seconds long and at least 0.25 s; nil when there is no room.
    private var roomForSpeed: (start: Double, end: Double)? {
        freeSpan(among: project.speeds, length: 2, minimum: 0.25) { ($0.start, $0.end) }
    }

    /// Whether Add Speed has a stretch to take: the one chosen on the clip, or room at the playhead.
    public var canAddSpeed: Bool { !isMultiClip && (selectedRange != nil || roomForSpeed != nil) }

    /// Adds a speed stretch: over the stretch chosen on the clip when there is one, as the Speed menu sets it (choosing
    /// a stretch leaves the playhead at its end, where a new one would otherwise go), else at the playhead in the room
    /// adjacent speeds leave.
    public func addSpeed(rate: Double = 2) {
        guard !isMultiClip else { return }
        let minRate = StudioProject.speedRates.min() ?? 0.5
        let maxRate = StudioProject.speedRates.max() ?? 4
        let clamped = rate.isFinite ? min(max(rate, minRate), maxRate) : 2
        let effectiveRate = abs(clamped - 1) > 0.01 ? clamped : 2
        if selectedRange != nil { return setSpeed(effectiveRate) }
        guard let (start, end) = roomForSpeed else { return }
        let speed = StudioProject.Speed(start: start, end: end, rate: effectiveRate)
        let normalized = StudioProject.normalizedSpeeds(project.speeds + [speed], duration: duration)
        change(named: String(localized: "Add Speed", bundle: .module)) {
            project.speeds = normalized
        }
        if let placed = normalized.first(where: { $0.start <= start && start < $0.end }) {
            selection = .speed(placed.start)
        }
    }

    /// How far the speed stretch starting at `start` can reach before meeting an adjacent speed or the recording's ends.
    public func limits(ofSpeedAt start: Double) -> ClosedRange<Double> {
        guard let index = project.speeds.firstIndex(where: { $0.start == start }) else { return 0...max(0, duration) }
        let speed = project.speeds[index]
        let minBound = index > 0 ? min(speed.start, project.speeds[index - 1].end) : 0
        let maxBound = index + 1 < project.speeds.count ? max(speed.end, project.speeds[index + 1].start) : max(speed.end, duration)
        return minBound...max(minBound, maxBound)
    }

    /// Moves the speed stretch starting at `speedStart` to start at `newStart`, preserving its duration within its
    /// neighbor limits. Keeps the speed selected if it was selected before.
    @discardableResult
    public func moveSpeed(at speedStart: Double, to newStart: Double) -> ClosedRange<Double>? {
        guard !isMultiClip, let index = project.speeds.firstIndex(where: { $0.start == speedStart }) else { return nil }
        let speed = project.speeds[index]
        let length = speed.end - speed.start
        let bounds = limits(ofSpeedAt: speedStart)
        let clampedStart = min(max(newStart, bounds.lowerBound), max(bounds.lowerBound, bounds.upperBound - length))
        let clampedEnd = min(bounds.upperBound, clampedStart + length)
        return commitSpeed(speed, at: index, start: clampedStart, end: clampedEnd, named: String(localized: "Move Speed", bundle: .module))
    }

    /// Resizes the speed stretch starting at `speedStart` to `newStart...newEnd`, clamped within its neighbor limits
    /// and at least `StudioProject.shortestSpeed` long. Keeps the speed selected if it was selected before.
    @discardableResult
    public func resizeSpeed(at speedStart: Double, start newStart: Double, end newEnd: Double) -> ClosedRange<Double>? {
        guard !isMultiClip, let index = project.speeds.firstIndex(where: { $0.start == speedStart }) else { return nil }
        let speed = project.speeds[index]
        let bounds = limits(ofSpeedAt: speedStart)
        let shortest = min(StudioProject.shortestSpeed, max(0, bounds.upperBound - bounds.lowerBound))
        let clampedStart = min(max(newStart, bounds.lowerBound), bounds.upperBound - shortest)
        let clampedEnd = min(max(newEnd, clampedStart + shortest), bounds.upperBound)
        return commitSpeed(speed, at: index, start: clampedStart, end: clampedEnd, named: String(localized: "Resize Speed", bundle: .module))
    }

    private func commitSpeed(
        _ speed: StudioProject.Speed, at index: Int, start: Double, end: Double, named name: String
    ) -> ClosedRange<Double> {
        let updated = StudioProject.Speed(start: start, end: end, rate: speed.rate)
        guard updated != speed else { return speed.start...speed.end }
        let wasSelected = selection == .speed(speed.start)
        change(named: name) { project.speeds[index] = updated }
        if wasSelected { selection = .speed(updated.start) }
        return updated.start...updated.end
    }

    /// Moves one end of the speed stretch starting at `speedStart` to `time`, keeping the other end fixed and
    /// enforcing minimum length and neighbor bounds. Returns the resulting range, or nil if no such speed exists.
    @discardableResult
    public func setSpeedEdge(at speedStart: Double, start: Bool, to time: Double) -> ClosedRange<Double>? {
        guard let speed = project.speeds.first(where: { $0.start == speedStart }) else { return nil }
        if start {
            let clamped = min(time, speed.end - StudioProject.shortestSpeed)
            return resizeSpeed(at: speedStart, start: clamped, end: speed.end)
        } else {
            let clamped = max(time, speed.start + StudioProject.shortestSpeed)
            return resizeSpeed(at: speedStart, start: speed.start, end: clamped)
        }
    }

    // MARK: Camera layout

    /// Whether stretches of the movie can show the camera another way than its layout does: a camera was
    /// recorded, and the layout isn't side by side, which widens the whole movie and so can't come and go.
    public var canChangeLayoutAlongTheTimeline: Bool {
        hasCamera && project.camera.layout != .sideBySide
    }

    /// When the camera shows, as the movie will have it: its layout, the stretches of the timeline, and where
    /// the camera filled what was recorded while the project hasn't taken those as stretches.
    private var cameraPlan: StudioCameraPlan {
        StudioCameraPlan(camera: project.camera, segments: project.cameraSegments, recordedFills: telemetry.camera?.fills ?? [])
    }

    /// Whether the camera shows anywhere in the movie: in its layout, or in a stretch of the timeline. Its
    /// mirror applies wherever it does.
    public var showsCamera: Bool {
        hasCamera && cameraPlan.usesCamera
    }

    /// Whether the camera's bubble shows anywhere in the movie: its layout is the bubble, or a stretch is. Its
    /// shape, size, and corner apply wherever it does.
    public var showsBubble: Bool {
        let plan = cameraPlan
        return hasCamera && (plan.base == .pictureInPicture || plan.stretches.contains { $0.layout == .pictureInPicture })
    }

    /// A stretch of the camera's layout at the playhead, three seconds long, in the room the others leave: camera
    /// only, or the bubble where the layout is camera only already.
    private var roomForCameraSegment: (start: Double, end: Double)? {
        guard canChangeLayoutAlongTheTimeline else { return nil }
        return freeSpan(among: project.cameraSegments, length: 3, minimum: StudioProject.shortestSegment) { ($0.start, $0.end) }
    }

    public var canAddCameraSegment: Bool { roomForCameraSegment != nil }

    public func addCameraSegment() {
        guard let (start, end) = roomForCameraSegment else { return }
        let segment = StudioProject.CameraSegment(
            start: start, end: end, layout: project.camera.layout == .cameraOnly ? .pictureInPicture : .cameraOnly
        )
        change(named: String(localized: "Add Layout", bundle: .module)) {
            project.cameraSegments = (project.cameraSegments + [segment]).sorted { $0.start < $1.start }
        }
        selection = .cameraSegment(segment.id)
    }

    /// How far a stretch can reach before it meets the one before it or the one after it, or the ends of the recording.
    public func limits(ofCameraSegment id: UUID) -> ClosedRange<Double> {
        guard let segment = project.cameraSegments.first(where: { $0.id == id }) else { return 0...duration }
        let before = project.cameraSegments.filter { $0.id != id && $0.end <= segment.start }.map(\.end).max() ?? 0
        let after = project.cameraSegments.filter { $0.id != id && $0.start >= segment.end }.map(\.start).min() ?? duration
        return before...max(before, after)
    }

    /// Changes a stretch, kept within its limits and at least `StudioProject.shortestSegment` long.
    public func updateCameraSegment(_ id: UUID, _ change: (inout StudioProject.CameraSegment) -> Void) {
        guard let index = project.cameraSegments.firstIndex(where: { $0.id == id }) else { return }
        let limits = limits(ofCameraSegment: id)
        var segment = project.cameraSegments[index]
        change(&segment)
        let shortest = min(StudioProject.shortestSegment, max(0, limits.upperBound - limits.lowerBound))
        segment.start = min(max(segment.start, limits.lowerBound), limits.upperBound - shortest)
        segment.end = min(max(segment.end, segment.start + shortest), limits.upperBound)
        project.cameraSegments[index] = segment
    }

    /// Moves one end of a stretch to `time`, the other staying where it is, as `setZoomEdge` does a zoom's: an end
    /// taken past the other stops `StudioProject.shortestSegment` short of it, and either stays within the
    /// stretch's limits. Returns where the stretch is then; nil when there is no such stretch.
    @discardableResult
    public func setCameraSegmentEdge(_ id: UUID, start: Bool, to time: Double) -> ClosedRange<Double>? {
        updateCameraSegment(id) { segment in
            if start { segment.start = min(time, segment.end - StudioProject.shortestSegment) }
            else { segment.end = max(time, segment.start + StudioProject.shortestSegment) }
        }
        return project.cameraSegments.first { $0.id == id }.map { $0.start...$0.end }
    }

    /// Shows the camera another way in the chosen stretch, as one step that Undo names.
    public func setCameraSegmentLayout(_ id: UUID, _ layout: StudioProject.Camera.Layout) {
        guard let index = project.cameraSegments.firstIndex(where: { $0.id == id }), layout != .sideBySide else { return }
        change(named: String(localized: "Change Layout", bundle: .module)) {
            project.cameraSegments[index].layout = layout
        }
    }

    public func removeCameraSegment(_ id: UUID) {
        change(named: String(localized: "Remove Layout", bundle: .module)) {
            project.cameraSegments.removeAll { $0.id == id }
        }
        if selection == .cameraSegment(id) { selection = .none }
    }

    public func removeZoom(_ id: UUID) {
        change(named: String(localized: "Remove Zoom", bundle: .module)) {
            project.zooms.removeAll { $0.id == id }
        }
        if selection == .zoom(id) { selection = .none }
    }

    /// The shortest cut, in seconds (matches `cut(_:)`).
    public static let shortestCut = StudioProject.minimumKeptDuration
    /// Minimum gap kept between adjacent cuts while resizing so dragging an edge never merges a cut into its neighbor.
    public static let minimumCutGap = 0.05

    /// Takes back the cut that starts at `start`: that stretch is in the movie again.
    public func restoreCut(at start: Double) {
        guard !isMultiClip else { return }
        change(named: String(localized: "Restore Cut", bundle: .module)) {
            project.cuts.removeAll { $0.lowerBound == start }
        }
        if selection == .cut(start) { selection = .none }
    }

    /// How far the cut starting at `start` can reach before it meets an adjacent cut or the recording's ends.
    public func limits(ofCutAt start: Double) -> ClosedRange<Double> {
        guard let index = project.cuts.firstIndex(where: { $0.lowerBound == start }) else { return 0...max(0, duration) }
        let cut = project.cuts[index]
        let minBound: Double = if index > 0 {
            min(cut.lowerBound, project.cuts[index - 1].upperBound + Self.minimumCutGap)
        } else {
            0
        }
        let maxBound: Double = if index + 1 < project.cuts.count {
            max(cut.upperBound, project.cuts[index + 1].lowerBound - Self.minimumCutGap)
        } else {
            max(cut.upperBound, duration)
        }
        return minBound...max(minBound, maxBound)
    }

    /// Resizes the cut starting at `cutStart` to `newStart...newEnd`, clamped within its neighbor limits and
    /// at least `shortestCut` long. Keeps the cut selected if it was selected before.
    @discardableResult
    public func resizeCut(at cutStart: Double, start newStart: Double, end newEnd: Double) -> ClosedRange<Double>? {
        guard !isMultiClip, let index = project.cuts.firstIndex(where: { $0.lowerBound == cutStart }) else { return nil }
        let cut = project.cuts[index]
        let bounds = limits(ofCutAt: cutStart)
        let shortest = min(Self.shortestCut, max(0, bounds.upperBound - bounds.lowerBound))
        let clampedStart = min(max(newStart, bounds.lowerBound), bounds.upperBound - shortest)
        let clampedEnd = min(max(newEnd, clampedStart + shortest), bounds.upperBound)
        let otherCuts = project.cuts.enumerated().reduce(0.0) { $0 + ($1.offset == index ? 0 : $1.element.upperBound - $1.element.lowerBound) }
        let edges = limitedCutEdges((clampedStart, clampedEnd), otherCuts: otherCuts, keepingEnd: newEnd == cut.upperBound)
        guard edges.end >= edges.start else { return cut }
        let updated = edges.start...edges.end
        guard updated != cut else { return cut }
        let wasSelected = selection == .cut(cutStart)
        change(named: String(localized: "Resize Cut", bundle: .module)) {
            project.cuts[index] = updated
        }
        if wasSelected { selection = .cut(updated.lowerBound) }
        return updated
    }

    private func limitedCutEdges(
        _ edges: (start: Double, end: Double), otherCuts: Double, keepingEnd: Bool
    ) -> (start: Double, end: Double) {
        let available = max(0, duration - otherCuts - StudioProject.minimumKeptDuration)
        func leavesTooLittle(_ start: Double, _ end: Double) -> Bool {
            duration - (otherCuts + (end - start)) < StudioProject.minimumKeptDuration
        }
        guard leavesTooLittle(edges.start, edges.end) else { return edges }
        if keepingEnd {
            let start = edges.end - available
            return (leavesTooLittle(start, edges.end) ? edges.end - available.nextDown : start, edges.end)
        }
        let end = edges.start + available
        return (edges.start, leavesTooLittle(edges.start, end) ? end.nextDown : end)
    }

    /// Moves one end of the cut starting at `cutStart` to `time`, keeping the other end fixed and the cut
    /// at least `shortestCut` long within its neighbor limits. Returns the resulting cut range, or nil when
    /// no cut starts at `cutStart`.
    @discardableResult
    public func setCutEdge(at cutStart: Double, start: Bool, to time: Double) -> ClosedRange<Double>? {
        guard let cut = project.cuts.first(where: { $0.lowerBound == cutStart }) else { return nil }
        if start {
            let clamped = min(time, cut.upperBound - Self.shortestCut)
            return resizeCut(at: cutStart, start: clamped, end: cut.upperBound)
        } else {
            let clamped = max(time, cut.lowerBound + Self.shortestCut)
            return resizeCut(at: cutStart, start: cut.lowerBound, end: clamped)
        }
    }

    private func cutsIncluding(_ additions: [ClosedRange<Double>]) -> [ClosedRange<Double>]? {
        let cuts = StudioProject.mergedRanges(project.cuts + additions, from: 0, to: duration)
        let removed = cuts.reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) }
        guard duration - removed >= Self.shortestCut else { return nil }
        return cuts
    }

    /// Whether leaving `range` out, with the cuts already made, would leave nothing of the movie. Cut refuses that, and
    /// its buttons are dimmed and say so rather than doing nothing.
    public func cutWouldEmptyMovie(_ range: ClosedRange<Double>) -> Bool {
        let lower = max(0, range.lowerBound), upper = min(duration, range.upperBound)
        guard upper > lower else { return false }
        return cutsIncluding([lower...upper]) == nil
    }

    /// Whether the stretch chosen on the clip can be cut: Cut is dimmed, saying why, where it would leave nothing.
    public var canCutChosenRange: Bool {
        !isMultiClip && (selectedRange.map { !cutWouldEmptyMovie($0) } ?? false)
    }

    /// Leaves `range` (the recording's seconds) out of the movie, joined with cuts it meets.
    public func cut(_ range: ClosedRange<Double>) {
        let lower = max(0, range.lowerBound), upper = min(duration, range.upperBound)
        guard !isMultiClip, upper - lower >= Self.shortestCut, let cuts = cutsIncluding([lower...upper]) else { return }
        // The cut it became, with those it met: the cuts are apart, so only that one holds its start.
        guard let merged = cuts.first(where: { $0.contains(lower) }) else { return }
        change(named: String(localized: "Cut", bundle: .module)) {
            project.cuts = cuts
        }
        selection = .cut(merged.lowerBound)
    }

    /// Keeps only `range` (the recording's seconds) by cutting everything before and after it in one undoable step,
    /// preserving any existing interior cuts while refusing a trim that would leave the movie completely empty.
    public func keepOnly(_ range: ClosedRange<Double>) {
        guard !isMultiClip else { return }
        let lower = max(0, min(range.lowerBound, duration))
        let upper = max(lower, min(range.upperBound, duration))
        guard upper - lower >= Self.shortestCut else { return }
        var additions: [ClosedRange<Double>] = []
        if lower >= Self.shortestCut { additions.append(0...lower) }
        if duration - upper >= Self.shortestCut { additions.append(upper...duration) }
        guard !additions.isEmpty else {
            if selection == .range(range) { selection = .none }
            return
        }
        guard let cuts = cutsIncluding(additions) else { return }
        guard cuts != project.cuts else {
            selection = .none
            return
        }
        change(named: String(localized: "Keep Only", bundle: .module)) {
            project.cuts = cuts
        }
        selection = .none
    }

    // MARK: Undo

    /// Changes made from here until `endContinuousChange()` (a slider or a zoom being dragged) are taken
    /// back as one.
    public func beginContinuousChange() {
        lastUnnamedChange = nil
        continuousRegistered = false
    }

    public func endContinuousChange() {
        continuousRegistered = nil
        lastUnnamedChange = nil
        scheduleSave(immediately: true)
    }

    /// Makes `body`'s change to the project as one step that Undo names `name`.
    private func change(named name: String, _ body: () -> Void) {
        namingChange = true
        body()
        namingChange = false
        undoManager?.setActionName(name)
    }

    private func registerUndo(back old: StudioProject) {
        guard let undoManager else { return }
        // Undoing and redoing register their way back as they are.
        if undoManager.isUndoing || undoManager.isRedoing {
            lastUnnamedChange = nil
        } else {
            if let registered = continuousRegistered {
                guard !registered else { return }
                continuousRegistered = true
            } else if !namingChange {
                let now = Date()
                defer { lastUnnamedChange = now }
                if let last = lastUnnamedChange, now.timeIntervalSince(last) < 0.4 { return }
            }
        }
        if namingChange { lastUnnamedChange = nil }
        undoManager.registerUndo(withTarget: self) { document in
            document.project = old
        }
    }

    // MARK: Time

    /// The parts of the recording the movie keeps, as its composition lays them end to end: the playhead's
    /// time and the movie's are read through the same parts the compositor draws each frame from, so the
    /// playhead is never anywhere but on the frame shown.
    private var keptSegments: [StudioComposition.Segment] {
        if !project.clips.isEmpty {
            return StudioComposition.clipSegments(clips: project.clips, primaryDuration: duration)
        }
        return StudioComposition.keptSegments(duration: duration, cuts: project.cuts, speeds: project.speeds, freezeFrames: project.freezeFrames)
    }

    /// The movie's time for the recording's `time`: the end of a cut for a time inside one.
    public func movieTime(_ time: Double) -> Double {
        if isMultiClip { return min(max(time, 0), timelineDuration) }
        return StudioComposition.movieTime(forSource: time, in: keptSegments)
    }

    /// The recording's time for the movie's `time`.
    public func recordingTime(_ time: Double) -> Double {
        if isMultiClip { return min(max(time, 0), timelineDuration) }
        let segments = keptSegments
        // With all of it cut the movie is empty, and its one time is the recording's end, where the playhead stays.
        guard !segments.isEmpty else { return duration }
        return StudioComposition.sourceTime(time, in: segments)
    }

    // MARK: Keeping

    /// Requests an immediate asynchronous save. Call `flushSave` when the caller must wait for the file.
    public func save() {
        scheduleSave(immediately: true)
    }

    /// Waits for the newest revision, including edits made while an earlier snapshot was being written.
    /// Failed writes leave the document dirty and are surfaced to the window rather than merely logged.
    public func flushSave() async throws {
        guard managesProjectFiles else { throw CocoaError(.fileWriteNoPermission) }
        pendingSave?.cancel()
        pendingSave = nil
        try await persistLatest()
    }

    private func persistLatest() async throws {
        while savedRevision < projectRevision {
            let revision = projectRevision
            let snapshot = project
            saveState = .saving
            do {
                try await projectWriter.save(snapshot, revision: revision, to: folder.appending(path: StudioFiles.project))
                savedRevision = max(savedRevision, revision)
                saveState = savedRevision == projectRevision ? .saved : .pending
            } catch {
                // A failed superseded snapshot does not override the state of a newer save.
                if revision != projectRevision || savedRevision >= revision { continue }
                saveState = .failed(error.localizedDescription)
                Log.studio.error("Saving the Studio project failed: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
                throw error
            }
        }
    }

    private func scheduleSave(immediately: Bool = false) {
        guard managesProjectFiles, hasPendingSave else { return }
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            if !immediately {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            guard !Task.isCancelled, let self else { return }
            try? await persistLatest()
        }
    }

    /// Internal storage injection for deterministic failure and ordering tests.
    func setProjectWriter(_ writer: StudioProjectWriter) {
        projectWriter = writer
    }

    public func markExported() {
        hasUnexportedChanges = false
    }

    /// Splitting an incoming clip can shorten its crossfade and move the
    /// resulting join. Follow that exact source frame in both Undo directions.
    private func followSplit(from old: [StudioProject.TimelineClip], to new: [StudioProject.TimelineClip]) {
        guard !old.isEmpty, !new.isEmpty, abs(old.count - new.count) == 1 else { return }
        let undoing = old.count > new.count
        let before = undoing ? new : old, after = undoing ? old : new
        guard let index = before.indices.first(where: { before[$0] != after[$0] }),
              before[index].transitionIn == .crossfade, before[index].id == after[index].id,
              before[index].sourceStart == after[index].sourceStart,
              after[index].sourceEnd == after[index + 1].sourceStart,
              before[index].sourceEnd == after[index + 1].sourceEnd else { return }
        let original = StudioComposition.clipSegments(clips: before, primaryDuration: duration)
        let split = StudioComposition.clipSegments(clips: after, primaryDuration: duration)
        guard original.indices.contains(index), split.indices.contains(index + 1) else { return }
        let oldTime = original[index].movieStart + (after[index].sourceEnd - original[index].sourceStart) / original[index].speed
        let newTime = split[index + 1].movieStart
        if abs(time - (undoing ? newTime : oldTime)) < 0.000_001 {
            time = undoing ? oldTime : newTime
        }
    }

    private func projectChanged(from old: StudioProject) {
        cachedSplitLayout = nil
        hasUnexportedChanges = true
        projectRevision += 1
        saveState = .pending
        scheduleSave()
        // What is chosen and gone is no longer chosen: a zoom or a cut taken back, or a layout taken back or made
        // side by side.
        if selectionUnavailableInClipMode || selectionIsGone { selection = .none }
        if old.clips.isEmpty != project.clips.isEmpty {
            // The same observation path handles edits, undo and redo. Only the ruler changes clocks.
            if isMultiClip {
                let original = StudioComposition.keptSegments(
                    duration: duration, cuts: old.cuts, speeds: old.speeds, freezeFrames: old.freezeFrames
                )
                time = StudioComposition.movieTime(forSource: time, in: original)
            } else {
                time = recordingTime(time)
            }
        }
        if isMultiClip, old.clips != project.clips {
            followSplit(from: old.clips, to: project.clips)
            time = min(time, timelineDuration)
        }
        // The preview isn't encoded, so the movie's quality is no reason to film it again, and the player sets how
        // loud each sound plays as it plays.
        var seen = project
        seen.quality = old.quality
        seen.audio = old.audio
        if seen != old { scheduleComposition() }
    }

    var selectionIsGone: Bool {
        switch selection {
        case .redaction(let id): !project.redactions.contains { $0.id == id }
        case .textOverlay(let id): !project.textOverlays.contains { $0.id == id }
        case .clip(let id): !project.clips.contains { $0.id == id }
        case .freezeFrame(let id): !project.freezeFrames.contains { $0.id == id }
        case .zoom(let id): !project.zooms.contains { $0.id == id }
        case .cut(let start): !project.cuts.contains { $0.lowerBound == start }
        case .speed(let start): !project.speeds.contains { $0.start == start }
        case .cameraSegment(let id): !canChangeLayoutAlongTheTimeline || !project.cameraSegments.contains { $0.id == id }
        case .range, .none: false
        }
    }

    private func scheduleComposition() {
        // Invalidate immediately, including during the debounce, so an older in-flight result cannot win.
        generation += 1
        rebuild?.cancel()
        previewBuild?.cancel()
        previewState = composition == nil ? .preparing : .updating
        rebuild = Task { [weak self] in
            // Shortly after the last change, so a slider being dragged doesn't make a movie per step.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            await self?.buildPreview()
        }
    }
}

/// The files of a Studio project folder that Studio writes; the history keeps the recording as it was made
/// (source.mp4) and the settings of the movie it holds (exported.json) beside them.
nonisolated public enum StudioFiles {
    public static let telemetry = "telemetry.json"
    public static let project = "project.json"
    public static let exportedProject = "exported.json"
    public static let pendingExport = ".studio-export.pending"

    /// History renames this file to exported.json only after replacing the movie. During
    /// publication or after an interruption, neither the old nor the new marker is proof.
    public static func hasPendingExport(in folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appending(path: pendingExport).path(percentEncoded: false), &info) == 0 || errno != ENOENT
    }
    /// The camera, recorded in a movie of its own while the screen was.
    public static let camera = "camera.mov"
    /// The system's sound and the microphone, each as recorded, in a file of its own (`StudioSound`).
    public static let systemAudio = "system audio.m4a"
    public static let microphone = "microphone.m4a"

    /// Reserved package and project filenames that a custom background asset must never collide with.
    public static let reservedFileNames: Set<String> = [
        "movie.mp4", telemetry.lowercased(), project.lowercased(), exportedProject, pendingExport,
        camera.lowercased(), systemAudio.lowercased(), microphone.lowercased(), StudioSound.pendingFileName,
    ]

    /// Verifies that an asset filename stored in `project.json` is a safe single path component (no slashes,
    /// traversal, or collision with reserved Studio package filenames).
    public static func isValidAssetName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\\"), !name.contains("\0"),
              !reservedFileNames.contains(name.lowercased()) else {
            return false
        }
        return (name as NSString).lastPathComponent == name
    }
}
