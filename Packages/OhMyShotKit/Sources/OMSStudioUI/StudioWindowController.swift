@_spi(StudioUI) import OMSStudio
import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import OMSDesign
import Observation
import OMSCore
import OSLog
import SwiftUI
import UniformTypeIdentifiers
#if DEBUG
import ApplicationServices
#endif

/// Studio keeps the original recording and renders the editable project separately for preview and export.
/// When Capture History retains the project, closing normally updates its movie unless export was
/// cancelled or redactions need review. Otherwise closing asks how to keep unsaved work.
public final class StudioWindowController: NSWindowController, NSWindowDelegate {
    public struct Actions {
        /// Call the review check after encoding, before delivering any result.
        public typealias MakeGIF = @MainActor (URL, @escaping @MainActor () -> Bool, @escaping @Sendable (Double) -> Void) async throws -> Void
        /// Keeps the exported movie (a file in a temporary place) in place of the recording, the recording as it
        /// was made kept in the project, with the settings it was made with; returns the file that now holds
        /// the movie.
        public var keep: (StudioExporter.Movie, StudioProject) throws -> URL
        /// Puts the file on the clipboard.
        public var copy: (URL) -> Void
        /// Saves a copy to the export location; returns where it went.
        public var save: (URL) -> URL?
        /// How far along an export is, from 0 to 1, or nil once it is done: shown in the menu bar while the
        /// window is gone.
        public var progress: (Double?) -> Void
        /// Bind the source and destination when the person asks, before a
        /// temporary movie has to be rendered for an edited project.
        public var prepareGIF: (@MainActor () -> MakeGIF?)?

        public init(
            keep: @escaping (StudioExporter.Movie, StudioProject) throws -> URL, copy: @escaping (URL) -> Void, save: @escaping (URL) -> URL?,
            progress: @escaping (Double?) -> Void, prepareGIF: (@MainActor () -> MakeGIF?)? = nil
        ) {
            self.keep = keep
            self.copy = copy
            self.save = save
            self.progress = progress
            self.prepareGIF = prepareGIF
        }
    }

    /// One of the built-in backgrounds, for the inspector.
    public struct Swatch: Identifiable {
        public let name: String
        public let title: String
        public let picture: CGImage
        public var id: String { name }

        public init(name: String, title: String, picture: CGImage) {
            self.name = name
            self.title = title
            self.picture = picture
        }
    }

    public var onClose: (() -> Void)?
    public var onDiscard: (() -> Void)?
    /// A later retry can finish the project, but cannot re-arm automatic sharing.
    public var onExportFailed: (() -> Void)?
    public var onSaved: ((URL, Bool) -> Void)?
    /// A result-aware copy action for hosts that can report a failed clipboard write.
    public var copyRecording: ((URL) -> Bool)?
    public let studio: StudioDocument
    let model = StudioWindowModel()
    private let actions: Actions
    public let retainsInHistory: Bool
    /// Capture History can change while an existing project is open or exporting.
    public var currentHistoryRetention: (() -> Bool)?
    private var historyWillRetainProject: Bool { currentHistoryRetention?() ?? retainsInHistory }
    let player: AVPlayer
    private let playerView: PlayerLayerView
    private var timeObserver: Any?
    private var pendingSeek: UUID?
    private var itemStatus: NSKeyValueObservation?
    private var playerRate: NSKeyValueObservation?
    private var itemDidEnd: (any NSObjectProtocol)?
    private var observation: Task<Void, Never>?
    private var soundObservation: Task<Void, Never>?
    private var windowLease: ActiveResources.Lease?
    /// The newest exported movie in the history, while the project hasn't changed since.
    private var exported: URL?
    /// True asks waiting export requests to recheck the current revision. False reports cancellation or failure.
    private var exporting: Task<Bool, Never>?
    /// Keep encoding separate from publication so close and cancellation can be exercised without a codec.
    var renderMovie: @MainActor (StudioDocument, StudioProject, URL, @escaping @Sendable (Double) -> Void) async throws -> StudioExporter.Movie = {
        document, project, destination, progress in
        let composition = try await document.makeExportComposition(project: project)
        try Task.checkCancellation()
        return try await StudioExporter.export(composition, to: destination, progress: progress)
    }
    private var exportingPackage: Task<Void, Never>?
    private var packageExportID: UUID?
    private var externallySavedProject: StudioProject?
    var askingToClose = false
    private var makingGIF: Task<Void, Never>?
    /// Set by Cancel: exporting stops, including the export after it that a change made meanwhile asks for.
    private var cancelled = false
    /// The project snapshot for which the user explicitly cancelled export, so closing does not immediately
    /// re-launch a background export without asking.
    var cancelledExportProject: StudioProject?
    /// Runs once the window has closed and its movie is kept.
    private var closeCompletions: [(Bool) -> Void] = []
    private var preparingToClose: Task<Void, Never>?
    /// Imports and pause detection run in order. A forced close cancels the whole queue.
    private var pendingEdits: [Task<Void, Never>] = []
    private var preparedClose: CloseDecision?
    private var closingID: UUID?
    private var didClose: Bool { closingID != nil }
    private var finishedClosing = false

    /// - Parameter movie: the movie in the history, when it was exported from the project as it is now.
    public init(
        document: StudioDocument, title: String, swatches: [Swatch], movie: URL?,
        sourcePath: String? = nil, appName: String? = nil,
        actions: Actions, retainsInHistory: Bool = true
    ) {
        studio = document
        self.actions = actions
        self.retainsInHistory = retainsInHistory
        exported = movie
        let player = AVPlayer()
        self.player = player
        playerView = PlayerLayerView(player: player)
        playerView.onPixelSizeChange = { [weak document] size in document?.setPreviewSize(size) }
        let window = StudioWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1180, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.title = title
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 900, height: 600)
        super.init(window: window)
        model.controller = self
        window.onKeyDown = { [weak self] event in self?.handleKeyDown(event) ?? false }
        let hosting = NSHostingController(rootView: StudioView(
            document: studio, model: model, player: playerView, swatches: swatches, sourcePath: sourcePath, appName: appName
        ))
        hosting.sceneBridgingOptions = [.toolbars]
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(CGSize(width: 1180, height: 780))
        window.center()
        window.delegate = self
        // Laid out now, so the preview's size is known before its first composition is made.
        window.layoutIfNeeded()
        // The window's own undo manager (SwiftUI's, in a hosted window), which Edit › Undo and ⌘Z reach.
        studio.undoManagerProvider = { [weak window] in window?.undoManager }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.playerMoved(to: time.seconds) }
        }
        playerRate = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
            guard player.rate == 0 else { return }
            Task { @MainActor [weak self] in
                guard let self, self.studio.isPlaying, self.player.rate == 0 else { return }
                self.pausePlayback()
            }
        }
        observation = Task { [weak self] in
            guard let studio = self?.studio else { return }
            for await _ in observeValues({ studio.compositionGeneration }) {
                self?.reloadPlayer()
            }
        }
        // How loud each sound plays is set on the player as it plays: the movie isn't made again for it.
        soundObservation = Task { [weak self] in
            guard let studio = self?.studio else { return }
            for await audio in observeValues({ studio.project.audio }) {
                self?.player.currentItem?.audioMix = studio.composition?.audioMix(for: audio)
            }
        }
        studio.loadWaveform()
        // A handoff from quick edits may have already prepared this composition.
        if studio.composition == nil {
            Task { [weak self] in
                guard let self, !didClose else { return }
                await studio.makeComposition()
            }
        }
        studio.save()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func show() {
        guard !finishedClosing else { return }
        if didClose {
            // History can reopen this window while its background export is still running. That export
            // may finish normally, but it must not tear down a window the user has returned to.
            closingID = nil
            completeClose(saved: false)
        }
        if windowLease == nil { windowLease = ActiveResources.shared.acquire(.window) }
        showWindow(nil)
        AppActivation.bringForward(window)
    }

    // MARK: Playing

    func pausePlayback() {
        if player.rate != 0, pendingSeek == nil {
            let time = player.currentTime().seconds
            if time.isFinite { updatePosition(to: time) }
        }
        player.pause()
        studio.isPlaying = false
        model.shuttleRate = 0
    }

    func togglePlay() {
        guard !studio.compositionFailed, studio.composition != nil else { return }
        if player.rate != 0 {
            pausePlayback()
        } else {
            if let composition = studio.composition, currentMovieTime >= composition.duration - 0.05 {
                seek(toMovieTime: 0)
            }
            player.rate = 1
            studio.isPlaying = true
            model.shuttleRate = 1
        }
    }

    private var movieDuration: Double { TransportBar.movieDuration(of: studio) }

    /// A freeze maps many movie positions to one ruler time. Keep the exact player or seek time
    /// while it still represents the current ruler position, even across a preview rebuild.
    var currentMovieTime: Double {
        if !studio.isMultiClip, let time = model.movieTime, time <= movieDuration, loadedRecordingTime(time) == studio.time { return time }
        return loadedMovieTime(studio.time)
    }

    /// Shows the recording at `time` (its seconds; a time inside a cut shows the cut's end).
    func seek(toRecordingTime time: Double) {
        guard time.isFinite else { return }
        studio.time = min(max(time, 0), studio.timelineDuration)
        seekPlayer(to: loadedMovieTime(studio.time))
    }

    func seek(toMovieTime time: Double) {
        guard time.isFinite else { return }
        let limit = studio.isMultiClip ? min(movieDuration, studio.timelineDuration) : movieDuration
        let target = min(max(time, 0), limit)
        studio.time = loadedRecordingTime(target)
        seekPlayer(to: target)
    }

    private func seekPlayer(to time: Double) {
        model.movieTime = time
        guard player.currentItem != nil else { return }
        let id = UUID()
        pendingSeek = id
        player.seek(to: CMTime(seconds: time, preferredTimescale: 6_000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.pendingSeek == id else { return }
                self.pendingSeek = nil
                if !finished, !self.didClose {
                    let actual = self.player.currentTime().seconds
                    if actual.isFinite { self.updatePosition(to: actual) }
                }
            }
        }
    }

    private func updatePosition(to movieTime: Double) {
        let target = min(max(movieTime, 0), movieDuration)
        model.movieTime = target
        studio.time = loadedRecordingTime(target)
    }

    private func playerMoved(to movieTime: Double) {
        guard player.rate != 0, pendingSeek == nil, movieTime.isFinite else { return }
        updatePosition(to: movieTime)
        if player.rate > 0, let composition = studio.composition, movieTime >= composition.duration - 0.02 {
            pausePlayback()
        } else if player.rate < 0, movieTime <= 0.02 {
            pausePlayback()
        }
    }

    /// Maps a timeline time onto the `AVPlayerItem` currently loaded in `player` (whose cuts or speeds may
    /// briefly lag `studio.project` during a debounced rebuild while an edge is dragged).
    func loadedMovieTime(_ recordingTime: Double) -> Double {
        if studio.isMultiClip {
            return min(max(recordingTime, 0), studio.composition?.duration ?? studio.timelineDuration)
        }
        guard let segments = studio.composition?.segments, !segments.isEmpty else {
            return studio.movieTime(recordingTime)
        }
        return StudioComposition.movieTime(forSource: recordingTime, in: segments)
    }

    func loadedRecordingTime(_ movieTime: Double) -> Double {
        if studio.isMultiClip {
            return min(max(movieTime, 0), studio.timelineDuration)
        }
        guard let segments = studio.composition?.segments, !segments.isEmpty else {
            return studio.recordingTime(movieTime)
        }
        return StudioComposition.sourceTime(movieTime, in: segments)
    }

    /// Plays the newest composition from where the preview was.
    private func reloadPlayer() {
        guard let composition = studio.composition else { return }
        let item = AVPlayerItem(asset: composition.asset)
        item.videoComposition = composition.videoComposition
        item.audioMix = composition.audioMix(for: studio.project.audio)
        item.audioTimePitchAlgorithm = StudioComposition.timePitch
        let generation = studio.compositionGeneration
        itemStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Log.studio.error("The Studio preview couldn't play: \(item.error.map(Log.kind(of:)) ?? "no error", privacy: .public), \(String(describing: item.error), privacy: .private)")
            let message = item.error?.localizedDescription ?? String(localized: "The recording couldn’t be read", bundle: .module)
            Task { @MainActor [weak self] in
                guard let self, self.studio.compositionGeneration == generation else { return }
                self.pausePlayback()
                self.studio.previewFailed(message)
            }
        }
        if let itemDidEnd {
            NotificationCenter.default.removeObserver(itemDidEnd)
        }
        itemDidEnd = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.studio.compositionGeneration == generation else { return }
                if let composition = self.studio.composition {
                    self.updatePosition(to: composition.duration)
                }
                self.pausePlayback()
            }
        }
        let previousRate = player.rate
        player.replaceCurrentItem(with: item)
        let limit = studio.isMultiClip ? min(studio.timelineDuration, composition.duration) : studio.timelineDuration
        studio.time = min(max(studio.time, 0), limit)
        seekPlayer(to: currentMovieTime)
        if previousRate > 0 {
            player.rate = previousRate
            model.shuttleRate = previousRate
        } else if previousRate < 0 {
            pausePlayback()
        }
    }

    // MARK: Keeping

    /// The same guard covers keyboard commands and the split Save button. Keep the package backup
    /// available, and take the person to the first proposed mask instead of closing their project.
    private func canOutputMovie() -> Bool {
        guard let first = studio.project.redactions.first(where: { $0.needsReview }) else {
            return !studio.project.requiresRedactionReview
        }
        pausePlayback()
        studio.selection = .redaction(first.id)
        if let span = studio.redactionSpan(for: first.id) {
            seek(toRecordingTime: span.middle)
            model.reveal(span.middle)
        }
        VoiceOver.announce(StudioProject.redactionDeliveryMessage, from: window)
        return false
    }

    /// Exports the movie into the history, once per change; returns its file, or nil when it failed (said
    /// with an alert). A change made while a movie is being made is exported after it, so what is kept, on
    /// closing above all, is the project as it was left.
    private func exportIfNeeded() async -> URL? {
        guard exportingPackage == nil, makingGIF == nil else { return nil }
        cancelled = false
        while true {
            guard !cancelled else { return nil }
            do { try await studio.flushSave() } catch { return nil }
            guard !cancelled, !Task.isCancelled, exportingPackage == nil, makingGIF == nil, canOutputMovie() else { return nil }
            if let exported, !studio.hasUnexportedChanges { return exported }
            if let exporting {
                guard await exporting.value else { return nil }
                continue
            }
            let task = makeExport()
            exporting = task
            guard await task.value else { return nil }
        }
    }

    /// One export of the project as it is now.
    private func makeExport() -> Task<Bool, Never> {
        Task { () -> Bool in
            // What the movie is made from: a change made while it is made waits for the next export.
            let project = studio.project
            model.exportLabel = nil
            model.progress = 0
            defer {
                model.progress = nil
                model.exportLabel = nil
                // Cleared here, before anyone waiting hears the result, so none of them finds it still running.
                exporting = nil
                actions.progress(nil)
            }
            let temporary = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
            do {
                try Task.checkCancellation()
                let movie = try await renderMovie(studio, project, temporary) { fraction in
                    // The export holds the window controller until it ends, so this may too.
                    Task { @MainActor in
                        guard self.exporting != nil, !self.cancelled else { return }
                        self.model.progress = fraction
                        if self.window?.isVisible != true { self.actions.progress(fraction) }
                    }
                }
                try Task.checkCancellation()
                // An edit overtook the encoder. Never publish the older pixels, even momentarily.
                // The waiting loop will render the new revision or guide the user back to review.
                guard studio.project == project else {
                    try? FileManager.default.removeItem(at: temporary)
                    return true
                }
                let url = try actions.keep(movie, project)
                studio.markExported()
                cancelledExportProject = nil
                exported = url
                return true
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                onExportFailed?()
                if !(error is CancellationError), !Task.isCancelled { fail(error) }
                return false
            }
        }
    }

    /// Whether Make GIF can be offered.
    var canMakeGIF: Bool { actions.prepareGIF != nil }

    /// Makes a GIF of the movie as the project is now: from the movie in the history when it was made from the project
    /// as it is, else from one exported for the GIF alone, which the history never sees and which goes once the GIF is
    /// made. The project and the movie in the history stay as they are. Closing the window stops it.
    func makeGIF() {
        guard makingGIF == nil, exporting == nil, exportingPackage == nil, canOutputMovie(),
              let makeGIF = actions.prepareGIF?() else { return }
        let project = studio.project
        let revision = studio.editRevision
        let stillReviewed: @MainActor () -> Bool = { [weak self] in
            guard let self, !didClose, !Task.isCancelled, studio.editRevision == revision,
                  !StudioFiles.hasPendingExport(in: studio.folder) else { return false }
            return studio.project.canDeliverMovie(exportedProject: project)
        }
        let current = studio.hasUnexportedChanges ? nil : exported
        makingGIF = Task {
            model.makesGIF = true
            model.progress = 0
            defer {
                model.progress = nil
                model.makesGIF = false
                makingGIF = nil
            }
            do {
                try Task.checkCancellation()
                try await StudioExporter.withMovie(
                    current: current, composition: { try await self.studio.makeExportComposition(project: project) },
                    progress: { fraction in Task { @MainActor in self.showGIFProgress(fraction) } },
                    { movie, progress in
                        try Task.checkCancellation()
                        guard stillReviewed() else { throw CancellationError() }
                        try await makeGIF(movie, stillReviewed, progress)
                    }
                )
                try Task.checkCancellation()
                VoiceOver.announce(String(localized: "GIF made", bundle: .module), from: window)
            } catch {
                if !(error is CancellationError), !Task.isCancelled { fail(error, title: String(localized: "The GIF couldn’t be made", bundle: .module)) }
            }
        }
    }

    /// Stops the GIF being made: nothing of it is kept.
    func cancelGIF() {
        makingGIF?.cancel()
    }

    private func showGIFProgress(_ fraction: Double) {
        guard makingGIF != nil, model.makesGIF else { return }
        model.progress = fraction
    }

    func copyMovie() {
        guard makingGIF == nil else { return NSSound.beep() }
        Task {
            guard let url = await exportIfNeeded() else { return }
            if let copyRecording {
                guard copyRecording(url) else {
                    model.showCopyFeedback(.failed)
                    VoiceOver.announce(String(localized: "Couldn’t copy", bundle: .module), from: window)
                    return
                }
            } else {
                actions.copy(url)
            }
            model.showCopyFeedback(.copied)
            VoiceOver.announce(String(localized: "Copied", bundle: .module), from: window)
        }
    }

    func saveMovie() {
        guard makingGIF == nil else { return NSSound.beep() }
        Task {
            guard let url = await exportIfNeeded() else { return }
            guard saveCopy(url) != nil else { return NSSound.beep() }
            model.flashSaved()
            VoiceOver.announce(String(localized: "Saved", bundle: .module), from: window)
        }
    }

    @discardableResult
    func saveCopy(_ url: URL) -> URL? {
        let project = studio.project
        guard canOutputMovie(), let destination = actions.save(url) else { return nil }
        externallySavedProject = project
        onSaved?(destination, studio.project == project)
        return destination
    }

    func saveMovieAs() {
        guard makingGIF == nil else { return NSSound.beep() }
        guard let window else { return }
        Task {
            guard let url = await exportIfNeeded() else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = url.lastPathComponent
            panel.allowedContentTypes = [.mpeg4Movie]
            guard await panel.beginSheetModal(for: window) == .OK, let destination = panel.url,
                  !studio.hasUnexportedChanges, canOutputMovie() else { return }
            if let result = await saveCopyAs(from: url, to: destination) {
                switch result {
                case .saved(_):
                    model.flashSaved()
                    VoiceOver.announce(String(localized: "Saved", bundle: .module), from: window)
                case .failed(let failure):
                    fail(failure)
                case .cancelled:
                    break
                }
            }
        }
    }

    /// Exports a self-contained `.omsstudio` project package containing the recorded movie, telemetry, project
    /// settings, and any sidecar assets so the project can be archived, shared, or reopened later.
    func exportProjectPackage(closeAfterSaving: Bool = false) {
        guard !didClose, makingGIF == nil, exporting == nil, exportingPackage == nil, let window else {
            if closeAfterSaving {
                askingToClose = false
                completeClose(saved: false)
            }
            return NSSound.beep()
        }
        let id = UUID()
        packageExportID = id
        exportingPackage = Task {
            var shouldClose = false
            defer {
                exportingPackage = nil
                packageExportID = nil
                model.exportLabel = nil
                model.progress = nil
                if closeAfterSaving, !didClose {
                    askingToClose = false
                    if shouldClose { prepareClose() }
                    else { completeClose(saved: false) }
                }
            }
            do {
                try await studio.flushSave()
            } catch {
                fail(error, title: String(localized: "The project package couldn’t be exported", bundle: .module))
                return
            }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(window.title).\(StudioPackage.fileExtension)"
            panel.allowedContentTypes = [StudioPackage.contentType]
            panel.message = String(localized: "Editable projects include the uncut, unredacted source movie, pointer and click data, and any camera or audio tracks. Recorded keystrokes are included unless you strip them. Export a movie to share only the edited result.", bundle: .module)
            let strip = NSButton(checkboxWithTitle: String(localized: "Strip recorded keystrokes", bundle: .module), target: nil, action: nil)
            strip.state = .on
            strip.sizeToFit()
            panel.accessoryView = strip
            guard !Task.isCancelled, await panel.beginSheetModal(for: window) == .OK, !Task.isCancelled, let destination = panel.url else { return }
            let sourceMovie = studio.source
            let studioFolder = studio.folder
            let project = studio.project
            model.exportLabel = String(localized: "Exporting project package…", bundle: .module)
            model.progress = 0
            do {
                try await Self.writePackage(source: sourceMovie, folder: studioFolder, project: project, to: destination,
                                            stripKeystrokes: strip.state == .on, duration: studio.duration) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.packageExportID == id else { return }
                        self.model.progress = max(self.model.progress ?? 0, fraction)
                    }
                }
                externallySavedProject = project
                shouldClose = true
                model.flashSaved()
                VoiceOver.announce(String(localized: "Saved", bundle: .module), from: window)
            } catch {
                if !(error is CancellationError), !Task.isCancelled {
                    fail(error, title: String(localized: "The project package couldn’t be exported", bundle: .module))
                }
            }
        }
    }

    @concurrent private static func writePackage(
        source: URL, folder: URL, project: StudioProject, to destination: URL, stripKeystrokes: Bool, duration: Double,
        progress: @Sendable (Double) -> Void
    ) async throws {
        try StudioPackage.export(sourceMovie: source, studioFolder: folder, project: project, to: destination,
                                 stripKeystrokes: stripKeystrokes, movieDuration: duration, progress: progress)
    }

    func saveCopyAs(from source: URL, to destination: URL?) async -> SaveOutcome? {
        await saveCopyAs(from: source, to: destination) { source, destination in
            await AtomicFileCopy.save(source, as: destination)
        }
    }

    func saveCopyAs(from source: URL, to destination: URL?, save: (URL, URL) async -> SaveOutcome) async -> SaveOutcome? {
        guard let destination, canOutputMovie() else { return nil }
        let project = studio.project
        let outcome = await save(source, destination)
        if case .saved(let url) = outcome {
            if studio.project == project { externallySavedProject = project }
            onSaved?(url, studio.project == project)
        }
        return outcome
    }

    // MARK: Asynchronous edits

    func enqueueProjectEdit(onFinish: (() -> Void)? = nil, _ operation: @escaping (StudioDocument) async -> Void) {
        guard !didClose else {
            onFinish?()
            return
        }
        let previous = pendingEdits.last
        let task = Task {
            defer {
                pendingEdits.removeFirst()
                onFinish?()
            }
            await previous?.value
            guard !Task.isCancelled, !didClose else { return }
            await operation(studio)
        }
        pendingEdits.append(task)
    }

    /// Opens a file chooser to append an external MP4 or MOV clip onto the Studio timeline.
    func importVideoClip() {
        guard let window, studio.clipConversionIssue == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, .movie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Add Clip", bundle: .module)
        panel.message = String(localized: "Choose a video to add to the timeline.", bundle: .module)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                self?.importVideoClip(from: url)
            }
        }
    }

    func importVideoClip(from url: URL) {
        enqueueProjectEdit { document in
            do {
                try await document.appendVideoClip(from: url)
            } catch {
                guard !Task.isCancelled, !self.didClose else { return }
                Log.studio.error("Importing video clip failed: \(String(describing: error), privacy: .private)")
                self.fail(error, title: String(localized: "The video clip couldn’t be added", bundle: .module))
            }
        }
    }

    /// Asks for a picture for the movie's background, in a sheet, and makes it the background: from the Desktop
    /// Pictures folder until one has been chosen. A file that isn't a picture beeps, as in the editor.
    func chooseBackgroundPicture() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Use Picture", bundle: .module)
        panel.message = String(localized: "Choose a picture for the movie’s background.", bundle: .module)
        if studio.lastPicture == nil {
            let pictures = URL(filePath: "/System/Library/Desktop Pictures", directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: pictures.path(percentEncoded: false)) { panel.directoryURL = pictures }
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            // Counted as the sheet goes, so a quit straight after waits for it.
            MainActor.assumeIsolated {
                self?.enqueueProjectEdit { document in
                    do {
                        try await document.choosePicture(at: url)
                    } catch {
                        guard !Task.isCancelled else { return }
                        Log.studio.error("Choosing a Studio background picture failed: \(String(describing: error), privacy: .private)")
                        NSSound.beep()
                    }
                }
            }
        }
    }

    // MARK: Window

    /// Whether closing would export: the project changed since the movie in the history was made.
    public var hasUnexportedChanges: Bool {
        studio.hasUnexportedChanges
    }

    /// Includes edits still waiting for media to load or audio analysis to finish.
    public var hasPendingProjectSave: Bool { studio.hasPendingSave || !pendingEdits.isEmpty }

    /// Whether a GIF is being made, which closing stops and waits for.
    public var isMakingGIF: Bool { makingGIF != nil }

    /// Whether a `.omsstudio` package export is in progress, which closing and quitting wait for.
    public var isExportingPackage: Bool { exportingPackage != nil }

    /// Whether a movie is being exported after the window closed (the menu bar shows how far along).
    public var isExportingAfterClosing: Bool {
        exporting != nil && window?.isVisible != true
    }

    /// Stops the export under way, keeping nothing of it: the history keeps the movie it had, and the
    /// changes wait for the next export.
    public func cancelExport() {
        if let exportingPackage {
            exportingPackage.cancel()
            return
        }
        guard let exporting else { return }
        cancelled = true
        cancelledExportProject = studio.project
        exporting.cancel()
    }

    /// Closes the window after resolving any unsaved changes. Cancellation leaves it open.
    public func close(then done: @escaping () -> Void) {
        closeIfSaved { saved in if saved { done() } }
    }

    /// A failed project write cancels closing (and, for the app coordinator, quitting). The window stays
    /// open with its unsaved state and Retry action; exported movies never stand in for the editable project.
    public func closeIfSaved(then done: @escaping (Bool) -> Void) {
        guard !finishedClosing else { return done(true) }
        closeCompletions.append(done)
        prepareClose(.quit)
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        prepareClose()
        return false
    }

    var requiresExternalCopy: Bool { !historyWillRetainProject && externallySavedProject != studio.project }

    enum CloseAction: Equatable {
        case keep, quit, exportAndSave, discard(StudioProject), skipExport(StudioProject)
    }

    enum CloseDecision: Equatable {
        case cancel, confirmExternalCopy, confirmCancelledExport, discard, skipExport, keep
    }

    /// Re-evaluate work that can change during every suspension, including a new edit arriving during
    /// the last write. A destructive choice applies only to the revision that was shown in its alert.
    func closeDecision(for request: CloseAction) async throws -> CloseDecision {
        var action = request
        while !didClose, !Task.isCancelled {
            if let makingGIF {
                if action != .quit { makingGIF.cancel() }
                await makingGIF.value
                continue
            }
            if let last = pendingEdits.last {
                await last.value
                continue
            }
            if let exportingPackage {
                await exportingPackage.value
                continue
            }
            guard window?.attachedSheet == nil else { return .cancel }
            if !historyWillRetainProject, let exporting {
                _ = await exporting.value
                continue
            }
            let discard = action == .discard(studio.project) && !historyWillRetainProject
            if requiresExternalCopy, !discard, action != .exportAndSave { return .confirmExternalCopy }
            do {
                try await studio.flushSave()
            } catch {
                guard discard, action == .discard(studio.project), !historyWillRetainProject else { throw error }
            }
            guard !didClose, !Task.isCancelled else { return .cancel }
            guard pendingEdits.isEmpty, exportingPackage == nil, makingGIF == nil else { continue }
            guard window?.attachedSheet == nil else { return .cancel }
            if action == .exportAndSave {
                guard let movie = await exportIfNeeded(), !didClose, !Task.isCancelled else { return .cancel }
                guard saveCopy(movie) != nil else {
                    fail(CocoaError(.fileWriteUnknown), title: String(localized: "The edited movie couldn’t be saved", bundle: .module))
                    return .cancel
                }
                action = .keep
                continue
            }
            if !historyWillRetainProject {
                guard exporting == nil else { continue }
                if action == .discard(studio.project) { return .discard }
                return requiresExternalCopy ? .confirmExternalCopy : .skipExport
            }
            if studio.hasUnexportedChanges, cancelledExportProject == studio.project {
                return action == .quit || action == .skipExport(studio.project) ? .skipExport : .confirmCancelledExport
            }
            return .keep
        }
        return .cancel
    }

    func prepareClose(_ action: CloseAction = .keep) {
        guard preparingToClose == nil, !askingToClose, !didClose else { return }
        guard let window else { return completeClose(saved: false) }
        preparingToClose = Task {
            do {
                let decision = try await closeDecision(for: action)
                preparingToClose = nil
                guard !didClose, !Task.isCancelled else { return }
                switch decision {
                case .cancel:
                    completeClose(saved: false)
                case .confirmExternalCopy:
                    askingToClose = true
                    confirmExternalCopy(for: window)
                case .confirmCancelledExport:
                    askingToClose = true
                    confirmCancelledExport(for: window)
                case .discard, .skipExport, .keep:
                    preparedClose = decision
                    if decision == .discard { onDiscard?() }
                    window.close()
                }
            } catch {
                preparingToClose = nil
                guard !didClose, !Task.isCancelled else { return }
                show()
                completeClose(saved: false)
            }
        }
    }

    public func windowWillClose(_ notification: Notification) {
        SharedColorPanel.dismiss(for: model)
        let id = UUID()
        closingID = id
        let decision = preparedClose
        preparedClose = nil
        let gif = makingGIF
        let packageExport = exportingPackage
        let lastEdit = pendingEdits.last
        let preparation = preparingToClose
        preparation?.cancel()
        for task in pendingEdits { task.cancel() }
        gif?.cancel()
        pausePlayback()
        let shouldExport = (decision == .keep || decision == nil) && historyWillRetainProject
            && studio.hasUnexportedChanges && !studio.project.requiresRedactionReview
        guard gif != nil || packageExport != nil || lastEdit != nil || preparation != nil || shouldExport else {
            return finishClosing(id, decision: decision)
        }
        Task {
            await preparation?.value
            await gif?.value
            await packageExport?.value
            await lastEdit?.value
            guard closingID == id else { return }
            if shouldExport, historyWillRetainProject, !studio.project.requiresRedactionReview { _ = await exportIfNeeded() }
            finishClosing(id, decision: decision)
        }
    }

    private func finishClosing(_ id: UUID, decision: CloseDecision?) {
        guard closingID == id, !finishedClosing else { return }
        // A background export can outlive the old History setting. Keep the window's hold on the
        // recording and ask for a copy before the coordinator can release the last reference.
        if decision != nil, decision != .discard, requiresExternalCopy {
            closingID = nil
            show()
            prepareClose()
            return
        }
        finishedClosing = true
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        playerRate = nil
        if let itemDidEnd { NotificationCenter.default.removeObserver(itemDidEnd) }
        itemDidEnd = nil
        observation?.cancel()
        soundObservation?.cancel()
        player.replaceCurrentItem(with: nil)
        itemStatus = nil
        studio.releasePreview()
        windowLease = nil
        onClose?()
        completeClose(saved: true)
    }

    func completeClose(saved: Bool) {
        let completions = closeCompletions
        closeCompletions = []
        completions.forEach { $0(saved) }
    }

    private func fail(_ error: any Error, title: String = String(localized: "The movie couldn’t be exported", bundle: .module)) {
        NSSound.beep()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        if let failure = error as? ExportFailure {
            alert.informativeText = "\(failure.summary)\n\(failure.detail)"
        } else {
            alert.informativeText = error.localizedDescription
        }
        guard let window, window.isVisible else {
            NSApp.activate()
            alert.runModal()
            return
        }
        alert.beginSheetModal(for: window, completionHandler: nil)
    }

    // MARK: Menu commands

    @objc func copy(_ sender: Any?) {
        copyMovie()
    }

    @objc func save(_ sender: Any?) {
        saveMovie()
    }

    #if DEBUG
    private func axValue(_ element: AXUIElement, _ attribute: CFString) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &result) == .success else { return nil }
        return result
    }

    private func findAX(_ predicate: (AXUIElement) -> Bool) -> AXUIElement? {
        guard let window else { return nil }
        let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let windows = axValue(app, kAXWindowsAttribute as CFString) as? [AXUIElement] ?? []
        guard let target = windows.first(where: { axValue($0, kAXTitleAttribute as CFString) as? String == window.title }) else { return nil }
        var pending = [target]
        while let element = pending.popLast() {
            if predicate(element) { return element }
            pending += axValue(element, kAXChildrenAttribute as CFString) as? [AXUIElement] ?? []
        }
        return nil
    }

    static let keyboardCheckDefaults = [
        "timelineAccessible": false, "timelineFocus": false, "optionArrowSelectsZoom": false,
        "deleteRemovesChosenZoom": false, "undoRestoresZoom": false, "markIn": false, "arrowSeeks": false,
        "markOut": false, "deleteCutsRange": false, "undoRestoresRange": false, "timeFieldFocus": false,
        "timeFieldSet": false, "returnCommitsTime": false, "playheadAXIncrement": false, "playheadAXMoves": false
    ]

    static func debugAlternativeStart(for zoom: StudioProject.Zoom) -> String? {
        let latest = zoom.end - StudioProject.shortestZoom
        let before = StudioTimeInput.format(zoom.start)
        for candidate in [min(zoom.start + 0.1, latest), max(0, zoom.start - 0.1)] {
            let text = StudioTimeInput.clock(candidate, rounding: .down)
            if text != before, let time = StudioTimeInput.parse(text), time <= latest { return text }
        }
        return nil
    }

    /// Runs against the synthetic demo's real responder chain and accessibility elements. It leaves
    /// the project as it found it and never posts a key to another app or to the global event stream.
    public func debugKeyboardChecks() async -> [String: Bool] {
        var checks = Self.keyboardCheckDefaults
        guard let window else {
            checks["window"] = false
            return checks
        }
        let original = studio.project
        let originalTime = studio.time
        let originalSelection = studio.selection
        defer {
            studio.project = original
            studio.selection = originalSelection
            seek(toRecordingTime: originalTime)
        }
        func key(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ) else { return }
            window.sendEvent(event)
        }
        func until(_ predicate: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(2)
            while !predicate(), ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
            }
            return predicate()
        }
        guard let timeline = findAX({ axValue($0, kAXIdentifierAttribute as CFString) as? String == "studio-timeline" }) else {
            return checks
        }
        checks["timelineAccessible"] = true
        checks["timelineFocus"] = AXUIElementSetAttributeValue(timeline, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
        studio.selection = .none
        seek(toRecordingTime: 0)
        key(124, String(UnicodeScalar(NSRightArrowFunctionKey)!), modifiers: .option)
        checks["optionArrowSelectsZoom"] = await until { studio.selectedZoom != nil }
        if let id = studio.selectedZoom {
            let zooms = studio.project.zooms
            let remaining = zooms.filter { $0.id != id }
            if remaining.count == zooms.count - 1 {
                key(51, "\u{7F}")
                checks["deleteRemovesChosenZoom"] = await until { studio.project.zooms == remaining }
                if checks["deleteRemovesChosenZoom"] == true {
                    _ = debugUndo()
                    checks["undoRestoresZoom"] = await until { studio.project.zooms == zooms }
                }
            }
        }
        studio.selection = .none
        seek(toRecordingTime: min(0.5, studio.duration / 4))
        key(34, "i")
        checks["markIn"] = await until { studio.selectedRange != nil }
        let before = studio.time
        key(124, String(UnicodeScalar(NSRightArrowFunctionKey)!))
        checks["arrowSeeks"] = await until { studio.time > before }
        key(31, "o")
        checks["markOut"] = await until { studio.selectedRange.map { abs($0.upperBound - studio.time) < 0.001 } ?? false }
        if checks["markOut"] == true {
            let oldCuts = studio.project.cuts
            key(51, "\u{7F}")
            checks["deleteCutsRange"] = await until { studio.project.cuts != oldCuts }
            if checks["deleteCutsRange"] == true {
                _ = debugUndo()
                checks["undoRestoresRange"] = await until { studio.project.cuts == oldCuts }
            }
        }
        if let zoom = studio.project.zooms.first {
            studio.selection = .zoom(zoom.id)
            func startField() -> AXUIElement? {
                findAX { axValue($0, kAXIdentifierAttribute as CFString) as? String == "studio-start-time" }
            }
            if await until({ startField() != nil }), let field = startField() {
                checks["timeFieldFocus"] = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
                if let target = Self.debugAlternativeStart(for: zoom), let start = StudioTimeInput.parse(target) {
                    checks["timeFieldSet"] = AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, target as CFString) == .success
                    if checks["timeFieldFocus"] == true, checks["timeFieldSet"] == true {
                        key(36, "\r")
                        checks["returnCommitsTime"] = await until {
                            guard let current = studio.project.zooms.first(where: { $0.id == zoom.id }) else { return false }
                            return abs(current.start - start) < 0.002 && StudioTimeInput.format(current.start) == target
                        }
                    }
                }
            }
        }
        let playheadLabel = String(localized: "Playhead", bundle: .module)
        if let playhead = findAX({ axValue($0, kAXDescriptionAttribute as CFString) as? String == playheadLabel }) {
            let before = studio.time
            checks["playheadAXIncrement"] = AXUIElementPerformAction(playhead, kAXIncrementAction as CFString) == .success
            if checks["playheadAXIncrement"] == true {
                checks["playheadAXMoves"] = await until { studio.time > before }
            }
        }
        return checks
    }

    /// Exercises the actual SwiftUI buttons through this process's own accessibility tree. No global
    /// input, external application or user capture is involved in the synthetic Studio checks.
    public func debugTimelineControl(_ action: String) -> Bool {
        let label: String
        switch action {
        case "zoom-in": label = String(localized: "Zoom In Timeline", bundle: .module)
        case "zoom-out": label = String(localized: "Zoom Out Timeline", bundle: .module)
        case "fit-selection": label = String(localized: "Fit Selection", bundle: .module)
        case "fit": label = String(localized: "Fit", bundle: .module)
        default: return false
        }
        guard let button = findAX({ element in
            let role = axValue(element, kAXRoleAttribute as CFString) as? String
            let title = axValue(element, kAXTitleAttribute as CFString) as? String
            let description = axValue(element, kAXDescriptionAttribute as CFString) as? String
            return role == kAXButtonRole as String && (title == label || description == label)
        }) else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    /// For scripted screenshots that show nothing: the window behind the wallpaper in the middle of the
    /// main display.
    public func showBehindWallpaper() {
        guard let window else { return }
        if windowLease == nil { windowLease = ActiveResources.shared.acquire(.window) }
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        if let screen = NSScreen.screens.first {
            window.setFrameOrigin(CGPoint(x: screen.frame.midX - window.frame.width / 2, y: screen.frame.midY - window.frame.height / 2))
        }
        window.orderFront(nil)
    }

    /// Moves the preview to `time` (the recording's seconds), for scripted renders.
    public func debugSeek(to time: Double) {
        seek(toRecordingTime: time)
    }

    /// Changes the padding, as its slider does, for scripted checks.
    public func debugSetPadding(_ padding: Double) {
        studio.project.padding = padding
    }

    /// Plays or pauses, as Space does, for scripted checks.
    public func debugTogglePlay() {
        togglePlay()
    }

    /// The preview's player, for scripted checks: its item's status, whether its layer has a frame to show,
    /// and where it is.
    public var debugPlayerState: String {
        let item = player.currentItem
        return "item \(item.map { "\($0.status.rawValue)" } ?? "none"), size \(item.map { "\(Int($0.presentationSize.width))x\(Int($0.presentationSize.height))" } ?? "-"), time \(String(format: "%.2f", player.currentTime().seconds)), rate \(player.rate), ready \(playerView.isReadyForDisplay)"
    }

    /// Chooses the first zoom, as a click on the timeline would, for scripted renders.
    public func debugSelectFirstZoom() {
        if let id = studio.project.zooms.first?.id { studio.selection = .zoom(id) }
    }

    /// Exports as Copy would, without the clipboard: keeps the movie in the history.
    public func debugExport() async -> URL? {
        await exportIfNeeded()
    }

    /// Leaves `range` (the recording's seconds) out, as Cut does, for scripted renders.
    public func debugCut(_ range: ClosedRange<Double>) {
        studio.cut(range)
    }

    /// Chooses a stretch on the clip, as a drag along it does, for scripted renders.
    public func debugChoose(_ range: ClosedRange<Double>?) {
        if let range { studio.selection = .range(range) } else if studio.selectedRange != nil { studio.selection = .none }
    }

    /// Sends Undo down the window's responder chain as Edit › Undo would, for scripted checks; returns who
    /// answered and whether the project's undo manager is the one used.
    public func debugUndo() -> String {
        let undo = Selector(("undo:"))
        var responder = window?.firstResponder
        var chain: [String] = []
        while let current = responder {
            chain.append("\(type(of: current))\(current.responds(to: undo) ? "*" : "")")
            if current.responds(to: undo), current.tryToPerform(undo, with: nil) {
                return "answered by \(type(of: current)); chain \(chain.joined(separator: " > ")); same manager \(current.undoManager === studio.undoManager)"
            }
            responder = current.nextResponder
        }
        return "nobody answered; chain \(chain.joined(separator: " > "))"
    }

    /// Exports and cancels it `after` seconds in, for scripted checks; returns what was left.
    public func debugExportAndCancel(after delay: Duration) async -> String {
        let export = Task { await exportIfNeeded() }
        try? await Task.sleep(for: delay)
        cancelExport()
        let url = await export.value
        return "result \(url?.lastPathComponent ?? "nil"), changes waiting \(studio.hasUnexportedChanges), progress \(model.progress.map { String($0) } ?? "nil"), sheet \(window?.attachedSheet != nil), exporting \(exporting != nil)"
    }

    /// Closes without exporting, for cleaning up after scripted checks.
    public func debugCloseWithoutExporting() {
        studio.markExported()
        window?.close()
    }
    #endif
}

/// Window subclass forwarding key-down events to the controller for window-level timeline shortcuts.
private final class StudioWindow: NSWindow {
    var onKeyDown: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }
}


/// What the window's toolbar and overlay show.
@Observable
final class StudioWindowModel {
    enum TimelineZoomAction: Equatable {
        case zoomIn
        case zoomOut
        case reset
    }

    weak var controller: StudioWindowController?
    /// How far along an export or a GIF is, from 0 to 1; nil while none runs.
    var progress: Double?
    /// Optional label override shown under the progress bar; nil falls back to "Exporting…" or "Making the GIF…".
    var exportLabel: String?
    /// What runs is a GIF being made, rather than an export.
    var makesGIF = false
    /// Signals the timeline viewport to reveal `time` after a window-level keyboard seek or navigation.
    var revealRequest: (id: Int, time: Double)?
    /// Signals the timeline viewport to zoom in, zoom out, or reset from keyboard shortcuts (`⌘=`, `⌘-`, `⌘0`).
    var timelineZoomRequest: (id: Int, action: TimelineZoomAction)?
    /// Current playback shuttle rate (`0` when paused, `1`/`2`/`4` forward, `-1`/`-2` reverse).
    var shuttleRate: Float = 0
    /// The exact movie clock can keep moving while the ruler holds on a frozen frame.
    var movieTime: Double?
    /// Whether `StudioZoomAim` currently holds keyboard focus so arrow keys nudge the target instead of seeking.
    var isAimingFocused = false
    var redactionCanvasFocused = false
    var focusedRedactionSpan: StudioRedactionSpan.ID?
    private(set) var detectingPauses = false
    private(set) var removedPauses: Int?
    enum CopyFeedback { case copied, failed }
    private(set) var copyFeedback: CopyFeedback?
    private(set) var splitFeedback: String?
    @ObservationIgnored private var splitReset: Task<Void, Never>?
    var saved = false
    @ObservationIgnored private var copiedReset: Task<Void, Never>?
    @ObservationIgnored private var savedReset: Task<Void, Never>?

    func removePauses() {
        guard let controller, !detectingPauses, !controller.studio.isMultiClip else { return }
        detectingPauses = true
        removedPauses = nil
        controller.enqueueProjectEdit(onFinish: { self.detectingPauses = false }) { document in
            let removed = await document.removePauses()
            guard !Task.isCancelled, !document.isMultiClip else { return }
            self.removedPauses = removed
        }
    }

    func reveal(_ time: Double) {
        revealRequest = ((revealRequest?.id ?? 0) + 1, time)
    }

    func requestTimelineZoom(_ action: TimelineZoomAction) {
        timelineZoomRequest = ((timelineZoomRequest?.id ?? 0) + 1, action)
    }

    func showCopyFeedback(_ feedback: CopyFeedback) {
        copyFeedback = feedback
        copiedReset = resetFeedback(replacing: copiedReset) { [weak self] in self?.copyFeedback = nil }
    }

    func showSplitFeedback(_ reason: String?) {
        splitFeedback = reason
        splitReset?.cancel()
        guard reason != nil else { return }
        splitReset = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.splitFeedback = nil
        }
    }

    func flashSaved() {
        saved = true
        savedReset = resetFeedback(replacing: savedReset) { [weak self] in self?.saved = false }
    }
}

/// The preview: the movie fitted in the view with nothing behind it, so the canvas sits on the window's
/// ground rather than between black bars.
final class PlayerLayerView: NSView {
    /// Hears the view's size in pixels when it settles: after a live resize rather than all through it.
    var onPixelSizeChange: ((CGSize) -> Void)?
    private let playerLayer = AVPlayerLayer()

    /// Whether the layer has a frame to show.
    var isReadyForDisplay: Bool {
        playerLayer.isReadyForDisplay
    }
    /// The picture border around the movie, so a pale background holds against the window's ground.
    private let edge = CALayer()
    private var reportedSize: CGSize?
    private var videoRectObservation: NSKeyValueObservation?

    init(player: AVPlayer) {
        super.init(frame: .zero)
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.clear.cgColor
        wantsLayer = true
        edge.borderWidth = 0.5
        edge.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "hidden": NSNull()]
        playerLayer.addSublayer(edge)
        videoRectObservation = playerLayer.observe(\.videoRect) { [weak self] _, _ in
            DispatchQueue.main.async { self?.placeEdge() }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(String(localized: "Preview", bundle: .module))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func makeBackingLayer() -> CALayer {
        playerLayer
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if !inLiveResize { reportSize() }
        placeEdge()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        placeEdge()
    }

    /// The border on the movie's own rectangle, once there is one: the separator's hairline, the 1 pt
    /// contrast hairline under Increase Contrast.
    private func placeEdge() {
        let rect = playerLayer.videoRect
        edge.isHidden = rect.isEmpty
        edge.frame = rect
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        edge.borderWidth = contrast ? 1 : 0.5
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.isDark
            edge.borderColor = contrast
                ? NSColor(white: dark ? 1 : 0, alpha: dark ? 0.5 : 0.35).cgColor
                : NSColor.separatorColor.cgColor
        }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        reportSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        reportSize()
    }

    private func reportSize() {
        let size = convertToBacking(bounds).size
        guard size.width > 0, size.height > 0, size != reportedSize else { return }
        reportedSize = size
        onPixelSizeChange?(size)
    }
}
